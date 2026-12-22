import Foundation

/// A command exists only in memory and is bound to a single period of live sharing.
enum TypedCommand {
    enum Failure: Error, LocalizedError, Equatable {
        case empty, tooLong, ended, notReady, transport
        var errorDescription: String? {
            switch self {
            case .empty: "请输入文字指令。"
            case .tooLong: "指令超过 4000 字节，请分开发送。"
            case .ended: "请先在 SkyType 中开始或恢复会话。"
            case .notReady: "正在连接屏幕，请稍后重试。"
            case .transport: "指令未发出，请检查连接后重新发送。"
            }
        }
    }

    struct Event: Encodable {
        let type = "input.text.append"
        let source = "typed"
        let event_id = UUID().uuidString
        let submission_id = UUID().uuidString
        let text: String
    }

    static func validated(_ raw: String) throws -> String {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw Failure.empty }
        guard words.utf8.count <= 4000 else { throw Failure.tooLong }
        return words
    }

    static func payload(_ raw: String, session: UUID?, expected: UUID) throws -> Data {
        guard session == expected else { throw Failure.ended }
        let words = try validated(raw)
        return try JSONEncoder().encode(Event(text: words))
    }

    static func subtitle(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }
}
