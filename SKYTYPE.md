# SkyType 119

基于 [SkyPhone 0.30.0 (113)](https://github.com/anandx/skydive-ios/tree/9e2857a45c24157e200f657052a82d36a653fafa)。保留上游许可文件和第三方声明，新增中文指令输入、快捷指令、通知回复、麦克风开关和系统实时活动。包名、登录和配对记录均独立于 TestFlight 版本。

## 选择版本

- **iOS 27 及以上使用标准版。** 配对完成后独立运行，可复用小火箭。下文以标准版为例。首次使用前查看[小火箭详细设置和故障排查](Docs/shadowrocket-zh.md)。
- **iOS 17、18、26 可尝试实验兼容版。** 需在 Mac 上用 Xcode 启动 WebDriverAgent 并保持运行，打开新会话会进入 SkyType。iOS 17、18 只能短时在后台处理文字任务。详细步骤和已知限制见[旧系统适配说明](Docs/ios-compat-zh.md)。

## 自行签名安装

1. 从 [SkyType 119 发布页](https://github.com/aiwentongxue/SkyType/releases/tag/v0.30.0-119) 下载 `SkyType-119-unsigned.ipa` 和 `SHA256SUMS`。这是 iOS 27 及以上的标准版，安装前需自行签名。将两份文件放在同一目录，在 Mac 终端进入该目录，运行 `shasum -a 256 -c SHA256SUMS`，确认显示 OK。
2. 在本地签名工具中导入 IPA，选择自己的签名证书、私钥及覆盖目标设备和 App ID 的描述文件。请勿将私钥或密码上传到仓库或发给他人。
3. 为 SkyType 单独保留一个 Bundle ID。包内默认值为 `dev.aiwentongxue.skytype`。如需改为自己的 ID，请在签名前同步修改主程序 Info.plist 中的下列字段。例如使用 `com.example.skytype` 时，保留各项后缀和星号。

   | 字段 | 示例值 |
   | --- | --- |
   | CFBundleIdentifier | `com.example.skytype` |
   | BGTaskSchedulerPermittedIdentifiers 第一项 | `com.example.skytype.probe.*` |
   | CFBundleURLTypes 第一项的 CFBundleURLName | `com.example.skytype.reply` |

   保留 URL Scheme `skytype-local`。如果另一个 App 已在使用描述文件指定的 ID，请换用独立的描述文件，避免覆盖。签名工具若无法同步修改这些字段，可改用下文的源码构建方式。
4. 确保签名工具会签署内嵌的 WebRTC.framework，再签署主程序，并嵌入匹配的描述文件。按描述文件允许的权限签名。此包使用系统实时活动并复用现有 VPN，不含 VPN 和小组件扩展。
5. 安装签好的 IPA，在 iPhone 上按提示开启开发者模式。首次使用按下文「第一次使用」完成配对和登录。升级请沿用同一团队和 Bundle ID。

## 选择快捷指令唤起方式

在 SkyType 首页「开始会话」上方有两行设置。

- **快捷指令** 决定长按操作按钮后的输入方式。点「语音优先」后确认「使用语音优先」，看到蓝色对勾才表示已选中。改回打字时点「文字优先」。也可以在右上角齿轮 →「快捷指令唤起方式」更改，两个入口同步。
- **手动开麦** 只影响在首页点「开始会话」启动的会话。右侧时长限制适用于两种唤起方式。例如「手动开麦」开着、上面勾选「文字优先」，按操作按钮仍然是静音文字模式。

使用已绑定的「给 Skydive 发指令」，把「文字指令」留空。设置会保存在本机，新会话采用新选择。

| 偏好 | 暂无会话 | 会话正在进行 |
| --- | --- | --- |
| 文字优先（默认） | 系统弹出键盘，提交后在后台开始静音文字会话 | 打字发送到当前会话 |
| 语音优先 | 默认在当前 App 请求语音会话，首次确认共享。看到「正在聆听」后说话 | 语音会话可直接继续说。文字会话仍弹出输入框，不自动开启录音 |

切换已开始的会话模式需要先停止再唤起。预填文字或由其他操作传入的文字一律按文本处理，新建时会请你确认。通知回复始终发送文字。「启动 SkyType」不会询问文字，语音优先时也支持留在当前 App。

## 在当前 App 里使用操作按钮

已登录、配对并绑定「给 Skydive 发指令」的用户可沿用原绑定。保持手机解锁、Wi-Fi 和 Shadowrocket 连接。请允许通知和实时活动。

### 连续语音

1. 在首页选「语音优先」并确认。打开「设置 → 快捷指令唤起方式」，确认「语音时留在当前 App」已开启。升级会保留之前的偏好。
2. 如果还没允许麦克风，先在「设置 → 测试麦克风」中完成授权和本机测试。没有麦克风或实时活动权限时，快捷指令会打开 SkyType。
3. 打开计算器，长按操作按钮。首次在其他 App 启动时会询问是否允许共享麦克风、屏幕和可见通知。取消后不会开始会话。确认后，后续长按可直接启动。改用文字优先或关闭「语音时留在当前 App」会清除这次确认。
4. 展开灵动岛，看到「正在聆听」后说「在当前计算器计算 37 乘 24 并回复」。得到 888 后直接说「再加 12 并回复」，无需再次按键。看到 900 后在灵动岛点停止。说完一条指令后，麦克风仍会共享到暂停或结束会话为止。
5. 若仍跳转，先检查绑定的快捷指令中是否另有「打开 App」或「询问输入」步骤。若系统拒绝后台开麦，可关闭「语音时留在当前 App」恢复前台启动。

### 文字输入

1. 在计算器或主屏幕长按操作按钮，输入「用计算器计算 37×24 并回复」。取消或提交空白内容不会开始共享。
2. 没有会话时，文字模式在后台连接并自动发送。连接完成后，指令指定的 App 可能会打开。例如在主屏幕提交上面的指令，最终会打开计算器。你可以在通知和灵动岛查看回复。
3. 已经连接时，可再长按按钮输入「再加 12 并回复」，或长按答复通知点「回复」。命令发给当前会话，保留上下文。
4. 点系统实时活动的停止按钮或通知里的「停止会话」结束共享。也可以打开 SkyType 查看会话或停止。手动暂停后请在 App 内点「继续」。

文字模式下，提交指令即开始与 OpenAI 共享当前手机屏幕、可见通知和文字。需要进入敏感页面前请先停止。预填指令的自动化在新建会话前会请求确认。

如果后台任务被 iOS 拒绝、取消或过期，请先核对手机状态。程序不会把旧指令重发给下一次会话。可以手动打开 SkyType 使用「开始会话」。

## 第一次使用

1. 在 Shadowrocket 中启用「包含路由 10.7.0.1/32」，保持 VPN 连接、Wi-Fi 开启和 iPhone 解锁。这一版只验证已有的本机回环，验证失败时不会自动添加或切换 VPN。
2. 打开 SkyType，在 ChatGPT 页面完成登录。按「设置手机控制」的提示允许本地网络访问，在「设置 → 隐私与安全性 → 开发者模式」中批准这台手机上的 SkyType 配对。按需开启通知。
3. 在「设置 → 操作按钮 → 快捷指令 → 选取快捷指令」里搜索 SkyType，选「给 Skydive 发指令」。另一个「启动 SkyType」用于直接开始会话。
4. 若操作按钮列表没有显示 App 提供的操作，请在「快捷指令」中新建一条指令，添加 SkyType 的「给 Skydive 发指令」并留空参数，让操作按钮执行这条快捷指令。要保留语音和文字切换能力，请移除旧快捷指令中单独的「询问输入」步骤。没有操作按钮时，可以将这条快捷指令添加到主屏幕。

## 每次会话

- 开始前可选麦克风，默认关闭。无需系统录屏弹窗。使用操作按钮提交指令或手动按「开始会话」后，应用会通过已配对的开发者服务从本机获取连续截图，与 OpenAI 共享整个屏幕、可见通知、提交的文字以及选择开启时的麦克风音频。请留意屏幕内容，打开敏感页面前先停止。
- 在应用内也可用下方输入框发指令。每条指令最多 4000 个 UTF-8 字节。发送到其他 App 的长文本或非 ASCII 文字可能替换剪贴板。
- 标准版在当前 App 启动会话时使用 iOS 27 的 [LongRunningIntent](https://developer.apple.com/documentation/appintents/longrunningintent)。连续语音还使用 [AudioRecordingIntent](https://developer.apple.com/documentation/appintents/audiorecordingintent)，录音期间需保持实时活动。应用内发起的会话使用持续后台任务。展开灵动岛查看摘要，完整内容在应用内。显示位置、字数、更新时机和后台执行受系统调度影响。默认共享上限 30 分钟，开始前可改为 5、15、30 或 60 分钟。需切换麦克风时停止会话并重新选择。
- 暂停会停止共享并使旧的回复入口失效。点击「停止」终止会话。系统取消后台任务也会结束该会话。使用时请保持手机解锁。
- 如需回退，先停止会话，在「设置 → 操作按钮」中重新选回原功能。TestFlight 版 SkyPhone 的登录、配对和手机上原有的其他 App 均独立。

## 操作按钮和通知键盘

- 灵动岛显示答复摘要。操作按钮、应用内输入框和通知回复都能向当前会话发指令。旧通知不会启动新会话。
- 114 移除了连接及重连时的常驻虚拟键盘。App 需要向手机输入文字时，使用原有的 Indigo 通道分别发送按下和松开事件，支持组合键和粘贴。手机端的中文输入法仍由 iOS 管理。
- 如果只出现光标，先结束 iPhone 镜像并断开外接键盘，再在真机的「备忘录」空白页和通知回复中分别试一下。更新前的通知不能用于新会话，请用新通知重试。

## 更新和回退

更新前先停止会话，使用原来的团队、App ID 和描述文件覆盖安装，保留当前登录和配对记录。给 GestaltX 等其他应用签名时请使用独立的 App ID，同一标识符会造成覆盖。使用同一 App ID 的历史版本回退前请保存重要数据。

## 从源码构建

本地包显示为 SkyType 0.30.0（119）。构建号应使用纯数字。构建脚本会在编译前后用 DeviceHub 的实际版本校验器检查，避免因元数据无效而中断初始化。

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
bash Scripts/test-skytype-input.sh
bash Scripts/test-reconnect.sh
bash Scripts/test-login.sh
bash Scripts/test-skytype-compat.sh
```

编译产物在 `.build/DerivedData/Build/Products/Release-iphoneos/CellUseDemo.app`。默认构建仅含主程序和 WebRTC，使用前需用对应的签名身份签署嵌入的框架和 App，并在主包中嵌入匹配的描述文件。使用本机 Xcode 工具链构建时，脚本仅为本次构建启用了项目锁定的 Swift 宏。可选的 `WITH_ACTIVITY_EXTENSION=1` 构建会包含原版 WidgetKit 扩展，需要为 `APP_ID.activity` 准备单独的描述文件。源码包不含私钥、签名口令、配置文件、用户登录信息和任何配对记录。
