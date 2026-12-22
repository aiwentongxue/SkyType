// SkyType uses Indigo key transitions rather than attaching an external
// keyboard. The system can keep showing its own software keyboard, including
// in notification replies and shortcut prompts outside our app.
trait KeyEdgeWriter {
    async fn edge(&mut self, usage: KeyboardUsage, state: ButtonState) -> Result<(), HidError>;
}

impl KeyEdgeWriter for IndigoHidClient<Box<dyn idevice::ReadWrite>> {
    async fn edge(&mut self, usage: KeyboardUsage, state: ButtonState) -> Result<(), HidError> {
        tokio::time::timeout(
            Duration::from_millis(180),
            self.send_keyboard(u64::from(usage.raw()), state),
        ).await.map_err(|_| HidError::Device(
            IdeviceError::UnexpectedResponse("Indigo key delivery timed out".into())
        ))?
    }
}

struct EdgeKeyboard<'a, T> {
    hid: &'a mut T,
    // Retained outside the future so timeout/cancellation can also release.
    held: &'a mut BTreeSet<KeyboardUsage>,
}

fn modifier(usage: KeyboardUsage) -> bool {
    (0xe0..=0xe7).contains(&usage.raw())
}

impl<T: KeyEdgeWriter> EdgeKeyboard<'_, T> {
    async fn release_except(&mut self, keep: &BTreeSet<KeyboardUsage>) -> Result<(), HidError> {
        let mut release: Vec<_> = self.held.difference(keep).copied().collect();
        release.sort_by_key(|key| modifier(*key));
        let mut failure = None;
        for key in release {
            match self.hid.edge(key, ButtonState::Up).await {
                Ok(()) => { self.held.remove(&key); }
                Err(error) => { failure.get_or_insert(error); }
            }
        }
        failure.map_or(Ok(()), Err)
    }
}

impl<T: KeyEdgeWriter> KeyboardStateSink for EdgeKeyboard<'_, T> {
    async fn replace(&mut self, pressed: BTreeSet<KeyboardUsage>) -> Result<(), HidError> {
        // Release regular keys before modifiers. Press modifiers first for
        // Cmd-V, Shift, etc. Preserve shared keys while changing a chord.
        self.release_except(&pressed).await?;
        let mut down: Vec<_> = pressed.difference(self.held).copied().collect();
        down.sort_by_key(|key| !modifier(*key));
        for key in down {
            // A failed write might have reached the device. Never repeat a
            // key-down. Try to lift every held key even if one release fails.
            self.held.insert(key);
            if let Err(error) = self.hid.edge(key, ButtonState::Down).await {
                let _ = self.release_except(&BTreeSet::new()).await;
                return Err(error);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod soft_keyboard_tests {
    use super::*;
    use ButtonState::{Down, Up};

    #[derive(Default)]
    struct Recorder {
        events: Vec<(u8, ButtonState)>,
        fail_at: Vec<usize>,
        stall_at: Option<usize>,
    }
    impl KeyEdgeWriter for Recorder {
        async fn edge(&mut self, key: KeyboardUsage, state: ButtonState) -> Result<(), HidError> {
            self.events.push((key.raw(), state));
            if self.stall_at == Some(self.events.len()) {
                std::future::pending::<()>().await;
            }
            if self.fail_at.contains(&self.events.len()) {
                return Err(HidError::Device(IdeviceError::ServiceNotFound));
            }
            Ok(())
        }
    }

    #[tokio::test]
    async fn paste_shift_and_plain_taps_leave_no_held_key() {
        let mut writer = Recorder::default();
        let mut keys = BTreeSet::new();
        let mut sink = EdgeKeyboard { hid: &mut writer, held: &mut keys };
        let mut cleanup = InputCleanupState::default();
        for (usage, modifiers) in [(0x19, 8), (4, 2), (5, 0)] {
            handle_keyboard_intent_with_sink(KeyboardIntent::Tap { usage, modifiers },
                                             &mut cleanup, &mut sink).await.unwrap();
            assert!(sink.held.is_empty());
            assert!(cleanup.pressed_keys.is_empty());
        }
        assert_eq!(writer.events, [(0xe3,Down),(0x19,Down),(0x19,Up),(0xe3,Up),
                                   (0xe1,Down),(4,Down),(4,Up),(0xe1,Up),(5,Down),(5,Up)]);
    }

    #[tokio::test]
    async fn shared_modifiers_do_not_repeat_and_cancel_releases_all() {
        let mut writer = Recorder::default();
        let mut keys = BTreeSet::new();
        let mut sink = EdgeKeyboard { hid: &mut writer, held: &mut keys };
        let mut cleanup = InputCleanupState::default();
        for intent in [KeyboardIntent::Down { usage: 4, modifiers: 2 },
                       KeyboardIntent::Tap { usage: 5, modifiers: 2 },
                       KeyboardIntent::CancelAll, KeyboardIntent::CancelAll] {
            handle_keyboard_intent_with_sink(intent, &mut cleanup, &mut sink).await.unwrap();
        }
        assert!(sink.held.is_empty());
        assert_eq!(writer.events, [(0xe1,Down),(4,Down),(5,Down),(5,Up),(4,Up),(0xe1,Up)]);
    }

    #[tokio::test]
    async fn failed_chord_retains_only_unreleased_edges_and_never_replays_down() {
        let mut writer = Recorder { fail_at: vec![2, 3], ..Default::default() };
        let mut keys = BTreeSet::new();
        let mut sink = EdgeKeyboard { hid: &mut writer, held: &mut keys };
        let mut cleanup = InputCleanupState::default();
        let tap = KeyboardIntent::Tap { usage: 0x19, modifiers: 8 };
        assert!(handle_keyboard_intent_with_sink(tap, &mut cleanup, &mut sink).await.is_err());
        assert_eq!(sink.held.len(), 1);
        assert!(cleanup.pressed_keys.is_empty());
        sink.replace(BTreeSet::new()).await.unwrap();
        assert!(sink.held.is_empty());
        assert_eq!(writer.events, [(0xe3,Down),(0x19,Down),(0x19,Up),(0xe3,Up),(0x19,Up)]);
    }

    #[tokio::test]
    async fn aborted_write_is_balanced_before_next_use() {
        let mut writer = Recorder { stall_at: Some(2), ..Default::default() };
        let mut keys = BTreeSet::new();
        let mut sink = EdgeKeyboard { hid: &mut writer, held: &mut keys };
        let mut cleanup = InputCleanupState::default();
        let tap = KeyboardIntent::Tap { usage: 4, modifiers: 2 };
        let timed = tokio::time::timeout(Duration::from_millis(20),
            handle_keyboard_intent_with_sink(tap, &mut cleanup, &mut sink)).await;
        assert!(timed.is_err());
        sink.replace(BTreeSet::new()).await.unwrap();
        assert!(keys.is_empty());
        assert_eq!(writer.events, [(0xe1,Down),(4,Down),(4,Up),(0xe1,Up)]);
    }
}
