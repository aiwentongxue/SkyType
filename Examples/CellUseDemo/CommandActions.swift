import AppIntents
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

struct SendSkyText: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "给 Skydive 发指令"
    static let description = IntentDescription("输入文字给 Skydive。文字模式会直接在后台开始共享屏幕。需要麦克风时打开 SkyType。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var supportedModes: IntentModes { .foreground(.dynamic) }
    @Parameter(title: "文字指令", description: "留空时会弹出输入框")
    var instruction: String?

    @MainActor func perform() async throws -> some IntentResult {
        let actions = CommandActions.shared
        let launch = CommandLaunch.shared
        func mic() -> Bool { UserDefaults.standard.bool(forKey: "skytype.mic") }
        let target = try launch.target(microphone: mic())
        let supplied = instruction.flatMap { $0.isEmpty ? nil : $0 }
        let words: String
        if let supplied {
            words = try TypedCommand.validated(supplied)
        } else {
            let prompt: IntentDialog
            if target.startsSession {
                prompt = target.microphone
                    ? "输入指令。提交后向 OpenAI 共享屏幕和麦克风。"
                    : "输入指令。提交后在后台向 OpenAI 共享屏幕及可见通知，麦克风关闭。"
            } else {
                prompt = "输入给 Skydive 的指令"
            }
            words = try TypedCommand.validated(try await $instruction.requestValue(prompt))
        }
        try Task.checkCancellation()
        try launch.validate(target, microphone: mic())
        if target.startsSession {
            // A prefilled automation never went through the interactive disclosure.
            if supplied != nil {
                let notice: IntentDialog = target.microphone
                    ? "开始向 OpenAI 共享屏幕和麦克风，并发送预设指令？"
                    : "开始向 OpenAI 共享屏幕，并发送预设指令？"
                try await requestConfirmation(dialog: notice)
            }
            if !target.microphone && UIApplication.shared.applicationState != .active {
                try await runInBackground(words: words, target: target)
                return .result()
            }
            if systemContext.currentMode != .foreground && UIApplication.shared.applicationState != .active {
                guard systemContext.currentMode.canContinueInForeground else { throw CommandLaunch.Failure.foreground }
                try await continueInForeground("打开 SkyType，连接后执行指令。", alwaysConfirm: false)
            }
        }
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable else { throw CommandLaunch.Failure.foreground }
        let ready = actions.owner?.textReady == true ? actions.session : nil
        try launch.submit(words, target: target, microphone: mic(), readySession: ready) { text, token in
            try actions.send(text, to: token)
        }
        return .result()
    }

    private nonisolated func runInBackground(words: String, target: CommandLaunch.Target) async throws {
        let job = UUID()
        try await performBackgroundTask { @Sendable in
            try await SkyRuntime.shared.run(job: job, words: words, target: target, progress: self.progress)
        } onCancel: { _ in
            Task { @MainActor in SkyRuntime.shared.cancel(job: job) }
        }
    }
}
