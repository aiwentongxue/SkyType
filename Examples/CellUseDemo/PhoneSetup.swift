import DeviceHubMedia
import SwiftUI
import DeviceHubClient
import DeviceHubCore
import NetworkExtension
import Network
import UIKit
import UserNotifications

struct PhoneSetup: View {
    @Bindable var model: ProbeModel
    @State private var vpnChoice = VPNChoice(.setup)
    var continueToNotifications: (() -> Void)? = nil
    @State private var offerNotifications = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var journey = SetupJourney(emit: SkyPhoneAnalytics.setup)
    @Environment(\.scenePhase) private var phase
    @State private var stage: Stage = .welcome
    @State private var work: Task<Void,Never>?
    @State private var missingImage: DeviceSummary?
    @State private var preparingImage = false
    @State private var showingFeedback = false
    @State private var showRouteGuide = false
    @State private var connectionSource: SetupJourney.ConnectionSource?
    @State private var phoneCheck: PhoneCheck?
    @State private var preparationStep: PreparationStep?
    @State private var issue = ""
    @State private var openSettings = false
    @State private var retryPair = false
    private enum DiscoveryStatus {
        case checking, visibleLocally, unavailable, notVisible, denied, stopped

        var message: String {
            switch self {
            case .checking: "正在检查本地网络…"
            case .visibleLocally: "已在本地网络发现 SkyType。请在系统设置中检查开发者模式。"
            case .unavailable: "无法启动设备发现。请检查 Wi-Fi 和本地网络权限后重试。"
            case .notVisible: "未找到配对服务。请检查 Wi-Fi 和本地网络权限后重试。"
            case .denied: "本地网络权限已关闭。请在系统设置中为 SkyType 开启「本地网络」，然后返回重试。"
            case .stopped: "设备发现已停止。若仍未找到开发者模式，请重试。"
            }
        }
    }
    @State private var discoveryStatus: DiscoveryStatus = .checking
    @State private var retriedDiscovery = false
    @State private var helpExpanded = false
    @State private var returningFromNetworkSettings = false
    @State private var needsPairingRetry = false
    @State private var wifi = SetupJourney.WiFiRecovery()
    @State private var handoff = SetupJourney.Handoff()
    @State private var nearbyHosts: NWBrowser?
    @State private var showModeHelp = false
    // Only the user can confirm the switch. A Bonjour result is not that confirmation.
    @State private var completedModeStep = false
    @State private var modeDisabled = false
    @State private var tools = false

    enum Stage {
        case welcome, starting, reveal, preparingPairing, pair, pairing, expired, choose, finding, ready, failed
        var progress: Int {
            switch self {
            case .welcome, .starting: 1
            case .reveal, .preparingPairing: 2
            default: 3
            }
        }
    }

    private var waitingForPeer: Bool {
        guard stage == .pairing, model.pairing, model.advertising,
              let attempt = model.pairingAttempt else { return false }
        return attempt.phase == .awaitingApproval && attempt.failure == nil && !attempt.expired()
    }

    private func recordHandoff(_ phase: ScenePhase) {
        if phase == .background {
            if let event = handoff.leave(waitingForPeer: waitingForPeer, starting: stage == .pairing && (!model.pairing || !model.advertising)) {
                journey.record(.handoff(event))
            }
            journey.record(.background)
        } else if phase == .active {
            journey.record(.resumed)
            let attempt = model.pairingAttempt
            let reachedPeer = attempt?.phase == .peerConnected || attempt?.phase == .saving ||
                attempt?.phase == .saved || attempt?.phase == .ready
            let expired = attempt?.failure == .backgroundDenied || attempt?.failure == .backgroundExpired || attempt?.failure == .timedOut ||
                attempt?.expired() == true
            if let event = handoff.resume(waitingForPeer: waitingForPeer, reachedPeer: reachedPeer, expired: expired) {
                journey.record(.handoff(event))
            }
        }
    }

    private var needsModeCheck: Bool {
        modeDisabled || (!returning && !completedModeStep && model.devices.isEmpty && !model.hasSession)
    }

    private var busy: Bool { [.starting,.reveal,.preparingPairing,.pairing,.finding].contains(stage) }
    private var pairingStep: Bool { stage == .pair || stage == .pairing }
    private var showingMode: Bool { stage == .reveal || (stage == .welcome && modeDisabled) }
    private var compactHeader: Bool { pairingStep || showingMode }
    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var appName: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? "SkyType" }
    private var title: String {
        switch stage {
        case .welcome:
            if modeDisabled { "开启开发者模式" }
            else { returning ? "重新连接 iPhone" : "允许 SkyType 控制手机" }
        case .reveal: discoveryStatus == .denied ? "允许访问本地网络" : "开启开发者模式"
        case .preparingPairing: "正在准备配对"
        case .starting: "正在设置 SkyType"
        case .pair: "配对这台 \(deviceName)"
        case .pairing:
            model.pairingAttempt?.phase == .saving ? "正在保存配对" :
                (model.advertising ? "请在系统设置中批准" : "正在启动配对")
        case .expired: model.pairingAttempt?.failure == .deviceLocked ? "设备已锁定" : "配对超时"
        case .choose: "选择当前 iPhone"
        case .finding: preparingImage ? "正在准备 iPhone" : "正在检查 iPhone"
        case .ready: "设置完成"
        case .failed: missingImage == nil ? "请再试一次" : (preparationStep == nil ? "准备手机控制" : "准备已停止")
        }
    }
    private var modeDetail: String { "\(appName) 需要此权限才能控制你的 \(deviceName)。" }
    private var detail: String? {
        switch stage {
        case .welcome:
            if modeDisabled { return modeDetail }
            return returning ? "SkyType 将使用已保存的配对。请保持 iPhone 解锁并连接 Wi-Fi。" : "SkyType 需要通过本机连接获取画面和执行点击。你可以自行决定何时向 OpenAI 共享屏幕。"
        case .reveal:
            return discoveryStatus == .denied ? "SkyType 需要此权限来发现这台 iPhone。" : modeDetail
        case .preparingPairing: return nil
        case .starting: return "请按 iOS 提示授权，系统可能会要求输入锁屏密码。"
        case .pair: return nil
        case .pairing:
            if model.pairingAttempt?.phase == .saving { return "正在完成连接，请保持这台 iPhone 解锁。" }
            return !model.advertising ? "请等到系统设置中显示 SkyType。" : nil
        case .expired: return "保持这台 \(deviceName) 解锁。点「重试配对」，再前往「设置 → 隐私与安全性 → 开发者模式」。"
        case .choose: return "只选择你手中的这台 iPhone。"
        case .finding:
            if let phoneCheck { return phoneCheck.rawValue + "…请将 SkyType 保持在前台，并保持 iPhone 解锁。" }
            return preparingImage ? (preparationStep?.activity ?? "正在连接 iPhone") + "…请停留在此页面并保持 iPhone 解锁。" : "请保持 Wi-Fi 连接，SkyType 正在检查屏幕和触控。"
        case .ready: return "已连接这台 iPhone。只有在开始会话后才会向 OpenAI 共享屏幕。"
        case .failed: return issue
        }
    }
    private var symbol: String {
        switch stage {
        case .reveal where discoveryStatus == .denied: "network"
        case .welcome, .starting, .reveal: "lock.shield.fill"
        case .pair, .pairing: "gearshape.fill"
        case .ready: "checkmark"
        case .expired: "clock.arrow.circlepath"
        case .failed: "arrow.clockwise"
        default: "iphone"
        }
    }

    private var setupReport: String {
        let device = UIDevice.current
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"
        let vpn = model.localConnection.status == .connected ? "已连接" : "未连接"
        let network = (stage == .reveal && discoveryStatus == .denied) || model.lastFailure == .localNetworkDenied ? "denied" : "unknown"
        return [
            "SkyType \(build), \(device.model), \(device.systemName) \(device.systemVersion)",
            "当前 VPN 状态为 \(vpn)，本地网络权限为 \(network)",
            journey.supportID.map { "诊断编号 " + $0 },
            connectionSource.map { "连接来源 " + $0.rawValue },
            phoneCheck.map { "上次检查 " + $0.rawValue }, model.pairingSummary, journey.summary
        ].compactMap { $0 }.joined(separator:"\n")
    }

    @ViewBuilder private var reportButton: some View {
        if SendFeedback.endpoint != nil {
            Button("反馈设置问题") { showingFeedback = true }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                if stage != .ready && stage != .failed && !returning {
                    HStack(spacing:6) {
                        ForEach(1...3,id:\.self) { i in
                            Capsule().fill(i <= stage.progress ? Color.blue : Color.blue.opacity(0.14)).frame(height:5)
                        }
                    }.frame(width:116).accessibilityLabel("第 \(stage.progress) 步，共 3 步")
                }
                if stage != .pairing || !model.advertising {
                    Image(systemName:symbol).font(.system(size:compactHeader ? 25 : 36,weight:.medium))
                        .foregroundStyle(.white).frame(width:compactHeader ? 58 : 86,height:compactHeader ? 58 : 86)
                        .background(LinearGradient(colors:[.cyan,.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                        .shadow(color:.blue.opacity(0.2),radius:14,y:7).accessibilityHidden(true)
                }
                VStack(spacing:10) {
                    Text(title).font(.title.bold()).tracking(-0.6).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }.multilineTextAlignment(.center)
                if busy && stage != .reveal && !(stage == .pairing && model.advertising) { ProgressView().accessibilityLabel(title) }
                if stage == .failed, let reference = journey.supportID {
                    Text("诊断编号 " + reference).font(.footnote).foregroundStyle(.secondary)
                }
                if model.chatGPTUnreachable && !busy && stage != .welcome {
                    VStack(spacing: 6) {
                        Text(model.vpnRecoveryHint).font(.subheadline).fixedSize(horizontal:false,vertical:true)
                        VPNRecoveryActions(model:model, disconnect:disconnect)
                    }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius:16))
                }
                if stage == .welcome || (stage == .failed && journey.supportID == "VPN-01") {
                    Button("查看小火箭设置指南") { showRouteGuide = true }
                        .frame(minHeight: 44)
                }
                instructions
                if showingMode { buttons }
            }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity)
        }
        // Start pairing instructions at the top even if the instructions were scrolled.
        .id(stage == .pairing)
        .background(LinearGradient(
            colors:[colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red:0.9,green:0.95,blue:1),
                    Color(uiColor:.systemBackground)],
            startPoint:.top,endPoint:.bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge:.bottom) {
            if !busy && !showingMode && stage != .choose && stage != .pair {
                VStack(spacing:12) { buttons }.frame(maxWidth:.infinity)
                    .padding(.horizontal,24).padding(.vertical,12)
            }
        }
        .sheet(isPresented:$showRouteGuide) { ShadowrocketGuideSheet() }
        .navigationTitle("手机准备耗时").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button((busy && stage != .reveal) || stage == .choose ? "取消" : "关闭") {
                    if stage == .pairing, model.pairing, !model.pairedNow {
                        model.pairingFailed(.cancelled, cancellationSource: .setupClosed)
                    }
                    journey.record(.exited)
                    if stage == .reveal { endDiscovery() }
                    else if busy || stage == .choose { disconnect() }
                    dismiss()
                }
            }
            if !busy && (model.hasSession || !model.devices.isEmpty || model.localConnection.status == .connected) {
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        if model.hasSession || model.agentRun != nil {
                            Button("其他控制",systemImage:"slider.horizontal.3") { tools = true }
                        }
                        if model.hasSession || model.localConnection.status == .connected {
                            Button("断开连接",systemImage:"power",role:.destructive) { disconnect() }
                        }
                        if !model.devices.isEmpty {
                            Button("重新配对",systemImage:"arrow.clockwise") { journey.record(.recovery(.pairAgain)); begin(forcePair:true) }
                        }
                    } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("更多选项")
                }
            }
        }
        .inlineVPNChoice(vpnChoice, offerDownload: !returning && !simulatedVPN)
        .interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: LocalPairing.connected)) { _ in
            guard waitingForPeer else { return }
            LocalPairing.allow(false)
            model.pairingAdvanced(.peerConnected)
            journey.record(.step(.peer))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            LocalPairing.allow(false)
            if waitingForPeer { model.interruptWaitingForUnlock() }
        }
        .onChange(of: phase) { _, phase in
            recordHandoff(phase)
            if phase == .active && returningFromNetworkSettings && stage == .reveal && discoveryStatus == .denied {
                returningFromNetworkSettings = false
                retryDiscovery(.discoveryRetry)
            }
        }
        // Browse during the instructions, without adding a delay to pairing.
        .onChange(of: phase == .active && (pairingStep || stage == .expired), initial: true) { _, needed in
            nearbyHosts?.cancel()
            nearbyHosts = needed ? PairingHostLabel.browse() : nil
        }
        .onDisappear {
            nearbyHosts?.cancel()
            nearbyHosts = nil
            if !showModeHelp && !tools && !showingFeedback { journey.record(.exited) }
            if stage == .reveal { endDiscovery() }
        }
        .task {
            guard continueToNotifications != nil, !returning, SessionNotifications.preferred else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            offerNotifications = settings.authorizationStatus == .notDetermined
        }
        .onAppear {
            journey.start(returning:returning)
            guard stage == .welcome else { return }
            guard !modeDisabled else { return }
            if model.phoneReady { journey.record(.step(.ready)); stage = .ready }
            else if model.localConnection.status == .connected && model.initialized && !model.hasSession {
                if model.devices.isEmpty { showUnpairedSetup() }
                else if model.devices.count > 1 || (UserDefaults.standard.string(forKey:"glide.lastPhone").map { saved in
                    !model.devices.contains { $0.id.rawValue == saved }
                } ?? false) { journey.record(.step(.choose)); stage = .choose }
            }
            else if model.agentRun != nil { tools = true }
        }
        .onChange(of:model.phoneReady) { _, ready in
            if stage == .ready && !ready && !tools { stage = .welcome }
        }
        .task { await observeWiFi() }
        .onChange(of: wifi.path) { _, _ in resumeDiscoveryIfNeeded() }
        .onChange(of: discoveryFailed) { _, _ in resumeDiscoveryIfNeeded() }
        .onChange(of: canResumeDiscovery) { _, _ in resumeDiscoveryIfNeeded() }
        .sheet(isPresented:$showingFeedback) {
            if let endpoint = SendFeedback.endpoint {
                NavigationStack {
                    SendFeedback(endpoint:endpoint, pairingSummary:setupReport, diagnostics:true)
                        .toolbar {
                            ToolbarItem(placement:.cancellationAction) {
                                Button("关闭") { showingFeedback = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented:$showModeHelp) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        Text("先检查这台 \(deviceName)").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("wifi","检查 Wi-Fi","打开「设置 → Wi-Fi」，开启 Wi-Fi 并连接网络。")
                        item("network","允许访问本地网络","在「设置 → 隐私与安全性 → 本地网络」中允许 \(appName)。")
                        primary("在这台 \(deviceName) 上重试") {
                            showModeHelp = false
                            retryDiscovery(.retryAfterHelp)
                        }
                        Divider()
                        Text("使用 Mac 辅助设置（可选）").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("1.circle.fill","连接 \(deviceName)","用数据线连接已安装 Xcode 的可信 Mac。出现提示时点「信任」。")
                        item("2.circle.fill","在 Xcode 中启动配对","在 Xcode 菜单中选择 Open Developer Tool → Device Hub。选中你的 \(deviceName)，若出现 Pair，请点按它。")
                        item("3.circle.fill","再次检查系统设置","在 \(deviceName) 上重新打开「设置 → 隐私与安全性」，查找「开发者模式」。")
                        Link("Apple 开发者模式指南",destination:URL(string:"https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device")!)
                            .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                    }.padding(24)
                }
                .navigationTitle("找不到开发者模式？").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showModeHelp = false } }
            }.presentationDetents([.large])
        }
        .sheet(isPresented:$tools,onDismiss:{ stage = model.phoneReady ? .ready : .welcome }) {
            NavigationStack {
                ScrollView { GlidePanel(model:model).padding() }
                    .navigationTitle("其他控制").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { tools = false } }
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        switch stage {
        case .welcome where modeDisabled:
            developerModeInstructions
        case .welcome, .starting:
            VStack(spacing:18) {
                item("shield","Shadowrocket","请开启包含路由 10.7.0.1/32 并连接小火箭。此版本只复用当前 VPN。")
                item("network","本地网络","点「允许」，以便 SkyType 发现这台 iPhone。")
            }.card()
        case .reveal where discoveryStatus == .denied:
            VStack(alignment:.leading,spacing:16) {
                item("1.circle.fill","开启本地网络","点下方按钮打开 SkyType 的系统设置。")
                Divider()
                item("2.circle.fill","返回 SkyType","返回后将自动重新检查。")
            }.card()
        case .reveal:
            developerModeInstructions
        case .expired:
            EmptyView()
        case .pair:
            Text("请在这台 \(deviceName) 的「开发者模式」中批准 SkyType 配对。")
                .multilineTextAlignment(.center)
            primary("开始配对") { retryWaitingPairing() }
        case .pairing:
            if model.advertising && (waitingForPeer || model.pairingAttempt?.phase == .peerConnected) {
                VStack(alignment:.leading,spacing:14) {
                    item("1.circle.fill","打开系统设置","隐私与安全性 → 开发者模式")
                    Divider()
                    item("2.circle.fill","点「与 \(model.pairingHostName) 配对」","批准配对请求。如果系统要求输入密码，请使用这台 \(deviceName) 的锁屏密码。")
                    Divider()
                    item("3.circle.fill","返回 \(appName)","系统会自动检查连接。")
                }.card()
                if model.pairingAttempt?.phase == .peerConnected {
                    Text("正在完成配对…").font(.subheadline)
                } else if waitingForPeer {
                    if handoff.offerHelp {
                        Text("仍在等待批准。如果找不到配对选项，请在此重新开始配对。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("重新开始配对", action: restartWaitingPairing)
                            .buttonStyle(.bordered).controlSize(.large)
                    }
                    Menu {
                        Button("找不到开发者模式？") { retryDiscovery(.pairingModeMissing) }
                        if !handoff.offerHelp {
                            Button("重新开始配对", action: restartWaitingPairing)
                        }
                    } label: {
                        Label("配对帮助",systemImage:"questionmark.circle")
                            .font(.subheadline.weight(.medium)).frame(minHeight:44)
                    }.tint(.secondary)
                }
            }
        case .choose:
            ForEach(model.devices) { device in
                Button(device.name) { work = Task { await find(device) } }.buttonStyle(.bordered)
            }
        case .ready:
            VStack(spacing:16) {
                if model.localConnection.usingExistingRoute {
                    item("shield.lefthalf.filled","复用现有 VPN","已保留当前 VPN 连接。")
                }
                item("checkmark.circle.fill","屏幕已连接","已能在本机获取 iPhone 画面。")
                item("hand.tap.fill","触控已就绪","会话期间可返回 SkyType 停止共享。")
            }.card()
        default: EmptyView()
        }
    }

    private var developerModeInstructions: some View {
        VStack(alignment:.leading,spacing:12) {
            if retriedDiscovery {
                item("1.circle.fill","再次检查系统设置","退回「设置」首页，重新进入「隐私与安全性 → 开发者模式」，开启后按提示操作。")
            } else {
                item("1.circle.fill","检查开发者模式","若已开启，请点「继续」。若未开启，请前往「设置 → 隐私与安全性 → 开发者模式」打开它。")
            }
            if !modeDisabled {
                Button {
                    withAnimation { helpExpanded.toggle() }
                    if helpExpanded { retryDiscovery(.discoveryHelpExpanded) }
                } label: {
                    HStack {
                        Text("没有显示开发者模式？")
                        Spacer(minLength:4)
                        Image(systemName:"chevron.right")
                            .rotationEffect(.degrees(helpExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight:44)
                    .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .padding(.leading,38)
                .accessibilityValue(helpExpanded ? "已展开" : "已收起")
                .accessibilityHint(helpExpanded ? "收起帮助。" : "展开帮助并尝试在系统设置中显示开发者模式。")
                if helpExpanded {
                    VStack(spacing:8) {
                        HStack {
                            if discoveryStatus == .checking { ProgressView().controlSize(.small) }
                            Text(discoveryFailed && wifi.path == .unavailable
                                 ? "请在「设置 → Wi-Fi」中连接网络，然后返回 SkyType。"
                                 : discoveryStatus.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        Button("仍然找不到？") {
                            journey.record(.recovery(.macHelp))
                            showModeHelp = true
                        }
                        .frame(minHeight:44)
                        .accessibilityHint("查看 Wi-Fi、本地网络与 Mac 辅助设置步骤。")
                        Button(action:{ retryDiscovery(.discoveryRetry) }) {
                            Label("再次尝试显示开发者模式",systemImage:"arrow.clockwise")
                                .multilineTextAlignment(.center)
                                .frame(maxWidth:.infinity,minHeight:36)
                        }
                        .buttonStyle(.bordered)
                        .disabled(discoveryStatus == .checking)
                        reportButton
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            Divider()
            item("2.circle.fill","返回 \(appName)", needsPairingRetry
                 ? "开启开发者模式后，返回此处点「重试配对」。"
                 : "开启后，返回此处点「继续」开始配对。")
            if modeDisabled { reportButton }
        }.card()
    }

    private var appSettingsButton: some View {
        Button("打开 SkyType 系统设置") {
            journey.record(.recovery(.openSettings))
            UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!)
        }
    }

    private func retryDiscovery(_ source: SetupJourney.Recovery) {
        if stage == .pairing {
            guard waitingForPeer, !model.pairedNow else { return }
            // A fresh pairing host owns a different challenge. Do not count
            // deliberate Developer Mode recovery as abandoning setup.
            model.pairingFailed(.developerModeRetry)
            needsPairingRetry = true
        }
        journey.record(.recovery(source))
        retriedDiscovery = true
        helpExpanded = true
        reveal()
    }

    private func item(_ icon:String,_ name:String,_ body:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:icon).font(.title3).foregroundStyle(.blue).frame(width:26)
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.headline)
                Text(body).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .welcome where modeDisabled:
            primary("继续") { journey.record(.step(.continued)); continueAfterModeCheck() }
        case .reveal where discoveryStatus == .denied:
            primary("打开 SkyType 系统设置") {
                returningFromNetworkSettings = true
                journey.record(.recovery(.openSettings))
                UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) { opened in
                    if !opened { returningFromNetworkSettings = false }
                }
            }
            Menu {
                Button("重试") { retryDiscovery(.discoveryRetry) }
                Button("开发者模式帮助") { journey.record(.recovery(.macHelp)); showModeHelp = true }
                reportButton
            } label: {
                Label("需要帮助？",systemImage:"questionmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(minHeight:44)
            }.tint(.secondary)
        case .reveal:
            primary(needsPairingRetry ? "重试配对" : "继续") {
                journey.record(.step(.continued))
                if needsPairingRetry { journey.record(.recovery(.pairingRetryRequested)) }
                endDiscovery(continueSetup:true)
            }
        case .welcome:
            primary(returning ? "重新连接" : "继续") { begin() }
        case .expired:
            primary("重试配对") {
                guard stage == .expired, !model.pairedNow else { return }
                journey.record(.recovery(.pairingRetryRequested))
                retryWaitingPairing()
            }
        case .ready:
            if offerNotifications, let continueToNotifications {
                primary("继续", action:continueToNotifications)
            } else {
                primary("完成") { dismiss() }
            }
        case .failed:
            if let phone = missingImage {
                primary(preparationStep == nil ? "准备 iPhone" : "重新准备") {
                    journey.record(.recovery(.preparePhone))
                    work = Task { await find(phone, prepareImage:true) }
                }
                Button("先不下载，重新检查") { journey.record(.recovery(.checkWithoutDownload)); begin() }
            } else {
                if openSettings { appSettingsButton }
                if phoneCheck == .discovery && connectionSource == .saved && !retryPair {
                    Button("重新配对") {
                        journey.record(.recovery(.pairAgain))
                        begin(forcePair:true)
                    }.frame(minHeight:44)
                }
                primary(retryPair ? (connectionSource == .saved ? "重新配对" : "重试配对") : "重试") {
                    journey.record(.recovery(retryPair ? .pairAgain : .retry))
                    begin(forcePair:retryPair)
                }
            }
            reportButton
        default: EmptyView()
        }
    }

    private func primary(_ text:String, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(text).font(.headline).frame(maxWidth:.infinity,minHeight:56)
                .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
        }.disabled(model.closing)
    }

    private func showUnpairedSetup() {
        if needsModeCheck {
            helpExpanded = false
            retriedDiscovery = false
            reveal()
        } else {
            journey.record(.step(.pair))
            stage = .pair
        }
    }

    // Publication alone doesn't
    // confirm local visibility, and neither signal tells us the iOS switch state.
    private func reveal() {
        let previous = work
        previous?.cancel()
        discoveryStatus = .checking
        journey.record(.step(.mode))
        stage = .reveal
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            // Saved devices can load asynchronously during first preparation.
            if !retriedDiscovery && !needsModeCheck {
                stage = .welcome
                return
            }
            guard model.canStart, let name = try? await model.pairingServiceName(),
                  !Task.isCancelled, model.canStart else {
                if !Task.isCancelled {
                    journey.record(.blocked(.discoveryUnavailable))
                    discoveryStatus = .unavailable
                    helpExpanded = true
                }
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-simulateDiscoveryDenied") {
                showDiscoveryDenial()
                return
            }
            #endif
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type:"_remotepairing-pairable-host._tcp", domain:"local."), using:parameters)
            browser.start(queue:.main)
            defer { browser.cancel() }
            model.startPairing(discoveryOnly:true)
            var visibleLocally = false
            let start = ContinuousClock.now
            while model.pairing && !Task.isCancelled {
                // An empty browse alone says nothing about permission.
                switch browser.state {
                case .waiting(.dns(-65570)), .failed(.dns(-65570)):
                    showDiscoveryDenial()
                    await model.cancelPairing()
                    return
                default: break
                }
                if !visibleLocally && model.advertising && browser.browseResults.contains(where: {
                    guard case let .service(found, _, _, _) = $0.endpoint else { return false }
                    return found == name
                }) {
                    discoveryStatus = .visibleLocally
                    visibleLocally = true
                    journey.record(.step(.visible))
                }
                if start.duration(to:.now) > .seconds(visibleLocally ? 120 : 20) { break }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let denied = model.lastFailure == .localNetworkDenied
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if denied {
                showDiscoveryDenial()
            } else if visibleLocally {
                discoveryStatus = .stopped
            } else {
                journey.record(.blocked(.discoveryNotVisible))
                discoveryStatus = .notVisible
                helpExpanded = true
            }
        }
    }

    private func showDiscoveryDenial() {
        journey.record(.blocked(.localNetworkDenied))
        discoveryStatus = .denied
        helpExpanded = true
    }

    private func continueAfterModeCheck() {
        retriedDiscovery = false
        if needsPairingRetry {
            needsPairingRetry = false
            begin(forcePair:true, refreshed:true)
        } else if modeDisabled {
            modeDisabled = false
            begin()
        } else {
            completedModeStep = true
            if (simulatedVPN || model.localConnection.status == .connected) && model.initialized && model.devices.isEmpty {
                pair()
            } else {
                // Recheck the tunnel if Settings interrupted the connection.
                begin()
            }
        }
    }

    private func endDiscovery(continueSetup:Bool = false) {
        let previous = work
        previous?.cancel()
        stage = .preparingPairing
        work = Task {
            await previous?.value
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if continueSetup { continueAfterModeCheck() } else { stage = .welcome }
        }
    }

    private func disconnect() {
        work?.cancel()
        model.clearVPNWarning()
        model.localConnection.disconnect()
        stage = .welcome
        work = Task { await model.stop() }
    }

    private var simulatedVPN: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulateSetupVPN") { return true }
        #endif
        return false
    }

    private var discoveryFailed: Bool {
        stage == .reveal && (discoveryStatus == .unavailable || discoveryStatus == .notVisible)
    }

    private var canResumeDiscovery: Bool {
        phase == .active && !showModeHelp && !showingFeedback && !tools
    }

    private func resumeDiscoveryIfNeeded() {
        if wifi.shouldRetry(failedDiscovery:discoveryFailed, canResume:canResumeDiscovery) {
            retryDiscovery(.wifiRestored)
        }
    }

    // Observe while the sheet is visible. Never wait for this callback to start
    // the route check. A Wi-Fi-specific path can be down on a usable local VPN.
    private func observeWiFi() async {
        let monitor = NWPathMonitor(requiredInterfaceType:.wifi)
        let (stream, sink) = AsyncStream<SetupJourney.WiFiRecovery.Path>.makeStream(
            bufferingPolicy:.bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            switch path.status {
            case .satisfied: sink.yield(.available)
            case .unsatisfied: sink.yield(.unavailable)
            default: sink.yield(.unknown)
            }
        }
        monitor.start(queue:DispatchQueue(label:"skyphone.setup.wifi"))
        defer { monitor.cancel(); sink.finish() }
        for await path in stream {
            guard !Task.isCancelled else { return }
            wifi.path = path
        }
    }

    private func begin(forcePair:Bool = false, refreshed:Bool = false) {
        phoneCheck = nil
        connectionSource = nil
        preparationStep = nil
        missingImage = nil
        stage = .starting
        openSettings = false
        retryPair = false
        // A timeout is shown immediately. Serialize a subsequent retry with
        // the previous transport shutdown, even when disconnect takes time.
        let previous = work
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            if model.hasSession || model.agentRun != nil || model.initialized { await model.stop() }
            guard !Task.isCancelled else { return }
            if !simulatedVPN && !returning && model.localConnection.status != .connected {
                journey.record(.wifi(wifi.path))
            }
            journey.record(.step(.vpn))
            do {
                #if DEBUG && targetEnvironment(simulator)
                if simulatedVPN && ProcessInfo.processInfo.arguments.contains("-simulateVPNConflict") {
                    guard await vpnChoice.confirm() else { throw CancellationError() }
                }
                #endif
                if !simulatedVPN { try await model.connectLocalVPN(confirmSwitch: vpnChoice.confirm) }
            } catch is CancellationError {
                if !Task.isCancelled { stage = .welcome }
                return
            } catch {
                if !Task.isCancelled {
                    journey.record(.blocked(.vpnFailed))
                    fail(wifi.path == .unavailable
                         ? "请先连接 Wi-Fi，保持小火箭已连接后重试。"
                         : "未检测到本机路由。请检查 Shadowrocket 的「包含路由 10.7.0.1/32」，重新连接后再试。")
                }
                return
            }
            guard !Task.isCancelled else { return }
            if !simulatedVPN { SkyPhoneAnalytics.vpnRoute(shared:model.localConnection.usingExistingRoute) }
            journey.record(.step(.connected))
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.initialized else { journey.record(.blocked(.networkUnavailable)); fail("请开启 Wi-Fi，并在系统设置中允许 SkyType 访问本地网络。",settings:true); return }
            model.startDiscovery()
            if forcePair {
                // Only an explicit request for a new attempt may skip the walkthrough.
                if refreshed { pair() }
                else { journey.record(.step(.pair)); stage = .pair }
            }
            else if model.devices.isEmpty { showUnpairedSetup() }
            else if model.devices.count == 1 { await find(model.devices[0]) }
            else { journey.record(.step(.choose)); stage = .choose }
        }
    }

    private func restartWaitingPairing() {
        // Claim this attempt before yielding. A stale tap must never cancel a
        // peer approval or Keychain write that arrived after the button appeared.
        guard phase == .active, waitingForPeer, !model.pairedNow else { return }
        journey.record(.recovery(.restartPairing))
        model.pairingFailed(.cancelled, cancellationSource: .restart)
        work?.cancel()
        stage = .preparingPairing
        work = Task {
            await model.cancelPairing()
            guard !Task.isCancelled, stage == .preparingPairing, !model.pairedNow else { return }
            guard phase == .active else { stage = .pair; return }
            retryWaitingPairing()
        }
    }

    private func retryWaitingPairing() {
        // Reuse a live route. A disconnected route needs the normal consent check.
        if simulatedVPN || model.localConnection.status == .connected {
            pair()
        } else {
            begin(forcePair: true, refreshed: true)
        }
    }

    private func pair() {
        guard stage != .pairing else { return }
        handoff = SetupJourney.Handoff()
        journey.record(.step(.pairing))
        stage = .pairing
        guard model.canStart else { journey.record(.blocked(.busy)); fail("请稍后重试。",pair:true); return }
        let hosts = PairingHostLabel.hosts(in: nearbyHosts)
        work = Task {
            // Freeze the advertised name and the Settings instructions together.
            var name = PairingHostLabel.base
            if !hosts.isEmpty, let own = try? await model.pairingServiceName() {
                name = PairingHostLabel.choose(ownService: own, hosts: hosts)
            }
            guard !Task.isCancelled, stage == .pairing else { return }
            if name != model.pairingHostName {
                try? await model.restartPhoneDiscovery(hostName: name)
            }
            guard !Task.isCancelled, stage == .pairing else { return }
            guard model.canStart, model.pairingHostName == name else {
                journey.record(.blocked(.busy))
                fail("请稍后重试。", pair:true)
                return
            }
            model.startPairing(journey:journey)
            while model.pairing {
                guard !Task.isCancelled else { return }
                if model.pairingAttempt?.expired() == true {
                    model.pairingFailed(.timedOut)
                    await model.cancelPairing()
                    break
                }
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard model.pairedNow, let selected = model.justPairedDevice else {
                // A lost acknowledgement can leave a usable record. Re-enter normal
                // discovery first instead of forcing a second pairing over it.
                if model.needsPairingSaveRecovery {
                    let reason: SetupJourney.Reason = switch model.pairingAttempt?.failure {
                    case .backgroundDenied: .backgroundDenied
                    case .backgroundExpired: .backgroundExpired
                    default: .pairingRejected
                    }
                    journey.record(.blocked(reason))
                    fail("无法确认是否已保存配对。请保持 iPhone 解锁，点「重试」检查配对记录。")
                    return
                }
                switch model.pairingAttempt?.failure {
                case .deviceLocked:
                    journey.record(.blocked(.deviceLocked))
                    stage = .expired
                case .backgroundDenied, .backgroundExpired:
                    let denied = model.pairingAttempt?.failure == .backgroundDenied
                    journey.record(.blocked(denied ? .backgroundDenied : .backgroundExpired))
                    // Only replace a waiting attempt, never a pending keychain write.
                    guard model.pairingAttempt?.canRetryPairing == true else {
                        fail("配对中断，请重新配对。",pair:true)
                        return
                    }
                    stage = .expired
                case .timedOut:
                    journey.record(.blocked(model.pairingAttempt?.phase == .starting ? .advertisingTimeout : .pairingTimeout))
                    if model.pairingAttempt?.canRetryPairing == true { stage = .expired; return }
                    fail(model.pairingAttempt?.phase == .starting
                         ? "无法启动配对。请检查 Wi-Fi 和本地网络权限，然后重试。"
                         : "配对超时。请重试配对，然后在开发者模式中再次选择 \(model.pairingHostName)。",pair:true)
                case .connectionLost, .secureConnectionFailed:
                    journey.record(.blocked(model.pairingAttempt?.failure == .connectionLost ? .connectionLost : .secureConnectionFailed))
                    fail("配对完成前连接已断开。请保持 Wi-Fi 开启，重新选择 \(model.pairingHostName)。",pair:true)
                case .incorrectCode:
                    journey.record(.blocked(.incorrectCode))
                    fail("配对未获批准。请重新选择 \(model.pairingHostName) 并批准配对。",pair:true)
                default:
                    explain("配对尚未完成。请重试配对，在开发者模式中再次选择 \(model.pairingHostName)。",pair:true)
                }
                return
            }
            await find(selected, justPaired:true)
        }
    }

    private func find(_ selected: DeviceSummary, prepareImage: Bool = false, justPaired: Bool = false) async {
        preparationStep = nil
        missingImage = nil
        phoneCheck = nil
        let source: SetupJourney.ConnectionSource = prepareImage ? .preparation : (justPaired ? .newPairing : .saved)
        connectionSource = source
        preparingImage = prepareImage
        defer {
            preparingImage = false
        }
        journey.record(.step(.finding))
        if prepareImage { journey.record(.step(.prepare)) }
        while model.backgrounded {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        stage = .finding
        do {
            try Task.checkCancellation()
            try await model.waitForPhone(selected, preparingImage:prepareImage, savedPairing:source == .saved, check: { check in
                phoneCheck = check
                journey.record(.step(check.diagnosticStep))
            }) { step in
                phoneCheck = nil
                preparationStep = step
                journey.record(.step(step.diagnosticStep))
            }
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingAdvanced(.ready) }
            journey.record(.step(.ready))
            returning = true
            stage = .ready
            return
        } catch let issue as DiscoveryIssue {
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingFailed(.connectionFailed) }
            let reason: SetupJourney.Reason = switch issue {
            case .localNetworkDenied: .localNetworkDenied
            case .vpnDisconnected: .vpnFailed
            case .verificationRejected: .authenticationFailed
            case .verificationFailed: .secureConnectionFailed
            case .browserStopped: .discoveryUnavailable
            case .noResponse: source.discoveryFailure
            }
            journey.record(.blocked(reason))
            fail(issue.guidance, settings:issue == .localNetworkDenied || issue == .noResponse,
                 pair:issue == .verificationRejected)
            return
        } catch GlideReconnectError.busy {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(.busy))
            // The active preparation owns its connection and consent.
            fail("手机控制正在使用中。请等待准备完成后重试。")
            return
        } catch {
            guard !Task.isCancelled else { return }
        }
        let failure = model.lastFailure
        if failure == nil, let check = phoneCheck, check != .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(check.failure))
            fail(check.rawValue + "超时。" + check.recovery, settings:true)
            if model.hasSession || model.connecting { await model.stop() }
            return
        }
        if model.hasSession || model.connecting { await model.stop() }
        guard !Task.isCancelled else { return }
        let disclosure = "SkyType 会从 GitHub 或 jsDelivr 下载 Apple 开发者镜像（21 MB），校验文件并将设备标识符发送给 Apple 签名。若旧镜像已注册但未挂载，SkyType 会替换它。"
        // Discovery precedes connect(), which resets lastFailure. An earlier
        // attempt's transport error cannot explain this discovery timeout.
        if phoneCheck == .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(source.discoveryFailure))
            let hint = source == .saved ? "若曾在开发者模式中移除 SkyType，请点「重新配对」。否则请检查 Wi-Fi 和本地网络权限后重试。" : PhoneCheck.discovery.recovery
            fail("找不到已配对的 iPhone。" + hint, settings:true)
            return
        }
        if let step = preparationStep,
           offersPhonePreparation(failure) ||
           failure == .connectionLost || failure == .deviceOffline || failure == nil {
            missingImage = selected
            journey.record(.blocked(step.diagnosticFailure))
            fail(step.activity + "\n" + step.recovery + "\n\n" + disclosure)
            return
        }
        if offersPhonePreparation(failure) {
            if justPaired { model.pairingFailed(.developerImage) }
            journey.record(.blocked(failure == .developerImageIncompatible ? .imageIncompatible : .imageRequired))
            missingImage = selected
            let reason = failure == .developerImageIncompatible
                ? "无法启动屏幕和触控服务。请点「准备 iPhone」，先检查是否已有镜像。"
                : "为「" + selected.name + "」准备屏幕和触控服务。"
            fail(reason + " " + disclosure)
            return
        }
        if justPaired { model.pairingFailed(.connectionFailed) }
        explain("无法连接这台 iPhone。请打开 Wi-Fi、解锁手机，并在系统设置中检查 SkyType 的本地网络权限。",settings:true)
    }

    private func fail(_ text:String,settings:Bool = false,pair:Bool = false) {
        issue = text; openSettings = settings; retryPair = pair; stage = .failed
    }

    private func explain(_ fallback:String,settings:Bool = false,pair:Bool = false) {
        let reason: SetupJourney.Reason = switch model.lastFailure {
        case .localNetworkDenied: .localNetworkDenied
        case .developerModeDisabled: .developerModeDisabled
        case .connectionLost: .connectionLost
        case .secureConnectionFailed: .secureConnectionFailed
        case .deviceOffline: .deviceOffline
        case .deviceLocked: .deviceLocked
        case .deviceBusy: .busy
        case .developerImageUnavailable: .imageRequired
        case .developerImageIncompatible: .imageIncompatible
        case .needsPairing: .needsPairing
        case .pairingTimedOut: .pairingTimeout
        case .pairingRejected: .pairingRejected
        case .incorrectPairingCode: .incorrectCode
        case .corruptPairingRecord: .corruptRecord
        case .peerAuthenticationFailed: .authenticationFailed
        case .decoderFailed, .mediaStalled: .mediaFailed
        default: pair ? .pairingFailed : .phoneUnreachable
        }
        journey.record(.blocked(reason))
        switch model.lastFailure {
        case .localNetworkDenied: fail("请为 SkyType 开启「本地网络」，再返回重试。",settings:true)
        case .developerModeDisabled:
            modeDisabled = true
            stage = .welcome
        case .deviceLocked: fail("请解锁这台 iPhone 后重试。")
        case .deviceBusy: fail("请先结束其他手机控制会话，再重试。")
        case .secureConnectionFailed where phoneCheck == .firstFrame:
            fail("已保留配对。连接成功但未收到第一帧画面。请退出 iPhone 镜像，保持真机解锁并连接 Wi-Fi，再点「重试」。")
        case .secureConnectionFailed where phoneCheck == .connection:
            fail("已保留配对。找到了这台 iPhone，但无法建立安全连接。请打开 Wi-Fi、解锁手机并重试。")
        case .developerImageUnavailable,.developerImageIncompatible:
            fail("已保留配对。请重新打开「手机控制」并点「重新连接」，检查开发者镜像。")
        case .needsPairing,.pairingTimedOut,.pairingRejected,.incorrectPairingCode,.corruptPairingRecord,.peerAuthenticationFailed:
            fail("请重新开始配对，在开发者模式中选择 \(model.pairingHostName) 并批准请求。",pair:true)
        case .decoderFailed,.mediaStalled: fail("请将 iPhone 竖起，解锁后重试。")
        default: fail(fallback,settings:settings,pair:pair)
        }
    }
}

private extension View {
    func card() -> some View {
        padding(20).frame(maxWidth:.infinity).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.07),radius:16,y:6)
    }
}

private extension PreparationStep {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .connecting: .connectingImage
        case .checking: .checkingImage
        case .download: .download
        case .verify: .verify
        case .identifiers: .identifiers
        case .signing: .signing
        case .transfer: .transfer
        case .confirm: .confirm
        case .controls: .controls
        }
    }

    // The last observed phase localizes the failure, not necessarily its root cause.
    var diagnosticFailure: SetupJourney.Reason {
        switch self {
        case .connecting: .phoneUnreachable
        case .checking: .imageCheckFailed
        case .download: .downloadFailed
        case .verify: .verificationFailed
        case .identifiers: .deviceCheckFailed
        case .signing: .signingFailed
        case .transfer: .transferFailed
        case .confirm: .confirmationFailed
        case .controls: .controlsFailed
        }
    }
}

private extension PhoneCheck {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .discovery: .locating
        case .connection: .opening
        case .firstFrame: .firstFrame
        case .freshFrame: .freshFrame
        case .touch: .touch
        case .controls: .controlGate
        }
    }

    var failure: SetupJourney.Reason {
        switch self {
        case .discovery: .discoveryStalled
        case .connection: .connectionStalled
        case .firstFrame: .firstFrameStalled
        case .freshFrame: .staleFrame
        case .touch: .touchStalled
        case .controls: .controlsStalled
        }
    }
}
