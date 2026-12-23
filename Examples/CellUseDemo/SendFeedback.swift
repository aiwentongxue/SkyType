import SwiftUI

struct SendFeedback: View {
    let endpoint: URL
    let pairingSummary: String?
    var diagnostics = false
    @State private var includePairing = false

    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var email = ""
    @State private var submissionID = UUID()
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?

    static var endpoint: URL? {
        guard Bundle.main.object(forInfoDictionaryKey: "SkyPhoneFeedbackEnabled") as? String == "YES" else { return nil }
        return URL(string: "https://skyphone.anandxyz.chatgpt.site/api/feedback")
    }

    private var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var report: String {
        guard (diagnostics || includePairing), let pairingSummary else { return trimmedMessage }
        if trimmedMessage.isEmpty { return pairingSummary }
        return trimmedMessage + "\n\n" + pairingSummary
    }

    var body: some View {
        Form {
            if diagnostics, let pairingSummary {
                Section {
                    Text(pairingSummary).font(.footnote)
                } header: {
                    Text("将要发送的设置信息")
                } footer: {
                    Text("包含设置耗时与设备软件信息，不包含验证码或画面。请勿填写密码或配对码。")
                }
            }
            Section(diagnostics ? "补充反馈（可选）" : "反馈") {
                TextEditor(text: $message)
                    .frame(minHeight: 120)
                    .accessibilityLabel("反馈")
            }
            if !diagnostics, let pairingSummary {
                Section {
                    Toggle("附加设置信息", isOn: $includePairing)
                } footer: {
                    Text(pairingSummary)
                }
            }
            Section {
                TextField("回复邮箱（可选）", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("如需回复，请留下电子邮箱。")
            }
            Section {
                Button {
                    sending = true
                    Task { await submit() }
                } label: {
                    if sending {
                        ProgressView("正在发送…")
                    } else {
                        Text(diagnostics ? "发送设置报告" : "发送反馈")
                    }
                }
                .disabled(report.isEmpty)
                if let error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(sending)
        .navigationBarBackButtonHidden(sending)
        .navigationTitle(diagnostics ? "检查设置报告" : "发送反馈")
        .onChange(of: message) { submissionID = UUID() }
        .onChange(of: includePairing) { submissionID = UUID() }
        .onChange(of: email) { submissionID = UUID() }
        .alert("反馈已发送", isPresented: $sent) {
            Button("完成") { dismiss() }
        }
    }

    private func submit() async {
        defer { sending = false }
        error = nil
        guard report.utf16.count <= 4000 else {
            error = "反馈内容请控制在 4000 字以内。"
            return
        }
        let payload = Submission(
            id: submissionID.uuidString,
            message: report,
            email: trimmedEmail,
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        )
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard response is HTTPURLResponse else {
                error = "发送失败，请重试。"
                return
            }
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.ok {
                sent = true
            } else {
                error = switch result.error {
                case "invalid_email": "请输入有效的电子邮箱或留空。"
                case "rate_limited": "反馈服务繁忙，请稍后再试。"
                default: "发送失败，请重试。"
                }
            }
        } catch {
            self.error = "发送失败，请重试。"
        }
    }

    private struct Submission: Encodable {
        let id: String
        let message: String
        let email: String
        let version: String
        let build: String
    }

    private struct Receipt: Decodable {
        let ok: Bool
        let error: String?
    }
}
