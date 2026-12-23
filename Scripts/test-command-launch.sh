#!/bin/bash
# Host regression tests for the exact AppIntent -> connection -> frame handoff.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/launch.swift" <<'SWIFT'
import Foundation

@main struct Check {
    @MainActor static func main() throws {
        let router = CommandLaunch()
        let now = ContinuousClock.now
        let first = "打开计算器，计算 37×24 并回复"
        let second = "再加 12 并回复"
        let session = UUID()
        var delivered: [String] = []
        func send(_ words: String, _ token: UUID) throws {
            let payload = try TypedCommand.payload(words, session: session, expected: token)
            let object = try JSONSerialization.jsonObject(with: payload) as! [String:String]
            precondition(object["type"] == "input.text.append" && object["source"] == "typed")
            delivered.append(object["text"]!)
        }
        func rejects<E: Error & Equatable>(_ expected: E, _ operation: () throws -> Void) {
            do { try operation(); fatalError("Expected a rejection") }
            catch { precondition(error as? E == expected, "Wrong error: \(error)") }
        }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "skytype.mic")
        precondition(ShortcutInput.saved(in: defaults) == .text)
        defaults.set("unknown", forKey: ShortcutInput.key)
        precondition(ShortcutInput.saved(in: defaults) == .text)
        defaults.set("voice", forKey: ShortcutInput.key)
        let mode = ShortcutInput.saved(in: defaults)
        precondition(mode == .voice)
        for fresh in [true, false] {
            for listening in [true, false] {
                for pref in ShortcutInput.allCases {
                    precondition(pref.route(newSession: fresh, hasText: true, listening: listening) == .supplied)
                    let expected: ShortcutInput.Route = pref == .text ? .ask : fresh ? .startVoice : listening ? .listening : .ask
                    precondition(pref.route(newSession: fresh, hasText: false, listening: listening) == expected)
                }
            }
        }
        let speech = try router.target(microphone: true)
        rejects(CommandLaunch.Failure.microphoneChanged) { try router.requestVoice(speech, preference: .text) }
        try router.requestVoice(speech, preference: mode, now: now)
        precondition(router.requestedMicrophone == true && !router.waiting)
        rejects(CommandLaunch.Failure.busy) { _ = try router.target(microphone: false) }
        rejects(CommandLaunch.Failure.expired) {
            _ = try router.begin(request: router.requestID!, microphone: true, now: now.advanced(by: .seconds(13)))
        }
        rejects(CommandLaunch.Failure.expired) { try router.requestVoice(speech, preference: mode) }
        let again = try router.target(microphone: true)
        try router.requestVoice(again, preference: mode, now: now)
        _ = try router.begin(request: router.requestID!, microphone: true, now: now)
        router.connected(to: session)
        let pending = try router.firstFrame(for: session)
        precondition(pending == nil && !router.waiting && router.requestedMicrophone == nil)
        router.end()
        let target = try router.target(microphone:false)
        precondition(target.startsSession && router.requestID == nil)
        rejects(TypedCommand.Failure.empty) {
            try router.submit("  \n",target:target,microphone:false,readySession:nil,send:send)
        }
        rejects(TypedCommand.Failure.tooLong) {
            try router.submit(String(repeating:"测",count:1334),target:target,microphone:false,readySession:nil,send:send)
        }
        rejects(CommandLaunch.Failure.microphoneChanged) {
            try router.submit(first,target:target,microphone:true,readySession:nil,send:send)
        }
        precondition(router.requestID == nil && !router.waiting)
        try router.submit(" "+first+" ",target:target,microphone:false,readySession:nil,now:now,send:send)
        let handle = router.requestID!
        precondition(delivered.isEmpty && router.waiting)
        rejects(CommandLaunch.Failure.expired) {
            try router.submit(first,target:target,microphone:false,readySession:nil,send:send)
        }
        let attempt = try router.begin(request:handle,microphone:false,now:now)
        precondition(router.requestID == nil && router.isConnecting(attempt))
        rejects(CommandLaunch.Failure.expired) { _ = try router.begin(request:handle,microphone:false) }
        rejects(CommandLaunch.Failure.busy) { _ = try router.target(microphone:false) }
        router.connected(to:session)
        let stale = try router.firstFrame(for:UUID(),now:now)
        precondition(stale == nil && router.waiting)
        for _ in 0..<30 {
            if let text = try router.firstFrame(for:session,now:now) { try send(text,session) }
        }
        precondition(delivered == [first] && !router.waiting)
        let hot = try router.target(microphone:false)
        precondition(!hot.startsSession)
        try router.submit(second,target:hot,microphone:false,readySession:session,send:send)
        precondition(delivered == [first,second] && router.requestID == nil && !router.waiting)
        router.end(paused:true)
        rejects(CommandLaunch.Failure.paused) { _ = try router.target(microphone:false) }
        router.connected(to:UUID())
        rejects(CommandLaunch.Failure.expired) {
            try router.submit(first,target:hot,microphone:false,readySession:session,send:send)
        }
        router.end()
        let starting = try router.begin(request:nil,microphone:false)
        let warm = try router.target(microphone:false)
        precondition(!warm.startsSession)
        try router.submit(first,target:warm,microphone:false,readySession:nil,now:now,send:send)
        router.abandon(starting)
        precondition(!router.waiting)
        let fresh = try router.target(microphone:false)
        try router.submit(first,target:fresh,microphone:false,readySession:nil,now:now,send:send)
        rejects(CommandLaunch.Failure.expired) {
            _ = try router.begin(request:router.requestID!,microphone:false,now:now.advanced(by:.seconds(13)))
        }
        let retry = try router.begin(request:nil,microphone:true)
        router.abandon(starting)
        precondition(router.isConnecting(retry))
        router.connected(to:session)
        let early = try router.target(microphone:true)
        try router.submit(second,target:early,microphone:true,readySession:nil,now:now,send:send)
        rejects(CommandLaunch.Failure.expired) {
            _ = try router.firstFrame(for:session,now:now.advanced(by:.seconds(51)))
        }
        precondition(!router.waiting && delivered == [first,second])
        router.end()
        print("PASS: new and existing sessions, Unicode, exactly-once first frame, cancellation, stale prompt, pause, timeout and mic change")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 6 Examples/CellUseDemo/{TypedCommand,CommandLaunch}.swift "$tmp/launch.swift" -o "$tmp/check"
"$tmp/check"
