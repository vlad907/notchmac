#!/bin/bash
# Runs the unit tests. Extra arguments are passed to `swift test`
# (for example: Scripts/test.sh --filter NotchGeometry).
#
# With only the Command Line Tools installed (no Xcode), SwiftPM does not find
# the Swift Testing framework on its own, so its location is passed explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."

DEV_DIR="$(xcode-select -p)"
if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
    FW="$DEV_DIR/Library/Developer/Frameworks"
    LIB="$DEV_DIR/Library/Developer/usr/lib"
    exec swift test \
        -Xswiftc -F -Xswiftc "$FW" \
        -Xlinker -F -Xlinker "$FW" \
        -Xlinker -rpath -Xlinker "$FW" \
        -Xlinker -rpath -Xlinker "$LIB" \
        "$@"
else
    exec swift test "$@"
fi
