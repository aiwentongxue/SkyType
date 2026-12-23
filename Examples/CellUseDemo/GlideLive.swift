import AVFoundation
import ActivityKit
import UIKit
import UserNotifications
import CellUse
#if !SKYTYPE_COMPAT
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
#endif
import Foundation
@preconcurrency import WebRTC

#if !SKYTYPE_COMPAT
extension RemoteDisplayFrame {
    var glideGeometry: GlideScreenGeometry? {
        let geometry = GlideScreenGeometry(nativePixels: metadata.pixelSize, orientation: metadata.orientation)
        return geometry.matchesScreenshot(width: image.width, height: image.height) ? geometry : nil
    }
}

#endif
private struct IncomingEvent: Sendable {
    let data: Data
    let arrival: Double
}

private struct IncomingFeedback: Sendable {
    let feedback: FastFeedback
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    let stream: AsyncStream<IncomingEvent>
    let feedbackStream: AsyncStream<IncomingFeedback>
    private let sink: AsyncStream<IncomingEvent>.Continuation
    private let feedbackSink: AsyncStream<IncomingFeedback>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(128))
        (feedbackStream,feedbackSink) = AsyncStream.makeStream(of:IncomingFeedback.self,bufferingPolicy:.bufferingOldest(256))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed {
            sink.finish()
            feedbackSink.finish()
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        if let fast = ReplyPipeline.extractFastFeedback(from:buffer.data) {
            if case .ignore = fast { return }
            if case .dropped = feedbackSink.yield(IncomingFeedback(feedback:fast,arrival:arrival)) {
                if case .inkBatch = fast {
                    if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
                }
            }
            return
        }
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
    }
    func finish() {
        sink.finish()
        feedbackSink.finish()
    }
}

@MainActor @Observable final class GlideLive {
    private static let ssl: Void = { RTCInitializeSSL() }()
    @ObservationIgnored private var capture: SkydiveAudio?
    @ObservationIgnored private var callFactory: RTCPeerConnectionFactory?
    private(set) var active = false
    private(set) var connected = false
    @ObservationIgnored private var recordedFirstPhoneAction = false
    private(set) var message = ""
    private(set) var note: SessionNote?
    private(set) var unreadUpdate: SessionNote?

    private var alertID = UUID()
    @ObservationIgnored private let progress = SessionProgress()
    @ObservationIgnored private var intentProgress: Progress?
    private(set) var textSession: UUID?
    private(set) var micEnabled = false
    private(set) var textReady = false
    private(set) var progressUnavailable = false

    func sendText(_ raw: String, expected: UUID) throws {
        guard streaming, !paused, UIApplication.shared.isProtectedDataAvailable else {
            throw TypedCommand.Failure.ended
        }
        let bytes = try TypedCommand.payload(raw, session: textSession, expected: expected)
        guard textReady, let channel, channel.readyState == .open else { throw TypedCommand.Failure.notReady }
        guard channel.sendData(RTCDataBuffer(data: bytes, isBinary: false)) else {
            throw TypedCommand.Failure.transport
        }
        progress.show("指令已发送")
        clearSessionNotification()
    }

    private func beginCommands() {
        let token = UUID()
        textSession = token
        textReady = false
        progressUnavailable = false
        CommandActions.shared.owner = self
        CommandLaunch.shared.connected(to: token)
        let minutes = UserDefaults.standard.integer(forKey: "skytype.interval")
        progress.start(minutes: minutes > 0 ? minutes : 30, voice: micEnabled, intentProgress: intentProgress, stopped: { [weak self] in
            guard let self, self.textSession == token else { return }
            self.stop()
        }, unavailable: { [weak self] in
            guard let self, self.textSession == token else { return }
            self.progressUnavailable = true
        })
    }

    private func endCommands() {
        if CommandActions.shared.owner === self { CommandActions.shared.owner = nil }
        textSession = nil
        intentProgress = nil
        textReady = false
        progress.finish(success: true)
        clearSessionNotification()
    }

    func markUpdateRead() {
        alertID = UUID()
        unreadUpdate = nil
        activity.setMissedUpdate(false)
    }

    private var recovery = ScreenRecovery()
    private var lastHelp: (text:String, time:Double)?
    private var lastServerReplyAt = -Double.infinity
    private var noteExpiry: Task<Void,Never>?
    private var acceptingNotesSince = Double.infinity

    private func display(_ next: SessionNote?, arrival: Double? = nil) {
        guard streaming else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if ReplyPipeline.shouldIgnoreDisplay(
            incoming:next,
            current:note,
            isLocal:arrival == nil,
            sinceLastServerReply:now - lastServerReplyAt
        ) { return }
        if let next, next.kind == .help, arrival == nil {
            if let lastHelp, lastHelp.text == next.text, now - lastHelp.time < 15 { return }
            lastHelp = (next.text,now)
        }
        guard note != next || arrival != nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        noteExpiry?.cancel()
        note = next
        if let next, next.needsAlert, arrival != nil {
            lastServerReplyAt = start
        }
        var islandRequested: Bool?
        if let next, next.showsInLiveActivity {
            progress.show(next.preview.text)
            let preview = next.preview
            if next.needsAlert {
                // Only flag known delivery failures. ActivityKit doesn't report expansion.
                markUpdateRead()
                let sendingBanner = ReplyPipeline.shouldNotify(next, backgrounded:leftApp,
                    bannersAvailable:bannersAvailable, enabled:SessionNotifications.preferred)
                let expand = ReplyPipeline.shouldExpandActivity(next, backgrounded:leftApp, sendingBanner:sendingBanner)
                let requested = expand && requestIslandAlert(next, bannerUnavailable:!sendingBanner)
                islandRequested = requested
                if !expand { activity.update(.feedback(preview)) }
                if sendingBanner { deliverNotification(next, islandRequested:requested) }
            } else {
                activity.update(.feedback(preview))
            }
        } else if next == nil {
            activity.update(audioReady || !micEnabled ? .sharing : .ready)
        }
        diagnostics.record(.feedback,.processed,since:start,arrival:arrival,
            notice:next.flatMap { GlideReport.Notice(rawValue:$0.kind.rawValue) } ?? .cleared,
            islandRequested:islandRequested)
        guard let next else { return }
        let lifetime: Int = switch next.kind {
        case .reply: 24
        case .done, .help: 18
        case .progress: 5
        }
        noteExpiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
            self?.display(nil)
        }
    }

    private static let notificationID = "skyphone-session-latest"
    private(set) var bannersAvailable = false
    @ObservationIgnored private var notificationTask: Task<Void,Never>?
    @ObservationIgnored private var permissionTask: Task<Void,Never>?

    private func prepareNotifications() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled else { return }
            self?.bannersAvailable = SessionNotifications.canShowBanner(settings)
        }
    }

    func returnedToApp() {
        background(false)
        clearSessionNotification()
        prepareNotifications()
    }

    private func clearSessionNotification() {
        alertID = UUID()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
    }

    @discardableResult
    private func requestIslandAlert(_ update: SessionNote, bannerUnavailable: Bool) -> Bool {
        let requested = activity.requestReply(update.preview)
        if ReplyPipeline.shouldBadge(update, backgrounded:leftApp, activityRequested:requested, bannerUnavailable:bannerUnavailable) {
            unreadUpdate = update
            activity.setMissedUpdate(true)
        }
        return requested
    }

    private func deliverNotification(_ update: SessionNote, islandRequested: Bool) {
        let id = alertID
        let previous = notificationTask
        // Serialize additions so a slow older request can't replace the newest reply.
        notificationTask = Task { [weak self] in
            await previous?.value
            guard let self, self.leftApp, self.alertID == id else { return }
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = SessionActivity.alertTitle(for:update.kind)
            content.body = update.preview.text
            guard let token = self.textSession, self.streaming else { return }
            content.categoryIdentifier = CommandActions.category
            content.userInfo = ["turn": token.uuidString]
            content.sound = nil
            content.interruptionLevel = .timeSensitive
            let request = UNNotificationRequest(identifier:Self.notificationID, content:content, trigger:nil)
            do {
                try await center.add(request)
                // The user may have returned or stopped while add was in flight.
                if self.alertID != id {
                    center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
                    center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
                }
            } catch {
                guard self.leftApp, self.alertID == id, !islandRequested else { return }
                self.requestIslandAlert(update, bannerUnavailable:true)
            }
        }
    }

    private func clearNotes() {
        recovery = ScreenRecovery()
        lastHelp = nil
        lastServerReplyAt = -Double.infinity
        acceptingNotesSince = .infinity
        noteExpiry?.cancel()
        noteExpiry = nil
        note = nil
    }
    private(set) var issue: ControlIssue? {
        didSet { activity.setIssue(issue) }
    }
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var feedbackPump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    private var audioMonitor: Task<Void,Never>?
    private(set) var audioReady = false
    private(set) var endedNormally = false
    private(set) var quietInput = false
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:720,height:1560)
    @ObservationIgnored private var replies: CommandReplies?
    private var callRecovery = CallRecovery()
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private let frameGate = SignalGate()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var connection = SessionConnection()
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var generation = UUID()
    private var device: DeviceSession?
    private var screenGeometry: GlideScreenGeometry?
    private var inputSince = 0.0
    private var inputRevision: UInt64 = 0
    #if SKYTYPE_COMPAT
    private let pairedLaunchAvailable = false
    #else
    private var pairedLaunchAvailable: Bool { skydive_launch_available() }
    @ObservationIgnored private let launcher = PairedLauncher()
    #endif
    private var failedLaunches = Set<QuickLaunch>()
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    private var transition = UUID()
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private var actionInFlight = false
    private var publishedSample = ScreenSample()
    private var dragReference: ScreenSample?
    private var confirmation: ScreenConfirmation?
    private var confirmedAction: Date?
    private var feedback = NavigationFeedback()
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false

    private func cancelContact() {
        contactTimeout?.cancel()
        contactTimeout = nil
        dragReference = nil
        guard touching || cursor.dragStart != nil else { return }
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        transition = UUID()
        frameGate.signal()
        if touching, let device { Task { try? await device.command(.releaseAllInput) } }
        touching = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }


    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    private(set) var needsUnmute = false

    func resumeFromButton(_ model: ProbeModel) {
        guard paused else { return }
        if needsUnmute {
            do { try AVAudioApplication.shared.setInputMuted(false) }
            catch { message = "无法取消 SkyType 静音。"; return }
        }
        resume(model)
    }

    func resume(_ model: ProbeModel) {
        let intentStart = intentProgress != nil && model.intentRestoreID != nil
        guard connected, !armed, model.canRestorePhone,
              (intentStart && leftApp == model.backgrounded) || (!leftApp && !model.backgrounded),
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        needsUnmute = false
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        beginCommands()
        if !micEnabled {
            microphone?.isEnabled = false
            diagnostics.sharing(true)
            acceptingNotesSince = ProcessInfo.processInfo.systemUptime
            issue = nil
            quietInput = false
            message = "可在下方输入，也可用操作按钮或长按通知回复。"
            activity.ensureActive()
            activity.update(.sharing)
            return
        }
        if intentStart && (!Self.canRecordInBackground || !ShortcutInput.permitsBackgroundVoice() || intentProgress?.isCancelled == true) {
            stop("后台语音未获授权或已取消。", .setupInterrupted)
            return
        }
        if !intentStart {
            do {
                if AVAudioSession.sharedInstance().category == .record { try PhoneMic.activate() }
                else { try Self.activateAudio() }
            } catch { audioFailed(); return }
        }
        microphone?.isEnabled = true
        guard capture?.startCapture() == true else {
            recordInput()
            audioFailed()
            return
        }
        diagnostics.sharing(true)
        acceptingNotesSince = ProcessInfo.processInfo.systemUptime
        issue = nil
        activity.ensureActive()
        activity.update(.ready)
        monitorAudio()
    }

    private func recordInput() {
        guard let capture else { return }
        let session = AVAudioSession.sharedInstance()
        diagnostics.route(muted:AVAudioApplication.shared.isInputMuted,
                          builtIn:session.currentRoute.inputs.contains { $0.portType == .builtInMic },
                          recordingOnly:session.category == .record, signal:capture.hasSignal)
        diagnostics.input(frames:Int(capture.inputFrames), forwarded:Int(capture.deliveredFrames),
                          signal:capture.hasSignal, status:capture.lastStatus)
    }

    private func monitorAudio() {
        audioMonitor?.cancel()
        audioReady = false
        quietInput = false
        message = "正在开启麦克风…"
        progress.show("正在开启麦克风…")
        guard let pc = peer else { return }
        audioMonitor = Task {
            var health = AudioHealth(now:ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled && streaming {
                do { try await Task.sleep(for:.milliseconds(audioReady ? 500 : (quietInput ? 400 : 125))) } catch { return }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                let counters: MediaCounters = await withCheckedContinuation { reply in
                    pc.statistics { report in
                        var sample = MediaCounters()
                        for stat in report.statistics.values {
                            sample.include(type:stat.type,values:stat.values)
                        }
                        reply.resume(returning:sample)
                    }
                }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                if intentProgress != nil && (!ActivityAuthorizationInfo().areActivitiesEnabled ||
                    intentProgress?.isCancelled == true || !UIApplication.shared.isProtectedDataAvailable) {
                    stop()
                    return
                }
                recordInput()
                if AVAudioApplication.shared.isInputMuted {
                    pause()
                    issue = .muted
                    needsUnmute = true
                    message = "SkyType 的麦克风已静音。"
                    return
                }
                diagnostics.media(audio:counters.audioPackets,video:counters.videoPackets,
                                  seconds:counters.sampledSeconds,energy:counters.energy)
                var measured = counters
                measured.rawSignal = capture?.hasSignal
                measured.deliveredFrames = capture?.deliveredFrames
                switch health.update(measured,now:ProcessInfo.processInfo.systemUptime) {
                case .pending: break
                case .flowing:
                    if !audioReady {
                        diagnostics.firstSound()
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        quietInput = false
                        message = "请说出你的指令。"
                        if textReady { progress.show("正在聆听，请说出指令") }
                    }
                case .quiet:
                    if !quietInput {
                        audioReady = false
                        quietInput = true
                        message = "请关闭 SkyType，用「语音备忘录」试录。若仍然无声，请重启 iPhone。"
                        progress.show("未检测到声音，请检查麦克风")
                    }
                case .noVideo:
                    connection.stage = .videoStream
                    stop("屏幕画面未能发出，请重新开始会话。", .connectionFailed)
                    return
                case .restart:
                    // A quiet but running background input must not be
                    // deactivated. Reopening it requires a new user gesture.
                    if intentProgress != nil {
                        audioReady = false
                        progress.show("请说话以检查麦克风")
                        continue
                    }
                    audioReady = false
                    quietInput = false
                    diagnostics.restartedAudio()
                    message = "正在重新连接麦克风…"
                    progress.show(message)
                    microphone?.isEnabled = false
                    capture?.stopCapture()
                    do {
                        try await Task.sleep(for:.milliseconds(250))
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        try AVAudioSession.sharedInstance().setActive(false)
                        try PhoneMic.activate(alternate:true)
                        microphone?.isEnabled = true
                        guard capture?.startCapture() == true else {
                            recordInput()
                            audioFailed()
                            return
                        }
                    } catch {
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        audioFailed()
                        return
                    }
                case .stalled:
                    audioFailed()
                    return
                }
            }
        }
    }

    private func audioFailed() {
        connection.stage = .audioStream
        let message = intentProgress == nil ? "麦克风已停止发送声音，请重新开始会话。"
            : "后台麦克风未能发送声音（\(capture?.lastStatus ?? 0)）。请重试或在设置中关闭「语音时留在当前 App」。"
        stop(message, .connectionFailed)
    }

    private func clearObservation() {
        publishedSample = ScreenSample()
        confirmation = nil
        confirmedAction = nil
        feedback = NavigationFeedback()
        inputSince = .infinity
    }

    func pause() {
        guard streaming else { return }
        #if !SKYTYPE_COMPAT
        launcher.cancelLaunch()
        #endif
        transition = UUID()
        cancelContact()
        CommandLaunch.shared.end(paused: true)
        endCommands()
        armed = false
        paused = true
        clearObservation()
        frameGate.signal()
        shareAfter = .distantFuture
        frameTime = .distantPast
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false
        capture?.stopCapture()
        recordInput()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        diagnostics.sharing(false)
        clearNotes()
        issue = nil
        activity.update(.paused)
        message = "当前未共享屏幕或麦克风。"
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        cancelContact()
        leftApp = value
        activity.setBackgrounded(value)
        guard connected else {
            if value && intentProgress == nil { stop("连接中断。请点「开始会话」重试，并保持 SkyType 在前台。", .setupInterrupted) }
            return
        }
        transition = UUID()
        frameGate.signal()
        frameTime = .distantPast
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        if armed {
            shareAfter = Date()
            inputSince = .infinity
        }
    }

    func stop(_ reason: String = "会话已结束。", _ end: GlideReport.End = .stopped) {
        guard active else { return }
        endedNormally = end == .stopped || end == .hangup
        CommandLaunch.shared.end()
        endCommands()
        #if !SKYTYPE_COMPAT
        launcher.cancelLaunch()
        #endif
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        cancelContact()
        recordInput()
        capture?.stopCapture()
        clearNotes()
        let failureIssue: ControlIssue? = switch end {
        case .phoneDisconnected: .disconnected
        case .channelClosed, .serviceEnded, .serviceError: .service
        case .confirmation: .confirmation
        default: nil
        }
        clearSessionNotification()
        unreadUpdate = nil
        activity.end(issue:failureIssue)
        issue = nil
        diagnostics.finish(end)
        SkyPhoneAnalytics.endSession(end,connected:connected,firstActionAccepted:recordedFirstPhoneAction,
                                     duration:ProcessInfo.processInfo.systemUptime-origin,
                                     trace:end == .connectionFailed ? connection : nil,
                                     ice:peer?.iceConnectionState.rawValue, channel:channel?.readyState.rawValue,
                                     possibleVPNConflict:frameModel?.possibleVPNConflict == true)
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        needsUnmute = false
        clearObservation()
        active = false; connected = false; generation = UUID()
        armed = false; paused = false
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameGate.signal()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        if let model = frameModel, let id = device?.id {
            // Stop local capture too. Leave the paired VPN available.
            Task { @MainActor in
                guard !self.active, model.session?.id == id, !model.closing else { return }
                await model.stop()
            }
        }
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        replies?.cancel()
        replies = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        callFactory = nil
        capture = nil
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    func clearSessionMessage() {
        if !active { message = "" }
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>, tappedAt: Double,
               intentProgress: Progress? = nil, microphone: Bool = false, preparedInput: SkydiveAudio? = nil) {
        guard !active, model.readyToStream, let session = model.session,
              (preparedInput != nil) == (intentProgress != nil && microphone),
              let geometry = model.latestFrame?.glideGeometry else {
            SkyPhoneAnalytics.gate(.blocked, reason:.screenUnavailable)
            message = "无法获取屏幕画面。"; return
        }
        prepareNotifications()
        self.intentProgress = intentProgress
        capture = preparedInput
        micEnabled = microphone
        endedNormally = false
        active = true; message = "请保持 SkyType 在前台，正在连接。"; device = session
        frameModel = model
        origin = ProcessInfo.processInfo.systemUptime
        recordedFirstPhoneAction = false
        SkyPhoneAnalytics.track(.sessionStarted)
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        failedLaunches.removeAll()
        leftApp = intentProgress != nil && model.backgrounded; checking = false; inputs = 0; receipts.removeAll()
        setScreenGeometry(geometry)
        inputSince = 0
        inputRevision = model.inputRevision
        let id = generation
        feedback = NavigationFeedback()
        diagnostics.start(at:origin,tappedAt:tappedAt)
        usageAccount = account
        diagnostics.measureStart(meter)
        let trace = SessionConnection()
        connection = trace
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id, self.micEnabled else { return }
                self.diagnostics.interruption()
                if self.streaming {
                    self.pause()
                    self.issue = .interrupted
                    self.message = ControlIssue.interrupted.hint
                }
            }
        }
        run = Task {
            do {
                if micEnabled {
                    SkyPhoneAnalytics.gate(.microphone)
                    let allowed: Bool
                    if intentProgress != nil {
                        allowed = Self.canRecordInBackground && ShortcutInput.permitsBackgroundVoice()
                    } else {
                        allowed = await AVAudioApplication.requestRecordPermission()
                    }
                    guard allowed else {
                        SkyPhoneAnalytics.gate(.blocked, reason:.microphoneDenied)
                        throw GlideError("请允许麦克风访问，或关闭麦克风后使用文字模式。")
                    }
                }
                SkyPhoneAnalytics.gate(.allowed)
                try Task.checkCancellation()
                try await connect(model,account,trace)
            } catch {
                guard generation == id else { return }
                trace.record(error)
                if trace.audioCode == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue {
                    stop("系统拒绝激活麦克风。请结束其他录音或通话后重试。", failure)
                } else if trace.answerTimedOut {
                    stop("ChatGPT 响应超时。配对已保存，请点「开始会话」重试。", failure)
                } else if ChatGPTReachability.isNetworkFailure(error) {
                    stop("无法连接 ChatGPT，请检查 Shadowrocket 和网络。", failure)
                } else { stop(error.localizedDescription, failure) }
            }
        }
    }

    static var canRecordInBackground: Bool {
        AVAudioApplication.shared.recordPermission == .granted &&
        ActivityAuthorizationInfo().areActivitiesEnabled && UIApplication.shared.isProtectedDataAvailable
    }

    static func releaseVoiceSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers])
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount, _ trace: SessionConnection) async throws {
        trace.stage = .audioSession
        if micEnabled && capture == nil { try Self.activateAudio() }
        trace.stage = .peerCreation
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        _ = Self.ssl
        let io = capture ?? SkydiveAudio()
        capture = io
        let factory = RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),
            decoderFactory:RTCDefaultVideoDecoderFactory(),audioDevice:io)
        callFactory = factory
        let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
        guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
            throw GlideError("WebRTC 无法启动。")
        }
        peer = pc
        trace.stage = .mediaTracks
        let mic = factory.audioTrack(withTrackId:"mic")
        let source = factory.videoSource(forScreenCast:true)
        let capturer = RTCVideoCapturer(delegate:source)
        let video = factory.videoTrack(with:source,trackId:"screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("麦克风音轨不可用。") }
        guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("屏幕视频轨道不可用。") }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
        trace.stage = .dataChannel
        guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("未建立指令通道。") }
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        trace.stage = .offer
        let offer = try await pc.offer(for:constraints)
        try Task.checkCancellation()
        trace.stage = .localDescription
        try await pc.setLocalDescription(offer)
        trace.stage = .iceGathering
        for _ in 0..<150 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        let answer = try await account.answer(pc.localDescription?.sdp ?? offer.sdp,width:cursor.width,height:cursor.height,pairedLaunchAvailable:pairedLaunchAvailable,trace:trace)
        try Task.checkCancellation()
        trace.stage = .remoteDescription
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        trace.stage = .channelOpen
        for _ in 0..<750 where data.readyState != .open { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("无法打开指令通道。") }
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
        activity.setBackgrounded(leftApp)
        activity.start()
        #if !SKYTYPE_COMPAT
        model.clearVPNWarning()
        #endif
        callRecovery = CallRecovery()
        replies = CommandReplies(send: { [weak self] results in
            guard let self, self.active else { return false }
            let id = UUID().uuidString
            let reply: [String:Any] = ["type":"computer.command.results", "event_id":id,
                                       "results":results, "held_modifiers":[String]()]
            guard let bytes = try? JSONSerialization.data(withJSONObject:reply),
                  self.channel?.sendData(RTCDataBuffer(data:bytes,isBinary:false)) == true else { return false }
            self.diagnostics.sentReply(id:id,at:ProcessInfo.processInfo.systemUptime)
            return true
        }, failed: { [weak self] in
            self?.stop("无法确认指令。", .replyFailed)
        })
        diagnostics.connected()
        connected = true
        SkyPhoneAnalytics.trackSessionMilestone(.sessionConnected,elapsed:ProcessInfo.processInfo.systemUptime-origin,trace:trace)
        resume(model)
        try Task.checkCancellation()
        var renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        // Wake faster while waiting for a post-action screenshot so responses arrive sooner.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                signal.yield(())
                let fast = self.map { $0.feedback.pending != nil || Date() <= $0.shareAfter } ?? false
                do { try await Task.sleep(for:fast ? .milliseconds(50) : .milliseconds(150),clock:.continuous) } catch { return }
            }
        }
        pump = Task {
            var processed = Date.distantPast
            var pacing = ScreenPacing()
            var wait = ControlWait()
            for await _ in signals {
                guard !Task.isCancelled else { return }
                let frame = model.latestFrame
                let newGeometry = frame.flatMap { isFresh($0) ? $0.glideGeometry : nil }
                let geometryChanged = newGeometry.map { $0 != screenGeometry } ?? false
                if inputRevision != model.inputRevision || geometryChanged {
                    cancelContact()
                    inputRevision = model.inputRevision
                    transition = UUID()
                    inputSince = .infinity
                    frameTime = .distantPast
                    if !geometryChanged, feedback.pending != nil, confirmation != nil {
                        // A missed capture suspends input. Keep only the baseline
                        // for the completed gesture, never its touch or queued input.
                        publishedSample = ScreenSample()
                        confirmation?.captureInterrupted()
                    } else {
                        clearObservation()
                    }
                    pacing = ScreenPacing()
                    if let newGeometry { setScreenGeometry(newGeometry) }
                    else { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
                    frameGate.signal()
                }
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: data.readyState == .open,
                    background: streaming && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && $0.metadata.receivedAt > shareAfter } ?? false)
                if streaming && leftApp == model.backgrounded && Date() > shareAfter {
                    let reason: ControlIssue?
                    if quietInput { reason = .silent }
                    else if checking { reason = .safety }
                    else if !model.inputReady { reason = .touch }
                    else if state == .paused { reason = .screen }
                    else { reason = nil }
                    let currentIssue = wait.update(reason,now:ProcessInfo.processInfo.systemUptime)
                    if currentIssue != issue { issue = currentIssue }
                } else { wait = ControlWait() }
                // App transitions and pending feedback aren't capture stalls.
                diagnostics.tick(unavailable:state == .paused && streaming && Date() > shareAfter &&
                                 leftApp == model.backgrounded && (frame == nil || frame.map(valid) == false))
                switch state {
                case .disconnected:
                    stop(data.readyState == .open ? "手机控制连接已断开。" : "实时通道已关闭。",
                         data.readyState == .open ? .phoneDisconnected : .channelClosed)
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.glideGeometry == nil) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            frameGate.signal()
                            cursor = GlideCursor(width:cursor.width,height:cursor.height)
                        }
                    }
                    frameTime = .distantPast
                case .ready:
                    guard let f = frame, f.metadata.receivedAt > processed else { continue }
                    let stamp = f.metadata.receivedAt
                    let prior = model.previousFrameTime
                    // Exclude the screenshot already in flight at a sharing boundary.
                    guard prior > shareAfter || feedback.pending != nil else { continue }
                    guard !actionInFlight, feedback.canSample(previous:prior,frame:stamp) else { continue }
                    let urgent = feedback.pending != nil || touching || frameTime <= max(lastAction,shareAfter)
                    guard pacing.shouldRender(stamp,urgent:urgent) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or refresh a still screen after 250 ms of recent activity.
                    let compare = feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < (stamp.timeIntervalSince(lastAction) < 2 ? 0.25 : 1)
                    let pending = feedback.pending
                    let result = await renderer.prepare(f.image,time:stamp,compareWith:compare ? frameTime : nil,
                                                        tapTarget:feedback.target,reference:frameTime)
                    guard !Task.isCancelled, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), model.latestFrame.map(valid) == true else { continue }
                    guard !actionInFlight, pending == feedback.pending, stamp > lastAction, let result else { continue }
                    pacing.rendered(duplicate:result.duplicate)
                    if pending != nil {
                        let accepted = confirmation?.accepts(result.sample,at:stamp,switchChanged:result.switchChanged) == true
                        if !accepted || !feedback.ready(previous:prior,frame:stamp,switchChanged:result.switchChanged) {
                            processed = stamp
                            diagnostics.render(since:started,skipped:true,moving:true)
                            continue
                        }
                    }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false)
                    publishedSample = result.sample
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    progress.frame()
                    if let lift = feedback.pending {
                        confirmedAction = lift
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                    }
                    frameTime = stamp
                    if inputSince == .infinity { inputSince = ProcessInfo.processInfo.systemUptime }
                    frameGate.signal()
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow)
                    if !textReady, let token = textSession {
                        textReady = true
                        if micEnabled && audioReady { progress.show("正在聆听，请说出指令") }
                        do {
                            if let words = try CommandLaunch.shared.firstFrame(for: token) {
                                try sendText(words, expected: token)
                                message = "已发送指令"
                            }
                        } catch {
                            stop("首条指令未送达。请重新开始会话。", .replyFailed)
                            return
                        }
                    }
                }
            }
        }
        feedbackPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.feedbackStream {
                guard !Task.isCancelled, let self else { return }
                self.receiveFastFeedback(item.feedback,arrival:item.arrival)
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            try await receive(bytes.data,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("通道已关闭。", .channelClosed)
    }

    private func receiveFastFeedback(_ feedback: FastFeedback, arrival: Double) {
        guard active else { return }
        switch feedback {
        case .ignore: return
        case .label(let progress):
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
        case .inkBatch(let commands):
            diagnostics.batch()
            var batchReply: SessionNote?
            func flushReply() {
                guard let reply = batchReply else { return }
                batchReply = nil
                guard !recovery.suppresses(reply,at:arrival) else { return }
                display(reply,arrival:arrival)
                ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
            }
            defer { flushReply() }
            let allowed = streaming && arrival >= acceptingNotesSince
            for (index,cmd) in commands.enumerated() {
                if let result = receipts[cmd.id] { replies?.append(result); continue }
                let began = ProcessInfo.processInfo.systemUptime
                let handled = allowed && (cmd.note != nil || cmd.isClear)
                if handled {
                    if let reply = cmd.note {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCommandCoalesces(in:commands,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) {
                        display(nil)
                    }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":cmd.id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[cmd.id] = result
                replies?.append(result)
            }
            flushReply()
        }
    }

    private func setScreenGeometry(_ geometry: GlideScreenGeometry) {
        screenGeometry = geometry
        let pixels = geometry.displayedPixels
        cursor = GlideCursor(width:720,height:2 * Int((360 * Double(pixels.height) / Double(pixels.width)).rounded()))
    }

    private func isFresh(_ frame: RemoteDisplayFrame) -> Bool {
        GlideControlState.captureIsFresh(frame.metadata.receivedAt,now:Date())
    }

    private func valid(_ frame: RemoteDisplayFrame) -> Bool {
        guard frameModel?.inputRevision == inputRevision,
              let geometry = frame.glideGeometry else { return false }
        return geometry == screenGeometry && isFresh(frame)
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { return }
        if let progress = SessionNote.label(event) {
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
            return
        }
        switch event["type"] as? String {
        case "computer.safety.started": cancelContact(); checking = true; return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else { failure = .safetyBlocked; throw GlideError("OpenAI 已阻止此操作。") }
            checking = false; return
        case "error":
            diagnostics.serviceError(event,arrival:arrival)
            if callRecovery.recover(event, checkingSafety: checking) {
                // Keep receipts. An error is never permission to replay an action.
                #if !SKYTYPE_COMPAT
                launcher.cancelLaunch()
                #endif
                cancelContact()
                transition = UUID()
                cursor = GlideCursor(width:cursor.width,height:cursor.height)
                clearObservation()
                frameTime = .distantPast
                if streaming { shareAfter = Date() }
                frameGate.signal()
                return
            }
            failure = .serviceError
            throw GlideError("服务返回错误。请检查最后一次操作再重新开始。")
        case "session.created":
            callRecovery.accepted = true; return
        case "session.closed":
            failure = .serviceEnded
            throw GlideError("SkyType 已结束会话。")
        case "computer.commands":
            callRecovery.accepted = true
            diagnostics.batch()
        default: return
        }
        let updates = (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }
        var batchReply: SessionNote?
        func flushReply() {
            guard let reply = batchReply else { return }
            batchReply = nil
            guard !recovery.suppresses(reply,at:arrival) else { return }
            display(reply,arrival:arrival)
            ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
        }
        defer { flushReply() }
        for (index,item) in updates.enumerated() {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else { throw GlideError("指令无效。") }
            if let result = receipts[id] { replies?.append(result); continue }
            let kind = body["type"] as? String
            if kind != "computer.ink" { flushReply() }
            let began = ProcessInfo.processInfo.systemUptime
            let launch = QuickLaunch.parse(body)
            let actionKind: GlideReport.Kind
            if launch != nil { actionKind = .launch }
            else { actionKind = GlideCursor.requestsHome(body) ? .home : .init(command:kind) }
            // Text replies never enter the touch or keyboard decoder.
            if kind == "computer.ink" || kind == "computer.annotations.clear" {
                let reply = SessionNote.ink(body)
                let allowed = streaming && arrival >= acceptingNotesSince
                let handled = allowed && (reply != nil || kind == "computer.annotations.clear")
                if handled {
                    if let reply {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCoalesces(in:updates,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) { display(nil) }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[id] = result
                replies?.append(result)
                continue
            }
            if kind == "computer.confirm" {
                diagnostics.record(actionKind,.ended,since:began)
                failure = .confirmation
                throw GlideError("该请求需要确认，操作已停止。") }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("语音助手已结束会话。", .hangup); return
            }
            var linkPath: GlideReport.LinkPath?
            var pickupMs: Int?
            var serviceMs: Int?
            var unconfirmed = false
            var scrollStep: GlideReport.Scroll?
            var screenDelay: TimeInterval?
            var tapPoint: CGPoint?
            var tapped = false
            var navigated = false
            var verticalScroll = false
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                let current = transition
                guard streaming, leftApp == model.backgrounded,
                      launch != nil || GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("已暂停屏幕控制。") }
                guard arrival >= inputSince, feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    throw GlideError("正在等待基于最新画面的指令。")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                try await frameGate.wait(until:until) {
                    frameTime <= max(lastAction,shareAfter) && transition == current
                }
                diagnostics.frameWait(since:began)
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter), let geometry = screenGeometry,
                      model.latestFrame.map(valid) == true else { throw GlideError("屏幕画面已变化。") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                let verticalDrag = cursor.isVerticalDrag
                let reference = dragReference ?? publishedSample
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("触控不可用。")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        dragReference = reference
                        contactStart = began
                        lastMovement = 0
                    }
                    // Let vertical lists stop under the finger. Keep paging
                    // gestures quick and retain the longer icon drop hold.
                    let longPress = began-contactStart >= 0.5
                    if kind == "computer.release", lastMovement > 0, longPress || verticalDrag {
                        let remaining = (longPress ? 0.16 : 0.12) - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("拖动已取消。") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                            throw GlideError("触控已中断。")
                        }
                        #if SKYTYPE_COMPAT
                        try await device.command(geometry.command(for:event)) {
                            transition == current && streaming && !checking && model.inputReady &&
                            model.session?.id == device.id && model.latestFrame.map(valid) == true
                        }
                        #else
                        try await device.command(geometry.command(for:event))
                        #endif
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("触控已中断。") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        dragReference = nil
                        verticalScroll = verticalDrag
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if let launch {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          !failedLaunches.contains(launch) else { throw GlideError("无法启动应用。") }
                    // An open callback acknowledges the handoff only. Require a fresh
                    // view before accepting another command, even across scene changes.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let sessionID = generation
                    #if !SKYTYPE_COMPAT
                    let (opened,path) = try await launcher.openApp(launch) {
                        streaming && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    linkPath = path
                    pickupMs = launcher.pickupMs
                    serviceMs = launcher.serviceMs
                    #else
                    let opened = try await device.open(launch) {
                        streaming && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    let path: GlideReport.LinkPath = opened ? .paired : .appNotMatched
                    linkPath = path
                    #endif
                    try Task.checkCancellation()
                    guard sessionID == generation, streaming else { throw GlideError("会话已变化。") }
                    if path.blocksRepeat { failedLaunches.insert(launch) }
                    issue = .deliveryFailed
                    guard opened || path.needsVerification else { throw GlideError("请通过屏幕导航。") }
                    // A timed-out request may still have foregrounded the app.
                    // Keep the navigation fence until a post-launch image is sent.
                    if opened { inputs += 1 }
                    else {
                        unconfirmed = true
                        failedInputs += 1
                        receipt["status"] = "failed"
                        receipt["code"] = "execution_failed"
                    }
                    navigated = true
                    lastAction = Date()
                    shareAfter = lastAction
                    frameTime = .distantPast
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("无法返回主屏幕。") }
                    issue = .deliveryFailed
                    actionInFlight = true
                    defer { actionInFlight = false }
                    #if SKYTYPE_COMPAT
                    try await device.command(.buttonTap(.home)) {
                        transition == current && streaming && !checking && model.inputReady &&
                        model.session?.id == device.id && model.latestFrame.map(valid) == true
                    }
                    #else
                    try await device.command(.buttonTap(.home))
                    #endif
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction
                    frameTime = .distantPast
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                } else if let action = try cursor.decode(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction,
                          GlideControlState.captureIsFresh(frameTime,now:Date()) else { throw GlideError("输入不可用。") }
                    if case let .tap(x,y) = action { tapped = true; tapPoint = CGPoint(x:x,y:y) }
                    issue = .deliveryFailed
                    if case let .swipe(x,y,endX,endY,_) = action {
                        navigated = true
                        if kind == "computer.scroll" {
                            let distance = abs(endY-y)
                            if abs(endX-x) > distance { scrollStep = .horizontal }
                            else if distance < 0.15 { scrollStep = endY < y ? .fineDown : .fineUp }
                            else if distance < 0.4 { scrollStep = endY < y ? .normalDown : .normalUp }
                            else { scrollStep = endY < y ? .largeDown : .largeUp }
                        }
                        verticalScroll = kind != "computer.hotkey" && abs(endY-y) > abs(endX-x)
                    }
                    // Keep partial gestures and text out of the next actionable view.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let contextIsValid = { @MainActor in
                        self.transition == current && self.streaming && self.leftApp && model.backgrounded && model.inputReady &&
                        // Publication is frozen until delivery completes. Validate the
                        // latest capture, including orientation and input revision.
                        model.session?.id == device.id && model.latestFrame.map(self.valid) == true
                     }
                    #if !SKYTYPE_COMPAT
                    if case let .typeText(text) = action, LiveText.needsPaste(text) {
                        guard contextIsValid() else { throw GlideError("屏幕画面已变化。") }
                        try await PairedLauncher.stageText(text)
                        guard contextIsValid() else { throw GlideError("屏幕画面已变化。") }
                        try await KeyRelease.send {
                            try await device.command(.keyTap(.character("v"), modifiers: [.command]))
                        }
                    } else {
                        try await PhoneInputDelivery.deliver(action,settleVertical:kind != "computer.hotkey",acknowledgesKeyRelease:true,contextIsValid:contextIsValid,send:{ event in
                            let command = try geometry.command(for:event)
                            if case .character = event {
                                try await KeyRelease.send { try await device.command(command) }
                            } else {
                                try await device.command(command)
                            }
                        })
                    }
                    #else
                    guard contextIsValid() else { throw GlideError("屏幕画面已变化。") }
                    try await device.perform(action, valid: contextIsValid)
                    #endif
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                }
                try Task.checkCancellation()
                if inputs > before && streaming {
                    if note?.kind == .help || note?.kind == .done { display(nil) }
                }
                if (navigated || tapped) && streaming {
                    if note == nil {
                        display(SessionNote(.progress,verticalScroll ? "正在滚动…" : "正在查看屏幕…"))
                    }
                    let sentAt = lastAction
                    confirmedAction = nil
                    let handoff = launch != nil || GlideCursor.requestsHome(body)
                    let motion: ScreenConfirmation.Kind = verticalScroll || scrollStep != nil ? .scroll : .navigation
                    confirmation = ScreenConfirmation(before:reference,kind:tapped ? .tap : (handoff ? .launch : motion))
                    feedback.began(at:lastAction,tap:tapped,target:tapPoint)
                    if navigated { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    // Wait for a post-input image before acknowledging a tap or lift. If
                    // capture stalls, retain the guard against stale input.
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(2600))
                    try await frameGate.wait(until:timeout) {
                        feedback.pending != nil && streaming
                    }
                    // Slow captures may not have produced a comparable pair yet.
                    // Allow one bounded recovery for any input, waking on publication.
                    if feedback.pending == sentAt, streaming, confirmation?.needsRecovery == true {
                        try await frameGate.wait(until:timeout.advanced(by:.milliseconds(2600))) {
                            feedback.pending == sentAt && streaming
                        }
                    }
                    if feedback.pending != nil && streaming {
                        let unchanged = confirmation?.unchanged == true
                        if !unchanged { diagnostics.navigationTimeout() }
                        // Do not certify a no-op or replay it. Require a new observation
                        // before accepting any further input, including queued commands.
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                        inputSince = .infinity
                        shareAfter = Date()
                        frameTime = .distantPast
                        issue = unchanged ? .noVisibleChange : .frameTimeout
                        throw GlideError("画面未显示操作结果。")
                    }
                    guard confirmedAction == sentAt, streaming else {
                        issue = .screenChanged
                        throw GlideError("屏幕观察已中断。")
                    }
                    // Delivery alone does not prove the previous problem cleared.
                    lastHelp = nil
                    recovery = ScreenRecovery()
                    screenDelay = Date().timeIntervalSince(sentAt)
                }
                let outcome: GlideReport.Result = unconfirmed ? .deliveryFailed : (inputs > before ? .accepted : .processed)
                diagnostics.record(actionKind,outcome,since:began,arrival:arrival,scroll:scrollStep,
                                   link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if let screenDelay {
                    if tapped { diagnostics.tapFrame(delay:screenDelay) }
                    else { diagnostics.navigationFrame(delay:screenDelay) }
                }
                if outcome == .accepted { callRecovery.actionSucceeded() }
                if outcome == .accepted && !recordedFirstPhoneAction {
                    recordedFirstPhoneAction = true
                    SkyPhoneAnalytics.trackSessionMilestone(.firstPhoneAction,elapsed:ProcessInfo.processInfo.systemUptime-origin)
                }
            } catch {
                try Task.checkCancellation()
                cancelContact()
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                diagnostics.record(actionKind,issue,since:began,arrival:arrival,scroll:scrollStep,link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if streaming && arrival >= acceptingNotesSince && !checking {
                    switch issue {
                    case .unsupported,
                         .invalidAction where actionKind != .click:
                        if launch == nil { display(SessionNote(.help,"无法在这台 iPhone 上完成该操作。")) }
                    case .invalidAction, .inputUnavailable, .frameTimeout, .screenChanged, .noVisibleChange,
                         .deliveryFailed where launch == nil:
                        if note?.kind == .progress { display(nil) }
                        if recovery.missed(at:ProcessInfo.processInfo.systemUptime) {
                            display(SessionNote(.help,"请在手机上检查最后一次操作再继续。"))
                        }
                    default: break
                    }
                }
                // Keep stale commands blocked. Use the previously accepted
                // failure receipt without replaying input on a changed screen.
                if issue != .oldView { failedInputs += 1 }
                receipt["status"] = "failed"
                receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; replies?.append(receipt)
        }
    }
}
