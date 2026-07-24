#!/bin/bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_ROOT="$PROJECT_ROOT/dist/FloatReader.app"
CONTENTS_ROOT="$APP_ROOT/Contents"

cd "$PROJECT_ROOT"
swift build -c release
BIN_ROOT="$(swift build -c release --show-bin-path)"

mkdir -p "$PROJECT_ROOT/dist"
# Build products should not appear as a second installed app in Spotlight,
# Launchpad-style launchers, or other application lists.
touch "$PROJECT_ROOT/dist/.metadata_never_index"
rm -rf -- "$APP_ROOT"
mkdir -p "$CONTENTS_ROOT/MacOS" "$CONTENTS_ROOT/Resources"
ditto "$BIN_ROOT/FloatReader" "$CONTENTS_ROOT/MacOS/FloatReader"
ditto "$PROJECT_ROOT/Packaging/Info.plist" "$CONTENTS_ROOT/Info.plist"
ditto "$PROJECT_ROOT/Packaging/AppIcon.icns" "$CONTENTS_ROOT/Resources/AppIcon.icns"
ditto "$PROJECT_ROOT/LICENSE" "$CONTENTS_ROOT/Resources/LICENSE.txt"
ditto "$PROJECT_ROOT/THIRD_PARTY_NOTICES.md" "$CONTENTS_ROOT/Resources/THIRD_PARTY_NOTICES.md"
ditto \
    "$PROJECT_ROOT/.build/checkouts/ZIPFoundation/Sources/ZIPFoundation/Resources/PrivacyInfo.xcprivacy" \
    "$CONTENTS_ROOT/Resources/PrivacyInfo.xcprivacy"
codesign --force --deep --sign - "$APP_ROOT"

echo "$APP_ROOT"
