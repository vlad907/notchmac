#!/bin/bash
# Builds Perch and wraps it into build/Perch.app (ad-hoc signed).
# Usage: Scripts/bundle.sh [debug|release]      UNIVERSAL=1 adds an Intel slice.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/Perch.app"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    swift build -c "$CONFIG" --triple arm64-apple-macosx14.0
    swift build -c "$CONFIG" --triple x86_64-apple-macosx14.0
    ARM="$(swift build -c "$CONFIG" --triple arm64-apple-macosx14.0 --show-bin-path)/Perch"
    X86="$(swift build -c "$CONFIG" --triple x86_64-apple-macosx14.0 --show-bin-path)/Perch"
else
    swift build -c "$CONFIG"
    BIN="$(swift build -c "$CONFIG" --show-bin-path)/Perch"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    lipo -create "$ARM" "$X86" -output "$APP/Contents/MacOS/Perch"
else
    cp "$BIN" "$APP/Contents/MacOS/Perch"
fi

cp Support/Info.plist "$APP/Contents/Info.plist"
# Sign with a stable identity when there is one, so macOS keeps the app's
# permissions (Accessibility, Automation) across rebuilds. An ad-hoc signature
# changes with every build and resets them. Override with PERCH_SIGN_IDENTITY.
IDENTITY="${PERCH_SIGN_IDENTITY:-Perch Local Signing}"
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    codesign --force --sign "$IDENTITY" "$APP"
    echo "Signed with $IDENTITY"
else
    codesign --force --sign - "$APP"
    echo "Signed ad hoc (permissions reset on each build)"
fi
echo "Built $APP"
