#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# Recent SDKs ship SwiftUI macros with full Xcode. Keep an explicitly selected toolchain.
if [[ -z "${DEVELOPER_DIR:-}" && ! -x "$(xcode-select -p)/usr/bin/actool" && -x /Applications/Xcode.app/Contents/Developer/usr/bin/actool ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# Some Command Line Tools versions omit this built-in macro directory on incremental builds.
YELLOWPAGE_SWIFTC="$(xcrun --find swiftc)"
YELLOWPAGE_TEST_PLUGINS="$(dirname "$YELLOWPAGE_SWIFTC")/../lib/swift/host/plugins/testing"
if [[ -d "$YELLOWPAGE_TEST_PLUGINS" ]]; then
    swift test --disable-xctest -Xswiftc -plugin-path -Xswiftc "$YELLOWPAGE_TEST_PLUGINS" "$@"
else
    swift test --disable-xctest "$@"
fi
