import ActivityKit
import Foundation

struct SkydiveAttributes: ActivityAttributes {
    #if SKYTYPE_COMPAT
    static let replyURL = URL(string:"skytype-compat-local://read-reply")!
    #else
    static let replyURL = URL(string:"skytype-local://read-reply")!
    #endif

    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var issue: ControlIssue?
        var hasUnreadUpdate = false
        var title: String { issue?.title ?? phase.title }
        var sharingActive: Bool { phase.sharingActive }
        var feedbackNote: SessionNote? {
            if case .feedback(let note) = phase { return note }
            return nil
        }
    }

    enum Phase: Codable, Hashable {
        case ready, sharing, paused, feedback(SessionNote)

        var title: String {
            switch self {
            case .ready: "正在连接"
            case .sharing: "共享中"
            case .paused: "已暂停共享"
            case .feedback(let note):
                switch note.kind {
                case .reply: "回复"
                case .done: "完成"
                case .progress: "正在处理"
                case .help: "需要协助"
                }
            }
        }

        var sharingActive: Bool {
            switch self {
            case .sharing, .feedback: true
            default: false
            }
        }
    }
}
