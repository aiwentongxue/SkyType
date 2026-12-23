#!/bin/bash
# Local-only WDA companion build. No Device Hub/Rust/bootstrap or VPN extension.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${APP_ID:?Set APP_ID to the bundle ID for the compatibility build}"
xcodegen generate --spec project-compat.yml --project .
xcodebuild -project SkyTypeCompat.xcodeproj -scheme SkyTypeCompat -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$PWD/.build/CompatDerivedData" \
  -clonedSourcePackagesDirPath "$PWD/.build/compat-packages" -jobs 6 \
  PROBE_BUNDLE_ID="$APP_ID" CODE_SIGNING_ALLOWED=NO build
