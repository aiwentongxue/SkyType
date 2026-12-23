import Foundation

// Plain text only. Only the bounded preview goes into a Live Activity.
// Never pass these strings to input delivery or the diagnostic recorder.
struct SessionNote: Codable, Hashable, Sendable {
    enum Kind: String, Codable { case progress, reply, help, done }
    let kind: Kind
    let text: String

    init?(_ kind: Kind, _ raw: String?) {
        guard let raw else { return nil }
        let clean = String(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        self.kind = kind
        text = kind == .progress ? Self.clip(clean,bytes:240) : clean
    }

    private static func clip(_ value:String,bytes:Int) -> String {
        guard value.utf8.count > bytes else { return value }
        var result = ""
        for character in value {
            if result.utf8.count + character.utf8.count > bytes - 3 { break }
            result.append(character)
        }
        return result + "…"
    }

    // Processing text changes several times during a command. Keep it in-app
    // so the system does not animate the compact activity for every step.
    var showsInLiveActivity: Bool { kind != .progress }

    var needsAlert: Bool {
        kind == .reply || kind == .help
    }

    var preview: SessionNote {
        let compact = text.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        return SessionNote(kind,Self.clip(compact,bytes:240)) ?? self
    }

    func appending(_ fragment: SessionNote) -> SessionNote {
        guard fragment.text != text else { return self }
        return SessionNote(kind,text + "\n" + fragment.text) ?? self
    }

    static func ink(_ body: [String:Any]) -> SessionNote? {
        guard body["type"] as? String == "computer.ink" else { return nil }
        let ink = body["ink"] as? [String:Any] ?? body
        guard let tool = (ink["tool"] ?? body["tool"]) as? String,
              tool.caseInsensitiveCompare("text1") == .orderedSame
                  || tool.caseInsensitiveCompare("text") == .orderedSame else { return nil }
        guard let reply = SessionNote(.reply,(ink["text"] ?? body["text"]) as? String) else { return nil }
        for (prefix,kind) in [("[done]",Kind.done),("[help]",.help)] where reply.text.lowercased().hasPrefix(prefix) {
            return SessionNote(kind,String(reply.text.dropFirst(prefix.count)))
        }
        return reply
    }

    static func label(_ event: [String:Any]) -> SessionNote? {
        guard event["type"] as? String == "computer.label.updated" else { return nil }
        return SessionNote(.progress,event["title"] as? String)
    }
}

struct SavedReply: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let note: SessionNote

    static func insert(_ entry: SavedReply, into items: inout [SavedReply]) -> [UUID] {
        items.removeAll { $0.id == entry.id }
        items.insert(entry,at:0)
        let expired = items.dropFirst(30).map(\.id)
        items.removeLast(expired.count)
        return expired
    }
}

// Keep transient connection status separate from answers and saved history.
enum ControlIssue: String, Codable, Sendable {
    case screen, touch, orientation, safety, silent, muted, interrupted, disconnected, service, confirmation

    var title: String {
        switch self {
        case .screen: "等待屏幕画面"
        case .touch: "等待触控就绪"
        case .orientation: "请旋转 iPhone"
        case .safety: "正在检查操作"
        case .silent: "未检测到声音"
        case .muted: "已暂停 · 麦克风静音"
        case .interrupted: "已暂停 · 音频中断"
        case .disconnected: "手机已断开"
        case .service: "连接已断开"
        case .confirmation: "需要确认"
        }
    }

    var hint: String {
        switch self {
        case .screen: "请解锁 iPhone 并保持屏幕常亮。"
        case .touch: "若触控仍未恢复，请在 SkyType 中重新连接。"
        case .orientation: "请将 iPhone 竖起以继续。"
        case .safety: "请等待检查完成。"
        case .silent: "请检查麦克风和音频输入。"
        case .muted: "请打开 SkyType，取消静音后继续。"
        case .interrupted: "音频恢复后，请返回 SkyType 继续。"
        case .disconnected: "请打开 SkyType 重新连接这台 iPhone。"
        case .service: "请检查网络并重新开始会话。"
        case .confirmation: "请在 iPhone 上确认操作后继续。"
        }
    }
}

struct ControlWait {
    private var candidate: ControlIssue?
    private var since = 0.0
    mutating func update(_ reason: ControlIssue?, now: Double) -> ControlIssue? {
        if reason != candidate {
            candidate = reason
            since = now
        }
        // Let the bounded capture recovery finish before requesting assistance.
        let threshold = reason == .screen || reason == .touch ? 5.2 : 1.5
        return now - since >= threshold ? reason : nil
    }
}
