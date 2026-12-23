import SwiftUI

/// One request per visible screen. Dismissal, backgrounding and caller
/// cancellation all preserve the current connection.
@MainActor @Observable
final class VPNChoice {
    enum Source: String { case setup, session, tap }
    private let source: Source
    init(_ source: Source) { self.source = source }

    private(set) var presented = false
    @ObservationIgnored private var answer: AsyncStream<Bool>.Continuation?

    func confirm() async -> Bool {
        guard !presented, !Task.isCancelled else { return false }
        let (stream, sink) = AsyncStream<Bool>.makeStream()
        answer = sink
        presented = true
        SkyPhoneAnalytics.vpnChoice("shown", source: source.rawValue)
        defer {
            answer = nil
            presented = false
            sink.finish()
        }
        for await allow in stream {
            guard !Task.isCancelled else { return false }
            SkyPhoneAnalytics.vpnChoice(allow ? "switch" : "keep", source: source.rawValue)
            return allow
        }
        return false
    }

    func resolve(_ allow: Bool) {
        answer?.yield(allow)
        answer?.finish()
        answer = nil
    }
}

extension View {
    /// Replace only the contents of the enclosing navigation stack. Keep the
    /// owning view and its connection task alive until the decision returns.
    func inlineVPNChoice(_ choice: VPNChoice, offerDownload: Bool = false) -> some View {
        modifier(InlineVPNChoice(choice: choice, offerDownload: offerDownload))
    }
}

private struct InlineVPNChoice: ViewModifier {
    let choice: VPNChoice
    let offerDownload: Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        ZStack {
            if choice.presented {
                VPNConflictScreen(offerDownload: offerDownload) { allow in
                    choice.resolve(allow && phase == .active)
                }
            } else {
                content
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background { choice.resolve(false) }
        }
        .onDisappear { choice.resolve(false) }
    }
}

struct VPNConflictScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    let offerDownload: Bool
    let finish: (Bool) -> Void
    @State private var cached = false
    @State private var showingHelp = false
    @State private var downloading = false
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    private var needsFiles: Bool { offerDownload && !cached }
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if showingHelp {
                    VStack(alignment: .leading, spacing: 16) {
                        Button("返回") { showingHelp = false }
                            .accessibilityIdentifier("vpnChoiceBack")
                            .frame(minHeight: 44)
                        Text("使用现有 VPN")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("通过当前 VPN 无法连接这台设备。若工作或 ChatGPT 需要此连接，请点「取消」保留它。")
                        Text("正在使用 Shadowrocket？").font(.headline)
                        Text("在小火箭的「设置 → 其它」开启「包含路由 10.7.0.1/32」。重新连接小火箭，再返回 SkyType 重试。")
                        Link("在 App Store 查看 Shadowrocket", destination: URL(string: "https://apps.apple.com/app/id932747118")!)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("vpnShadowrocketStore")
                        Text("这是独立的付费应用，代理服务需另行准备。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Link("VPN 设置与已测试的配置", destination: URL(string: "https://skyphone.anandxyz.chatgpt.site/#vpn")!)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("vpnSetupFAQ")
                    }
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.white).frame(width: 86, height: 86)
                        .background(LinearGradient(colors: [.cyan, .blue, .indigo],
                            startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        .shadow(color: .blue.opacity(0.2), radius: 14, y: 7).accessibilityHidden(true)
                    VStack(spacing: 10) {
                        Text("连接 SkyType").font(.title.bold()).tracking(-0.6)
                            .accessibilityAddTraits(.isHeader)
                        Text("SkyType 通过本机 VPN 控制这台 iPhone。")
                            .foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center)
                    if downloading {
                        ProgressView("正在下载并检查设置文件…")
                        Text("文件准备完成前会保留现有 VPN 连接。")
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "info.circle").foregroundStyle(.blue).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("可能有其他 VPN 在运行").font(.headline)
                                Text("切换到 SkyType 可能会断开当前 VPN 并影响 ChatGPT 或工作网络。")
                            }
                        }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                        if failed {
                            Text("下载失败，VPN 未更改。请重试，或稍后在设置时下载。")
                        } else if needsFiles {
                            Text("切换前将从 GitHub 或 jsDelivr 下载最多 21 MB 的设置文件。")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(.horizontal, 24).padding(.vertical, 20).frame(maxWidth: .infinity)
        }
        .id(showingHelp)
        .background(LinearGradient(
            colors: [colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red: 0.9, green: 0.95, blue: 1),
                     Color(uiColor: .systemBackground)], startPoint: .top, endPoint: .bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if !downloading && !showingHelp {
                VStack(spacing: 8) {
                    Button {
                        if needsFiles { downloading = true }
                        else { finish(true) }
                    } label: {
                        Text(failed ? "重新下载" : "连接并继续")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(.white)
                            .background(Color(red: 0.14, green: 0.35, blue: 0.88), in: RoundedRectangle(cornerRadius: 20))
                    }
                    if failed {
                        Button("切换并稍后下载") { finish(true) }.frame(minHeight: 44)
                    }
                    Button { showingHelp = true } label: {
                        HStack {
                            Text("保留当前 VPN")
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .navigationTitle("手机准备耗时").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", role: .cancel) { finish(false) }
                    .accessibilityIdentifier("vpnChoiceCancel")
            }
        }
        .task {
            if offerDownload { cached = await DDIPrefetch.isCached() }
        }
        .task(id: downloading) {
            guard downloading else { return }
            SkyPhoneAnalytics.prefetch("started")
            do {
                try await DDIPrefetch.fetch()
                try Task.checkCancellation()
                SkyPhoneAnalytics.prefetch("verified")
                finish(phase == .active)
            } catch {
                guard !Task.isCancelled else { return }
                SkyPhoneAnalytics.prefetch("failed")
                failed = true
                downloading = false
            }
        }
    }
}

struct VPNRecoveryActions: View {
    let model: ProbeModel
    let disconnect: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button { model.checkVPNReachability() } label: {
                Label(model.checkingVPN ? "正在检查…" : "重新检查", systemImage:"arrow.clockwise")
                    .frame(minHeight:44)
            }.disabled(model.checkingVPN)
            Button("断开 SkyType 本机连接", role:.destructive) {
                guard !model.localConnection.usingExistingRoute else {
                    model.clearVPNWarning()
                    return
                }
                disconnect()
            }.frame(minHeight:44)
        }.font(.subheadline.weight(.semibold))
    }
}
