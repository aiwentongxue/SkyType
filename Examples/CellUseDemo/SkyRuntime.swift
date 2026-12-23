import Foundation
import Observation
import UIKit

/// The app and the action button can enter in either order. They must observe
/// the same account, local controller and WebRTC session even with no scene.
@MainActor @Observable final class SkyRuntime {
    static let shared = SkyRuntime()
    let model = ProbeModel()
    let account = GlideAccount()
    let live = GlideLive()
    private(set) var starting = false
    @ObservationIgnored private var jobID: UUID?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var operation: Task<Void, Error>?
    #if !SKYTYPE_COMPAT
    @ObservationIgnored private var pendingInput: SkydiveAudio?

    private func releasePendingInput() {
        guard let pendingInput else { return }
        self.pendingInput = nil
        pendingInput.stopCapture()
        GlideLive.releaseVoiceSession()
    }
    #endif

    struct StartFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ text: String) { message = text }
    }

    func cancelStart() {
        if starting, let id = jobID { cancel(job: id) }
    }

    func cancel(job: UUID) {
        guard jobID == job else { return }
        operation?.cancel()
        #if !SKYTYPE_COMPAT
        releasePendingInput()
        #endif
        if let attempt, CommandLaunch.shared.owns(attempt) {
            if live.active { live.stop() }
            else { CommandLaunch.shared.abandon(attempt) }
        }
    }

    #if !SKYTYPE_COMPAT
    func run(job: UUID, input: ShortcutPayload, target: CommandLaunch.Target, progress: Progress) async throws {
        try Task.checkCancellation()
        guard jobID == nil, !live.active, !model.pairing, !model.testing, !model.connecting,
              !account.busy else { throw CommandLaunch.Failure.busy }
        guard target.startsSession, target.microphone == input.microphone, UIApplication.shared.isProtectedDataAvailable else {
            throw CommandLaunch.Failure.foreground
        }
        account.restoreIfNeeded()
        guard account.signedIn, !account.skydiveAccessDenied, !account.needsAccessDecision,
              UserDefaults.standard.bool(forKey:"glide.connectedOnce") else {
            throw StartFailure("请先在 SkyType 中完成登录和手机配对，再重新输入指令。")
        }
        let launch = CommandLaunch.shared
        // Reserve and claim synchronously. No other scene can claim this job.
        switch input {
        case .voice:
            guard ShortcutInput.permitsBackgroundVoice(), GlideLive.canRecordInBackground else {
                throw StartFailure("请先在 SkyType 允许麦克风和实时活动，再开启后台语音。")
            }
            try launch.requestVoice(target, preference: .voice)
        case .text(let words):
            try launch.submit(words, target:target, microphone:false, readySession:nil) { _,_ in
                throw CommandLaunch.Failure.expired
            }
        }
        guard let request = launch.requestID else { throw CommandLaunch.Failure.expired }
        let id = try launch.begin(request:request, microphone:input.microphone)
        jobID = job
        attempt = id
        starting = true
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object:nil, queue:.main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancel(job:job) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            launch.abandon(id)
            if model.intentRestoreID == id { model.intentRestoreID = nil }
            starting = false
            operation = nil
            attempt = nil
            jobID = nil
        }
        let work = Task { @MainActor in
            try await self.serve(id:id, progress:progress, voice:input.microphone)
        }
        operation = work
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
            Task { @MainActor in self.cancel(job: job) }
        }
    }

    private func serve(id: UUID, progress: Progress, voice: Bool) async throws {
        let launch = CommandLaunch.shared
        let tap = ProcessInfo.processInfo.systemUptime
        let minutes = UserDefaults.standard.integer(forKey:"skytype.interval")
        progress.totalUnitCount = Int64(min(60, max(1, minutes > 0 ? minutes : 30)) * 60 + 3)
        progress.localizedDescription = voice ? "SkyType · 屏幕与麦克风" : "SkyType · 仅共享屏幕"
        progress.localizedAdditionalDescription = "正在连接这台 iPhone"
        progress.completedUnitCount = 1
        guard !Task.isCancelled, !progress.isCancelled, launch.isConnecting(id),
              UIApplication.shared.isProtectedDataAvailable else { throw CancellationError() }
        // The permission to begin recording belongs to the user's gesture.
        // Start one RemoteIO unit now, with no sample delivery until the
        // peer is ready. Never reactivate it after a slow phone connection.
        defer { releasePendingInput() }
        if voice {
            guard ShortcutInput.permitsBackgroundVoice(), GlideLive.canRecordInBackground else {
                throw CommandLaunch.Failure.microphoneChanged
            }
            progress.localizedAdditionalDescription = "正在准备麦克风"
            let input = SkydiveAudio()
            do { try GlideLive.activateAudio() }
            catch {
                throw StartFailure("系统无法启动后台音频（\((error as NSError).code)）。请结束其他录音或通话后重试，或关闭「语音时留在当前 App」。")
            }
            pendingInput = input
            guard input.prepareCapture() else {
                throw StartFailure("麦克风启动失败（\(input.lastStatus)）。请结束其他录音或通话后重试，或关闭「语音时留在当前 App」。")
            }
            progress.localizedAdditionalDescription = "麦克风已开启，正在连接 iPhone"
        }
        model.intentRestoreID = id
        let hasScene = UIApplication.shared.connectedScenes.contains {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }
        model.sceneChanged(isBackground: !hasScene, streamingAudio: true)
        do {
            try await model.restorePhone()
            try Task.checkCancellation()
            if voice && (!ShortcutInput.permitsBackgroundVoice() || !GlideLive.canRecordInBackground) {
                throw CommandLaunch.Failure.microphoneChanged
            }
            guard !progress.isCancelled, launch.isConnecting(id),
                  UIApplication.shared.isProtectedDataAvailable, account.signedIn,
                  !account.skydiveAccessDenied else { throw CancellationError() }
        } catch {
            releasePendingInput()
            if !model.closing && (model.hasSession || model.connecting || model.discoveryActive) { await model.stop() }
            if error is CancellationError || error is CommandLaunch.Failure { throw error }
            if let issue = error as? DiscoveryIssue { throw StartFailure(issue.guidance) }
            switch error as? GlideReconnectError {
            case .tunnel: throw StartFailure("无法复用小火箭。请检查 Wi-Fi，打开 SkyType「设置 → 小火箭设置指南」核对 10.7.0.1/32。")
            case .initialization: throw StartFailure(model.message)
            case .pairing, .choose: throw StartFailure("请在 SkyType 检查手机配对。")
            default: throw StartFailure("后台连接手机失败，请保持 iPhone 解锁并检查小火箭。")
            }
        }
        progress.localizedAdditionalDescription = "正在连接 Skydive"
        progress.completedUnitCount = 2
        let meter = Task { await account.usage() }
        live.start(model, account, meter:meter, tappedAt:tap, intentProgress:progress, microphone:voice,
                   preparedInput:pendingInput)
        if live.active { pendingInput = nil }
        starting = false
        guard live.active else {
            releasePendingInput()
            meter.cancel()
            if !model.closing { await model.stop() }
            throw StartFailure("后台未取得可用的手机画面，指令未发送。")
        }
        defer {
            // Cancellation for an earlier job must never stop a later call.
            if launch.owns(id), live.active { live.stop() }
        }
        let firstFrameDeadline = ContinuousClock.now.advanced(by:.seconds(45))
        while launch.owns(id) && live.active {
            try Task.checkCancellation()
            if progress.isCancelled || !UIApplication.shared.isProtectedDataAvailable { throw CancellationError() }
            if !live.textReady && ContinuousClock.now >= firstFrameDeadline {
                throw StartFailure("等待屏幕超时，已停止共享。")
            }
            try await Task.sleep(for: .milliseconds(live.textReady ? 350 : 100))
        }
        if !live.active && !live.endedNormally && !live.message.isEmpty && !Task.isCancelled {
            throw StartFailure(live.message)
        }
    }
    #endif
}
