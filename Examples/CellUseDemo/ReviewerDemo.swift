import SwiftUI

struct ReviewerDemo: View {
    @Bindable var model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @State private var phoneSetup = false
    @State private var stopping = false

    var body: some View {
        NavigationStack {
            List {
                Section("练习会话") {
                    NavigationLink("试用语音指令示例") {
                        ReviewerPracticeSession()
                    }
                    Text("通过计算器示例了解如何接收语音、执行操作和显示回复。本演示使用示例数据。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("在这台 iPhone 上进行实际检查") {
                    NavigationLink("测试麦克风") {
                        MicrophoneCheck()
                    }
                    NavigationLink("测试屏幕与触控") {
                        ReviewerPhoneCheck(model: model) {
                            phoneSetup = true
                        }
                    }
                    .accessibilityIdentifier("reviewer.phoneCheck")
                    Text("麦克风仅在本机检查。屏幕与触控测试需要已配对且开启开发者模式的 iPhone 真机，只会点击应用内的测试目标。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("完整 SkyType 会话") {
                    Text("请在首页登录有 Skydive 权限的 ChatGPT 账号，以测试实时 AI、画面传输和跨应用控制。")
                }
            }
            .navigationTitle("审核演示")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: close).disabled(stopping)
                }
            }
            .sheet(isPresented: $phoneSetup) {
                NavigationStack { PhoneSetup(model: model) }
            }
        }
        .interactiveDismissDisabled()
    }

    private func close() {
        guard !stopping else { return }
        stopping = true
        Task {
            if model.initialized || model.hasSession || model.localConnection.status == .connected {
                await model.stop()
                model.localConnection.disconnect()
            }
            dismiss()
        }
    }
}

private struct ReviewerPhoneCheck: View {
    @Bindable var model: ProbeModel
    let openSetup: () -> Void
    @State private var target = ProbeTargetControl()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                #if targetEnvironment(simulator)
                ContentUnavailableView("需要 iPhone 真机", systemImage: "iphone",
                    description: Text("模拟器可体验语音指令示例。配对、屏幕采集和触控需要真机。"))
                #else
                if model.phoneReady {
                    Text(model.challenge)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .accessibilityLabel("屏幕验证码为 \(model.challenge)")
                    ProbeTargetButton(control: target, activated: model.selfTapPassed) {
                        model.testTargetActivated()
                    }.frame(height: 54)
                    Button("检查屏幕和触控") { model.runSelfTap(target: target) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.testing)
                    Text("请保持此页面可见，等待 App 自动点击目标。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(model.message).accessibilityIdentifier("reviewer.phoneResult")
                } else {
                    Text("请先按「手机控制」的提示连接这台 iPhone，再返回此处。")
                    Button("打开手机控制设置", action: openSetup).buttonStyle(.borderedProminent)
                }
                #endif
            }.padding(24).frame(maxWidth: .infinity)
        }
        .multilineTextAlignment(.center)
        .navigationTitle("屏幕与触控")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReviewerPracticeSession: View {
    @State private var state = Phase.idle

    private enum Phase {
        case idle, listening, paused, reply, finished
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Label("模拟练习", systemImage: "play.rectangle")
                    .font(.headline).foregroundStyle(.secondary)
                switch state {
                case .idle:
                    Text("无需登录或共享屏幕和麦克风，即可练习会话操作。")
                    Button("开始练习") { state = .listening }.buttonStyle(.borderedProminent)
                case .listening:
                    Text("正在聆听").font(.title.bold())
                    Button("播放示例指令「在计算器输入七」") { state = .reply }
                        .buttonStyle(.borderedProminent)
                    Button("暂停练习") { state = .paused }
                case .paused:
                    Text("已暂停").font(.title.bold())
                    Button("继续练习") { state = .listening }.buttonStyle(.borderedProminent)
                case .reply:
                    Text("7").font(.system(size: 72, weight: .light, design: .monospaced))
                        .accessibilityLabel("计算器示例结果为七")
                    Text("示例回复「我在计算器输入了七。」")
                    Button("再次尝试") { state = .listening }
                case .finished:
                    Text("练习已结束").font(.title.bold())
                    Button("重新开始") { state = .idle }
                }
                if state == .listening || state == .paused || state == .reply {
                    Button("结束练习", role: .destructive) { state = .finished }
                }
            }.padding(24).frame(maxWidth: .infinity)
        }
        .multilineTextAlignment(.center)
        .navigationTitle("语音指令示例")
        .navigationBarTitleDisplayMode(.inline)
    }
}
