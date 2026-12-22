// Only the PID stays in this session. No screen contents or identifiers cross the bridge.
struct Foreground {
    adapter: tcp::handle::AdapterHandle,
    port: Option<u16>,
    channel: Option<ictl_ax::Session<Box<dyn idevice::ReadWrite>>>,
    last: Option<i64>,
    failures: u8,
}

impl Foreground {
    async fn read(&mut self, port: u16) -> Option<i64> {
        let budget = Duration::from_millis(800);
        if self.channel.is_none() {
            let stream: Box<dyn idevice::ReadWrite> = Box::new(self.adapter.connect(port).await.ok()?);
            self.channel = Some(ictl_ax::Session::connect(stream, budget).await.ok()?);
        }
        let pid = self.channel.as_ref()?.frontmost_app_within(budget).await.ok()?.pid;
        (pid > 0).then_some(pid)
    }

    // Keep this future alive across captures. Retry the read channel independently
    // of HID. A sustained outage after a successful bind suspends input.
    async fn next_change(mut self) -> (Self, bool) {
        let Some(port) = self.port else { return std::future::pending().await };
        loop {
            if self.last.is_some() || self.failures != 0 {
                tokio::time::sleep(Duration::from_millis(if self.failures >= 3 { 900 } else { 250 })).await;
            }
            let result = tokio::time::timeout(Duration::from_millis(1100), self.read(port)).await;
            if let Ok(Some(pid)) = result {
                let changed = self.last.replace(pid).is_some_and(|old| old != pid);
                let restored = self.failures >= 3;
                self.failures = 0;
                if changed || restored { return (self, true); }
            } else {
                self.channel = None;
                self.failures = self.failures.saturating_add(1);
                if self.failures == 3 && self.last.is_some() { return (self, false); }
            }
        }
    }
}

async fn stage_text(adapter: &mut tcp::handle::AdapterHandle, handshake: &mut RsdHandshake,
                    id: u64, text: &str) -> Result<(), ()> {
    use idevice::core_device::{PasteboardServiceClient, GENERAL_PASTEBOARD};
    let mut board = PasteboardServiceClient::connect_rsd(adapter, handshake).await.map_err(|_| ())?;
    if quick_launch::skydive_launch_poll(id, false) != 0 { return Err(()); }
    board.set_text(text, GENERAL_PASTEBOARD).await.map_err(|_| ())
}
