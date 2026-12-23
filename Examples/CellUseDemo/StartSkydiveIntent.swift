import AppIntents
import Foundation
import Observation

// Handoff survives a cold launch in memory only. Never start sharing later
// from an old shortcut request or resume an explicitly paused session.
@MainActor @Observable final class SkydiveLaunch {
    static let shared = SkydiveLaunch()
    private(set) var pending: Date?

    func request() { pending = Date() }
    func consume() -> Bool {
        guard let pending else { return false }
        self.pending = nil
        return (0...10).contains(-pending.timeIntervalSinceNow)
    }
}

struct StartSkydiveIntent: AppIntent {
    static let title: LocalizedStringResource = "启动 SkyType"
    static let description = IntentDescription("按快捷指令唤起偏好打开 SkyType，开始与 OpenAI 共享屏幕。")
    #if SKYTYPE_COMPAT
    static var openAppWhenRun: Bool { true }
    #endif
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.shared.request()
        return .result()
    }
}

struct SkydiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendSkyText(), phrases: [
            "Send a command with \(.applicationName)"
        ], shortTitle: "给 Skydive 发指令", systemImageName: "text.bubble")
        AppShortcut(intent: StartSkydiveIntent(), phrases: [
            "Start \(.applicationName)",
            "Start a session in \(.applicationName)"
        ], shortTitle: "启动 SkyType", systemImageName: "waveform")
    }
}
