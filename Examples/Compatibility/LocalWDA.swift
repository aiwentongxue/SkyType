import Foundation

/// An XCTest runner on this same phone. Never accept an endpoint from
/// a URL scheme, user command, proxy or redirect.
@MainActor final class LocalWDA {
    enum Failure: Error, LocalizedError, Equatable {
        case unavailable, busy, locked, portrait, invalid, lost, rejected, stale
        var errorDescription: String? {
            switch self {
            case .unavailable: "无法连接本机 WebDriverAgent。请在 Mac 上用 Xcode 启动测试，检查 127.0.0.1 和端口 8100。"
            case .busy: "WebDriverAgent 已有测试会话。请先在 Mac 上结束该测试，重新启动测试服务。"
            case .locked: "请退出 iPhone 镜像，解锁手机再试。"
            case .portrait: "请保持手机正向竖屏，关闭分屏后重新连接。"
            case .invalid: "本机服务响应无效。请检查 WebDriverAgent 版本及启动参数。"
            case .lost: "本机测试会话已断开，请在 Xcode 中确认测试仍在运行。"
            case .rejected: "WebDriverAgent 未接受这次操作，请检查设备画面和 Xcode 测试状态。"
            case .stale: "屏幕已变化，本次操作已取消。"
            }
        }
    }

    struct Size: Equatable, Sendable {
        let width: Double
        let height: Double
        func point(_ x: Double, _ y: Double) throws -> (Double, Double) {
            guard (0..<1).contains(x), (0..<1).contains(y) else { throw Failure.invalid }
            return ((x * width).rounded(.down), (y * height).rounded(.down))
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let http: URLSession
    private(set) var token: UUID?
    private var opening = false
    private(set) var size: Size?
    private let origin = URL(string: "http://127.0.0.1:8100")!

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 7
        configuration.waitsForConnectivity = false
        http = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }

    private struct Reply {
        let value: Any
        let session: String?
    }

    @discardableResult
    private func call(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil,
                      session: UUID? = nil) async throws -> Reply {
        try Task.checkCancellation()
        guard session == nil || session == token else { throw Failure.lost }
        let prefix = session.map { "/session/" + $0.uuidString } ?? ""
        let url = origin.appendingPathComponent(prefix + path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await http.data(for: request) }
        catch {
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        guard session == nil || session == token else { throw Failure.lost }
        guard let status = response as? HTTPURLResponse, status.url == url,
              (200..<300).contains(status.statusCode) else { throw Failure.rejected }
        guard data.count <= (path == "/screenshot" ? 24_000_000 : 1_000_000),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["value"] else { throw Failure.invalid }
        if (value as? [String: Any])?["error"] != nil { throw Failure.rejected }
        if path == "/status", !(json["sessionId"] is NSNull || json["sessionId"] is String) {
            // Don't create a new session if the server cannot report ownership.
            throw Failure.invalid
        }
        let name = json["sessionId"] as? String
        if let session, method != "DELETE", name.flatMap(UUID.init(uuidString:)) != session { throw Failure.lost }
        return Reply(value: value, session: name)
    }

    func connect() async throws {
        guard !opening, token == nil else { throw Failure.busy }
        opening = true
        defer { opening = false }
        let status = try await call("/status")
        guard let info = status.value as? [String: Any], info["ready"] as? Bool == true,
              (info["message"] as? String)?.contains("WebDriverAgent") == true else { throw Failure.invalid }
        guard status.session == nil, info["sessionId"] as? String == nil else { throw Failure.busy }
        let check = try await call("/wda/locked")
        guard check.session == nil else { throw Failure.busy }
        guard check.value as? Bool == false else { throw Failure.locked }
        let reply = try await call("/session", "POST", ["capabilities": ["alwaysMatch": [String: String](), "firstMatch": [[String: String]()]]])
        let name = (reply.value as? [String: Any])?["sessionId"] as? String ?? reply.session
        guard let id = name.flatMap(UUID.init(uuidString:)) else { throw Failure.invalid }
        token = id
        do {
            let window = try await call("/window/size", session: id)
            guard let dimensions = window.value as? [String: Any],
                  let w = dimensions["width"] as? Double, let h = dimensions["height"] as? Double,
                  (240...4096).contains(w), (320...4096).contains(h), w < h else { throw Failure.portrait }
            size = Size(width: w, height: h)
        } catch {
            await close()
            throw error
        }
    }

    func close() async {
        guard let id = token else { return }
        token = nil
        size = nil
        // A cancelled connection task must still release only its own session.
        await Task { @MainActor in
            _ = try? await self.call("/session/" + id.uuidString, "DELETE")
        }.value
    }

    private func unlocked() async throws -> UUID {
        guard let id = token else { throw Failure.lost }
        let check = try await call("/wda/locked", session: id)
        guard check.value as? Bool == false else { throw Failure.locked }
        let rotation = try await call("/orientation", session: id)
        guard rotation.value as? String == "PORTRAIT" else { throw Failure.portrait }
        return id
    }

    func screenshot() async throws -> Data {
        let id = try await unlocked()
        let reply = try await call("/screenshot", session: id)
        guard let base64 = reply.value as? String, let data = Data(base64Encoded: base64),
              !data.isEmpty else { throw Failure.invalid }
        return data
    }

    enum Input {
        case tap(Double, Double)
        case swipe(Double, Double, Double, Double, Double)
        case text(String)
        case home
        case launch(String)
    }

    func send(_ input: Input, valid: @MainActor () -> Bool) async throws {
        guard let size, valid() else { throw Failure.stale }
        let id = try await unlocked()
        try Task.checkCancellation()
        guard valid(), self.size == size else { throw Failure.stale }
        switch input {
        case let .tap(x, y):
            let point = try size.point(x,y)
            try await call("/wda/tap", "POST", ["x":point.0, "y":point.1], session:id)
        case let .swipe(x,y,x2,y2,seconds):
            let a = try size.point(x,y), b = try size.point(x2,y2)
            guard seconds.isFinite && seconds >= 0 else { throw Failure.invalid }
            let duration = min(2.0,max(0.05,seconds))
            if a == b {
                try await call("/wda/touchAndHold", "POST", ["x":a.0, "y":a.1, "duration":duration], session:id)
            } else {
                try await call("/wda/dragfromtoforduration", "POST", [
                    "fromX":a.0, "fromY":a.1, "toX":b.0, "toY":b.1, "duration":duration
                ], session:id)
            }
        case let .text(text):
            guard !text.isEmpty, text.utf8.count <= 4000 else { throw Failure.invalid }
            try await call("/wda/keys", "POST", ["value":[text]], session:id)
        case .home:
            try await call("/wda/homescreen", "POST", [:])
        case let .launch(bundle):
            try await call("/wda/apps/launch", "POST", ["bundleId":bundle], session:id)
        }
    }
}
