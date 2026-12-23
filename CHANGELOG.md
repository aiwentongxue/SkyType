# Changelog

## SkyType 0.30.0（119）

- 修正语音快捷指令在后台重复激活音频时出现的 OSStatus 560557684。按键唤起后只启动一次音频设备，等会话就绪再传送声音。
- 连接过程中取消或锁屏会释放麦克风。后台语音失败时显示中文提示。

## SkyType 0.30.0（118）

- 标准版的「给 Skydive 发指令」和「启动 SkyType」支持在当前 App 发起连续语音会话。首次确认共享，灵动岛显示进度并可停止。可在设置中关闭「语音时留在当前 App」，恢复前台启动。
- 首页可直接选择「文字优先」或「语音优先」。蓝色对勾显示已保存的快捷指令偏好，与设置页同步。
- 将手动启动的麦克风开关改名为「手动开麦」，与操作按钮选项分行显示。升级保留 117 的选择。

## SkyType 0.30.0（117）

- 新增「快捷指令唤起方式」。默认文字优先，语音优先会进入前台并使用麦克风。已有操作按钮绑定可沿用，手动开麦选项独立。
- 补齐设置、登录、设备配对、权限、设备检测、用量与历史、通知、实时活动和错误提示的中文文案。
- 设置、手机控制和本机回环失败提示中加入[小火箭设置指南](Docs/shadowrocket-zh.md)。
- 标准版保留 iOS 27 的手机端配对和后台文字启动。新增最低部署版本为 iOS 17 的[实验兼容版](Docs/ios-compat-zh.md)，需要本机 WebDriverAgent，旧版系统真机测试待完成。

## SkyType 0.30.0（116）

- 长按操作按钮输入中文指令。麦克风关闭时可在当前 App 后台启动文字会话，已有会话会继续使用。
- 支持在通知里回复、通过灵动岛查看摘要和停止共享。
- 使用已有的本机回环路由，保留 Shadowrocket 连接。修复了虚拟键盘影响系统输入法的问题。

## Upstream cell-use history

## 0.1.0-alpha.2

- Optional `CellUseTunnel` SwiftPM product with an embedded packet-tunnel provider
  and host connection controller.
- App-extension template, signing entitlements and standalone iOS host example
  for developers bundling the connection inside their own apps.
- IPv4 route validation, packet checksum/payload tests and unsigned iOS
  app/extension build checks.

## 0.1.0-alpha.1

Initial developer preview, derived from Phone Probe build 20.

- Root `CellUse` Swift package: observation/action protocol, ordered runner,
  bounded input delivery, replay/freshness checks and redacted diagnostics.
- Separate `CellUseRuntime` Apple adapter with native session ownership checks,
  cancellation, screenshots and tap/swipe/US-ASCII input.
- Reference iOS app branded cell-use (build 21), including local VPN routing,
  pairing, ordinary/continued background work and scripted experiments.
- Pinned, checksum-verified DeviceHub/idevice transport patches and build scripts.
- Apache-2.0 original source, retained upstream notices, setup and integration docs.
