# SkyType

在 iPhone 上长按操作按钮，用中文指令让 Skydive 操作手机。在 SkyType 首页「快捷指令」一行直接切换「文字优先」或「语音优先」，蓝色对勾表示当前选择。原来的「给 Skydive 发指令」绑定可以继续使用。

**当前版本为 0.30.0（119）。** 标准版需要 iOS 27 及以上。另有最低部署版本为 iOS 17 的[实验兼容版](Docs/ios-compat-zh.md)，需要 Mac 和 WebDriverAgent，尚未在旧版 iOS 真机上验证。标准版提供未签名 IPA，可用自己的开发者证书签名安装。SkyType 是独立的第三方客户端，需要有 Skydive 访问权限的 ChatGPT 账号。

**[下载 SkyType 119 未签名 IPA](https://github.com/aiwentongxue/SkyType/releases/download/v0.30.0-119/SkyType-119-unsigned.ipa)** · [自行签名安装](SKYTYPE.md#自行签名安装) · [发布说明与校验值](https://github.com/aiwentongxue/SkyType/releases/tag/v0.30.0-119)

## 标准版快速上手

1. 按[签名步骤](SKYTYPE.md#自行签名安装)安装 IPA，或[从源码构建](SKYTYPE.md#从源码构建)。开启开发者模式，连接 Wi-Fi。按[小火箭设置指南](Docs/shadowrocket-zh.md)在 Shadowrocket 启用「包含路由 10.7.0.1/32」并连接。SkyType 复用现有路由，检测失败时不会自行切换 VPN。
2. 首次打开 SkyType，登录 ChatGPT，按「设置手机控制」完成配对，允许本地网络、通知和实时活动。
3. 在「设置 → 操作按钮 → 快捷指令」中选择「给 Skydive 发指令」。让「文字指令」参数留空。保持手机解锁，先用默认的「文字优先」测试。
4. 打开计算器，长按操作按钮，输入「在当前计算器计算 37×24 并回复」。看到 888 后，长按新通知并选择「回复」，输入「再加 12 并回复」。结果应为 900。
5. 展开灵动岛查看回复摘要，点停止按钮结束共享。也可以在通知里选「停止会话」。

想用连续语音时，先停止当前会话，在首页选「语音优先」并确认。在「设置 → 快捷指令唤起方式」保留「语音时留在当前 App」开启。允许麦克风和实时活动后，在计算器里长按操作按钮，首次按提示确认共享。等灵动岛显示「正在聆听」再说话，后续指令可直接说。关闭该选项可恢复前台启动。

预填文字和通知回复始终走文字通道。首页「手动开麦」只影响点「开始会话」时的模式。

> [!IMPORTANT]
> 会话期间，OpenAI 将收到屏幕、可见通知和指令，并可通过 Skydive 操作手机。语音会话还会持续共享麦克风声音。SkyType 通过已配对的开发者服务获取连续截图，开始时没有系统录屏弹窗。查看密码或其他敏感内容前，请先停止会话。

[使用说明](SKYTYPE.md)包含快捷指令绑定、通知回复、键盘排查和会话时限。文档中列出了从源码构建及运行测试所需的命令。

## 项目来源

SkyType 基于 [SkyPhone 0.30.0（113）](https://github.com/anandx/skydive-ios/tree/9e2857a45c24157e200f657052a82d36a653fafa) 开发，沿用 cell-use 的设备控制能力。此版本增加了中文文字指令、后台启动、通知回复和麦克风开关，并调整了键盘输入、实时活动和外部 VPN 连接。上游 SDK 的技术资料保留在 [Docs](Docs/README.md)。

代码采用 [Apache License 2.0](LICENSE)。上游署名见 [NOTICE](NOTICE)。第三方依赖、图标和商标的许可说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和 [Licenses](Licenses)。
