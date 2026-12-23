import AppIntents
import Foundation
import Observation
import UIKit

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
    static let description = IntentDescription("按快捷指令偏好启动会话并与 OpenAI 共享屏幕，语音模式也会共享麦克风。")
    #if SKYTYPE_COMPAT
    static var openAppWhenRun: Bool { true }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #else
    static var supportedModes: IntentModes { .foreground(.dynamic) }
    #endif
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        #if !SKYTYPE_COMPAT
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
        if ShortcutInput.saved() == .voice {
            let target = try CommandLaunch.shared.target(microphone: true)
            if !target.startsSession { return .result() }
            if try await startVoiceInPlace(target: target) { return .result() }
            try await bringForward()
            try Task.checkCancellation()
            guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
            try CommandLaunch.shared.requestVoice(target, preference: .saved())
            return .result()
        }
        try await bringForward()
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable, ShortcutInput.saved() == .text else {
            throw CommandLaunch.Failure.expired
        }
        #endif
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
