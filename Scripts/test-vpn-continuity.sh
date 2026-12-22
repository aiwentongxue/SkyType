#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Exercise the actual local check cleanup with deterministic route ownership.
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
enum SkyPhoneAnalytics { static func tapCheck(_ outcome: String) {} }
@MainActor final class Fixture {
    enum Phase { case active }
    var phase = Phase.active
    var running = true, passed = false, interrupted = false, status = ""
    var target = 0
    var model: Fixture { self }
    var localConnection: Fixture { self }
    var vpnChoice: Fixture { self }
    var agentRun: Fixture? { nil }
    var latestFrame: Fixture? { self }
    var metadata: Fixture { self }
    var receivedAt: Date { .distantFuture }
    var active = false, pairing = false, closing = false, testing = false
    var manualStartGeneration: UInt64 = 12
    var selfTapPassed = false, startsProfile = false, cancelled = false
    var message = "", lastSelfTapBlocker: String?
    var disconnected = false, stopped = false
    func confirm() async -> Bool { !cancelled }
    func restorePhone(confirmSwitch: () async -> Bool) async throws {
        guard await confirmSwitch() else { throw CancellationError() }
        if startsProfile { manualStartGeneration += 1 }
    }
    func runSelfTap(target: Int) {}
    func cancelSelfTap() {}
    func stop() async { stopped = true }
    func clearVPNWarning() {}
    func disconnect() { disconnected = true }

    static func run() async {
        for fresh in [true, false] {
            for success in [true, false] {
                let f = Fixture()
                f.startsProfile = fresh
                f.selfTapPassed = success
                await f.check()
                precondition(f.passed == success && f.stopped)
                precondition(f.disconnected == (fresh && !success))
            }
        }
        let cancel = Fixture()
        cancel.cancelled = true
        await cancel.check()
        precondition(!cancel.passed && !cancel.disconnected)
    }
SWIFT
sed -n '/^    private func check() async {/,/^    }$/p' Examples/CellUseDemo/GlideHome.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
}
@main struct Main {
    static func main() async {
        await Fixture.run()
        print("VPN continuity checks passed")
    }
}
SWIFT
swiftc -swift-version 6 -parse-as-library "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
