import AppIntents
#if !SKYTYPE_COMPAT
import ActivityKit
import AVFAudio
#endif
import Foundation
import UIKit
import UserNotifications

/// The command App Intent runs in the app process. No URL parameters or pasteboard bridge.
@MainActor final class CommandActions: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CommandActions()
    static let category = "skytype.text"
    static let reply = "skytype.reply"
    static let end = "skytype.stop"
    weak var owner: GlideLive?

    var session: UUID? {
        guard UIApplication.shared.isProtectedDataAvailable, let owner, owner.streaming else { return nil }
        return owner.textSession
    }

    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let action = UNTextInputNotificationAction(identifier: Self.reply, title: "回复", options: [.authenticationRequired],
            textInputButtonTitle: "发送", textInputPlaceholder: "输入下一条指令")
        let end = UNNotificationAction(identifier: Self.end, title: "停止会话", options: [.authenticationRequired, .destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [action,end], intentIdentifiers: [])])
    }

    func send(_ words: String, to expected: UUID) throws {
        guard let owner, session == expected else { throw TypedCommand.Failure.ended }
        try owner.sendText(words, expected: expected)
    }

    private func handle(action: String, token: UUID, text: String?) {
        guard token == session else { return }
        if action == Self.end { owner?.stop(); return }
        guard action == Self.reply, let text else { return }
        do { try send(text, to: token) }
        catch {
            let content = UNMutableNotificationContent()
            content.title = "SkyType · 未发送"
            content.body = error.localizedDescription
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "skytype.error", content: content, trigger: nil)) { _ in }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                           withCompletionHandler completion: @escaping @Sendable () -> Void) {
        let identifier = response.actionIdentifier
        let id = (response.notification.request.content.userInfo["turn"] as? String).flatMap(UUID.init)
        let text = (response as? UNTextInputNotificationResponse)?.userText
        DispatchQueue.main.async {
            if let id { self.handle(action: identifier, token: id, text: text) }
            completion()
        }
    }
}

// Keep the original intent name and parameter so existing Action Button
// assignments keep working after an in-place upgrade.
struct SendSkyText: AppIntent {
    static let title: LocalizedStringResource = "给 Skydive 发指令"
    static let description = IntentDescription("按 SkyType 设置唤起文字输入或语音会话。预填文字始终按文字处理。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .foreground(.dynamic) }
    @Parameter(title: "文字指令", description: "留空时使用设置中选择的唤起方式")
    var instruction: String?

    @MainActor func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
        let actions = CommandActions.shared
        let launch = CommandLaunch.shared
        let preference = ShortcutInput.saved()
        let supplied = instruction.flatMap { $0.isEmpty ? nil : $0 }
        let target = try launch.target(microphone: supplied == nil && preference == .voice)
        let route = preference.route(newSession: target.startsSession, hasText: supplied != nil,
                                     listening: actions.owner?.micEnabled == true && actions.owner?.streaming == true)
        let words: String
        switch route {
        case .listening:
            // The active microphone is already sending speech. Don't relaunch
            // the app or present a keyboard over the current task.
            return .result()
        case .startVoice:
            #if !SKYTYPE_COMPAT
            if try await startVoiceInPlace(target: target) { return .result() }
            #endif
            try await bringForward()
            try Task.checkCancellation()
            guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
            try launch.requestVoice(target, preference: .saved())
            return .result()
        case .supplied:
            words = try TypedCommand.validated(supplied ?? "")
            if target.startsSession {
                let consent: IntentDialog = "向 OpenAI 共享屏幕和可见通知并发送预设指令？麦克风将保持关闭。"
                if #available(iOS 18, *) {
                    try await requestConfirmation(dialog: consent)
                } else {
                    guard try await $instruction.requestConfirmation(for: words, dialog: consent) else { throw CancellationError() }
                }
            }
        case .ask:
            let prompt: IntentDialog = target.startsSession
                ? "输入指令。提交后向 OpenAI 共享屏幕和可见通知，麦克风关闭。"
                : "输入给 Skydive 的指令"
            words = try TypedCommand.validated(try await $instruction.requestValue(prompt))
        }
        try Task.checkCancellation()
        try launch.validate(target, microphone: false)
        if target.startsSession {
            guard supplied != nil || ShortcutInput.saved() == preference else { throw CommandLaunch.Failure.microphoneChanged }
            #if !SKYTYPE_COMPAT
            if UIApplication.shared.applicationState != .active {
                try await runInBackground(input: .text(words), target: target)
                return .result()
            }
            #endif
            try await bringForward()
        }
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
        let ready = actions.owner?.textReady == true ? actions.session : nil
        try launch.submit(words, target: target, microphone: false, readySession: ready) { text, token in
            try actions.send(text, to: token)
        }
        return .result()
    }

}

extension AppIntent {
    @MainActor func bringForward() async throws {
        guard UIApplication.shared.applicationState != .active else { return }
        if #available(iOS 26, *) {
            guard systemContext.currentMode != .foreground else { return }
            guard systemContext.currentMode.canContinueInForeground else { throw CommandLaunch.Failure.foreground }
            try await continueInForeground("打开 SkyType 并开始会话。", alwaysConfirm: false)
        } else {
            #if SKYTYPE_COMPAT
            guard let shortcut = self as? any ForegroundContinuableIntent else { throw CommandLaunch.Failure.foreground }
            try await shortcut.requestToContinueInForeground("打开 SkyType 并开始会话。")
            #endif
        }
    }
}

#if SKYTYPE_COMPAT
extension SendSkyText: ForegroundContinuableIntent {}
#else
extension SendSkyText: LongRunningIntent, CancellableIntent, AudioRecordingIntent {}
extension StartSkydiveIntent: LongRunningIntent, CancellableIntent, AudioRecordingIntent {}

/// The system owns the recording indicator and long-running Live Activity.
/// A pre-existing preference for foreground voice alone is not consent to
/// begin sharing the microphone from another app.
extension LongRunningIntent where Self: CancellableIntent & AudioRecordingIntent {
    @MainActor func startVoiceInPlace(target: CommandLaunch.Target) async throws -> Bool {
        guard target.startsSession, target.microphone, ShortcutInput.saved() == .voice else {
            throw CommandLaunch.Failure.expired
        }
        guard UIApplication.shared.applicationState != .active, ShortcutInput.inPlace(),
              AVAudioApplication.shared.recordPermission == .granted,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        if !UserDefaults.standard.bool(forKey: ShortcutInput.consentKey) {
            try await requestConfirmation(dialog: "允许语音快捷指令留在当前 App，向 OpenAI 共享麦克风、屏幕和可见通知并控制手机？可在灵动岛停止，在 SkyType 设置中关闭。")
            try Task.checkCancellation()
            try CommandLaunch.shared.validate(target, microphone: true)
            guard UIApplication.shared.isProtectedDataAvailable, ShortcutInput.saved() == .voice,
                  ShortcutInput.inPlace() else { throw CommandLaunch.Failure.expired }
            UserDefaults.standard.set(true, forKey: ShortcutInput.consentKey)
        }
        try await runInBackground(input: .voice, target: target)
        return true
    }

    nonisolated func runInBackground(input: ShortcutPayload, target: CommandLaunch.Target) async throws {
        let job = UUID()
        try await performBackgroundTask { @Sendable in
            try await SkyRuntime.shared.run(job: job, input: input, target: target, progress: self.progress)
        } onCancel: { _ in
            Task { @MainActor in SkyRuntime.shared.cancel(job: job) }
        }
    }
}
#endif
