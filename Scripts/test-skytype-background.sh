#!/bin/bash
# Exercise the production runtime with a simulated device, a fresh fake
# account and in-memory preferences. No iPhone, audio, or network operations.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -e '/^import UIKit$/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/SkyRuntime.swift > "$tmp/Runtime.swift"
sed -i.bak 's/ShortcutInput.permitsBackgroundVoice()/ShortcutInput.permitsBackgroundVoice(in: MockDefaults.shared.voiceSettings)/g' "$tmp/Runtime.swift"
cat > "$tmp/Mocks.swift" <<'SWIFT'
import Foundation
@MainActor final class UIApplication {
    static let shared = UIApplication()
    static let protectedDataWillBecomeUnavailableNotification = Notification.Name("test-lock")
    var isProtectedDataAvailable = true
    enum State { case foregroundActive, foregroundInactive, background }
    struct Scene { let activationState: State }
    var connectedScenes = [Scene]()
}
@MainActor final class MockDefaults {
    static let shared = MockDefaults()
    var mic = false
    let suite = UUID().uuidString
    lazy var voiceSettings = UserDefaults(suiteName:suite)!
    func bool(forKey key: String) -> Bool { key == "glide.connectedOnce" || (key == "skytype.mic" && mic) }
    func integer(forKey key: String) -> Int { 5 }
}
enum DiscoveryIssue: Error { case verification; var guidance: String { "unavailable" } }
enum GlideReconnectError: Error { case tunnel, initialization, pairing, choose }
struct AccountUsage {}
@MainActor final class GlideAccount {
    var busy = false, signedIn = true, skydiveAccessDenied = false, needsAccessDecision = false
    func restoreIfNeeded() {}
    func usage() async -> AccountUsage? { nil }
}
@MainActor final class ProbeModel {
    var intentRestoreID: UUID?
    var pairing = false, testing = false, connecting = false, closing = false
    var hasSession = false, discoveryActive = false, inBackground = false
    var fail = false, delay = false
    var message = "error"
    var starts = 0, stops = 0
    func sceneChanged(isBackground: Bool, streamingAudio: Bool) { inBackground = isBackground }
    func restorePhone() async throws {
        precondition(intentRestoreID != nil)
        starts += 1
        discoveryActive = true
        if fail { throw GlideReconnectError.tunnel }
        if delay { try await Task.sleep(for:.seconds(5)) }
        hasSession = true
    }
    func stop() async { stops += 1; hasSession = false; discoveryActive = false }
}
@MainActor final class SkydiveAudio {
    static var failOpen = false
    static var opened = 0
    var lastStatus = -1
    var prepared = false
    func prepareCapture() -> Bool {
        precondition(GlideLive.reserved && !prepared)
        guard !Self.failOpen else { return false }
        Self.opened += 1
        prepared = true
        return true
    }
    func stopCapture() {
        if prepared { Self.opened -= 1 }
        prepared = false
    }
}
@MainActor final class GlideLive {
    var active = false, textReady = false
    static var canRecordInBackground = true
    static var reserved = false
    static func activateAudio() throws { precondition(!reserved); reserved = true }
    static func releaseVoiceSession() { reserved = false }
    var endedNormally = true, recording = false
    var input: SkydiveAudio?
    var message = ""
    var messages = [String]()
    var stops = 0
    func start(_ model:ProbeModel, _ account:GlideAccount, meter:Task<AccountUsage?,Never>,
               tappedAt:Double, intentProgress:Progress?, microphone:Bool, preparedInput:SkydiveAudio?) {
        precondition(model.hasSession && model.inBackground && intentProgress?.completedUnitCount == 2)
        let t = UUID()
        CommandLaunch.shared.connected(to:t)
        let text = try! CommandLaunch.shared.firstFrame(for:t)
        if microphone {
            precondition(text == nil && Self.reserved && preparedInput?.prepared == true)
            input = preparedInput
            recording = true
        } else {
            precondition(!Self.reserved && preparedInput == nil)
            messages.append(text!)
        }
        textReady = true; active = true
    }
    func stop() {
        input?.stopCapture()
        input = nil
        Self.releaseVoiceSession(); recording = false
        stops += 1; active = false; textReady = false; CommandLaunch.shared.end()
    }
}
SWIFT
cat > "$tmp/Tests.swift" <<'SWIFT'
import Foundation
@main struct Run {
    @MainActor static func main() async throws {
        let runtime = SkyRuntime.shared
        func start(_ id: UUID, voice: Bool = false, payload: ShortcutPayload = .text("计算 37×24")) -> Task<Void,Error> {
            Task { @MainActor in
                let target = try CommandLaunch.shared.target(microphone:voice)
                try await runtime.run(job:id,input:payload,target:target,
                    progress: Progress(totalUnitCount:0))
            }
        }
        func fail(_ task: Task<Void,Error>) async {
            do { try await task.value; fatalError("should have failed") } catch {}
            precondition(runtime.model.intentRestoreID == nil && !runtime.live.active &&
                         !CommandLaunch.shared.waiting && !runtime.starting)
        }
        UIApplication.shared.isProtectedDataAvailable = false
        await fail(start(UUID()))
        UIApplication.shared.isProtectedDataAvailable = true
        runtime.account.signedIn = false
        await fail(start(UUID()))
        runtime.account.signedIn = true
        await fail(start(UUID(), voice: true))
        // The manual microphone switch does not change text intent behavior.
        MockDefaults.shared.mic = true
        precondition(runtime.model.starts == 0)
        runtime.model.fail = true
        await fail(start(UUID()))
        runtime.model.fail = false
        precondition(runtime.model.stops == 1)
        runtime.model.delay = true
        let old = UUID()
        let interrupted = start(old)
        for _ in 0..<100 where !runtime.model.discoveryActive { try await Task.sleep(for:.milliseconds(5)) }
        runtime.cancel(job:old)
        await fail(interrupted)
        precondition(runtime.model.stops == 2 && runtime.live.messages.isEmpty)
        runtime.model.delay = false
        let job = UUID()
        let current = start(job)
        for _ in 0..<100 where !runtime.live.active { try await Task.sleep(for:.milliseconds(5)) }
        runtime.cancel(job:old)
        precondition(runtime.live.active && runtime.live.stops == 0 && runtime.live.messages == ["计算 37×24"])
        runtime.cancel(job:job)
        _ = await current.result
        precondition(!runtime.live.active && runtime.live.stops == 1 && runtime.model.intentRestoreID == nil)
        let whenLocked = start(UUID())
        for _ in 0..<100 where !runtime.live.active { try await Task.sleep(for:.milliseconds(5)) }
        NotificationCenter.default.post(name:UIApplication.protectedDataWillBecomeUnavailableNotification,object:nil)
        _ = await whenLocked.result
        precondition(!runtime.live.active && runtime.live.stops == 2 && !CommandLaunch.shared.waiting)
        let prefs = MockDefaults.shared.voiceSettings
        defer { prefs.removePersistentDomain(forName: MockDefaults.shared.suite) }
        let previous = runtime.model.starts
        await fail(start(UUID(),voice:false,payload:.voice))
        await fail(start(UUID(),voice:true,payload:.voice))
        prefs.set("voice",forKey:ShortcutInput.key)
        await fail(start(UUID(),voice:true,payload:.voice))
        prefs.set(true,forKey:ShortcutInput.consentKey)
        prefs.set(false,forKey:ShortcutInput.inPlaceKey)
        await fail(start(UUID(),voice:true,payload:.voice))
        prefs.set(true,forKey:ShortcutInput.inPlaceKey)
        GlideLive.canRecordInBackground = false
        await fail(start(UUID(),voice:true,payload:.voice))
        GlideLive.canRecordInBackground = true
        precondition(runtime.model.starts == previous && !GlideLive.reserved)
        SkydiveAudio.failOpen = true
        await fail(start(UUID(),voice:true,payload:.voice))
        precondition(!GlideLive.reserved && SkydiveAudio.opened == 0 && runtime.model.starts == previous)
        SkydiveAudio.failOpen = false
        runtime.model.fail = true
        await fail(start(UUID(),voice:true,payload:.voice))
        precondition(!GlideLive.reserved && SkydiveAudio.opened == 0)
        runtime.model.fail = false
        runtime.model.delay = true
        let earlyID = UUID()
        let pending = start(earlyID,voice:true,payload:.voice)
        for _ in 0..<100 where !runtime.model.discoveryActive { try await Task.sleep(for:.milliseconds(5)) }
        precondition(GlideLive.reserved && !runtime.live.recording && SkydiveAudio.opened == 1)
        runtime.cancel(job:earlyID)
        precondition(SkydiveAudio.opened == 0 && !GlideLive.reserved)
        await fail(pending)
        runtime.model.delay = false
        let voiceID = UUID()
        let spoken = start(voiceID,voice:true,payload:.voice)
        for _ in 0..<100 where !runtime.live.active { try await Task.sleep(for:.milliseconds(5)) }
        precondition(runtime.live.recording && runtime.model.inBackground && !CommandLaunch.shared.waiting && SkydiveAudio.opened == 1)
        precondition(runtime.live.messages == ["计算 37×24","计算 37×24"])
        runtime.cancel(job:voiceID)
        _ = await spoken.result
        precondition(!runtime.live.recording && !GlideLive.reserved && !runtime.live.active && SkydiveAudio.opened == 0)
        let afterVoice = start(UUID())
        for _ in 0..<100 where !runtime.live.active { try await Task.sleep(for:.milliseconds(5)) }
        precondition(runtime.live.active && !runtime.live.recording && !GlideLive.reserved)
        NotificationCenter.default.post(name:UIApplication.protectedDataWillBecomeUnavailableNotification,object:nil)
        _ = await afterVoice.result
        print("PASS: activation and prepare once, cancelled setup releases hardware, reuses prepared input, stop and subsequent silent text")
        print("PASS: voice preference + explicit consent + permission, no synthetic first text, loss of route, stop and subsequent silent text")
        print("PASS: no scene, locked, signed out, audio changed, lost route, cancelled setup, stale and current cancellation, lock cleanup")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 6 Examples/CellUseDemo/{TypedCommand,CommandLaunch}.swift "$tmp/"*.swift -o "$tmp/run"
"$tmp/run"
