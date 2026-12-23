import SwiftUI
import UserNotifications

struct NotificationSetup: View {
    let finish: () -> Void
    @State private var requesting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bannerArrived = false

    var body: some View {
        ScrollView {
            VStack(spacing:24) {
                example
                VStack(spacing:12) {
                    Text("需要你帮忙 👋")
                        .font(.largeTitle.bold()).tracking(-0.7).accessibilityAddTraits(.isHeader)
                    Text("允许通知后，可以在其他 App 中长按回复通知，直接给 Skydive 发送中文指令或停止会话。")
                        .foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .multilineTextAlignment(.center).padding(.horizontal,12)
            }.frame(maxWidth:480).padding(24).frame(maxWidth:.infinity)
        }
        .safeAreaInset(edge:.bottom) {
            Button {
                requesting = true
                Task {
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                    finish()
                }
            } label: {
                Text("继续").font(.headline).frame(maxWidth:.infinity,minHeight:56)
                    .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
            }
            .disabled(requesting).frame(maxWidth:480).padding(.horizontal,24).padding(.vertical,12)
        }
        .navigationTitle("通知").navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(requesting)
    }

    private var example: some View {
        let visible = reduceMotion || bannerArrived
        return VStack(spacing:14) {
            HStack(spacing:12) {
                Image("SkydiveIcon").resizable().frame(width:42,height:42)
                    .clipShape(RoundedRectangle(cornerRadius:10)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(SessionActivity.alertTitle(for:.help)).font(.subheadline.bold())
                        Spacer(minLength:4)
                        Text("现在").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("需要先登录这个 App。请登录后让我继续操作。")
                        .font(.subheadline)
                }.fixedSize(horizontal:false,vertical:true)
            }
            .padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.16),radius:10,y:5)
            .accessibilityElement(children:.combine)
            .visualEffect { content, geometry in
                content.offset(y:visible ? 0 : -geometry.size.height - 64)
            }
            Text("通知示例").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal,12).padding(.vertical,42)
        .background { Image("LaunchSky").resizable().scaledToFill() }
        .clipShape(RoundedRectangle(cornerRadius:32))
        .task {
            guard !bannerArrived else { return }
            if reduceMotion { bannerArrived = true; return }
            // Let the setup screen settle before the example arrives.
            do { try await Task.sleep(for:.milliseconds(550)) } catch { return }
            withAnimation(.spring(duration:0.55,bounce:0.2)) { bannerArrived = true }
        }
    }
}

extension View {
    func notificationExplanation(isPresented: Binding<Bool>, onContinue: @escaping () -> Void) -> some View {
        alert("在 SkyType 需要协助时接收通知", isPresented:isPresented) {
            Button("继续", action:onContinue)
        } message: {
            Text("遇到无法完成的任务或需要你协助时，即使你在其他 App 里，SkyType 也能及时通知你。")
        }
    }
}

struct SessionNotifications: View {
    static let preference = "skyphone.alwaysNotify"
    private static let testNotificationID = "skyphone-test"
    static var preferred: Bool { UserDefaults.standard.object(forKey:preference) as? Bool ?? true }

    static func canShowBanner(_ settings: UNNotificationSettings) -> Bool {
        settings.authorizationStatus == .authorized && settings.alertSetting == .enabled && settings.alertStyle != .none
    }

    @AppStorage(Self.preference) private var enabled = true
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var explainNotifications = false
    @State private var pendingTest = false
    @State private var blocked = false
    @State private var requestID: UUID?
    @State private var message = ""
    @State private var testNeedsCheck = false

    var body: some View {
        List {
            Section {
                Toggle("会话通知", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        if value { request(test:false) }
                        else { enabled = false }
                    }
                ))
                Button("发送测试通知") { request(test:true) }
                if !message.isEmpty { Text(message).font(.subheadline) }
            } footer: {
                Text("通知中心仅保留最新的回复或协助请求。回到 SkyType 或会话结束时会自动清除。锁定屏幕上可能显示预览。关闭后仅使用实时活动提示。")
            }
            .disabled(requestID != nil)
            .task(id:requestID) {
                guard let id = requestID else { return }
                do { try await Task.sleep(for:.seconds(15)) } catch { return }
                guard requestID == id else { return }
                requestID = nil
                message = "正在等待系统响应，请检查通知权限后重试。"
                blocked = true
            }
            if blocked {
                Section {
                    Button("打开通知设置") {
                        if let url = URL(string:UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                } header: {
                    Text("请在系统设置中允许通知并开启横幅。")
                }
            }
        }
        .notificationExplanation(isPresented:$explainNotifications) {
            request(test:pendingTest, explained:true)
        }
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:phase) {
            guard phase == .active else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard !Task.isCancelled else { return }
            blocked = settings.authorizationStatus != .notDetermined && !Self.canShowBanner(settings)
            guard testNeedsCheck else { return }
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled, !pending.contains(where: { $0.identifier == Self.testNotificationID }) else { return }
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled, requestID == nil else { return }
            testNeedsCheck = false
            if delivered.contains(where: { $0.request.identifier == Self.testNotificationID }) {
                message = "测试通知已送达通知中心。若未看到横幅，请检查「设置 → 专注模式 → 当前模式 → App」是否允许 SkyType。"
            } else {
                message = "通知中心未找到测试通知。可关闭「会话通知」，改用实时活动提示。"
            }
        }
    }

    private func request(test: Bool, explained: Bool = false) {
        let id = UUID()
        requestID = id
        message = ""
        testNeedsCheck = false
        Task {
            defer { if requestID == id { requestID = nil } }
            let center = UNUserNotificationCenter.current()
            do {
                if !explained {
                    let current = await center.notificationSettings()
                    guard requestID == id else { return }
                    if current.authorizationStatus == .notDetermined {
                        pendingTest = test
                        explainNotifications = true
                        return
                    }
                }
                let allowed = try await center.requestAuthorization(options:[.alert,.sound])
                let settings = await center.notificationSettings()
                guard requestID == id else { return }
                blocked = !allowed || !Self.canShowBanner(settings)
                guard !blocked else { return }
                guard test else { enabled = true; return }
                let content = UNMutableNotificationContent()
                content.interruptionLevel = .timeSensitive
                content.title = "SkyType"
                content.body = "通知接收正常。"
                content.sound = nil
                center.removeDeliveredNotifications(withIdentifiers:[Self.testNotificationID])
                try await center.add(UNNotificationRequest(
                    identifier:Self.testNotificationID, content:content,
                    trigger:UNTimeIntervalNotificationTrigger(timeInterval:5,repeats:false)
                ))
                guard requestID == id else { return }
                testNeedsCheck = true
                message = "请现在切换到其他 App，5 秒后将发送测试通知。"
            } catch {
                guard requestID == id else { return }
                message = "无法设置通知，请重试。"
            }
        }
    }
}
