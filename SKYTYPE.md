# SkyType 116

基于 [SkyPhone 0.30.0 (113)](https://github.com/anandx/skydive-ios/tree/9e2857a45c24157e200f657052a82d36a653fafa)。保留上游许可文件和第三方声明，新增中文指令输入、快捷指令、通知回复、麦克风开关和系统实时活动。包名、登录和配对记录均独立于 TestFlight 版本。

## 在当前 App 里使用操作按钮

已登录、配对并绑定「给 Skydive 发指令」的用户可沿用原绑定。保持手机解锁、Wi-Fi 和 Shadowrocket 连接。要在当前 App 发起新会话，请保持 SkyType 的麦克风开关关闭，允许通知和实时活动。

1. 在计算器或主屏幕长按操作按钮，输入「用计算器计算 37×24 并回复」。取消或提交空白内容不会开始共享。
2. 没有会话时，文字模式在后台连接并自动发送。连接完成后，指令指定的 App 可能会打开。例如在主屏幕提交上面的指令，最终会打开计算器。你可以在通知和灵动岛查看回复。
3. 已经连接时，可再长按按钮输入「再加 12 并回复」，或长按答复通知点「回复」。命令发给当前会话，保留上下文。
4. 点系统实时活动的停止按钮或通知里的「停止会话」结束共享。也可以打开 SkyType 查看会话或停止。手动暂停后请在 App 内点「继续」。

文字模式下，提交指令即开始与 OpenAI 共享当前手机屏幕、可见通知和文字。需要进入敏感页面前请先停止。麦克风开关开启时，新会话沿用前台启动流程，开始后也会共享声音。预填指令的自动化在新建会话前会请求确认。

如果后台任务被 iOS 拒绝、取消或过期，请先核对手机状态。程序不会把旧指令重发给下一次会话。可以手动打开 SkyType 使用「开始会话」，也可以通过单独的「启动 SkyType」捷径发起前台连接。

## 第一次使用

1. 在 Shadowrocket 中启用「包含路由 10.7.0.1/32」，保持 VPN 连接、Wi-Fi 开启和 iPhone 解锁。这一版只验证已有的本机回环，验证失败时不会自动添加或切换 VPN。
2. 打开 SkyType，在 ChatGPT 页面完成登录。按「设置手机控制」的提示允许本地网络访问，在「设置 → 隐私与安全性 → 开发者模式」中批准这台手机上的 SkyType 配对。按需开启通知。
3. 在「设置 → 操作按钮 → 快捷指令 → 选取快捷指令」里搜索 SkyType，选「给 Skydive 发指令」。另一个「启动 SkyType」用于打开应用并发起共享。
4. 若操作按钮列表没有显示 App 提供的操作，请在「快捷指令」中新建一条指令，先加「询问输入」并选择「文本」，再加 SkyType 的「给 Skydive 发指令」，将「文字指令」参数设为上一步的结果。让操作按钮执行这条快捷指令。

## 每次会话

- 开始前可选麦克风，默认关闭。无需系统录屏弹窗。使用操作按钮提交指令或手动按「开始会话」后，应用会通过已配对的开发者服务从本机获取连续截图，与 OpenAI 共享整个屏幕、可见通知、提交的文字以及选择开启时的麦克风音频。请留意屏幕内容，打开敏感页面前先停止。
- 在应用内也可用下方输入框发指令。每条指令最多 4000 个 UTF-8 字节。发送到其他 App 的长文本或非 ASCII 文字可能替换剪贴板。
- 操作按钮发起的文字会话使用 iOS 27 的 [LongRunningIntent](https://developer.apple.com/documentation/appintents/longrunningintent)。应用内发起的会话使用持续后台任务。两者均使用系统实时活动。展开灵动岛查看摘要，完整内容在应用内。显示位置、字数、更新时机和后台执行受系统调度影响。默认共享上限 30 分钟，开始前可改为 5、15、30 或 60 分钟。需切换麦克风时停止会话并重新选择。
- 暂停会停止共享并使旧的回复入口失效。点击「停止」终止会话。系统取消后台任务也会结束该会话。使用时请保持手机解锁。
- 如需回退，先停止会话，在「设置 → 操作按钮」中重新选回原功能。TestFlight 版 SkyPhone 的登录、配对和手机上原有的其他 App 均独立。

## 操作按钮和通知键盘

- 灵动岛显示答复摘要。操作按钮、应用内输入框和通知回复都能向当前会话发指令。旧通知不会启动新会话。
- 114 移除了连接及重连时的常驻虚拟键盘。App 需要向手机输入文字时，使用原有的 Indigo 通道分别发送按下和松开事件，支持组合键和粘贴。手机端的中文输入法仍由 iOS 管理。
- 如果只出现光标，先结束 iPhone 镜像并断开外接键盘，再在真机的「备忘录」空白页和通知回复中分别试一下。更新前的通知不能用于新会话，请用新通知重试。

## 从源码构建

本地包显示为 SkyType 0.30.0（116）。构建号应使用纯数字。构建脚本会在编译前后用 DeviceHub 的实际版本校验器检查，避免因元数据无效而中断初始化。

使用 Apple Silicon Mac、Xcode 27.3、XcodeGen、Git、Python 3、ripgrep 和 rustup。在项目根目录执行以下命令。APP_ID 应为你自己的描述文件覆盖的 Bundle ID。

```bash
export RUSTUP_TOOLCHAIN=1.95.0
rustup toolchain install 1.95.0 --profile minimal --target aarch64-apple-ios,aarch64-apple-ios-sim
python3 Scripts/bootstrap.py
bash Scripts/build-glide-pairing.sh
export APP_ID=com.example.skytype
bash Scripts/build-skytype.sh
swift test
bash Scripts/test-skytype.sh
bash Scripts/test-command-launch.sh
bash Scripts/test-skytype-background.sh
bash Scripts/test-reconnect.sh
```

编译产物在 `.build/DerivedData/Build/Products/Release-iphoneos/CellUseDemo.app`。默认构建仅含主程序和 WebRTC，使用前需用对应的签名身份签署嵌入的框架和 App，并在主包中嵌入匹配的描述文件。使用本机 Xcode 工具链构建时，脚本仅为本次构建启用了项目锁定的 Swift 宏。可选的 `WITH_ACTIVITY_EXTENSION=1` 构建会包含原版 WidgetKit 扩展，需要为 `APP_ID.activity` 准备单独的描述文件。源码包不含私钥、签名口令、配置文件、用户登录信息和任何配对记录。
