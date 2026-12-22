#!/bin/bash
# After bootstrap.py, build-glide-pairing.sh and rustup installation.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${APP_ID:?Set APP_ID to your provisioning profile application bundle ID}"
bash Scripts/check-skytype-version.sh Config/Info.plist
# Default variant uses a shared external VPN and a system-managed Live Activity.
# Generate a separate spec in the same directory so relative paths stay valid.
spec=SkyType.generated.yml
trap 'rm -f "$spec"' EXIT
python3 - "$spec" "${WITH_ACTIVITY_EXTENSION:-0}" <<'PY'
from pathlib import Path
import sys
p=Path("project.yml").read_text()
for name in ["GlideTunnel"] + (["SkydiveActivity"] if sys.argv[2]!="1" else []):
    s=p.index("\n  "+name+":\n")
    end=p.index("\n  ",s+4)
    while p[end+3]==" ": end=p.index("\n  ",end+3)
    p=p[:s]+p[end:]
    p=p.replace("      - target: "+name+"\n        embed: true\n","")
if sys.argv[2]!="1":
    p=p.replace('    SWIFT_VERSION:', '    SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) SINGLE_PROFILE"\n    SWIFT_VERSION:',1)
Path(sys.argv[1]).write_text(p)
PY
xcodegen generate --spec "$spec" --project .
xcodebuild -skipMacroValidation -project CellUseDemo.xcodeproj -scheme CellUseDemo -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$PWD/.build/DerivedData" \
  -clonedSourcePackagesDirPath "$PWD/.build/packages" -jobs 8 \
  PROBE_BUNDLE_ID="$APP_ID" SKYPHONE_FEEDBACK_ENABLED=NO CODE_SIGNING_ALLOWED=NO build
bash Scripts/check-skytype-version.sh .build/DerivedData/Build/Products/Release-iphoneos/CellUseDemo.app/Info.plist
