#!/bin/bash
# Run against a booted simulator. Only the sample bundle IDs are installed.
set -euo pipefail
cd "$(dirname "$0")"
device="${SIMULATOR_ID:-booted}"
work="$PWD/../.work/integration"
mkdir -p "$work"
export COCOAPODS_DISABLE_STATS=true
(cd CocoaPods && pod install --no-repo-update)
(cd UIKit && pod install --no-repo-update)
check() {
    local name=$1
    shift
    local derived="$work/$name"
    xcodebuild "$@" -scheme "$name" -configuration Release -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$derived" build > "$work/$name.log" 2>&1 || {
        tail -5 "$work/$name.log" >&2
        exit 1
    }
    local app="$derived/Build/Products/Release-iphonesimulator/$name.app"
    xcodebuild "$@" -scheme "$name" -configuration Release -destination "generic/platform=iOS" \
        CODE_SIGNING_ALLOWED=NO -derivedDataPath "$derived" build > "$work/$name-device.log" 2>&1
    local bundle
    bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
    python3 ../Tools/check-product.py "$app" "$derived/Build/Products/Release-iphoneos/$name.app"
    xcrun simctl install "$device" "$app"
    local output="$work/$name.stdout"
    : > "$output"
    xcrun simctl launch --terminate-running-process --stdout="$output" "$device" "$bundle" --verify-modora
    for ((t=0;t<60;t++)); do
        if grep -q 'PASS: Modora Swift 5' "$output"; then
            if [[ "$name" == *UIKit* || "$name" == *Native* ]]; then
                if ! grep -q 'PASS: process event' "$output"; then sleep 0.25; continue; fi
                xcrun otool -L "$app/$name" > "$work/$name.libs"
                if grep -q '/SwiftUI.framework/' "$work/$name.libs"; then exit 1; fi
            fi
            echo "PASS $name: Swift 5 discovery, injection, routing and reload"
            return
        fi
        sleep 0.25
    done
    echo "No completion from $name" >&2
    exit 1
}
check ModoraPodExample -workspace CocoaPods/ModoraPodExample.xcworkspace
check ModoraPackageExample -project SwiftPM/ModoraPackageExample.xcodeproj
check ModoraUIKitExample -workspace UIKit/ModoraUIKitExample.xcworkspace
check ModoraNativePackageExample -project SwiftPM/ModoraPackageExample.xcodeproj
