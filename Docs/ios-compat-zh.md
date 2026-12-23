# SkyType 系统兼容性与测试方法

**推荐 iOS 27 及以上使用标准版。** 原有独立配对使用 Device Hub 的网络配对能力。苹果在 [Xcode 27 发行说明](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes)中列出了对设备系统的要求。文字快捷指令在其他应用上直接建立会话还依赖 [LongRunningIntent](https://developer.apple.com/documentation/appintents/longrunningintent)。仅降低标准版的部署版本无法补齐这些接口。

| 能力 | 标准版 iOS 27+ | 实验兼容版 iOS 26 | 实验兼容版 iOS 17、18 |
| --- | --- | --- | --- |
| 获取画面与控制 | 手机上的已配对服务 | Xcode 运行 WebDriverAgent | 同左 |
| 运行时需要 Mac | 配对完成后不需要 | 需要保持测试运行 | 同左 |
| 新建文字会话 | 可在当前 App 启动 | 先切到 SkyType 建立会话 | 同左 |
| 新建语音会话 | 允许麦克风和实时活动后可选留在当前 App | 先切到 SkyType 建立会话 | 同左 |
| 语音优先、中文文字、通知回复、会话上限 | 支持 | 保留 | 保留 |
| 系统实时活动、后台运行 | 快捷指令或持续处理任务 | 可申请持续处理任务 | 无持续处理任务，文字模式只有系统给出的短暂后台时间 |
| Shadowrocket 本机回环 | 需要现有可用回环 | 无需改代理设置 | 同左 |
| 操作方式 | 原生手势、配对服务启动应用和文字输入 | 竖屏截图、点击、滑动、长按、输入和返回主屏幕 | 同左 |

表中列出构建目标和代码支持范围。兼容版已做 arm64 构建和模拟服务测试，尚未在旧系统手机上验证完整会话。iOS 26 开始支持苹果的 [BGContinuedProcessingTask](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask)，具体运行时长由系统调度。iOS 17、18 上的文字模式无法保证跨 App 长时间执行，语音模式依赖真实音频会话。两种模式都会显示共享状态，均可在应用内停止。没有实体操作按钮的机型可以将快捷指令添加到主屏幕。

兼容版只使用同一台手机的地址 127.0.0.1。截图按需解码，复杂拖动会合并成一次手势，连续拖动、横屏和多任务窗口不在本次支持范围内。语音或文字指令仍需要互联网和有 Skydive 权限的账号。

## 准备兼容版

1. 准备支持目标 iOS 版本的 Mac、Xcode、数据线和可为目标设备签名的开发者账号。SkyType 兼容版和测试运行器需要各自独立的 Bundle ID。不同手机需要各自有权安装的描述文件。
2. 若从源码构建，使用 Xcode 27.3 和 XcodeGen，执行下面的命令。替换示例 ID。这个目标不编译 Device Hub、Rust、VPN 扩展或小组件。

   ~~~bash
   export APP_ID=com.example.skytype.compat
   bash Scripts/build-skytype-compat.sh
   bash Scripts/test-skytype-compat.sh
   ~~~

   构建结果在 .build/CompatDerivedData/Build/Products/Release-iphoneos/SkyTypeCompat.app。请对 WebRTC 框架和应用进行签名。也可打开 SkyTypeCompat.xcodeproj，在 Signing & Capabilities 中选择个人开发团队和独立的标识符，再运行到自己的设备。
3. 用数据线连接自己的 iPhone，解锁、信任 Mac 并按系统要求打开开发者模式。获取 [Appium 的 WebDriverAgent](https://github.com/appium/WebDriverAgent)，用 Xcode 打开 WebDriverAgent.xcodeproj。选择 WebDriverAgentRunner 方案和这台手机，在签名设置中给运行器指定开发团队和独立的 Bundle ID。
4. 在 Product → Scheme → Edit Scheme → Test → Arguments → Environment Variables 添加下表两行，勾选启用。若测试沿用 Run 动作的参数，请在 Run 下添加，或取消参数继承再填入。

   | 变量名 | 值 |
   | --- | --- |
   | USE_IP | 127.0.0.1 |
   | USE_PORT | 8100 |

   请使用支持 [USE_IP 绑定](https://github.com/appium/WebDriverAgent/blob/master/WebDriverAgentLib/Utilities/FBConfiguration.m)且[截图广播与 HTTP 服务都采用该地址](https://github.com/appium/WebDriverAgent/blob/master/WebDriverAgentLib/Routing/FBWebServer.m)的版本。测试服务拥有屏幕和输入权限，切勿将它暴露到局域网或公网。
5. 在 Xcode 按 ⌘U，查看测试日志，确认服务在 127.0.0.1 和 8100 端口运行。若显示其他地址，请先按 ⌘. 停止，再检查环境变量。不要与正在运行的 Appium 测试共享同一个服务。
6. 保持解锁、正向竖屏，退出 iPhone 镜像。打开「SkyType 兼容版 → 设置手机控制 → 检测本机连接」，通过后点「完成设置」。在设置中点「测试手机控制」，再点「开始测试」。观察测试目标是否收到点击。
7. 完成 ChatGPT 登录和通知设置后，长按操作按钮或运行「给 Skydive 发指令」。先在计算器验证 37×24，再尝试通知追问。准备输入密码或查看敏感信息前停止共享。
8. 在 SkyType 中停止会话。测试结束后还需在 Xcode 按 ⌘. 关闭测试运行器。SkyType 只结束自己创建的会话，已有的其他测试会话会被拒绝接管。

如果本机连接失败，请确认服务运行在同一台 iPhone 上。Mac 端转发到电脑的端口无法代替手机端本地监听。手机锁屏、方向变化、服务断开或会话不匹配会导致本次控制停止。修复后重新开始，未送达的操作不会自动重放。

若已同时构建两个版本，执行 `python3 Scripts/check-skytype-apps.py` 可核对实际二进制最低系统版本、内嵌框架、快捷指令参数和网络例外。
