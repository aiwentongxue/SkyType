import Foundation
import Observation

/// Keeps at most one unsent request in memory. A prompt belongs to the
/// sharing interval in which it was opened, including the connection phase.
@Observable @MainActor final class CommandLaunch {
    static let shared = CommandLaunch()

    enum Failure: Error, LocalizedError, Equatable {
        case paused, busy, expired, microphoneChanged, foreground
        var errorDescription: String? {
            switch self {
            case .paused: "会话已暂停。请在 SkyType 中继续后再发送。"
            case .busy: "上一条指令还在等待连接，请稍后再试。"
            case .expired: "会话已变化或等待超时，指令未发送。请重新输入。"
            case .microphoneChanged: "麦克风设置已改变，指令未发送。请重新输入。"
            case .foreground: "当前无法打开 SkyType。请解锁 iPhone 后重试。"
            }
        }
    }

    struct Target {
        fileprivate let id: UUID
        let startsSession: Bool
        let microphone: Bool
    }

    private enum Stage: Equatable {
        case idle, requested, connecting, sharing(UUID), paused
    }
    private var stage = Stage.idle
    private var id = UUID()
    @ObservationIgnored private var first: String?
    @ObservationIgnored private var microphone = false
    @ObservationIgnored private var deadline: ContinuousClock.Instant?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    private(set) var waiting = false

    var requestID: UUID? { stage == .requested ? id : nil }

    func target(microphone: Bool) throws -> Target {
        if stage == .paused { throw Failure.paused }
        guard first == nil else { throw Failure.busy }
        return Target(id: id, startsSession: stage == .idle, microphone: microphone)
    }

    func validate(_ target: Target, microphone: Bool) throws {
        guard target.id == id else { throw Failure.expired }
        guard first == nil else { throw Failure.busy }
        if target.startsSession && microphone != target.microphone { throw Failure.microphoneChanged }
    }

    func submit(_ raw: String, target: Target, microphone: Bool, readySession: UUID?,
                now: ContinuousClock.Instant = .now, send: (String, UUID) throws -> Void) throws {
        try validate(target, microphone: microphone)
        let text = try TypedCommand.validated(raw)
        if case let .sharing(token) = stage, readySession == token {
            try send(text, token)
            return
        }
        if stage == .idle {
            // Invalidate any second prompt which was opened while idle.
            id = UUID()
            self.microphone = microphone
            stage = .requested
            let request = id
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard self?.requestID == request else { return }
                self?.end()
            }
        }
        first = text
        waiting = true
        deadline = now.advanced(by: .seconds(stage == .requested ? 12 : 50))
    }

    /// Claim before the first suspension in the SwiftUI connection task.
    /// Manual starts and shortcut starts use the same single-flight gate.
    func begin(request: UUID?, microphone: Bool, now: ContinuousClock.Instant = .now) throws -> UUID {
        if let request {
            guard requestID == request else { throw Failure.expired }
            guard self.microphone == microphone else { end(); throw Failure.microphoneChanged }
            guard let deadline, now < deadline else { end(); throw Failure.expired }
            expiry?.cancel()
            expiry = nil
            self.deadline = now.advanced(by: .seconds(50))
        } else {
            guard stage == .idle else { throw Failure.busy }
            id = UUID()
        }
        stage = .connecting
        return id
    }

    func owns(_ attempt: UUID) -> Bool { id == attempt }

    func isConnecting(_ attempt: UUID) -> Bool {
        id == attempt && stage == .connecting
    }

    func connected(to token: UUID) {
        if stage == .paused { id = UUID() }
        stage = .sharing(token)
    }

    /// Consume before writing. An uncertain transport result must never be retried.
    func firstFrame(for token: UUID, now: ContinuousClock.Instant = .now) throws -> String? {
        guard stage == .sharing(token), let text = first else { return nil }
        let valid = deadline.map { now < $0 } ?? false
        clear()
        guard valid else { throw Failure.expired }
        return text
    }

    func abandon(_ request: UUID) {
        if id == request && (stage == .requested || stage == .connecting) { end() }
    }

    func end(paused: Bool = false) {
        clear()
        id = UUID()
        stage = paused ? .paused : .idle
    }

    private func clear() {
        expiry?.cancel()
        expiry = nil
        first = nil
        waiting = false
        deadline = nil
        microphone = false
    }
}
