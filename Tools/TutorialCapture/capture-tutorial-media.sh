#!/bin/bash
# Regenerates the Learn Relay lesson clips (Dashboard/Learn/Media) from the real app.
#
# It builds a Debug Relay, copies it under its own bundle id, and launches the copy with
# -RelayTutorialCapture. The copy plays each storyboard in
# Dashboard/Learn/Capture/TutorialStoryboards.swift on a sample dashboard, records its own
# window (no Screen Recording permission needed) and quits. Nothing touches your dashboards,
# defaults or SharedValues.json: the copy has its own defaults domain, which is deleted after,
# and capture runs keep shared values in a temporary file.
#
# Wireless data comes from Tools/WirelessSimulator: the script starts the simulator on
# 127.0.0.1 for the length of the run and gives the copy three of its receivers, renamed
# "Sample …". No real hardware is contacted, and LAN sharing stays off in the copy so no
# real Macs on the network can appear in a clip.
#
# The copy comes to the front while it records (real clicks need a key window). Don't type
# or click until it quits, about a minute for all lessons.
#
# Usage:
#   Tools/TutorialCapture/capture-tutorial-media.sh [lesson-id|all] [--no-build] [--keep]
#     lesson-id   record one lesson (e.g. tiles-and-modules) or several, comma-separated;
#                 default: all
#     --no-build  reuse the last Debug build in $DERIVED_DATA
#     --keep      leave the raw output folder and the app copy for inspection
#
# Environment:
#   DERIVED_DATA  derived data folder (default: $TMPDIR/RelayTutorialCaptureDD)
#   OUT_DIR       where clips land before being copied (default: $TMPDIR/RelayTutorialCaptureOut)
set -euo pipefail

LESSON="all"
BUILD=1
KEEP=0
for arg in "$@"; do
  case "$arg" in
    --no-build) BUILD=0 ;;
    --keep) KEEP=1 ;;
    -*) echo "Unknown option $arg" >&2; exit 2 ;;
    *) LESSON="$arg" ;;
  esac
done

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-${TMPDIR%/}/RelayTutorialCaptureDD}"
OUT_DIR="${OUT_DIR:-${TMPDIR%/}/RelayTutorialCaptureOut}"
MEDIA_DIR="$REPO/Dashboard/Learn/Media"
BUNDLE_ID="app.relay.Relay.tutorialcapture"
APP_COPY="${TMPDIR%/}/RelayTutorialCapture.app"
SHARED_VALUES="$HOME/Library/Application Support/Relay/SharedValues.json"
SIMULATOR="$REPO/Tools/WirelessSimulator/relay_wireless_sim.py"

if pgrep -f "RelayTutorialCapture.app/Contents/MacOS" >/dev/null; then
  echo "Another capture run is still going. Wait for it to finish." >&2
  exit 1
fi

if [[ $BUILD -eq 1 ]]; then
  echo "Building Debug Relay…"
  xcodebuild -project "$REPO/Relay.xcodeproj" -scheme Relay -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED_DATA" \
    build CODE_SIGNING_ALLOWED=NO -quiet
fi

BUILT_APP="$DERIVED_DATA/Build/Products/Debug/Relay.app"
[[ -d "$BUILT_APP" ]] || { echo "No Debug build at $BUILT_APP" >&2; exit 1; }

echo "Preparing a copy with bundle id $BUNDLE_ID…"
rm -rf "$APP_COPY"
cp -R "$BUILT_APP" "$APP_COPY"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_COPY/Contents/Info.plist"
codesign --force --deep -s - "$APP_COPY" >/dev/null 2>&1

# A fresh defaults domain would show first-launch prompts over the recording.
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
defaults write "$BUNDLE_ID" relay_previous_import_prompt_answered_v1 -bool true
defaults write "$BUNDLE_ID" relay_whatsnew_last_seen_version -string "999"
defaults write "$BUNDLE_ID" dashboard_tutorial_seen -bool true
defaults write "$BUNDLE_ID" dashboard_automation_tutorial_seen -bool true
defaults write "$BUNDLE_ID" automationScopePrimerShown -bool true
defaults write "$BUNDLE_ID" SUEnableAutomaticChecks -bool false
defaults write "$BUNDLE_ID" SUHasLaunchedBefore -bool true
# No Bonjour advertising or discovery of real Macs; the Sync & Mirror clip shows it off.
defaults write "$BUNDLE_ID" lan_sharing_enabled -bool false
# Shure Overview is a preview feature.
defaults write "$BUNDLE_ID" relay_preview_features_enabled -bool true
# Sample receivers, served by the simulator.
DEVICES_HEX="$(python3 -I "$SIMULATOR" --print-devices | python3 -I "$REPO/Tools/TutorialCapture/sample_devices.py" | xxd -p | tr -d '\n')"
defaults write "$BUNDLE_ID" external_devices_v1 -data "$DEVICES_HEX"

echo "Starting the wireless simulator…"
python3 -I "$SIMULATOR" >/dev/null 2>&1 &
SIM_PID=$!
trap 'kill "$SIM_PID" 2>/dev/null || true' EXIT
sleep 1

# Belt and braces: the copy shouldn't write SharedValues.json, but check.
SV_BEFORE=""
[[ -f "$SHARED_VALUES" ]] && SV_BEFORE="$(shasum "$SHARED_VALUES" | cut -d' ' -f1)"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
echo "Recording: $LESSON"
"$APP_COPY/Contents/MacOS/Relay" -RelayTutorialCapture "$LESSON" -RelayTutorialCaptureOut "$OUT_DIR" \
  -ApplePersistenceIgnoreState YES 2>&1 | grep "\[TutorialCapture\]" || true

if [[ -n "$SV_BEFORE" && "$(shasum "$SHARED_VALUES" | cut -d' ' -f1)" != "$SV_BEFORE" ]]; then
  echo "WARNING: SharedValues.json changed during the run. If no other Relay was open, restore it from a backup." >&2
fi

shopt -s nullglob
clips=("$OUT_DIR"/learn-*.mp4)
if [[ ${#clips[@]} -eq 0 ]]; then
  echo "No clips were written." >&2
  exit 1
fi
mkdir -p "$MEDIA_DIR"
for f in "$OUT_DIR"/learn-*.mp4 "$OUT_DIR"/learn-*-poster.jpg; do
  # Probe storyboards are experiments; they stay out of the app.
  [[ "$(basename "$f")" == learn-probe-* ]] && continue
  cp "$f" "$MEDIA_DIR"/
done
echo "Copied ${#clips[@]} clip(s) to $MEDIA_DIR:"
ls -lh "$MEDIA_DIR" | awk 'NR>1 {print "  " $5 "  " $9}'

if [[ $KEEP -eq 0 ]]; then
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -rf "$APP_COPY" "$OUT_DIR"
fi
