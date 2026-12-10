#!/bin/sh
# Runs the MinimalSyncCore tests inside an iOS simulator.
# Usage: app/scripts/test-core-ios.sh [simulator name or UDID]   (default: "iPhone 17")
#
# Plain `xcodebuild test` is the normal way. This script exists because in some sessions
# (no logged-in GUI, automation) xcodebuild fails with "Failed to prevent system sleep".
# It builds the test bundle and runs it with Apple's xctest runner inside the booted simulator.
# That runner has no keychain entitlement, so the Keychain suite skips itself here; it runs on the Mac.
set -eu
cd "$(dirname "$0")/../Core"
DEVICE="${1:-iPhone 17}"
UDID=$(xcrun simctl list devices available | grep -F "$DEVICE (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
[ -n "$UDID" ] || { echo "No available simulator named '$DEVICE'. List them with: xcrun simctl list devices available"; exit 1; }

DD=../build/CoreDerivedData
xcodebuild build-for-testing -quiet -scheme MinimalSyncCore -destination "id=$UDID" -derivedDataPath "$DD"
PRODUCTS="$(cd "$DD/Build/Products/Debug-iphonesimulator" && pwd)"
PLATFORM="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer"

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$PRODUCTS:$PLATFORM/Library/Frameworks" \
SIMCTL_CHILD_DYLD_LIBRARY_PATH="$PRODUCTS:$PLATFORM/usr/lib" \
  xcrun simctl spawn "$UDID" "$PLATFORM/Library/Xcode/Agents/xctest" "$PRODUCTS/MinimalSyncCoreTests.xctest" 2>&1 | tee /dev/stderr | grep -q "Test run with .* passed"
