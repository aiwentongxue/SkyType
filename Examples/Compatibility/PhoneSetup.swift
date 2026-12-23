import SwiftUI

struct PhoneSetup: View {
    let model: ProbeModel
    var continueToNotifications: (() -> Void)?
    @AppStorage("skytype.wdaReady") private var ready = false
    @Environment(\.dismiss) private var dismiss
    @State private var checked = false
    @State private var status = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        Form {
            Section("兼容版 · iOS 17 及以上") {
                Text("此版本通过这台 iPhone 上的 WebDriverAgent 测试服务获取画面并执行操作。需使用 Mac 和 Xcode 启动服务，使用期间请保持测试运行。")
                Text("如果设备运行 iOS 27，建议安装标准版，可直接在手机上配对和使用。")
            }
            Section("1　准备设备") {
                Text("将 iPhone 接入 Mac，在手机上信任这台电脑。在「设置 → 隐私与安全性」中开启开发者模式，按系统提示重启并确认。")
                Link("获取 Appium WebDriverAgent 源码", destination: URL(string: "https://github.com/appium/WebDriverAgent")!)
                Text("在 Xcode 打开 WebDriverAgent.xcodeproj，选中 WebDriverAgentRunner，设置自己的开发团队和独立的 App ID，选这台 iPhone 为运行目标。")
            }
            Section("2　只允许本机连接") {
                Text("在 Product → Scheme → Edit Scheme → Test → Arguments 的环境变量中添加以下两项并勾选。")
                Text("USE_IP = 127.0.0.1\nUSE_PORT = 8100").font(.body.monospaced()).textSelection(.enabled)
                Text("只使用可将控制和图像服务都绑定到本机的版本。按 ⌘U 运行测试。请勿将端口对局域网开放，使用完毕在 Xcode 按 ⌘. 停止。")
            }
            Section("3　测试屏幕") {
                Text("保持手机解锁、正向竖屏并退出 iPhone 镜像。检测只在本机读取一帧画面，不启动 ChatGPT 会话。可继续使用原代理，无需配置本机回环。")
                Button(job == nil ? "检测本机连接" : "检测中…") { check() }.disabled(job != nil)
                if !status.isEmpty { Text(status).foregroundStyle(checked ? Color.green : .secondary) }
                if checked {
                    Button("完成设置") {
                        ready = true
                        if let continueToNotifications { continueToNotifications() } else { dismiss() }
                    }
                }
            }
            Section("后台运行") {
                Text("新会话需要先打开 SkyType。iOS 17 和 18 仅允许短时后台文字控制，请及时回到 SkyType。语音模式会实际启用麦克风。iOS 26 及以上可请求系统持续处理任务。")
            }
        }
        .navigationTitle("设置手机控制")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("关闭") { dismiss() } }
        .onDisappear { job?.cancel() }
    }

    private func check() {
        checked = false
        status = ""
        job = Task {
            defer { job = nil }
            do {
                let device = DeviceSession()
                try await device.client.connect()
                do { _ = try await device.capture() }
                catch { await device.client.close(); throw error }
                await device.client.close()
                try Task.checkCancellation()
                checked = true
                status = "已读到竖屏画面。可在设置中继续测试点击。"
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}

/// Test exclusively inside our own foreground view. Never synthesize a tap
/// after dismissal, a layout change or a scene transition.
struct PhoneTapCheck: View {
    let model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var target = ProbeTargetControl()
    @State private var received = false
    @State private var status = ""
    @State private var job: Task<Void,Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 26) {
                Text("只在 SkyType 中测试一次点击。请保持竖屏，测试时不要触碰屏幕。").foregroundStyle(.secondary)
                ProbeTargetButton(control: target, activated: received) {
                    if job != nil { received = true }
                }.frame(height: 54)
                Button(job == nil ? "开始测试" : "检测中…") { run() }.disabled(job != nil || phase != .active)
                Text(status)
            }
            .padding()
            .navigationTitle("测试手机控制")
            .toolbar { Button("完成") { dismiss() } }
        }
        .onDisappear { job?.cancel() }
        .onChange(of: phase) { _, new in if new != .active { job?.cancel() } }
    }

    private func run() {
        let frame = target.measure()
        guard let point = frame.normalizedCenter else { status = "请将测试目标完整显示在屏幕上。"; return }
        received = false
        status = ""
        job = Task {
            defer { job = nil }
            let device = DeviceSession()
            do {
                try await device.client.connect()
                _ = try await device.capture()
                try await device.client.send(.tap(point.x, point.y)) {
                    !Task.isCancelled && phase == .active && target.measure() == frame &&
                    device.client.size?.width == frame.screen.width && device.client.size?.height == frame.screen.height
                }
                try await Task.sleep(for:.milliseconds(350))
                status = received ? "测试通过" : "未收到点击，请确认使用全屏竖屏。"
            } catch { status = Task.isCancelled ? "测试已取消。" : error.localizedDescription }
            await device.client.close()
        }
    }
}
