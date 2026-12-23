#!/bin/bash
# Exercise the actual compatibility transport without touching a phone, the network or its apps.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/Verify.swift" <<'SWIFT'
import Foundation

final class Stub: URLProtocol, @unchecked Sendable {
    static let id = UUID().uuidString
    enum Mode { case ready, busy, locked, sideways, other, redirect, lost, malformed }
    // One request at a time. The fixture is changed only after each await.
    nonisolated(unsafe) static var mode = Mode.ready
    nonisolated(unsafe) static var inputs: [(String, [String:Any])] = []
    nonisolated(unsafe) static var deleted = 0
    nonisolated(unsafe) static var started = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "127.0.0.1" && url.port == 8100 && url.scheme == "http")
        let route = url.path
        let prefix = "/session/" + Self.id
        var value: Any = NSNull()
        var token: Any = NSNull()
        var code = 200
        switch (request.httpMethod!,route) {
        case ("GET","/status"):
            value = ["message":Self.mode == .other ? "other" : "WebDriverAgent is ready to accept commands","ready":true] as [String:Any]
            if Self.mode == .busy { token = UUID().uuidString }
            if Self.mode == .redirect { code = 302 }
        case ("GET","/wda/locked"): value = Self.mode == .locked
        case ("POST","/session"):
            Self.started += 1
            token = Self.id
            value = ["sessionId":Self.id]
        case ("DELETE",prefix): Self.deleted += 1
        case ("POST","/wda/homescreen"): Self.inputs.append((route,[:]))
        default:
            precondition(route.hasPrefix(prefix + "/"), "Unexpected route: \(route)")
            token = Self.mode == .lost ? UUID().uuidString : Self.id
            let path = String(route.dropFirst(prefix.count))
            switch path {
            case "/window/size": value = ["width":400,"height":800]
            case "/wda/locked": value = Self.mode == .locked
            case "/orientation": value = Self.mode == .sideways ? "LANDSCAPE" : "PORTRAIT"
            case "/screenshot": value = Self.mode == .malformed ? "%%%" : "AQID"
            default:
                precondition(request.httpMethod == "POST")
                var body = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating:0,count:4096)
                    while case let count = stream.read(&buffer,maxLength:buffer.count), count > 0 {
                        body.append(contentsOf:buffer.prefix(count))
                    }
                }
                Self.inputs.append((path,try! JSONSerialization.jsonObject(with:body) as! [String:Any]))
            }
        }
        let data = try! JSONSerialization.data(withJSONObject:["sessionId":token,"value":value])
        let response = HTTPURLResponse(url:url,statusCode:code,httpVersion:nil,headerFields:nil)!
        client!.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client!.urlProtocol(self,didLoad:data)
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main struct Verify {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let api = LocalWDA(configuration:config)
        func reject(_ mode: Stub.Mode, _ reason: LocalWDA.Failure, _ body: () async throws -> Void) async {
            Stub.mode = mode
            defer { Stub.mode = .ready }
            do { try await body(); fatalError("accepted unsafe request") }
            catch { precondition(error as? LocalWDA.Failure == reason, "unexpected error \(error)") }
        }
        await reject(.busy,.busy) { try await api.connect() }
        await reject(.other,.invalid) { try await api.connect() }
        await reject(.locked,.locked) { try await api.connect() }
        await reject(.redirect,.rejected) { try await api.connect() }
        precondition(Stub.started == 0 && Stub.deleted == 0)
        try await api.connect()
        let image = try await api.screenshot()
        precondition(image == Data([1,2,3]))
        await reject(.malformed,.invalid) { _ = try await api.screenshot() }
        await reject(.lost,.lost) { _ = try await api.screenshot() }
        await reject(.sideways,.portrait) { try await api.send(.home) { true } }
        await reject(.locked,.locked) { try await api.send(.home) { true } }
        await reject(.ready,.invalid) { try await api.send(.tap(1,0.5)) { true } }
        var checks = 0
        await reject(.ready,.stale) { try await api.send(.tap(0.5,0.5)) { checks += 1; return checks == 1 } }
        precondition(Stub.inputs.isEmpty)
        try await api.send(.tap(0.25,0.75)) { true }
        try await api.send(.swipe(0.1,0.5,0.9,0.2,0.35)) { true }
        try await api.send(.swipe(0.4,0.3,0.4,0.3,0.8)) { true }
        try await api.send(.text("计算 37×24")) { true }
        try await api.send(.home) { true }
        precondition(Stub.inputs.map(\.0) == ["/wda/tap","/wda/dragfromtoforduration","/wda/touchAndHold","/wda/keys","/wda/homescreen"])
        precondition(Stub.inputs[0].1["x"] as? Int == 100 && Stub.inputs[0].1["y"] as? Int == 600)
        precondition(Stub.inputs[1].1["toY"] as? Int == 160)
        precondition(Stub.inputs[3].1["value"] as? [String] == ["计算 37×24"])
        await api.close()
        await api.close()
        precondition(Stub.deleted == 1 && api.token == nil && api.size == nil)
        await reject(.ready,.lost) { _ = try await api.screenshot() }
        print("PASS: loopback WDA, no takeover, lock, portrait, session binding, screenshot, stale input, gestures, Chinese text and teardown")
    }
}
SWIFT
swiftc -swift-version 6 Examples/Compatibility/LocalWDA.swift "$tmp/Verify.swift" -o "$tmp/verify"
"$tmp/verify"
