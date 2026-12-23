import SwiftUI
import CellUse

struct GlidePanel: View {
    let model: ProbeModel
    @State private var vision = false
    @State private var command = "向下滚动"
    @State private var key = ""
    @State private var confirm = false
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("控制模式", selection: $vision) {
                Text("本机").tag(false)
                Text("OpenAI 视觉").tag(true)
            }.pickerStyle(.segmented)
            Text("需要执行什么任务？").font(.title2.bold())
            TextField("输入或听写指令", text: $command, axis: .vertical)
                .lineLimit(1...4).focused($editing).textFieldStyle(.roundedBorder)
            if vision {
                SecureField("OpenAI API 密钥", text: $key)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder).privacySensitive().focused($editing)
                Text("最多执行 3 步。每步都会向 OpenAI 发送你的指令和完整截图，可能产生 API 费用。请仅使用不含敏感内容的测试页面，点击可能有偏差。")
            } else {
                HStack {
                    ForEach(["向下滚动", "点击通用", "输入 Hello"], id: \.self) { sample in
                        Button(sample) { command = sample }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                Text("输入「向上滚动」「向下滚动」或「点击通用」试试。点击时，目标文字在画面中只能出现一次。「输入」后可加最多 32 个可打印 ASCII 字符。本机模式仅在手机内处理画面。")
            }
            Text("先准备目标应用。启动后 4 秒内切换过去，返回此处可停止。")
                .font(.callout.bold())
            if let run = model.agentRun {
                Text("\(run.report.runner.status.chinese) · 已接收 \(run.report.runner.acceptedInputCount) 次输入").bold()
                if let reason = run.report.runner.stopReason { Text(reason) }
                Text(model.glideStatus)
                Text("关闭此页并重新连接以运行其他任务。")
            } else {
                Button {
                    editing = false
                    confirm = true
                } label: {
                    Label("开始任务", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.canArmControlDemo || (vision ? key.isEmpty || command.isEmpty : GlideCommand.local(command) == nil && LabelAgent.label(command) == nil))
                if !model.canArmControlDemo { Text("请返回手机控制设置进行连接。").foregroundStyle(.secondary) }
            }
        }
        .font(.subheadline)
        .padding().background(.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
        .confirmationDialog(vision ? "向 OpenAI 发送截图并允许最多 3 步操作？" : "允许在下一个应用中操作一次？", isPresented: $confirm, titleVisibility: .visible) {
            Button("启动并切换应用") {
                model.armGlide(goal: command, key: vision ? key.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
                key = ""
            }
        }
    }
}
