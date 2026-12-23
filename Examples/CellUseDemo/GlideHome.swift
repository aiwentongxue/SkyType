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
    #if !SKYTYPE_COMPAT
    @State private var vpnChoice = VPNChoice(.session)
    #endif
    @State private var model = SkyRuntime.shared.model
    @State private var account = SkyRuntime.shared.account
    @State private var live = SkyRuntime.shared.live
    @AppStorage("skytype.mic") private var useMic = false
    @AppStorage(ShortcutInput.key) private var shortcutMode: ShortcutInput = .text
    private var sharingNotice: String { notice(microphone: useMic, manual: true) }
    private func notice(microphone: Bool, manual: Bool = false) -> String {
        let start = manual ? "点「开始会话」后" : "快捷指令启动后"
        let input = microphone ? "屏幕、通知和麦克风声音" : "屏幕和可见通知，麦克风保持关闭"
        #if SKYTYPE_COMPAT
        return "兼容版通过本机 WebDriverAgent 操作手机。" + start + "，OpenAI 将收到" + input + "。"
        #else
        return start + "，OpenAI 将收到" + input + "。向其他 App 输入长文本或中文时可能替换剪贴板。"
        #endif
    }
    #if SKYTYPE_COMPAT
    @AppStorage("skytype.wdaReady") private var returning = false
    #else
    @AppStorage("glide.connectedOnce") private var returning = false
    #endif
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
    @AppStorage("skytype.startConsent.v3") private var shortcutConsent = false
    @State private var share = false
    @State private var explainNotifications = false
    @State private var resumeAfterNotifications: Bool?
    @State private var notificationStepFinished = false
    @State private var problem = ""
    @State private var showRouteGuide = false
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
        #if !SKYTYPE_COMPAT
        model.chatGPTUnreachable && !account.needsAccessDecision && !account.skydiveAccessDenied &&
        !account.checkingAccess && !needsInitialCheck &&
        !live.active && !account.busy && reconnect == nil && canStart && problem.isEmpty
        #else
        false
        #endif
    }

    private var accessConfirmation: some View {
        Label("已确认可使用 Skydive",systemImage:"checkmark.circle.fill")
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
            if live.paused { return "已暂停" }
            if live.quietInput { return "未检测到声音" }
            if let note = live.note {
                switch note.kind {
                case .reply: return "回复"
                case .done: return "完成"
                case .help: return "需要协助"
                case .progress: return "正在处理"
                }
            }
            return !live.micEnabled ? (live.textReady ? "等待文字指令" : "正在连接屏幕…") : (live.audioReady ? "正在聆听" : "正在连接…")
        }
        if live.active { return "正在连接…" }
        if account.busy { return account.code.isEmpty ? "正在连接…" : "请在 OpenAI 页面批准" }
        if showVPNWarning { return "请检查网络连接" }
        if !account.signedIn { return "连接 ChatGPT" }
        if account.checkingAccess || needsInitialCheck { return "正在检查 Skydive 使用权限…" }
        if connectedBeforeSetup { return "已连接 ChatGPT" }
        if account.skydiveAccessDenied { return "会话被拒绝" }
        if account.availability == .unavailable { return "暂时无法使用 Skydive" }
        if account.needsAccessDecision { return "无法验证使用权限" }
        return canStart ? "准备就绪" : "连接这台 iPhone"
    }
    private var subtitle: String {
        if CommandLaunch.shared.waiting && (reconnect != nil || live.active || SkyRuntime.shared.starting) {
            return "请保持解锁并停留在这里。连接后会自动发送指令。"
        }
        if reconnect != nil { return "请保持 iPhone 竖屏，等待连接。" }
        #if !SKYTYPE_COMPAT
        if showVPNWarning { return model.vpnRecoveryHint }
        #endif
        if let issue = live.issue { return issue.hint }
        if live.active { return live.quietInput || live.paused ? live.message : live.note?.text ?? live.message }
        if account.busy {
            if account.code.isEmpty { return "请在 OpenAI 页面完成登录。" }
            return copied ? "在 OpenAI 页面粘贴验证码并批准，点「完成」返回。" : "复制验证码并打开 OpenAI 页面。"
        }
        if !account.signedIn {
            return canStart ? "选择要在 SkyType 中使用的账号。" : "登录后即可检查 Skydive 使用权限。"
        }
        if connectedBeforeSetup { return "请先设置手机控制，再用语音或文字下达指令。" }
        if account.checkingAccess || needsInitialCheck { return "当前未共享屏幕或麦克风。" }
        if account.skydiveAccessDenied {
            switch account.denialCheck {
            case .unavailable: return "此账号暂时无法使用 Skydive。请切换账号或稍后再试。"
            case .unknown: return account.accessFailure?.hint ?? "无法验证 Skydive 使用权限。请检查网络并重试。"
            case .saveFailed: return "无法保存检查结果。请解锁 iPhone 后重试。"
            default: return "ChatGPT 拒绝了本次会话（HTTP 403）。请重新检查权限或切换账号。"
            }
        }
        if account.availability == .unavailable {
            return "此 ChatGPT 账号暂时无法使用 Skydive。请切换账号或稍后再试。"
        }
        if account.needsAccessDecision, let failure = account.accessFailure { return failure.hint }
        if account.requiresAccessRecheck {
            return "ChatGPT 拒绝了本次会话（HTTP 403）。请换用能连接 ChatGPT 的网络后重新检查。"
        }
        if account.needsAccessDecision {
            return "请检查网络后重试。若选择继续，SkyType 会在开始会话时验证权限。"
        }
        #if SKYTYPE_COMPAT
        return canStart ? sharingNotice : "请先在 Mac 的 Xcode 中启动本机 WebDriverAgent。"
        #else
        return canStart ? sharingNotice : "开启 Shadowrocket 后，设置屏幕共享和触控。"
        #endif
    }
    private var showsReply: Bool {
        live.active && live.note != nil && live.issue == nil && !live.quietInput && !live.paused
    }

    private var actionTitle: String {
        if SkyRuntime.shared.starting { return "取消连接" }
        if reconnect != nil { return "取消" }
        if account.busy { return "取消登录" }
        if !account.signedIn { return "使用 ChatGPT 登录" }
        if account.checkingAccess || needsInitialCheck { return "正在检查权限…" }
        if account.skydiveAccessDenied { return "重新检查权限" }
        if account.availability == .unavailable { return "切换 ChatGPT 账号" }
        if account.needsAccessDecision { return "重新检查" }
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
              !share, !explainNotifications, resumeAfterNotifications == nil, !inbox.presented, page == nil else { return }
        account.restoreIfNeeded()
        guard !account.skydiveAccessDenied, !account.needsAccessDecision, !needsInitialCheck else { return }
        settings = false
        beginSharing(fromShortcut:true)
    }

    // The user completed an authenticated text prompt or selected a voice launch.
    // Do not carry it into a later login, pairing, unlock, or unrelated start.
    private func handleFirstCommand(_ request: UUID) {
        let launch = CommandLaunch.shared
        guard UIApplication.shared.isProtectedDataAvailable, !live.active, reconnect == nil,
              !account.busy, !setup, !localTest, !share, !explainNotifications,
              resumeAfterNotifications == nil, !showSignInDetails, page == nil, !confirmAccountSwitch else {
            launch.abandon(request)
            problem = "当前无法开始会话，指令未发送。请完成当前操作后重试。"
            return
        }
        account.restoreIfNeeded()
        guard account.signedIn, !account.skydiveAccessDenied, !account.needsAccessDecision,
              !needsInitialCheck, canStart else {
            launch.abandon(request)
            problem = "请先在 SkyType 完成登录、权限检查和手机控制设置，再重新发送。"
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
        else { startSession(microphone: fromShortcut ? shortcutMode == .voice : useMic) }
    }

    private func startSession(checkNotifications: Bool = true, request: UUID? = nil, microphone: Bool? = nil) {
        let launch = CommandLaunch.shared
        guard reconnect == nil, !live.active, account.signedIn, !account.skydiveAccessDenied,
              !account.needsAccessDecision, !needsInitialCheck else {
            if let request { launch.abandon(request) }
            return
        }
        let attempt: UUID
        let wantsMic = launch.requestedMicrophone ?? microphone ?? useMic
        if request != nil && wantsMic && ShortcutInput.saved() != .voice {
            if let request { launch.abandon(request) }
            problem = "快捷指令偏好已变更，语音会话未启动。"
            return
        }
        do { attempt = try launch.begin(request: request, microphone: wantsMic) }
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
                    resumeAfterNotifications = wantsMic
                    explainNotifications = true
                    return
                }
            }
            SkyPhoneAnalytics.gate(.start)
            let tap = ProcessInfo.processInfo.systemUptime
            do {
                guard !Task.isCancelled else { return }
                let meter = Task { await account.usage() }
                do {
                    #if SKYTYPE_COMPAT
                    try await model.restorePhone()
                    #else
                    try await model.restorePhone(confirmSwitch: vpnChoice.confirm)
                    #endif
                } catch { meter.cancel(); throw error }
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
                live.start(model,account,meter:meter,tappedAt:tap,microphone:wantsMic)
                transferred = live.active
                if !transferred {
                    meter.cancel()
                    if !model.closing { await model.stop() }
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                SkyPhoneAnalytics.gate(.blocked, reason:.restoreFailed)
                #if !SKYTYPE_COMPAT
                if let issue = error as? DiscoveryIssue {
                    problem = issue.guidance
                    return
                }
                switch error as? GlideReconnectError {
                case .pairing, .choose: setup = true
                case .tunnel: problem = "无法复用 VPN。请连接小火箭并开启包含路由 10.7.0.1/32。"
                case .initialization: problem = model.message
                case .busy: problem = "手机控制正在使用中，请稍后重试。"
                default:
                    switch model.lastFailure {
                    case .needsPairing, .corruptPairingRecord, .peerAuthenticationFailed:
                        problem = "无法验证配对。请打开「设置 → 手机控制」重新配对。"
                    case .developerImageUnavailable, .developerImageIncompatible:
                        problem = "请打开「设置 → 手机控制 → 重新连接 → 准备 iPhone」安装开发者镜像。"
                    case .developerModeDisabled: problem = "请在「设置 → 隐私与安全性」中开启开发者模式。"
                    case .secureConnectionFailed: problem = "无法建立安全连接。请保持 iPhone 解锁并连接 Wi-Fi，点「开始会话」重试。"
                    case .deviceLocked: problem = "请解锁这台 iPhone 后重试。"
                    default: problem = "无法连接这台 iPhone。请检查 Wi-Fi 并点「开始会话」重试。"
                    }
                }
                #else
                problem = error.localizedDescription
                #endif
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
                    Label(live.needsUnmute ? "取消静音并继续" : live.paused ? "继续" : "暂停",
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
            .accessibilityLabel("停止会话")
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
                            }.accessibilityLabel("回复记录").padding(.top,14).disabled(reconnect != nil)
                        } else if choosingLogin {
                            Button { showSignInDetails = true } label: {
                                Image(systemName:"info.circle").font(.title3)
                                    .frame(width:44,height:44).contentShape(Rectangle())
                            }.accessibilityLabel("关于登录").padding(.top,14)
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        Button { settings = true } label: {
                            Image(systemName:"gearshape").font(.title3)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("设置")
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
                        "了解哪些账号可以使用 Skydive",
                        destination: URL(string:"https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows")!
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight:44)
                }
                if let update = live.unreadUpdate {
                    Button(action:openLiveReply) {
                        Label(update.kind == .help ? "查看协助请求" : "查看最新回复",
                              systemImage:"envelope.badge.fill")
                    }.buttonStyle(.bordered).padding(.top,10)
                }
                if live.active && returnedFromSession && (!alwaysNotify || !live.bannersAvailable) {
                    Button("没收到通知？") { showNotifications = true }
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
                        Label("复制验证码并打开 OpenAI",systemImage:"doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                } else if account.busy || account.checkingAccess {
                    ProgressView().padding(.top,16)
                }
                if !live.active && !account.busy && reconnect == nil {
                    if !problem.isEmpty {
                        Text(problem).foregroundStyle(.red).padding(.top,16)
                        if problem.contains("10.7.0.1") {
                            Button("查看小火箭设置指南") { showRouteGuide = true }.frame(minHeight:44)
                        }
                    }
                    else if showVPNWarning {
                        #if !SKYTYPE_COMPAT
                        VPNRecoveryActions(model:model) {
                            model.clearVPNWarning()
                            model.localConnection.disconnect()
                            Task { await model.stop() }
                        }
                        #else
                        Text("请检查当前网络能否连接 ChatGPT。")
                        #endif
                    }
                    else if !account.requiresAccessRecheck && !live.message.isEmpty && account.signedIn && !account.skydiveAccessDenied {
                        Text(live.message).font(.subheadline).foregroundStyle(.secondary).padding(.top,14)
                    }
                }
                Spacer(minLength:compact ? 16 : 40)
                if connectedBeforeSetup {
                    Label("当前未共享屏幕或麦克风。",systemImage:"lock.fill")
                        .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.bottom,20)
                }
                if live.active {
                    if live.streaming { CommandBar(live: live).id(live.textSession) }
                    sessionControls
                } else {
                    if account.signedIn && canStart && !account.busy && reconnect == nil && !SkyRuntime.shared.starting {
                        CommandMode(showShortcut: true).padding(.bottom,14)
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
                        Button("切换 ChatGPT 账号") {
                            SkyPhoneAnalytics.gate(.blocked, reason:.accessDenied)
                            confirmAccountSwitch = true
                        }.frame(minHeight:44)
                    } else if account.needsAccessDecision && !account.checkingAccess {
                        if account.availability == .unavailable {
                            Button("重新检查") { Task { await checkAccess(.retry) } }
                                .frame(minHeight:44)
                        } else if account.requiresAccessRecheck || account.accessFailure == .unauthorized {
                            Button("切换 ChatGPT 账号") { confirmAccountSwitch = true }
                                .frame(minHeight:44)
                        } else {
                            Button("跳过检查并继续") {
                                account.continueWithoutCheck()
                                if !canStart { setup = true }
                            }.frame(minHeight:44)
                        }
                    }
                }
                if !live.active && choosingLogin {
                    Button("改用验证码登录") { startLogin(usingCode:true) }
                        .font(.subheadline).frame(minHeight:44).padding(.top,8)
                    if canStart {
                        Button("测试手机控制") { localTest = true }.frame(minHeight:44)
                    }
                } else if connectedBeforeSetup {
                    Button("使用其他账号") { confirmAccountSwitch = true }.frame(minHeight:44)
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
            AccessibilityNotification.Announcement("已确认可使用 Skydive").post()
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.25)) {
                showAccessConfirmation = false
            }
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors:[Color(red:0.88,green:0.94,blue:1),Color(red:0.98,green:0.99,blue:1)],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        #if !SKYTYPE_COMPAT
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
        #endif
        .sensoryFeedback(.impact(weight:.light,intensity:0.75),trigger:live.connected) { was, now in !was && now }
        .sensoryFeedback(.impact(weight:.medium,intensity:0.85),trigger:live.connected) { was, now in was && !now }
        .onChange(of:shortcutMode) { _,_ in shortcutConsent = false }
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
                        Text("SkyType 是第三方应用。登录时 OpenAI 可能需要你授权 Codex 访问。")
                        Text("SkyType 会检查 Skydive 使用权限。登录信息保存在钥匙串中，直到你退出登录。")
                        Text("登录时不会共享屏幕或开启麦克风。")
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(24)
                }
                .navigationTitle("关于登录").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showSignInDetails = false } }
            }.presentationBackground(Color(uiColor:.systemBackground))
            .presentationDetents([.medium,.large])
        }
        .sheet(item:$expandedReply) { reply in
            NavigationStack {
                ScrollView {
                    Text(verbatim:reply.text).privacySensitive().multilineTextAlignment(.leading)
                        .frame(maxWidth:.infinity,alignment:.leading).padding()
                }.navigationTitle("SkyType").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { expandedReply = nil } }
                    .safeAreaInset(edge:.bottom) {
                        if live.active {
                            Button("停止会话") {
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
                    .toolbar { Button("完成") { showNotifications = false } }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$showRouteGuide) { ShadowrocketGuideSheet() }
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
        .alert("切换 ChatGPT 账号？",isPresented:$confirmAccountSwitch) {
            Button("退出登录",role:.destructive) {
                do {
                    try account.logout()
                    shortcutConsent = false
                    problem = ""
                } catch {
                    problem = error.localizedDescription
                }
            }
            Button("取消",role:.cancel) {}
        } message: {
            Text("退出后，请连接有 Skydive 使用权限的 ChatGPT 账号。")
        }
        .sheet(isPresented:$explainNotifications, onDismiss: {
            if !notificationStepFinished { resumeAfterNotifications = nil }
        }) {
            NavigationStack {
                NotificationSetup {
                    explainNotifications = false
                    notificationStepFinished = true
                }
            }
        }
        .alert("允许使用「启动 SkyType」共享屏幕？",isPresented:$share) {
            Button("开始共享") { SkyPhoneAnalytics.gate(.consent); shortcutConsent = true; startSession(microphone: shortcutMode == .voice) }
            Button("取消",role:.cancel) { SkyPhoneAnalytics.gate(.blocked, reason:.sharingCancelled) }
        } message: {
            Text(notice(microphone: shortcutMode == .voice) + " 此设置用于本次和之后的启动快捷指令。")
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
        #if !SKYTYPE_COMPAT
        // SwiftUI may publish .inactive after the process has already
        // backgrounded. Request at UIKit's earlier edge when possible.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if model.pairing { model.prepareForSettings() }
        }
        #endif
        .onChange(of:phase, initial:true) { _, phase in
            if phase == .background {
                if let pending = CommandLaunch.shared.requestID { CommandLaunch.shared.abandon(pending) }
                notificationStepFinished = false
                resumeAfterNotifications = nil
                returnedFromSession = live.streaming
                reconnect?.cancel()
                live.background(true)
            }
            if phase == .active {
                account.restoreIfNeeded()
                #if !SKYTYPE_COMPAT
                if model.chatGPTUnreachable { model.checkVPNReachability() }
                #endif
            }
            #if !SKYTYPE_COMPAT
            if phase == .inactive && model.pairing {
                model.prepareForSettings()
            } else if phase != .inactive || model.intentRestoreID == nil {
                model.sceneChanged(isBackground:phase == .background, streamingAudio:live.streaming || model.intentRestoreID != nil)
            }
            #else
            if phase != .inactive { model.sceneChanged(isBackground: phase == .background, streamingAudio: live.streaming) }
            #endif
            if phase == .active { handleShortcut() }
        }
        // iOS can return the permission result before the scene becomes active.
        .onChange(of:notificationStepFinished && phase == .active) { _, ready in
            guard ready else { return }
            notificationStepFinished = false
            guard let mode = resumeAfterNotifications else { return }
            resumeAfterNotifications = nil
            startSession(checkNotifications:false, microphone: mode)
        }
    }
}

private struct SkydiveSettings: View {
    let model: ProbeModel
    let account: GlideAccount
    let live: GlideLive
    @Environment(\.dismiss) private var dismiss
    @AppStorage("skytype.startConsent.v3") private var shortcutConsent = false
    @State private var confirmSignOut = false
    @State private var enteringReviewCode = false
    @State private var incorrectReviewCode = false
    @State private var reviewCode = ""
    private let configuredReviewCode = Bundle.main.object(forInfoDictionaryKey: "SkyPhoneReviewCode") as? String ?? ""

    @State private var logoutError = false
    @State private var destination: Destination?
    #if SKYTYPE_COMPAT
    @AppStorage("skytype.wdaReady") private var returning = false
    #else
    @AppStorage("glide.connectedOnce") private var returning = false
    #endif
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
                ShortcutPreferenceSection()
                if !live.active {
                    Section {
                        CommandMode()
                    } header: { Text("手动开始与时长") } footer: {
                        Text("「手动开麦」只在点首页「开始会话」时生效。共享时长上限适用于所有会话。")
                    }
                }
                if live.streaming {
                    Section {
                        Label(live.micEnabled ? "正与 OpenAI 共享屏幕和麦克风" : "正与 OpenAI 共享屏幕 · 麦克风已关",systemImage:"dot.radiowaves.left.and.right")
                    }
                }
                Section {
                    Button { destination = .phone } label: {
                        settingLabel("手机控制", icon: "iphone", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active || account.skydiveAccessDenied || account.needsAccessDecision ||
                              account.needsInitialCheck(returning:returning))
                    NavigationLink { ShortcutGuide() } label: {
                        settingLabel("操作按钮与快捷指令", icon: "button.vertical.left.press", color: .indigo)
                    }
                    NavigationLink { ShadowrocketGuide() } label: {
                        settingLabel("小火箭设置指南", icon: "network", color: .cyan)
                    }
                    Button { destination = .usage } label: {
                        settingLabel("用量与历史记录", icon: "chart.bar.fill", color: .teal, disclosure: true)
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("通用")
                } footer: {
                    if live.active {
                        Text("请先停止会话，再设置手机控制、测试设备或退出登录。")
                    }
                }
                Section {
                    NavigationLink { SessionNotifications() } label: {
                        settingLabel("通知", icon: "bell.fill", color: .red)
                    }
                    NavigationLink { MicrophoneCheck() } label: {
                        settingLabel("测试麦克风", icon: "mic.fill", color: .pink)
                    }
                    .disabled(live.active)
                    Button { destination = .tapCheck } label: {
                        settingLabel("测试手机控制", icon: "iphone.gen3.radiowaves.left.and.right", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active)
                } header: {
                    Text("设备检查")
                } footer: {
                    Text("通过本机连接在 SkyType 内检查屏幕画面并测试一次点击，不会启动 ChatGPT 会话。")
                }
                if account.signedIn {
                    if shortcutConsent {
                        Section {
                            Button("下次使用启动快捷指令时再次询问") { shortcutConsent = false }
                        } footer: {
                            Text("仅对「启动 SkyType」生效。在首页点「开始会话」仍会直接开始共享。")
                        }
                    }
                    Section {
                        Button("退出登录",role:.destructive) { confirmSignOut = true }
                            .disabled(live.active)
                    }
                }
                if !configuredReviewCode.isEmpty && !account.signedIn {
                    Section("帮助") {
                        Button("输入审核码") {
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
                            settingLabel("发送反馈", icon: "bubble.left.fill", color: .indigo)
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
                        .accessibilityLabel("SkyType 网站")
                        Text("版本 \(version)（\(build)）")
                        Text("供个人使用的第三方客户端。")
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
            .navigationTitle("设置")
            .toolbar { Button("完成") { dismiss() } }
            .sheet(item:$destination) { item in
                switch item {
                case .phone: NavigationStack { PhoneSetup(model:model) }
                case .usage: RunDetails(diagnostics:live.diagnostics,account:account)
                #if SKYTYPE_COMPAT
                case .reviewerDemo: EmptyView()
                #else
                case .reviewerDemo: ReviewerDemo(model:model)
                #endif
                case .tapCheck: PhoneTapCheck(model: model)
                }
            }
            .alert("输入审核码",isPresented:$enteringReviewCode) {
                SecureField("审核码",text:$reviewCode)
                    .keyboardType(.asciiCapable)
                Button("打开演示") {
                    if reviewCode.trimmingCharacters(in:.whitespacesAndNewlines) == configuredReviewCode {
                        destination = .reviewerDemo
                    } else {
                        incorrectReviewCode = true
                    }
                    reviewCode = ""
                }
                Button("取消",role:.cancel) { reviewCode = "" }
            }
            .alert("审核码有误",isPresented:$incorrectReviewCode) {
                Button("好",role:.cancel) {}
            }
            .confirmationDialog("退出 SkyType 登录？",isPresented:$confirmSignOut,titleVisibility:.visible) {
                Button("退出登录",role:.destructive) {
                    do { try account.logout(); shortcutConsent = false; dismiss() }
                    catch { logoutError = true }
                }
            }
            .alert("无法退出登录",isPresented:$logoutError) {
                Button("好",role:.cancel) {}
            } message: { Text("请解锁 iPhone 后重试。") }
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
        let stamp = history[index].startedAt?.formatted(date:.abbreviated,time:.standard) ?? "较早的会话"
        return index == 0 ? "最近一次 · " + stamp : stamp
    }
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                if account.signedIn {
                    Section("账号用量") {
                        if let usage {
                            ForEach(usage.windows.indices,id:\.self) { i in
                                let window = usage.windows[i]
                                VStack(alignment:.leading,spacing:5) {
                                    LabeledContent(window.label,value:window.remaining + " 可用")
                                    ProgressView(value:100-window.used_percent,total:100)
                                    Text("重置时间 " + Date(timeIntervalSince1970:Double(window.reset_at)).formatted(date:.abbreviated,time:.shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else if loading { ProgressView() }
                        else { Text("无法获取账号限额，请下拉重试。") }
                    }
                }
                if history.indices.contains(selected) {
                    let run = history[selected]
                    Section("会话历史") {
                        Picker("会话记录",selection:$selected) {
                            ForEach(history.indices,id:\.self) { i in Text(label(i)).tag(i) }
                        }.pickerStyle(.navigationLink)
                        if let build = run.build { LabeledContent("构建版本",value:build) }
                        LabeledContent("已执行操作",value:String(run.accepted))
                        LabeledContent("已拒绝指令",value:String(run.declined))
                        let helps = run.actions.filter { $0.notice == .help }
                        if let last = helps.last {
                            let resumed = run.actions.contains { $0.atMs > last.atMs && $0.result == .accepted }
                            LabeledContent("请求协助次数",value:String(helps.count))
                            LabeledContent("最后一次协助后有输入",value:resumed ? "是" : "无")
                        }
                        if let last = run.performance?.lastInputMs {
                            LabeledContent("距最后一次输入",value:String(format:"%.1f 秒",Double(max(0,run.durationMs-last))/1000))
                        }
                        if let timeouts = run.performance?.navigationTimeouts {
                            LabeledContent("屏幕更新超时次数",value:String(timeouts))
                        }
                    }

                    Section {
                        LabeledContent("共享时长",value:"\(run.sharingMs/1000) 秒")
                        if let changes = run.usageChange, !changes.isEmpty {
                            ForEach(changes.indices,id:\.self) { i in
                                let change = changes[i]
                                let label = change.seconds == 604800 ? "每周" : "\(change.seconds/3600) 小时"
                                LabeledContent(label,value:change.points == 0 ? "无明显变化" : String(format:"已用 %.2f%%",change.points))
                            }
                        } else if measuring && selected == 0 { Text("正在检查账号用量变化…").foregroundStyle(.secondary) }
                        else { Text("暂无可比较的用量数据。").foregroundStyle(.secondary) }
                    } header: { Text("估算用量") }
                    footer: { Text("根据会话期间账号用量的变化估算。其他会话、四舍五入和更新延迟都可能影响结果。") }

                    if let perf = run.performance {
                        Section {
                            if let span = perf.inputSpanMs {
                                LabeledContent("首次至末次输入",value:String(format:"%.2f 秒",Double(span)/1000))
                            }
                            if let frames = perf.navigationFrames, frames > 0 {
                                LabeledContent("导航后屏幕更新",value:"平均 \((perf.navigationDelayMs ?? 0)/frames) 毫秒")
                            }
                            if let packets = perf.audioPackets {
                                LabeledContent("已发送音频包",value:String(packets))
                                LabeledContent("已发送视频包",value:String(perf.videoPackets ?? 0))
                                if let signal = perf.signalDetected {
                                    LabeledContent("WebRTC 信号",value:signal ? "有信号" : "无声")
                                }
                                if let signal = perf.microphoneSignal {
                                    LabeledContent("麦克风信号",value:signal ? "有信号" : "无声")
                                }
                                if let count = perf.audioRestarts {
                                    LabeledContent("麦克风重试次数",value:String(count))
                                }
                            }
                            if let taps = perf.tapFrames, taps > 0 {
                                LabeledContent("点击后屏幕更新",value:"平均 \((perf.tapDelayMs ?? 0)/taps) 毫秒")
                            }
                            if let moving = perf.movingFrames {
                                LabeledContent("暂缓发送的动态帧",value:String(moving))
                            }
                            if let hits = perf.settleLimitHits {
                                LabeledContent("滚动等待达到 2 秒的次数",value:String(hits))
                            }
                            LabeledContent("已拦截过期指令",value:String(run.actions.filter { $0.result == .oldView }.count))
                            LabeledContent("指令批次",value:String(perf.batches))
                            LabeledContent("等待画面",value:"\(perf.frameWaitMs) 毫秒")
                            LabeledContent("等待指令耗时",value:String(format:"%.2f 秒",Double(perf.sleepMs)/1000))
                            LabeledContent("平均每帧处理时间",value:"\(perf.renderMs/max(1,perf.rendered)) 毫秒")
                            LabeledContent("已跳过重复帧",value:String(perf.skipped))
                        } header: { Text("性能") }
                        footer: { Text("画面处理包括缩放和去重。输入耗时不含启动和最后一次语音回复。") }
                    }
                    Section("会话详情") {
                        LabeledContent("结束原因",value:run.end?.chinese ?? "记录不完整")
                        if let code = run.serviceCode {
                            LabeledContent("服务错误",value:code)
                            if let matched = run.errorReferencesLastReply {
                                LabeledContent("错误与上次回复相关",value:matched ? "是" : "否")
                            }
                            if let ms = run.errorAfterReplyMs {
                                LabeledContent(ms < 0 ? "回复前发生错误" : "回复后发生错误",value:"\(abs(ms)) 毫秒")
                            }
                            if let ms = run.errorQueueMs { LabeledContent("错误排队时间",value:"\(ms) 毫秒") }
                        }
                        LabeledContent("持续时间",value:"\(run.durationMs/1000) 秒")
                        if let ms = run.phoneSetupMs { LabeledContent("手机准备耗时",value:"\(ms) 毫秒") }
                        if let ms = run.firstSoundMs { LabeledContent("启动至首次声音",value:"\(ms) 毫秒") }
                        if let ms = run.connectionMs { LabeledContent("实时连接耗时",value:"\(ms) 毫秒") }
                        LabeledContent("音频中断次数",value:String(run.interruptions))
                        LabeledContent("屏幕帧率",value:String(format:"%.1f",run.fps))
                        LabeledContent("平均画面延迟",value:"\(run.meanFrameAgeMs) 毫秒")
                        LabeledContent("控制停顿次数",value:String(run.stalls))
                    }
                    Section("时间线 · 最新在前") {
                        if run.omitted > 0 { Text("已省略较早的 \(run.omitted) 个事件") }
                        ForEach(run.actions.indices.reversed(),id:\.self) { i in
                            let action = run.actions[i]
                            RunEventRow(action:action)
                        }
                    }
                    Section {
                        Button("删除历史记录",role:.destructive) { confirmDelete = true }
                            .confirmationDialog("删除本机全部会话报告？",isPresented:$confirmDelete,titleVisibility:.visible) {
                                Button("删除全部报告",role:.destructive) {
                                    do { try diagnostics.delete(); dismiss() } catch { failed = true }
                                }
                            }
                        if failed { Text("无法删除报告。") }
                    } footer: {
                        Text("这台 iPhone 保留最近 20 次会话的报告。报告仅包含时间和操作类别，不包含截图、音频、输入文字或回复。")
                    }
                } else {
                    Text("暂无报告。下一次会话结束后，报告将保存在这里。")
                }
            }
            .navigationTitle("用量与历史记录")
            .task {
                history = diagnostics.history()
                usage = await account.usage()
                loading = false
                await diagnostics.waitForUsage()
                history = diagnostics.history()
                measuring = false
            }
            .refreshable { usage = await account.usage() }
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct RunEventRow: View {
    let action: GlideReport.Action
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(action.notice?.chinese ?? action.kind.chinese)
                    .font(.subheadline.weight(.medium))
                if let scroll = action.scroll { Text(scroll.chinese).font(.caption) }
                Spacer()
                Text(String(format:"%.2f 秒",Double(action.atMs)/1000)).monospacedDigit()
            }
            if action.notice == nil {
                Text("\(action.result.chinese) · \(action.durationMs) 毫秒")
                if let link = action.link { Text(link.label) }
                if let pickup = action.pickupMs, let service = action.serviceMs {
                    Text("取出请求 \(pickup) 毫秒 · 应用服务 \(service) 毫秒")
                }
                if let ms = action.screenMs { Text("屏幕在 \(ms) 毫秒后更新") }
                if action.timedOut == true { Text("屏幕更新超时").foregroundStyle(.orange) }
                if let delay = action.queueMs, delay > 0 { Text("排队 \(delay) 毫秒") }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

#if !SKYTYPE_COMPAT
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
                    Text("保持 iPhone 竖屏。SkyType 会识别下方验证码并自动点击一次目标，请勿自行点击。")
                    Text(model.challenge)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.5)
                    ProbeTargetButton(control: target, activated: passed) {
                        if running { model.testTargetActivated() }
                    }.frame(height: 54)
                    Button("测试一次点击") {
                        passed = false
                        interrupted = false
                        running = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(running || phase != .active)
                    Text(status).accessibilityIdentifier("settings.tapResult")
                    Text("屏幕画面仅在本机处理。本次测试不会启动 ChatGPT 会话。")
                        .foregroundStyle(.secondary).font(.footnote)
                }.padding(24).multilineTextAlignment(.center)
            }
            .navigationTitle("测试手机控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(running) }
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
            status = "请先停止当前会话，再进行测试。"
            return
        }
        SkyPhoneAnalytics.tapCheck("started")
        defer { SkyPhoneAnalytics.tapCheck(passed ? "verified" : (interrupted ? "interrupted" : "failed")) }
        let previousStart = model.localConnection.manualStartGeneration
        status = "正在连接这台 iPhone…"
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
            status = "正在检查屏幕和触控…"
            model.runSelfTap(target: target)
            for _ in 0..<120 where model.testing && !interrupted {
                try await Task.sleep(for: .milliseconds(50))
            }
            if interrupted { throw CancellationError() }
            if model.testing {
                status = "测试超时，未能验证点击。"
            } else if model.selfTapPassed {
                passed = true
                status = "SkyType 内的屏幕和触控测试通过，尚未测试其他 App。"
            } else {
                status = model.lastSelfTapBlocker == nil ? "未能验证点击，请重试。" : model.message
            }
        } catch is CancellationError {
            status = "测试中断，请保持 SkyType 在前台并重试。"
        } catch {
            status = "无法连接，请检查「手机控制」并重试。"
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
#endif
