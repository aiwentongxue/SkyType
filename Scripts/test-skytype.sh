#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
let id = UUID()
let examples = ["打开计算器，计算 37×24", "请把结果再加 12。", "A 👨‍👩‍👦\n🌁", "你好，\"测试\" 🎙️",String(repeating:"测",count:1333)+"a"]
var identifiers = Set<String>()
for text in examples {
    let data = try TypedCommand.payload(" \n"+text+"  ",session:id,expected:id)
    let sent = try JSONSerialization.jsonObject(with:data) as! [String:String]
    precondition(sent.count == 5 && sent["type"] == "input.text.append" && sent["text"] == text && sent["source"] == "typed")
    for name in ["event_id","submission_id"] {
        let value = sent[name]!
        precondition(UUID(uuidString:value) != nil && identifiers.insert(value).inserted)
    }
}
func rejects(_ text:String,_ session:UUID?,_ expected:TypedCommand.Failure) {
    do {
        _ = try TypedCommand.payload(text,session:session,expected:id)
        fatalError("unexpected delivery")
    } catch let issue as TypedCommand.Failure { precondition(issue == expected) }
    catch { fatalError("wrong error") }
}
rejects("  \t",id,.empty)
rejects(String(repeating:"你",count:1334),id,.tooLong)
rejects("旧通知",UUID(),.ended)
rejects("暂停时发送",nil,.ended)
precondition(TypedCommand.subtitle("  计算结果\n  888 ") == "计算结果 888")
precondition(TypedCommand.subtitle(String(repeating:"我",count:61)).count == 60)
print("PASS: UTF-8 event contract, unique IDs, blank and oversized input, paused or stale session, reply preview")
SWIFT
swiftc Examples/CellUseDemo/TypedCommand.swift "$tmp/main.swift" -o "$tmp/typed"
"$tmp/typed"
python3 - <<'PY'
from pathlib import Path
src = Path('Examples/CellUseDemo')
live = (src/'GlideLive.swift').read_text()
model = (src/'ProbeModel.swift').read_text()
policy = Path("Sources/CellUseTunnel/CellUseTunnelController.swift").read_text().split("public func connectUsingExistingRoute()")[1].split("/// Saves")[0]
assert "ExistingLocalRoute.verify()" in policy and "manager == nil" in policy
assert "saveToPreferences" not in policy and "startVPNTunnel" not in policy
assert "localConnection.connectUsingExistingRoute()" in model and "localConnection.connect(" not in model
assert "if micEnabled && capture == nil { try Self.activateAudio() }" in live
assert "let io = capture ?? SkydiveAudio()" in live
audio = (src/'SkydiveAudio.m').read_text()
assert audio.index("if (!atomic_load(&d->_sharing)") < audio.index("AudioUnitRender(d->_unit") < audio.index("d->_deliver(flags")
assert "if (!_unit && ![self openUnit])" in audio
assert audio.index("_deliver = delegate.deliverRecordedData;") < audio.index("atomic_store(&_sharing,true);")
resume = live.split("func resume(_ model:")[1].split("private func recordInput")[0]
assert resume.index("if !micEnabled") < resume.index("return\n        }") < resume.index("capture?.startCapture()")
assert resume.index("if !intentStart {") < resume.index("try Self.activateAudio()")
assert "if micEnabled {" in live.split("func start(_ model:")[1].split("AVAudioApplication.requestRecordPermission()")[0]
for name in ["func pause()", "func stop(_ reason:"]:
 assert "endCommands()" in live.split(name)[1].split("\n    }")[0]
assert "UNTextInputNotificationAction" in (src/'CommandActions.swift').read_text()
assert not any("import ReplayKit" in p.read_text() or "import ScreenCaptureKit" in p.read_text() for p in src.glob("*.swift"))
print("PASS: source invariants for shared VPN only, mic gating, notification, pause, stop and capture path")
PY

# Once the paired local runtime is built, test the actual generated transport.
native=.build/glide-pairing/Rust
if [[ -d .build/devicehub ]]; then bash Scripts/check-skytype-version.sh Config/Info.plist; fi
if [[ -f "$native/DeviceHubFFI/src/protocol.rs" ]]; then
    cmp Patches/soft-keyboard.rs "$native/DeviceHubFFI/src/soft_keyboard.rs"
    if grep -Eq 'create_keyboard_service|paste_chord|keyboard_service_id' "$native/DeviceHubFFI/src/protocol.rs"; then
        echo "Persistent HID keyboard detected" >&2
        exit 1
    fi
    CARGO_TARGET_DIR="$PWD/$native/.build/host" cargo test --locked \
        --manifest-path "$native/Cargo.toml" -p device-hub-ffi --lib soft_keyboard_tests
fi
