#!/bin/bash
# Run the same version validation that the actual DeviceHub recorder runs
# before phone discovery. iOS accepts some build values DeviceHub rejects.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=".build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubDiagnostics"
sed -n '/^public enum DiagnosticUploadFailure:/,/^}/p' "$src/DiagnosticModels.swift" > "$tmp/Failure.swift"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
func valid(_ version: String, _ build: String) -> Bool {
    (try? DiagnosticWireContext(installationID: UUID(), sessionID: UUID(),
                                appVersion: version, buildNumber: build)) != nil
}
precondition(valid("0.30.0", "113"))
precondition(!valid("0.30.0", "113.1"))
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    guard let version = plist["CFBundleShortVersionString"] as? String,
          let build = plist["CFBundleVersion"] as? String, valid(version, build) else {
        print("DeviceHub rejected version metadata in \(path). Use a numeric CFBundleVersion.")
        exit(1)
    }
    print("DeviceHub accepted \(version) build \(build)")
}
SWIFT
swiftc -swift-version 6 "$src/DiagnosticWireContext.swift" "$tmp/Failure.swift" "$tmp/main.swift" -o "$tmp/check"
"$tmp/check" "${@:-Config/Info.plist}"
