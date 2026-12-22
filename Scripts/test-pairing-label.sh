#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import Network
let suite = "SkyType.LabelTest." + UUID().uuidString
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
let own = UUID().uuidString
let other = UUID().uuidString
let key = "skyphone.pairingLabel"
let endpoint = NWEndpoint.service(name: other, type: "_remotepairing-pairable-host._tcp",
                                  domain: "local.", interface: nil)
let txt = NWTXTRecord(["name": "SkyType", "identifier": other])
let parsed = PairingHostLabel.host(endpoint: endpoint, metadata: .bonjour(NWTXTRecord(txt.data)))
precondition(parsed?.service == other && parsed?.name == "SkyType")
precondition(PairingHostLabel.host(endpoint: endpoint, metadata: .none) == nil)
precondition(PairingHostLabel.host(endpoint: endpoint, metadata: .bonjour(NWTXTRecord(["model":"Mac"]))) == nil)
precondition(PairingHostLabel.hosts(in: nil).isEmpty)
@MainActor func label(_ hosts: [(String, String)]) -> String {
    PairingHostLabel.choose(ownService: own, hosts: hosts, defaults: defaults)
}
precondition(label([]) == "SkyType" && defaults.string(forKey:key) == nil)
precondition(label([(other, "SkyPhone")]) == "SkyType")
defaults.set("SQZ", forKey:key)
precondition(label([]) == "SkyType")
precondition(label([(own.lowercased(), "SkyType"), (other, "SkyType SQZ"), (other, "Mac")]) == "SkyType")
precondition(label([(own, "SkyType"), (other, "skytype")]) == "SkyType SQZ")
let hosts = [(other, "SkyType"), (UUID().uuidString, "SkyType SQZ")]
let replacement = label(hosts)
precondition(replacement != "SkyType SQZ" && replacement != "SkyType")
precondition(label(hosts) == replacement)
precondition(label([]) == "SkyType")
for invalid in ["", "ABCDEF", "123", "a b", "aab", "A😀B", "I0O", "John’s iPhone"] {
    defaults.set(invalid,forKey:key)
    let resolved = label(hosts)
    precondition(resolved.wholeMatch(of:/SkyType [A-HJ-NP-Z]{3}/) != nil)
    precondition(resolved == label(hosts))
}
print("Plain name, own rows, unrelated hosts, simultaneous collisions, suffix reuse and reset passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/PairingHostLabel.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
