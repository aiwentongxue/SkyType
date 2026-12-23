#!/bin/bash
# Exercise the production runtime with a simulated device, a fresh fake
# account and in-memory preferences. No iPhone, audio, or network operations.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -e '/^import UIKit$/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/SkyRuntime.swift > "$tmp/Runtime.swift"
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
@MainActor final class GlideLive {
    var active = false, textReady = false
    var message = ""
    var messages = [String]()
    var stops = 0
    func start(_ model:ProbeModel, _ account:GlideAccount, meter:Task<AccountUsage?,Never>,
               tappedAt:Double, intentProgress:Progress?) {
        precondition(model.hasSession && model.inBackground && intentProgress?.completedUnitCount == 2)
        let t = UUID()
        CommandLaunch.shared.connected(to:t)
        let text = try! CommandLaunch.shared.firstFrame(for:t)
        messages.append(text!)
        textReady = true; active = true
    }
    func stop() {
        stops += 1; active = false; textReady = false; CommandLaunch.shared.end()
    }
}
SWIFT
cat > "$tmp/Tests.swift" <<'SWIFT'
import Foundation
@main struct Run {
    @MainActor static func main() async throws {
        let runtime = SkyRuntime.shared
        func start(_ id: UUID, voice: Bool = false) -> Task<Void,Error> {
            Task { @MainActor in
                let target = try CommandLaunch.shared.target(microphone:voice)
                try await runtime.run(job:id,words:"计算 37×24",target:target,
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
        print("PASS: no scene, locked, signed out, audio changed, lost route, cancelled setup, stale and current cancellation, lock cleanup")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 6 Examples/CellUseDemo/{TypedCommand,CommandLaunch}.swift "$tmp/"*.swift -o "$tmp/run"
"$tmp/run"
