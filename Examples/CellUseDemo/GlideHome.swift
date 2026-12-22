import NetworkExtension
import SwiftUI
import UserNotifications
import SafariServices
import UniformTypeIdentifiers

private struct ApprovalPage: Identifiable {
    let url: URL
    let id = UUID()
}

private struct ApprovalBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url:url)
    }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}

private struct PresentedReply: Identifiable {
    let id = UUID()
    let text: String
}

struct GlideHome: View {
    @State private var vpnChoice = VPNChoice(.session)
    @State private var model = SkyRuntime.shared.model
    @State private var account = SkyRuntime.shared.account
    @State private var live = SkyRuntime.shared.live
    @AppStorage("skytype.mic") private var useMic = false
    private var sharingNotice: String {
        let input = useMic ? "屏幕、通知和麦克风声音" : "屏幕和可见通知，麦克风保持关闭"
        return "开始后，OpenAI 将收到" + input + "。向其他 App 输入长文本或中文时可能替换剪贴板。"
    }
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var reconnect: Task<Void,Never>?
    private var canStart: Bool { returning || model.phoneReady }
    @State private var showAccessConfirmation = false
    @State private var login: Task<Void,Never>?
    @State private var settings = false
    @State private var showSignInDetails = false
    @State private var showNotifications = false
    @State private var returnedFromSession = false
    @AppStorage(SessionNotifications.preference) private var alwaysNotify = true
    @State private var setup = false
    @State private var localTest = false
    @State private var finishingSetup = false
    private var choosingLogin: Bool { !account.signedIn && !account.busy }
    private var connectedBeforeSetup: Bool {
        account.signedIn && !canStart && account.availability == .available && !account.checkingAccess &&
        !account.skydiveAccessDenied && !account.needsAccessDecision && !live.active && reconnect == nil
    }
    @State private var confirmAccountSwitch = false
    @State private var page: ApprovalPage?
    @State private var copied = false
    @AppStorage("skydive.shareConsent.v2") private var shortcutConsent = false
    @State private var share = false
    @State private var explainNotifications = false
    @State private var resumeAfterNotifications = false
    @State private var problem = ""
    @State private var expandedReply: PresentedReply?
    @State private var inbox = ReplyInbox.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric private var orbSize = 164.0
    private let ink = Color(red:0.09,green:0.16,blue:0.26)
    private let blue = Color(red:0.14,green:0.35,blue:0.88)
    private var needsInitialCheck: Bool {
        account.needsInitialCheck(returning:returning)
    }

    private func checkAccess(_ source: SkyPhoneAnalytics.AccessSource) async {
        let after403 = account.requiresAccessRecheck
        if let result = await account.checkAccess() {
            if source == .retry { live.clearSessionMessage() }
            SkyPhoneAnalytics.accessChecked(result,source:source,failure:account.accessFailure,after403:after403)
        }
    }

    private func recheckDeniedAccess() async {
        guard let result = await account.recheckDeniedAccess() else { return }
        live.clearSessionMessage()
        SkyPhoneAnalytics.denialRechecked(result,failure:account.accessFailure)
    }

    private var showVPNWarning: Bool {
        model.chatGPTUnreachable && !account.needsAccessDecision && !account.skydiveAccessDenied &&
        !account.checkingAccess && !needsInitialCheck &&
        !live.active && !account.busy && reconnect == nil && canStart && problem.isEmpty
    }

    private var accessConfirmation: some View {
        Label("Skydive access confirmed",systemImage:"checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(red:0.02,green:0.43,blue:0.24))
            .fixedSize(horizontal:false,vertical:true)
    }

    private var skipArrival: Bool {
        account.checkingAccess || account.availability != nil ||
        reduceMotion || textSize.isAccessibilitySize || showsReply || live.active ||
        reconnect != nil || settings || setup || share || SkydiveLaunch.shared.pending != nil
    }

    private var title: String {
        if CommandLaunch.shared.waiting && (reconnect != nil || live.active || SkyRuntime.shared.starting) { return "正在连接…" }
        if reconnect != nil { return "正在准备…" }
        if live.connected {
            if let issue = live.issue { return issue.title }
            if live.paused { return "Paused" }
            if live.quietInput { return "No sound detected" }
            if let note = live.note {
                switch note.kind {
                case .reply: return "Reply"
                case .done: return "Done"
                case .help: return "Needs help"
                case .progress: return "Working"
                }
            }
            return !live.micEnabled ? (live.textReady ? "等待文字指令" : "正在连接屏幕…") : (live.audioReady ? "正在聆听" : "正在连接…")
        }
        if live.active { return "Connecting…" }
        if account.busy { return account.code.isEmpty ? "Connecting…" : "Approve on OpenAI" }
        if showVPNWarning { return "Check your connection" }
        if !account.signedIn { return "Connect ChatGPT" }
        if account.checkingAccess || needsInitialCheck { return "Checking Skydive access…" }
        if connectedBeforeSetup { return "ChatGPT connected" }
        if account.skydiveAccessDenied { return "Session declined" }
        if account.availability == .unavailable { return "Skydive unavailable" }
        if account.needsAccessDecision { return "Couldn’t verify access" }
        return canStart ? "准备就绪" : "连接这台 iPhone"
    }
    private var subtitle: String {
        if CommandLaunch.shared.waiting && (reconnect != nil || live.active || SkyRuntime.shared.starting) {
            return "请保持解锁并停留在这里。连接后会自动发送指令。"
        }
        if reconnect != nil { return "请保持 iPhone 竖屏，等待连接。" }
        if showVPNWarning { return model.vpnRecoveryHint }
        if let issue = live.issue { return issue.hint }
        if live.active { return live.quietInput || live.paused ? live.message : live.note?.text ?? live.message }
        if account.busy {
            if account.code.isEmpty { return "Finish signing in with OpenAI." }
            return copied ? "Paste the code on OpenAI’s page and approve. Tap Done to return." : "Copy the code and open OpenAI in one tap."
        }
        if !account.signedIn {
            return canStart ? "Choose the account you want to use with SkyType." : "Sign in to check your Skydive access."
        }
        if connectedBeforeSetup { return "Set up phone control to start using voice commands." }
        if account.checkingAccess || needsInitialCheck { return "Your screen and microphone are off." }
        if account.skydiveAccessDenied {
            switch account.denialCheck {
            case .unavailable: return "Skydive isn’t available for this account right now. Switch accounts or check again later."
            case .unknown: return account.accessFailure?.hint ?? "Couldn’t verify Skydive access. Check your connection and try again."
            case .saveFailed: return "Couldn’t save the access check. Unlock your iPhone and try again."
            default: return "ChatGPT declined this session (HTTP 403). Check Skydive access again or switch accounts."
            }
        }
        if account.availability == .unavailable {
            return "Skydive isn’t available for this ChatGPT account right now. Switch accounts or check again later."
        }
        if account.needsAccessDecision, let failure = account.accessFailure { return failure.hint }
        if account.requiresAccessRecheck {
            return "ChatGPT refused the session (HTTP 403). Try a network where ChatGPT works, then check access again."
        }
        if account.needsAccessDecision {
            return "Check your connection and try again. If you continue, SkyType will verify access when you start a session."
        }
        return canStart ? sharingNotice : "开启 Shadowrocket 后，设置屏幕共享和触控。"
    }
    private var showsReply: Bool {
        live.active && live.note != nil && live.issue == nil && !live.quietInput && !live.paused
    }

    private var actionTitle: String {
        if SkyRuntime.shared.starting { return "取消连接" }
        if reconnect != nil { return "Cancel" }
        if account.busy { return "Cancel sign-in" }
        if !account.signedIn { return "Continue with ChatGPT" }
        if account.checkingAccess || needsInitialCheck { return "Checking access…" }
        if account.skydiveAccessDenied { return "Check access again" }
        if account.availability == .unavailable { return "Switch ChatGPT account" }
        if account.needsAccessDecision { return "Check again" }
        return canStart ? "开始会话" : "设置手机控制"
    }

    private func handleShortcut() {
        guard phase == .active else { return }
        if let request = CommandLaunch.shared.requestID {
            handleFirstCommand(request)
            return
        }
        guard SkydiveLaunch.shared.consume() else { return }
        guard !live.active, reconnect == nil, !account.busy, !setup, !localTest,
              !share, !explainNotifications, !resumeAfterNotifications, !inbox.presented, page == nil else { return }
        account.restoreIfNeeded()
        guard !account.skydiveAccessDenied, !account.needsAccessDecision, !needsInitialCheck else { return }
        if settings {
            settings = false
            problem = "Settings closed. Tap Start session when you’re ready."
            return
        }
        beginSharing(fromShortcut:true)
    }

    // The user already entered a command in the authenticated system prompt.
    // Do not carry it into a later login, pairing, unlock, or unrelated start.
    private func handleFirstCommand(_ request: UUID) {
        let launch = CommandLaunch.shared
        guard UIApplication.shared.isProtectedDataAvailable, !live.active, reconnect == nil,
              !account.busy, !setup, !localTest, !share, !explainNotifications,
              !resumeAfterNotifications, !showSignInDetails, page == nil, !confirmAccountSwitch else {
            launch.abandon(request)
            problem = "当前无法开始会话，指令未发送。请完成当前操作后重试。"
            return
        }
        account.restoreIfNeeded()
        guard account.signedIn, !account.skydiveAccessDenied, !account.needsAccessDecision,
              !needsInitialCheck, canStart else {
            launch.abandon(request)
            problem = "请先在 SkyType 完成登录、访问检查和手机配对，再重新发送。"
            return
        }
        settings = false
        inbox.presented = false
        expandedReply = nil
        startSession(checkNotifications: false, request: request)
    }

    private func startLogin(usingCode: Bool) {
        guard choosingLogin, login == nil else { return }
        SkyPhoneAnalytics.gate(.signInPrompt)
        problem = ""
        login = Task { @MainActor in
            defer { login = nil }
            copied = false
            SkyPhoneAnalytics.gate(.login, codeLogin:usingCode)
            do {
                if usingCode { try await account.login() }
                else { try await account.browserLogin(browser: SharedBrowser.current()) }
                SkyPhoneAnalytics.gate(.signedIn, codeLogin:usingCode)
                await checkAccess(usingCode ? .code : .browser)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                SkyPhoneAnalytics.gate(.blocked, reason:cancelled ? .signInCancelled : .signInFailed, codeLogin:usingCode)
                if !cancelled { problem = error.localizedDescription }
            }
        }
    }

    private func beginSharing(fromShortcut: Bool) {
        // Check access on the current network before starting phone or VPN setup.
        if !account.signedIn {
            // A shortcut may surface login but must never initiate authorization.
            if !fromShortcut { startLogin(usingCode:false) }
        }
        else if account.checkingAccess || needsInitialCheck { return }
        else if account.skydiveAccessDenied {
            guard !fromShortcut else { return }
            Task { await recheckDeniedAccess() }
        }
        else if account.availability == .unavailable { confirmAccountSwitch = true }
        else if account.needsAccessDecision { Task { await checkAccess(.retry) } }
        else if !canStart { setup = true }
        else if fromShortcut && !shortcutConsent { SkyPhoneAnalytics.gate(.share); share = true }
        else { startSession() }
    }

    private func startSession(checkNotifications: Bool = true, request: UUID? = nil) {
        let launch = CommandLaunch.shared
        guard reconnect == nil, !live.active, account.signedIn, !account.skydiveAccessDenied,
              !account.needsAccessDecision, !needsInitialCheck else {
            if let request { launch.abandon(request) }
            return
        }
        let attempt: UUID
        do { attempt = try launch.begin(request: request, microphone: useMic) }
        catch { problem = error.localizedDescription; return }
        problem = ""
        reconnect = Task { @MainActor in
            var transferred = false
            defer {
                if !transferred { launch.abandon(attempt) }
                reconnect = nil
            }
            if checkNotifications && alwaysNotify {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                guard !Task.isCancelled, phase == .active else { return }
                if settings.authorizationStatus == .notDetermined {
                    explainNotifications = true
                    return
                }
            }
            SkyPhoneAnalytics.gate(.start)
            let tap = ProcessInfo.processInfo.systemUptime
            do {
                guard !Task.isCancelled else { return }
                let meter = Task { await account.usage() }
                do { try await model.restorePhone(confirmSwitch:vpnChoice.confirm) }
                catch { meter.cancel(); throw error }
                guard !Task.isCancelled, phase == .active, !model.backgrounded,
                      account.signedIn, !account.skydiveAccessDenied else {
                    meter.cancel()
                    if !model.closing { await model.stop() }
                    return
                }
                guard launch.isConnecting(attempt), UIApplication.shared.isProtectedDataAvailable else {
                    meter.cancel()
                    if !model.closing { await model.stop() }
                    return
                }
                live.start(model,account,meter:meter,tappedAt:tap)
                transferred = live.active
                if !transferred {
                    meter.cancel()
                    if !model.closing { await model.stop() }
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                SkyPhoneAnalytics.gate(.blocked, reason:.restoreFailed)
                if let issue = error as? DiscoveryIssue {
                    problem = issue.guidance
                    return
                }
                switch error as? GlideReconnectError {
                case .pairing, .choose: setup = true
                case .tunnel: problem = "无法复用 VPN。请连接小火箭并开启包含路由 10.7.0.1/32。"
                case .initialization: problem = model.message
                case .busy: problem = "Phone control is busy. Try again in a moment."
                default:
                    switch model.lastFailure {
                    case .needsPairing, .corruptPairingRecord, .peerAuthenticationFailed:
                        problem = "SkyType couldn’t verify your pairing. Open Settings, then Phone control to pair again."
                    case .developerImageUnavailable, .developerImageIncompatible:
                        problem = "Open Settings → Phone control → Reconnect → Prepare iPhone to install the developer image."
                    case .developerModeDisabled: problem = "Turn on Developer Mode in Settings under Privacy & Security."
                    case .secureConnectionFailed: problem = "SkyType couldn’t open a secure connection. Keep your iPhone unlocked with Wi-Fi on and tap Start to retry."
                    case .deviceLocked: problem = "Unlock this iPhone and try again."
                    default: problem = "SkyType couldn’t reach this iPhone. Check Wi-Fi and tap Start to retry."
                    }
                }
            }
        }
    }

    private func openLiveReply() {
        if let note = live.unreadUpdate ?? live.note {
            live.markUpdateRead()
            if let saved = inbox.items.first, saved.note == note { inbox.open(saved.id) }
            else { expandedReply = PresentedReply(text:note.text) }
        } else {
            inbox.open(inbox.items.first?.id)
        }
    }

    private var sessionControls: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:10)) : AnyLayout(HStackLayout(spacing:10))
        return layout {
            if live.connected {
                Button {
                    if live.paused { live.resumeFromButton(model) } else { live.pause() }
                } label: {
                    Label(live.needsUnmute ? "Unmute and resume" : live.paused ? "继续" : "暂停",
                          systemImage:live.paused ? "play.fill" : "pause.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal,20).padding(.vertical,10)
                        .frame(minWidth:100,minHeight:46)
                        .background(blue.opacity(0.08),in:Capsule())
                        .contentShape(Capsule())
                }
            }
            Button {
                live.stop()
            } label: {
                Label("停止",systemImage:"stop.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal,20).padding(.vertical,10)
                    .frame(minWidth:100,minHeight:46)
                    .background(blue.opacity(0.08),in:Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Stop session")
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 690 || textSize >= .xxLarge
            let replySpacing = compact ? 20.0 : min(56,geo.size.height * 0.07)
            let content = VStack(spacing:0) {
                HStack(spacing:7) { Image("SkydiveMark").resizable().frame(width:23,height:23); Text("SkyType") }.font(.title2.bold()).padding(.top,compact ? 16 : 26)
                    .frame(maxWidth:.infinity)
                    .overlay(alignment:.topLeading) {
                        if account.signedIn {
                            Button { inbox.open() } label: {
                                Image(systemName:"bubble.left.and.text.bubble.right").font(.title3).padding(12)
                            }.accessibilityLabel("Replies").padding(.top,14).disabled(reconnect != nil)
                        } else if choosingLogin {
                            Button { showSignInDetails = true } label: {
                                Image(systemName:"info.circle").font(.title3)
                                    .frame(width:44,height:44).contentShape(Rectangle())
                            }.accessibilityLabel("About sign-in").padding(.top,14)
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        Button { settings = true } label: {
                            Image(systemName:"gearshape").font(.title3)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("Settings")
                        .padding(.top,14).disabled(account.busy || account.checkingAccess || reconnect != nil)
                    }
                if !showsReply {
                    Spacer(minLength:compact ? 12 : 30)
                }
                let d = min(orbSize,geo.size.width*0.46,geo.size.height*(compact ? 0.15 : 0.25))
                if showVPNWarning {
                    Image("LaunchBloom").resizable().frame(width:d * 0.8,height:d * 0.8)
                        .overlay(alignment:.bottomTrailing) {
                            Image(systemName:"network.slash").font(.title2.bold())
                                .foregroundStyle(ink).padding(10)
                                .background(Color(red:1,green:0.93,blue:0.78),in:Circle())
                                .overlay { Circle().strokeBorder(.white,lineWidth:2) }
                        }.accessibilityHidden(true)
                } else {
                    SkydiveBloom(size:d,listening:live.streaming && live.micEnabled,
                                 visible:!setup && !settings && page == nil && !share && !account.busy && !confirmAccountSwitch)
                        .scaleEffect(reduceMotion ? 1 : (live.streaming ? 1.055 : (live.active || reconnect != nil ? 0.96 : 1)))
                        .animation(reduceMotion ? nil : .spring(duration:0.45,bounce:0.19),value:live.streaming)
                        .animation(reduceMotion ? nil : .easeInOut(duration:0.22),value:live.active || reconnect != nil)
                        .overlay(alignment:.bottomTrailing) {
                            if connectedBeforeSetup {
                                Image(systemName:"checkmark.circle.fill")
                                    .symbolRenderingMode(.palette).foregroundStyle(.white,Color(red:0.05,green:0.54,blue:0.35))
                                    .font(.system(size:d * 0.27)).padding(3).background(.white,in:Circle())
                                    .accessibilityHidden(true)
                            } else if (account.skydiveAccessDenied || account.availability == .unavailable) && !live.active {
                                let badgeSize = d * 0.23
                                Image(systemName:"xmark")
                                    .font(.system(size:badgeSize * 0.39,weight:.bold))
                                    .foregroundStyle(Color(red:0.48,green:0.27,blue:0.05))
                                    .frame(width:badgeSize,height:badgeSize)
                                    .background(Color(red:1,green:0.93,blue:0.78),in:Circle())
                                    .overlay { Circle().strokeBorder(.white,lineWidth:2) }
                                    .padding([.trailing,.bottom],d * 0.05)
                                    .accessibilityHidden(true)
                            }
                        }
                        .modifier(SkydiveArrival(size:d, viewport:geo.size, insets:geo.safeAreaInsets, skip:skipArrival))
                        .zIndex(1)
                        .padding(.vertical,showsReply ? replySpacing : 0)
                }
                Text(title)
                    .font(showsReply ? .headline : .system(size:30,weight:.bold))
                    .tracking(showsReply ? 0 : -0.9)
                    .frame(maxWidth:showsReply ? 320 : nil,alignment:showsReply ? .leading : .center)
                    .padding(.top,showsReply ? 0 : compact ? 16 : 40)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:title)
                let subtitleText = Text(verbatim:subtitle)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:subtitle)
                    .font(.body).lineSpacing(3).foregroundStyle(ink.opacity(0.73))
                    .multilineTextAlignment(showsReply ? .leading : .center)
                    .frame(maxWidth:320,alignment:showsReply ? .leading : .center)
                    .fixedSize(horizontal:false,vertical:true)
                Group {
                    if showsReply {
                        let reply = subtitleText
                            .privacySensitive()
                            .accessibilityIdentifier("session-reply")
                        if textSize.isAccessibilitySize {
                            reply
                        } else {
                            ViewThatFits(in:.vertical) {
                                reply
                                ScrollView { reply }.frame(maxWidth:320)
                            }
                            .frame(maxHeight:geo.size.height * 0.26)
                        }
                    } else {
                        subtitleText
                    }
                }.padding(.top,12)
                if account.signedIn && account.skydiveAccessDenied && !account.busy &&
                    !live.active && reconnect == nil {
                    Link(
                        "See who can use Skydive",
                        destination: URL(string:"https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows")!
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight:44)
                }
                if let update = live.unreadUpdate {
                    Button(action:openLiveReply) {
                        Label(update.kind == .help ? "Review help request" : "Read latest reply",
                              systemImage:"envelope.badge.fill")
                    }.buttonStyle(.bordered).padding(.top,10)
                }
                if live.active && returnedFromSession && (!alwaysNotify || !live.bannersAvailable) {
                    Button("Not seeing notifications?") { showNotifications = true }
                        .font(.subheadline).padding(.top,8)
                }
                if !account.code.isEmpty {
                    Text(account.code).font(.title2.monospaced().bold()).privacySensitive().padding(.vertical,14)
                    Button {
                        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:account.code]],
                            options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
                        copied = true
                        page = ApprovalPage(url:URL(string:"https://auth.openai.com/codex/device")!)
                    } label: {
                        Label("Copy code & open OpenAI",systemImage:"doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                } else if account.busy || account.checkingAccess {
                    ProgressView().padding(.top,16)
                }
                if !live.active && !account.busy && reconnect == nil {
                    if !problem.isEmpty { Text(problem).foregroundStyle(.red).padding(.top,16) }
                    else if showVPNWarning {
                        VPNRecoveryActions(model:model) {
                            model.clearVPNWarning()
                            model.localConnection.disconnect()
                            Task { await model.stop() }
                        }
                    }
                    else if !account.requiresAccessRecheck && !live.message.isEmpty && account.signedIn && !account.skydiveAccessDenied {
                        Text(live.message).font(.subheadline).foregroundStyle(.secondary).padding(.top,14)
                    }
                }
                Spacer(minLength:compact ? 16 : 40)
                if connectedBeforeSetup {
                    Label("Your screen and microphone are off.",systemImage:"lock.fill")
                        .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.bottom,20)
                }
                if live.active {
                    if live.streaming { CommandBar(live: live).id(live.textSession) }
                    sessionControls
                } else {
                    if account.signedIn && canStart && !account.busy && reconnect == nil && !SkyRuntime.shared.starting {
                        CommandMode().padding(.bottom,14)
                    }
                    Button {
                        if SkyRuntime.shared.starting { SkyRuntime.shared.cancelStart() }
                        else if let reconnect { SkyPhoneAnalytics.gate(.blocked, reason:.restoreCancelled); reconnect.cancel() }
                        else if account.busy { login?.cancel() }
                        else { beginSharing(fromShortcut:false) }
                    } label: {
                        HStack(spacing:10) {
                            if account.skydiveAccessDenied {
                                Image(systemName:"arrow.clockwise").font(.title3.weight(.semibold))
                            } else if account.availability == .unavailable {
                                Image(systemName:"person.crop.circle").font(.title3.weight(.semibold))
                            } else if reconnect == nil && !account.busy && !account.needsAccessDecision && account.signedIn && canStart {
                                Image(systemName:useMic ? "waveform" : "text.bubble.fill").font(.title3.weight(.semibold))
                            }
                            Text(actionTitle).font(.headline)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal,20).padding(.vertical,15)
                        .frame(maxWidth:.infinity,minHeight:60)
                        .background {
                            Capsule().fill(LinearGradient(colors:[Color(red:0.07,green:0.42,blue:0.92),blue,Color(red:0.18,green:0.23,blue:0.78)],
                                startPoint:.topLeading,endPoint:.bottomTrailing))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.24),lineWidth:1))
                                .shadow(color:blue.opacity(0.20),radius:14,y:7)
                        }
                        .contentShape(Capsule())
                    }.buttonStyle(.plain).frame(maxWidth:380)
                    .disabled(account.checkingAccess || needsInitialCheck)
                    if account.skydiveAccessDenied && !account.checkingAccess && !account.busy {
                        Button("Switch ChatGPT account") {
                            SkyPhoneAnalytics.gate(.blocked, reason:.accessDenied)
                            confirmAccountSwitch = true
                        }.frame(minHeight:44)
                    } else if account.needsAccessDecision && !account.checkingAccess {
                        if account.availability == .unavailable {
                            Button("Check again") { Task { await checkAccess(.retry) } }
                                .frame(minHeight:44)
                        } else if account.requiresAccessRecheck || account.accessFailure == .unauthorized {
                            Button("Switch ChatGPT account") { confirmAccountSwitch = true }
                                .frame(minHeight:44)
                        } else {
                            Button("Continue without checking") {
                                account.continueWithoutCheck()
                                if !canStart { setup = true }
                            }.frame(minHeight:44)
                        }
                    }
                }
                if !live.active && choosingLogin {
                    Button("Sign in with a code instead") { startLogin(usingCode:true) }
                        .font(.subheadline).frame(minHeight:44).padding(.top,8)
                    if canStart {
                        Button("Test phone control") { localTest = true }.frame(minHeight:44)
                    }
                } else if connectedBeforeSetup {
                    Button("Use a different account") { confirmAccountSwitch = true }.frame(minHeight:44)
                }
                if live.streaming {
                    Label(live.micEnabled ? "正与 OpenAI 共享屏幕和麦克风" : "正与 OpenAI 共享屏幕 · 麦克风已关",systemImage:"dot.radiowaves.left.and.right")
                        .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.top,18)
                } else if !live.active && account.signedIn && canStart && reconnect == nil && !account.skydiveAccessDenied && !account.needsAccessDecision {
                    if showAccessConfirmation && live.issue == nil && !showVPNWarning {
                        accessConfirmation.padding(.top,18).transition(.opacity)
                    } else {
                        Text(live.issue == nil && !showVPNWarning ? "可随时暂停或停止" : sharingNotice).font(.footnote).foregroundStyle(ink.opacity(0.67))
                            .padding(.top,18)
                    }
                }
                Color.clear.frame(height:compact ? 12 : 30).accessibilityHidden(true)
            }.padding(.horizontal,24)
            if account.signedIn || choosingLogin || textSize.isAccessibilitySize || compact {
                ScrollView { content.frame(minHeight:geo.size.height) }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                content.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .coordinateSpace(name:"home")
        .task(id:account.availability) {
            guard account.availability == .available else {
                showAccessConfirmation = false
                return
            }
            withAnimation(reduceMotion ? nil : .spring(duration:0.3,bounce:0.18)) {
                showAccessConfirmation = true
            }
            AccessibilityNotification.Announcement("Skydive access confirmed").post()
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.25)) {
                showAccessConfirmation = false
            }
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors:[Color(red:0.88,green:0.94,blue:1),Color(red:0.98,green:0.99,blue:1)],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        .accessibilityHidden(vpnChoice.presented)
        .allowsHitTesting(!vpnChoice.presented)
        .overlay {
            if vpnChoice.presented {
                NavigationStack {
                    VPNConflictScreen(offerDownload: false) { allow in
                        vpnChoice.resolve(allow && phase == .active)
                    }
                }
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background { vpnChoice.resolve(false) }
        }
        .onDisappear { vpnChoice.resolve(false) }
        .sensoryFeedback(.impact(weight:.light,intensity:0.75),trigger:live.connected) { was, now in !was && now }
        .sensoryFeedback(.impact(weight:.medium,intensity:0.85),trigger:live.connected) { was, now in was && !now }
        .onChange(of:useMic) { _,_ in shortcutConsent = false }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            reconnect?.cancel()
            SkyRuntime.shared.cancelStart()
            CommandLaunch.shared.end()
            live.stop()
        }
        .onOpenURL { url in
            if url == SkydiveAttributes.replyURL { openLiveReply() }
        }
        .onChange(of:live.active) { _, active in
            if !active { returnedFromSession = false }
        }
        .onChange(of:account.signedIn) { _, signedIn in
            if !signedIn {
                inbox.presented = false
                inbox.clear()
                live.clearSessionMessage()
            }
        }
        .sheet(isPresented:$inbox.presented) { ReplyHistory(live:live,inbox:inbox) }
        .sheet(isPresented:$showSignInDetails) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text("SkyType is an unofficial app. OpenAI may ask you to approve Codex access.")
                        Text("SkyType checks your Skydive access and saves your sign-in in Keychain until you sign out.")
                        Text("Signing in doesn’t share your screen or turn on your microphone.")
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(24)
                }
                .navigationTitle("About sign-in").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showSignInDetails = false } }
            }.presentationBackground(Color(uiColor:.systemBackground))
            .presentationDetents([.medium,.large])
        }
        .sheet(item:$expandedReply) { reply in
            NavigationStack {
                ScrollView {
                    Text(verbatim:reply.text).privacySensitive().multilineTextAlignment(.leading)
                        .frame(maxWidth:.infinity,alignment:.leading).padding()
                }.navigationTitle("SkyType").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { expandedReply = nil } }
                    .safeAreaInset(edge:.bottom) {
                        if live.active {
                            Button("Stop session") {
                                live.stop()
                                expandedReply = nil
                            }.padding()
                        }
                    }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$showNotifications) {
            NavigationStack {
                SessionNotifications()
                    .toolbar { Button("Done") { showNotifications = false } }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$settings) {
            SkydiveSettings(model:model,account:account,live:live)
                .onDisappear { if !account.signedIn { problem = "" } }
        }
        .sheet(isPresented:$localTest) { PhoneTapCheck(model:model) }
        .sheet(isPresented:$setup,onDismiss:{ finishingSetup = false }) {
            NavigationStack {
                if finishingSetup {
                    NotificationSetup { setup = false }
                } else {
                    PhoneSetup(model:model,continueToNotifications:account.signedIn ? { finishingSetup = true } : nil)
                }
            }
        }
        .onChange(of:account.browserURL) { _, url in
            page = url.map { ApprovalPage(url:$0) }
        }
        .onChange(of:account.busy) { _, busy in
            if !busy { page = nil }
        }
        .sheet(item:$page,onDismiss:{
            if account.browserURL != nil { login?.cancel() }
        }) { browser in
            ApprovalBrowser(url:browser.url).ignoresSafeArea()
        }
        .alert("Switch ChatGPT account?",isPresented:$confirmAccountSwitch) {
            Button("Sign out",role:.destructive) {
                do {
                    try account.logout()
                    shortcutConsent = false
                    problem = ""
                } catch {
                    problem = error.localizedDescription
                }
            }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Sign out, then connect an account with access to Skydive on ChatGPT.")
        }
        .sheet(isPresented:$explainNotifications) {
            NavigationStack {
                NotificationSetup {
                    explainNotifications = false
                    resumeAfterNotifications = true
                }
            }
        }
        .alert("允许使用「启动 SkyType」共享屏幕？",isPresented:$share) {
            Button("开始共享") { SkyPhoneAnalytics.gate(.consent); shortcutConsent = true; startSession() }
            Button("Cancel",role:.cancel) { SkyPhoneAnalytics.gate(.blocked, reason:.sharingCancelled) }
        } message: {
            Text(sharingNotice + " 此设置用于本次和之后的启动快捷指令。")
        }
        .onChange(of:CommandLaunch.shared.requestID, initial:true) { _, request in
            if request != nil { handleShortcut() }
        }
        .onChange(of:SkydiveLaunch.shared.pending,initial:true) { _,_ in handleShortcut() }
        .onChange(of:phase,initial:true) { _, phase in
            if phase == .active {
                live.returnedToApp()
                SkyPhoneAnalytics.recordAppOpened()
                account.restoreIfNeeded()
                if needsInitialCheck && !account.checkingAccess {
                    Task {
                        guard needsInitialCheck else { return }
                        await checkAccess(.restored)
                    }
                }
            }
        }
        // SwiftUI may publish .inactive after the process has already
        // backgrounded. Request at UIKit's earlier edge when possible.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if model.pairing { model.prepareForSettings() }
        }
        .onChange(of:phase, initial:true) { _, phase in
            if phase == .background {
                if let pending = CommandLaunch.shared.requestID { CommandLaunch.shared.abandon(pending) }
                resumeAfterNotifications = false
                returnedFromSession = live.streaming
                reconnect?.cancel()
                live.background(true)
            }
            if phase == .active {
                account.restoreIfNeeded()
                if model.chatGPTUnreachable { model.checkVPNReachability() }
            }
            if phase == .inactive && model.pairing {
                model.prepareForSettings()
            } else if phase != .inactive || model.intentRestoreID == nil {
                model.sceneChanged(isBackground:phase == .background, streamingAudio:live.streaming || model.intentRestoreID != nil)
            }
            if phase == .active { handleShortcut() }
        }
        // iOS can return the permission result before the scene becomes active.
        .onChange(of:resumeAfterNotifications && phase == .active) { _, ready in
            guard ready else { return }
            resumeAfterNotifications = false
            startSession(checkNotifications:false)
        }
    }
}

private struct SkydiveSettings: View {
    let model: ProbeModel
    let account: GlideAccount
    let live: GlideLive
    @Environment(\.dismiss) private var dismiss
    @AppStorage("skydive.shareConsent.v2") private var shortcutConsent = false
    @State private var confirmSignOut = false
    @State private var enteringReviewCode = false
    @State private var incorrectReviewCode = false
    @State private var reviewCode = ""
    private let configuredReviewCode = Bundle.main.object(forInfoDictionaryKey: "SkyPhoneReviewCode") as? String ?? ""

    @State private var logoutError = false
    @State private var destination: Destination?
    @AppStorage("glide.connectedOnce") private var returning = false
    private enum Destination: String, Identifiable {
        case phone, usage, reviewerDemo, tapCheck
        var id: String { rawValue }
    }

    private func settingLabel(_ title: String, icon: String, color: Color, disclosure: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 0)
            if disclosure {
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    var body: some View {
        NavigationStack {
            Form {
                if !live.active {
                    Section {
                        CommandMode()
                    } header: { Text("会话设置") } footer: {
                        Text("默认仅输入文字。关闭麦克风时不请求录音权限。系统实时活动可显示回复摘要，取消任务将停止共享。")
                    }
                }
                if live.streaming {
                    Section {
                        Label(live.micEnabled ? "正与 OpenAI 共享屏幕和麦克风" : "正与 OpenAI 共享屏幕 · 麦克风已关",systemImage:"dot.radiowaves.left.and.right")
                    }
                }
                Section {
                    Button { destination = .phone } label: {
                        settingLabel("Phone control", icon: "iphone", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active || account.skydiveAccessDenied || account.needsAccessDecision ||
                              account.needsInitialCheck(returning:returning))
                    NavigationLink {
                        Form {
                            Section("设置操作按钮") {
                                Text("1. 打开「设置」中的「操作按钮」。")
                                Text("2. 滑到「快捷指令」，点「选取快捷指令」。")
                                Text("3. 选择 SkyType 的「给 Skydive 发指令」。")
                            }
                            Section {
                                Text("开始会话后，在任意 App 中长按操作按钮，输入文字并提交。也可以长按 SkyType 的回复通知，点「回复」。")
                                Text("文字指令只发送到正在共享的会话。想更改麦克风选项，请先停止会话再切换。")
                            }
                        }.navigationTitle("操作按钮")
                    } label: {
                        settingLabel("操作按钮", icon: "button.vertical.left.press", color: .indigo)
                    }
                    Button { destination = .usage } label: {
                        settingLabel("Usage & history", icon: "chart.bar.fill", color: .teal, disclosure: true)
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("General")
                } footer: {
                    if live.active {
                        Text("Stop the session to use phone control, run device tests, or sign out.")
                    }
                }
                Section {
                    NavigationLink { SessionNotifications() } label: {
                        settingLabel("Notifications", icon: "bell.fill", color: .red)
                    }
                    NavigationLink { MicrophoneCheck() } label: {
                        settingLabel("Test microphone", icon: "mic.fill", color: .pink)
                    }
                    .disabled(live.active)
                    Button { destination = .tapCheck } label: {
                        settingLabel("Test phone control", icon: "iphone.gen3.radiowaves.left.and.right", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active)
                } header: {
                    Text("Device checks")
                } footer: {
                    Text("Test screen capture and one tap inside SkyType over the local VPN. No ChatGPT session is started.")
                }
                if account.signedIn {
                    if shortcutConsent {
                        Section {
                            Button("Ask next time I use the shortcut") { shortcutConsent = false }
                        } footer: {
                            Text("This only affects the Start SkyType shortcut. Tapping Start session still starts sharing immediately.")
                        }
                    }
                    Section {
                        Button("Sign out",role:.destructive) { confirmSignOut = true }
                            .disabled(live.active)
                    }
                }
                if !configuredReviewCode.isEmpty && !account.signedIn {
                    Section("Help") {
                        Button("Enter review code") {
                            reviewCode = ""
                            enteringReviewCode = true
                        }
                    }
                }
                if let endpoint = SendFeedback.endpoint {
                    Section {
                        NavigationLink {
                            SendFeedback(endpoint: endpoint, pairingSummary: model.pairingSummary)
                        } label: {
                            settingLabel("Send Feedback", icon: "bubble.left.fill", color: .indigo)
                        }
                    }
                }
                Section {
                    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—"
                    VStack(spacing: 5) {
                        Link(destination: URL(string: "https://skyphone.anandxyz.chatgpt.site/")!) {
                            HStack(spacing: 6) {
                                Image("SkydiveMark").resizable().frame(width: 18, height: 18)
                                Text("SkyType").fontWeight(.semibold)
                                Image(systemName: "arrow.up.right").font(.caption2.bold())
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("SkyType website")
                        Text("Version \(version) · Build \(build)")
                        Text("An unofficial client for personal use.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                LinearGradient(colors: [.blue.opacity(0.11), .clear], startPoint: .top, endPoint: .center)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .ignoresSafeArea()
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item:$destination) { item in
                switch item {
                case .phone: NavigationStack { PhoneSetup(model:model) }
                case .usage: RunDetails(diagnostics:live.diagnostics,account:account)
                case .reviewerDemo: ReviewerDemo(model:model)
                case .tapCheck: PhoneTapCheck(model: model)
                }
            }
            .alert("Enter review code",isPresented:$enteringReviewCode) {
                SecureField("Review code",text:$reviewCode)
                    .keyboardType(.asciiCapable)
                Button("Open demo") {
                    if reviewCode.trimmingCharacters(in:.whitespacesAndNewlines) == configuredReviewCode {
                        destination = .reviewerDemo
                    } else {
                        incorrectReviewCode = true
                    }
                    reviewCode = ""
                }
                Button("Cancel",role:.cancel) { reviewCode = "" }
            }
            .alert("Incorrect review code",isPresented:$incorrectReviewCode) {
                Button("OK",role:.cancel) {}
            }
            .confirmationDialog("Sign out of SkyType?",isPresented:$confirmSignOut,titleVisibility:.visible) {
                Button("Sign out",role:.destructive) {
                    do { try account.logout(); shortcutConsent = false; dismiss() }
                    catch { logoutError = true }
                }
            }
            .alert("Couldn’t sign out",isPresented:$logoutError) {
                Button("OK",role:.cancel) {}
            } message: { Text("Unlock your iPhone and try again.") }
        }
        .multilineTextAlignment(.leading)
    }
}

private struct RunDetails: View {
    let diagnostics: GlideDiagnostics
    let account: GlideAccount
    @State private var usage: AccountUsage?
    @State private var loading = true
    @State private var measuring = true
    @State private var history: [GlideReport] = []
    @State private var selected = 0
    @State private var confirmDelete = false

    private func label(_ index: Int) -> String {
        let stamp = history[index].startedAt?.formatted(date:.abbreviated,time:.standard) ?? "Earlier run"
        return index == 0 ? "Latest · " + stamp : stamp
    }
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                if account.signedIn {
                    Section("Account usage") {
                        if let usage {
                            ForEach(usage.windows.indices,id:\.self) { i in
                                let window = usage.windows[i]
                                VStack(alignment:.leading,spacing:5) {
                                    LabeledContent(window.label,value:window.remaining + " left")
                                    ProgressView(value:100-window.used_percent,total:100)
                                    Text("Resets " + Date(timeIntervalSince1970:Double(window.reset_at)).formatted(date:.abbreviated,time:.shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else if loading { ProgressView() }
                        else { Text("Account limits unavailable. Pull down to retry.") }
                    }
                }
                if history.indices.contains(selected) {
                    let run = history[selected]
                    Section("Session history") {
                        Picker("Run",selection:$selected) {
                            ForEach(history.indices,id:\.self) { i in Text(label(i)).tag(i) }
                        }.pickerStyle(.navigationLink)
                        if let build = run.build { LabeledContent("Build",value:build) }
                        LabeledContent("Actions delivered",value:String(run.accepted))
                        LabeledContent("Commands declined",value:String(run.declined))
                        let helps = run.actions.filter { $0.notice == .help }
                        if let last = helps.last {
                            let resumed = run.actions.contains { $0.atMs > last.atMs && $0.result == .accepted }
                            LabeledContent("Help shown",value:String(helps.count))
                            LabeledContent("Input after last Help",value:resumed ? "Yes" : "None")
                        }
                        if let last = run.performance?.lastInputMs {
                            LabeledContent("Time after last input",value:String(format:"%.1f s",Double(max(0,run.durationMs-last))/1000))
                        }
                        if let timeouts = run.performance?.navigationTimeouts {
                            LabeledContent("Screen update timeouts",value:String(timeouts))
                        }
                    }

                    Section {
                        LabeledContent("Time sharing",value:"\(run.sharingMs/1000) s")
                        if let changes = run.usageChange, !changes.isEmpty {
                            ForEach(changes.indices,id:\.self) { i in
                                let change = changes[i]
                                let label = change.seconds == 604800 ? "Weekly" : "\(change.seconds/3600) hour"
                                LabeledContent(label,value:change.points == 0 ? "No visible change" : String(format:"%.2f%% used",change.points))
                            }
                        } else if measuring && selected == 0 { Text("Checking account change…").foregroundStyle(.secondary) }
                        else { Text("No comparable usage readings yet.").foregroundStyle(.secondary) }
                    } header: { Text("Estimated usage") }
                    footer: { Text("Based on account changes during the run. Other sessions, rounding and delayed updates can affect this estimate.") }

                    if let perf = run.performance {
                        Section {
                            if let span = perf.inputSpanMs {
                                LabeledContent("First to last input",value:String(format:"%.2f s",Double(span)/1000))
                            }
                            if let frames = perf.navigationFrames, frames > 0 {
                                LabeledContent("Screen update after navigation",value:"\((perf.navigationDelayMs ?? 0)/frames) ms avg")
                            }
                            if let packets = perf.audioPackets {
                                LabeledContent("Audio packets sent",value:String(packets))
                                LabeledContent("Video packets sent",value:String(perf.videoPackets ?? 0))
                                if let signal = perf.signalDetected {
                                    LabeledContent("WebRTC signal",value:signal ? "Detected" : "Silent")
                                }
                                if let signal = perf.microphoneSignal {
                                    LabeledContent("Microphone signal",value:signal ? "Detected" : "Silent")
                                }
                                if let count = perf.audioRestarts {
                                    LabeledContent("Microphone retries",value:String(count))
                                }
                            }
                            if let taps = perf.tapFrames, taps > 0 {
                                LabeledContent("Screen update after tap",value:"\((perf.tapDelayMs ?? 0)/taps) ms avg")
                            }
                            if let moving = perf.movingFrames {
                                LabeledContent("Moving frames held back",value:String(moving))
                            }
                            if let hits = perf.settleLimitHits {
                                LabeledContent("Scroll waits reaching 2 seconds",value:String(hits))
                            }
                            LabeledContent("Stale commands blocked",value:String(run.actions.filter { $0.result == .oldView }.count))
                            LabeledContent("Command batches",value:String(perf.batches))
                            LabeledContent("Waiting for frames",value:"\(perf.frameWaitMs) ms")
                            LabeledContent("Wait commands",value:String(format:"%.2f s",Double(perf.sleepMs)/1000))
                            LabeledContent("Average frame processing",value:"\(perf.renderMs/max(1,perf.rendered)) ms")
                            LabeledContent("Duplicate frames skipped",value:String(perf.skipped))
                        } header: { Text("Performance") }
                        footer: { Text("Frame processing includes resizing and duplicate checks. Input timing excludes startup and the final voice reply.") }
                    }
                    Section("Session") {
                        LabeledContent("End reason",value:run.end?.rawValue ?? "Incomplete report")
                        if let code = run.serviceCode {
                            LabeledContent("Service error",value:code)
                            if let matched = run.errorReferencesLastReply {
                                LabeledContent("Error references last reply",value:matched ? "Yes" : "No")
                            }
                            if let ms = run.errorAfterReplyMs {
                                LabeledContent(ms < 0 ? "Error before reply" : "Error after reply",value:"\(abs(ms)) ms")
                            }
                            if let ms = run.errorQueueMs { LabeledContent("Error queued",value:"\(ms) ms") }
                        }
                        LabeledContent("Duration",value:"\(run.durationMs/1000) s")
                        if let ms = run.phoneSetupMs { LabeledContent("Phone setup",value:"\(ms) ms") }
                        if let ms = run.firstSoundMs { LabeledContent("Start to first sound",value:"\(ms) ms") }
                        if let ms = run.connectionMs { LabeledContent("Live connection",value:"\(ms) ms") }
                        LabeledContent("Audio interruptions",value:String(run.interruptions))
                        LabeledContent("Screen frames per second",value:String(format:"%.1f",run.fps))
                        LabeledContent("Average frame age",value:"\(run.meanFrameAgeMs) ms")
                        LabeledContent("Control stalls",value:String(run.stalls))
                    }
                    Section("Timeline · newest first") {
                        if run.omitted > 0 { Text("\(run.omitted) earlier events omitted") }
                        ForEach(run.actions.indices.reversed(),id:\.self) { i in
                            let action = run.actions[i]
                            RunEventRow(action:action)
                        }
                    }
                    Section {
                        Button("Delete history",role:.destructive) { confirmDelete = true }
                            .confirmationDialog("Delete all local session reports?",isPresented:$confirmDelete,titleVisibility:.visible) {
                                Button("Delete all reports",role:.destructive) {
                                    do { try diagnostics.delete(); dismiss() } catch { failed = true }
                                }
                            }
                        if failed { Text("Couldn’t delete the report.") }
                    } footer: {
                        Text("The last 20 runs stay on this iPhone. Reports contain timing and action categories, never screenshots, audio, typed text or replies.")
                    }
                } else {
                    Text("No report yet. Your next live session will save a report here.")
                }
            }
            .navigationTitle("Usage & history")
            .task {
                history = diagnostics.history()
                usage = await account.usage()
                loading = false
                await diagnostics.waitForUsage()
                history = diagnostics.history()
                measuring = false
            }
            .refreshable { usage = await account.usage() }
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct RunEventRow: View {
    let action: GlideReport.Action
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(action.notice?.rawValue.capitalized ?? action.kind.rawValue.capitalized)
                    .font(.subheadline.weight(.medium))
                if let scroll = action.scroll { Text(scroll.rawValue).font(.caption) }
                Spacer()
                Text(String(format:"%.2f s",Double(action.atMs)/1000)).monospacedDigit()
            }
            if action.notice == nil {
                Text("\(action.result.rawValue) · \(action.durationMs) ms")
                if let link = action.link { Text(link.label) }
                if let pickup = action.pickupMs, let service = action.serviceMs {
                    Text("Pickup \(pickup) ms · App service \(service) ms")
                }
                if let ms = action.screenMs { Text("Screen updated in \(ms) ms") }
                if action.timedOut == true { Text("Screen update timed out").foregroundStyle(.orange) }
                if let delay = action.queueMs, delay > 0 { Text("Queued for \(delay) ms") }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

private struct PhoneTapCheck: View {
    @State private var vpnChoice = VPNChoice(.tap)
    let model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var target = ProbeTargetControl()
    @State private var running = false
    @State private var passed = false
    @State private var status = ""
    @State private var interrupted = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Text("Keep your iPhone upright. SkyType will check the code below on your screen and tap the target once. Keep your hands off the target.")
                    Text(model.challenge)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.5)
                    ProbeTargetButton(control: target, activated: passed) {
                        if running { model.testTargetActivated() }
                    }.frame(height: 54)
                    Button("Test one tap") {
                        passed = false
                        interrupted = false
                        running = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(running || phase != .active)
                    Text(status).accessibilityIdentifier("settings.tapResult")
                    Text("Screen capture stays on this iPhone. This check uses the local VPN and doesn’t start a ChatGPT session.")
                        .foregroundStyle(.secondary).font(.footnote)
                }.padding(24).multilineTextAlignment(.center)
            }
            .navigationTitle("Test phone control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(running) }
            .inlineVPNChoice(vpnChoice)
        }
        .interactiveDismissDisabled(running)
        .onChange(of: phase) { _, next in
            if running && next != .active {
                interrupted = true
                model.cancelSelfTap()
            }
        }
        .onDisappear { if running { model.cancelSelfTap() } }
        .task(id: running) {
            if running { await check() }
        }
    }

    private func check() async {
        defer { running = false }
        guard !model.testing, !model.pairing, !model.closing, model.agentRun?.active != true else {
            status = "Finish the current session before testing."
            return
        }
        SkyPhoneAnalytics.tapCheck("started")
        defer { SkyPhoneAnalytics.tapCheck(passed ? "verified" : (interrupted ? "interrupted" : "failed")) }
        let previousStart = model.localConnection.manualStartGeneration
        status = "Connecting to this iPhone…"
        do {
            try await model.restorePhone(confirmSwitch:vpnChoice.confirm)
            try Task.checkCancellation()
            // The first frame can predate the new connection’s marker.
            let start = Date()
            for _ in 0..<40 {
                if interrupted || (model.latestFrame?.metadata.receivedAt ?? .distantPast) > start { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard !interrupted, phase == .active, !Task.isCancelled else { throw CancellationError() }
            status = "Checking screen and touch…"
            model.runSelfTap(target: target)
            for _ in 0..<120 where model.testing && !interrupted {
                try await Task.sleep(for: .milliseconds(50))
            }
            if interrupted { throw CancellationError() }
            if model.testing {
                status = "The check timed out. No tap was verified."
            } else if model.selfTapPassed {
                passed = true
                status = "Screen and touch verified inside SkyType. Other apps haven’t been tested."
            } else {
                status = model.lastSelfTapBlocker == nil ? "Couldn’t verify a tap. Try again." : model.message
            }
        } catch is CancellationError {
            status = "Check interrupted. Keep SkyType open and try again."
        } catch {
            status = "Couldn’t connect. Check Phone control and try again."
        }
        model.cancelSelfTap()
        if !model.closing { await model.stop() }
        // A successful tap hands a working route to Start session. Never
        // tear down a reused route or a profile restored on cold launch.
        if !passed && model.localConnection.manualStartGeneration != previousStart {
            model.clearVPNWarning()
            model.localConnection.disconnect()
        }
    }
}
