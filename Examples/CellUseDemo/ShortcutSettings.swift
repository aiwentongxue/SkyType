import SwiftUI

/// Only the persisted shortcut choice gets the check mark. The manual mic
/// switch is independent and cancelling the consent prompt changes neither.
struct ShortcutInputSelector: View {
    @AppStorage(ShortcutInput.key) private var input: ShortcutInput = .text
    @State private var confirmVoice = false

    private func option(_ choice: ShortcutInput, _ label: String) -> some View {
        let selected = input == choice
        return Button {
            guard !selected else { return }
            if choice == .voice { confirmVoice = true }
            else {
                UserDefaults.standard.removeObject(forKey: ShortcutInput.consentKey)
                input = .text
            }
        } label: {
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true)
                }
                Text(label).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(selected ? Color(red: 0.1, green: 0.34, blue: 0.86) : .clear, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("快捷指令，" + label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("skytype.shortcutInput." + choice.rawValue)
    }

    private var options: some View {
        HStack(spacing: 0) {
            option(.text, "文字优先")
            option(.voice, "语音优先")
        }
        .padding(.horizontal, 4)
        .background(Color.secondary.opacity(0.1), in: Capsule())
    }

    private var title: some View {
        Label("快捷指令", systemImage: "bolt.fill").font(.subheadline.weight(.semibold))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title.fixedSize()
                Spacer(minLength: 0)
                options.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                title
                options
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skytype.shortcutInput")
        .alert("使用语音优先？", isPresented: $confirmVoice) {
            Button("使用语音优先") { input = .voice }
            Button("取消", role: .cancel) {}
        } message: {
            Text("使用语音快捷指令时，SkyType 会开启麦克风，向 OpenAI 共享声音、屏幕和可见通知，并允许操作手机。手动开麦选项不受影响。")
        }
    }
}

struct ShortcutPreferenceSection: View {
    @AppStorage(ShortcutInput.key) private var input: ShortcutInput = .text

    #if !SKYTYPE_COMPAT
    @AppStorage(ShortcutInput.inPlaceKey) private var inPlace = true
    @AppStorage(ShortcutInput.consentKey) private var consent = false
    #endif

    var body: some View {
        Section {
            ShortcutInputSelector()
            #if !SKYTYPE_COMPAT
            if input == .voice {
                Toggle("语音时留在当前 App", isOn: $inPlace)
                    .onChange(of: inPlace) { _, enabled in
                        if !enabled { consent = false }
                    }
                    .accessibilityIdentifier("skytype.inPlaceVoice")
            }
            #endif
        } header: {
            Text("快捷指令唤起方式")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if input == .voice {
                    #if SKYTYPE_COMPAT
                    Text("长按操作按钮会打开 SkyType 并开启麦克风。看到「正在聆听」后说出指令。")
                    #else
                    if inPlace {
                        Text("在其他 App 长按操作按钮，首次需确认共享。请允许麦克风和实时活动，等灵动岛提示「正在聆听」后再说话。可在实时活动停止共享。")
                        Text("缺少权限时会打开 SkyType。如系统无法在后台开麦，可关闭此项，改用前台启动。")
                    } else {
                        Text("长按操作按钮会先打开 SkyType，再启动语音会话。看到「正在聆听」后说出指令。")
                    }
                    #endif
                } else {
                    #if SKYTYPE_COMPAT
                    Text("长按操作按钮输入文字。首次提交会打开 SkyType 连接本机，麦克风保持关闭。")
                    #else
                    Text("长按操作按钮弹出键盘，提交后在当前 App 开始会话，麦克风保持关闭。取消输入不会开始共享。")
                    #endif
                }
                Text("已有会话沿用原模式。预填指令和通知回复始终使用文字。")
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ShortcutGuide: View {
    var body: some View {
        Form {
            ShortcutPreferenceSection()
            Section("绑定操作按钮") {
                Text("1. 打开 iPhone「设置 → 操作按钮」，滑到「快捷指令」。")
                Text("2. 点「选取快捷指令」，搜索 SkyType，选择「给 Skydive 发指令」。将「文字指令」留空。")
                Text("3. 解锁后长按操作按钮。切换文字或语音偏好后，无需重新绑定。")
            }
            Section("没有操作按钮") {
                Text("在「快捷指令」App 新建快捷指令，添加「给 Skydive 发指令」，将它添加到主屏幕。不要在前面加入「询问输入」，否则每次都会弹出输入框。")
            }
            Section("会话与隐私") {
                Text("「启动 SkyType」会直接建立会话。想先输入指令，请选「给 Skydive 发指令」。语音优先时，两者都可以启动语音会话。")
                Text("首次使用前请完成登录和手机控制设置。分享期间 OpenAI 可看到屏幕和可见通知。处理敏感内容前请先停止会话。")
                Text("长按答复通知，选择「回复」即可继续输入。要切换正在共享的会话模式，请先停止，再重新唤起。")
            }
        }.navigationTitle("操作按钮与快捷指令").navigationBarTitleDisplayMode(.inline)
    }
}

struct ShadowrocketGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ShadowrocketGuide().toolbar { Button("完成") { dismiss() } }
        }
    }
}

struct ShadowrocketGuide: View {
    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "\(n).circle.fill").font(.title2).foregroundStyle(.blue)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 5)
            .accessibilityElement(children: .combine)
    }

    var body: some View {
        List {
            Section {
                Label("让一个 VPN 同时处理代理和本机连接", systemImage: "network").font(.headline)
                #if SKYTYPE_COMPAT
                Text("下面的回环步骤适用于 iOS 27 原生版。当前兼容版连接本机 WebDriverAgent，不要求小火箭开启 10.7.0.1/32。需要代理时可继续使用原节点。")
                #else
                Text("SkyType 通过本机回环连接这台 iPhone 的开发者服务。VPN 显示已连接时，仍需确认回环已开启。SkyType 不会替换你的 VPN。")
                #endif
            }
            Section("在 Shadowrocket 中操作") {
                step(1, "先连接 Wi-Fi", "保持 iPhone 解锁。打开小火箭，记下当前节点和「全局路由」模式。无需改订阅、节点或配置文件。")
                step(2, "打开「包含路由」", "点右下角「设置」，向下滑到「其它」，点「包含路由 10.7.0.1/32」，选择「开启」。若「其它」是分组标题，直接在该分组里找开关。")
                LabeledContent("包含路由 10.7.0.1/32") {
                    Label("开启", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }.font(.subheadline).accessibilityLabel("示例，包含路由 10.7.0.1/32 应设为开启")
                Text("上方是设置示例。请勿将该地址填成代理服务器、排除路由或自定义分流规则。").font(.footnote).foregroundStyle(.secondary)
                step(3, "按原节点重新连接", "回到小火箭「首页」，先断开再连接，期间网络可能短暂中断。确认开关开启、原节点仍选中。")
            }
            Section("回到 SkyType 验证") {
                step(4, "检查手机控制", "在「设置 → 隐私与安全性 → 本地网络」中允许 SkyType。回到 SkyType 的「设置 → 手机控制」，首次使用按提示配对，已配对点「重新连接」。")
                step(5, "先做本机测试", "退出 Mac 上的 iPhone 镜像。保持手机解锁、竖屏，在 SkyType「设置 → 测试手机控制」点「测试一次点击」。不要自己点测试目标。这一步不会启动 ChatGPT 会话。")
                step(6, "测试快捷指令", "选择「文字优先」，长按操作按钮，输入「打开计算器，计算 37×24 并回复」。看到 888 后从灵动岛或 SkyType 停止共享。")
            }
            Section("常见问题") {
                LabeledContent("已实测版本", value: "2.2.93（3488）")
                Text("找不到开关？在小火箭「设置」底部查看版本。2.2.94（3564）在测试设备上未显示此项。先核对版本和功能，保留配置，不要重置或卸载。")
                Text("VPN-01 表示本机回环未通过。检查包含路由和 Wi-Fi，重新连接小火箭。若 App 内启动失败，可在 iPhone「设置 → VPN」选中 Shadowrocket 后打开 VPN 状态。")
                Text("CTRL-01 若提示第一帧超时，请退出 iPhone 镜像，在真机解锁并让 SkyType 保持前台，重新测试。")
                Text("能看到画面但连不上 ChatGPT 时，另行检查原代理节点和联网规则。仅使用蜂窝网络时请先换到 Wi-Fi 排查。")
            }
            Section {
                Link("在 App Store 查看 Shadowrocket", destination: URL(string: "https://apps.apple.com/app/id932747118")!)
            } footer: { Text("Shadowrocket 是独立的付费应用。使用其他 VPN 时，也需要它提供同一地址的本机回环。") }
        }.navigationTitle("小火箭设置指南").navigationBarTitleDisplayMode(.inline)
    }
}
