import SwiftUI

struct CommandBar: View {
    let live: GlideLive
    @State private var draft = ""
    @State private var result = ""
    @FocusState private var writing: Bool
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("给 Skydive 发指令", text: $draft, axis: .vertical)
                    .lineLimit(1...4).focused($writing)
                    .submitLabel(.send).onSubmit(send).privacySensitive()
                    .accessibilityIdentifier("skytype.text")
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.headline).foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color(red: 0.14, green: 0.35, blue: 0.88), in: Circle())
                }
                .accessibilityLabel("发送指令")
                .disabled(!live.textReady || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
            .background(.white, in: RoundedRectangle(cornerRadius: 25))
            .overlay(RoundedRectangle(cornerRadius: 25).stroke(.blue.opacity(0.22)))
            if !result.isEmpty { Text(result).font(.footnote).foregroundStyle(.secondary) }
            if live.progressUnavailable {
                Label(backgroundHint, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: draft) { _, value in
            if !value.isEmpty { result = "" }
            if value.last == "\n" { send() }
        }
        .padding(.bottom, 14)
    }

    private var backgroundHint: String {
        if #available(iOS 26, *) { return "系统暂未允许后台任务。请在前台重试。" }
        return "此系统只支持短时后台文字操作。离开 SkyType 后请及时返回，系统收回运行时间时将停止共享。"
    }

    private func send() {
        guard let token = live.textSession, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try CommandActions.shared.send(draft, to: token)
            writing = false
            draft = ""
            result = "已发送"
        } catch { result = error.localizedDescription }
    }
}

struct CommandMode: View {
    @AppStorage("skytype.mic") private var useMic = false
    @AppStorage("skytype.interval") private var minutes = 30
    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $useMic) {
                Label("麦克风", systemImage: useMic ? "mic.fill" : "mic.slash.fill")
                    .font(.subheadline.weight(.medium))
            }.tint(.blue).fixedSize()
            Spacer(minLength: 0)
            Menu {
                Picker("每次共享上限", selection: $minutes) {
                    ForEach([5, 15, 30, 60], id: \.self) { value in Text("\(value) 分钟").tag(value) }
                }
            } label: {
                Label("\(minutes) 分钟", systemImage: "timer").font(.subheadline.weight(.medium)).foregroundStyle(.blue)
            }.accessibilityLabel("共享时长上限，\(minutes) 分钟")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 18))
    }
}
