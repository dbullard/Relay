#!/bin/bash
# Runs the RelayTests suite outside the app, cut off from the network and from Relay's
# real settings.
#
# `xcodebuild test` starts a copy of Relay and runs the tests inside it. This loads the same
# test bundle into Apple's plain `xctest` tool instead, so no Relay window, updater or sharing
# service starts. The run gets:
#   - an empty temporary home folder, so settings and files are not your own;
#   - a sandbox that refuses TCP connections to anything but this Mac, and refuses to change
#     anything in your real Library folder. UDP stays open: macOS checks a UDP listener's
#     replies without saying who they go to, so blocking it also breaks the tests that only
#     talk to this Mac.
#
# Usage:
#   Tools/IsolatedTests/run-isolated-tests.sh [--no-build] [TestClass[/testMethod] …]
#     --no-build  reuse the last build in $DERIVED_DATA
#     names       run only these; default: the whole suite
#
# Environment:
#   DERIVED_DATA  derived data folder (default: $TMPDIR/RelayIsolatedTestsDD)
set -euo pipefail

BUILD=1
TESTS=()
for arg in "$@"; do
  case "$arg" in
    --no-build) BUILD=0 ;;
    -*) echo "Unknown option $arg" >&2; exit 2 ;;
    *) TESTS+=("RelayTests.$arg") ;;
  esac
done

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="${TMPDIR:-/tmp}"
DERIVED_DATA="${DERIVED_DATA:-${TMP%/}/RelayIsolatedTestsDD}"

if [[ $BUILD -eq 1 ]]; then
  echo "Building Relay and its tests…"
  xcodebuild build-for-testing -quiet -project "$REPO/Relay.xcodeproj" -scheme Relay \
    -configuration Debug -destination 'platform=macOS' -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
fi

PRODUCTS="$DERIVED_DATA/Build/Products/Debug"
APP="$PRODUCTS/Relay.app"
BUNDLE="$APP/Contents/PlugIns/RelayTests.xctest"
[[ -d "$BUNDLE" ]] || { echo "No test build at $BUNDLE. Run without --no-build." >&2; exit 1; }

PLATFORM="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
XCTEST="$(xcrun --find xctest)"
TEST_HOME="$(mktemp -d "${TMP%/}/RelayIsolatedHome.XXXXXX")"
trap 'rm -rf "$TEST_HOME"' EXIT
mkdir -p "$TEST_HOME/Library/Preferences" "$TEST_HOME/Library/Application Support" "$TEST_HOME/Documents"

PROFILE='(version 1)
(allow default)
(deny network-outbound)
(allow network-outbound (remote ip "localhost:*"))
(allow network-outbound (remote unix-socket))
(allow network-outbound (local udp "*:*"))
(deny file-write* (subpath (param "REAL_LIBRARY")))'

SELECTION="All"
if [[ ${#TESTS[@]} -gt 0 ]]; then SELECTION="$(IFS=,; echo "${TESTS[*]}")"; fi

# macOS strips DYLD_ variables whenever a system tool such as sandbox-exec starts, so the
# shell inside the sandbox sets them, straight before xctest. XCTestBundlePath is how Relay
# knows it is under test (FileSharedValueStorage.isTestHost); Xcode sets it in its own runs.
/usr/bin/sandbox-exec -D REAL_LIBRARY="$HOME/Library" -p "$PROFILE" /bin/bash -c '
  export DYLD_LIBRARY_PATH="$1/Contents/MacOS:$2/usr/lib"
  export DYLD_FRAMEWORK_PATH="$1/Contents/Frameworks:$3:$2/Library/Frameworks"
  export HOME="$4" CFFIXED_USER_HOME="$4" LLVM_PROFILE_FILE=/dev/null
  export XCTestBundlePath="$6"
  exec "$5" -XCTest "$7" "$6"
' isolated "$APP" "$PLATFORM" "$PRODUCTS" "$TEST_HOME" "$XCTEST" "$BUNDLE" "$SELECTION"
