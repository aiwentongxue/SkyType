#!/usr/bin/env python3
"""Check the actual standard and compatibility iPhone builds, without a connected device."""
import json
import plistlib
import re
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def minimum_version(executable):
    command = ["xcrun", "vtool", "-show-build", str(executable)]
    versions = re.findall(r"\bminos\s+(\d+\.\d+)", subprocess.check_output(command, text=True))
    assert versions, executable.name
    return max(tuple(map(int, v.split("."))) for v in versions)


def check(app, minimum, native):
    info = read_plist(app / "Info.plist")
    expected = read_plist(root / "Config/Info.plist")
    for key in ("CFBundleVersion", "CFBundleShortVersionString"):
        assert info[key] == expected[key], key
    assert info["MinimumOSVersion"] == f"{minimum}.0"
    assert minimum_version(app / info["CFBundleExecutable"]) == (minimum, 0)
    for framework in (app / "Frameworks").glob("*.framework"):
        assert minimum_version(framework / framework.stem) <= (minimum, 0)
    extracted = json.loads((app / "Metadata.appintents/extract.actionsdata").read_bytes())
    actions = extracted["actions"]
    assert {"SendSkyText", "StartSkydiveIntent"} <= set(actions)
    shortcut = actions["SendSkyText"]
    assert not shortcut["openAppWhenRun"]
    assert [(p["name"], p["isOptional"]) for p in shortcut["parameters"]] == [("instruction", True)]
    protocols = {p.split(".")[-1] for p in shortcut["systemProtocols"]}
    assert "ForegroundContinuable" in protocols
    assert shortcut["isAuthPolExplicit"]
    if native:
        for key in ("SendSkyText", "StartSkydiveIntent"):
            action = actions[key]
            assert not action["openAppWhenRun"] and action["isAuthPolExplicit"]
            supported = {p.split(".")[-1] for p in action["systemProtocols"]}
            assert {"AudioRecording", "Cancellable", "ForegroundContinuable", "LongRunning",
                    "ProgressReporting"} <= supported
        assert info["NSSupportsLiveActivities"] and "audio" in info["UIBackgroundModes"]
        assert info["NSMicrophoneUsageDescription"].strip()
        assert shortcut["fullyQualifiedTypeName"] == "CellUseDemo.SendSkyText"
        assert "NSAppTransportSecurity" not in info
    else:
        assert "LongRunning" not in protocols
        assert info["NSAppTransportSecurity"] == {
            "NSExceptionDomains": {"127.0.0.1": {"NSExceptionAllowsInsecureHTTPLoads": True}}
        }
        assert "NSBonjourServices" not in info
    print(f"PASS: {info['CFBundleDisplayName']} {info['CFBundleVersion']}, iOS {minimum}.0, frameworks, shortcuts and network policy")


if __name__ == "__main__":
    check(root / ".build/DerivedData/Build/Products/Release-iphoneos/CellUseDemo.app", 27, True)
    check(root / ".build/CompatDerivedData/Build/Products/Release-iphoneos/SkyTypeCompat.app", 17, False)
