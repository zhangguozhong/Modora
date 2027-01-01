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
    # 离线验证时只允许使用现有的锁文件和缓存；首次接入保留 Xcode 自带的解析行为。
    if [[ "${MODORA_OFFLINE:-0}" == 1 ]]; then
        set -- -disableAutomaticPackageResolution -skipPackageUpdates "$@"
    fi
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
    verify_navigation "$name" "$bundle" "$app"
    verify_navigation "$name" "$bundle" "$app" --default-container
    verify_navigation "$name" "$bundle" "$app" --navigation-adapter
}
# 每个接入工程分别运行自定义导航、原有单页容器和系统栈适配器，确保三条展示路径都能卸载、重开。
verify_navigation() {
    local name=$1 bundle=$2 app=$3
    shift 3
    # 交给模拟器创建独占输出文件，避免复用旧日志导致误判或启动被拒绝。
    local output="$work/$(uuidgen).stdout" launch pid
    launch=$(xcrun simctl launch --terminate-running-process --stdout="$output" "$device" "$bundle" --verify-modora "$@")
    echo "$launch"
    pid=${launch##* }
    for ((t=0;t<60;t++)); do
        if grep -q 'PASS: Modora Swift 5' "$output"; then
            if [[ "$name" == *UIKit* || "$name" == *Native* ]]; then
                if ! grep -q 'PASS: process event' "$output"; then sleep 0.25; continue; fi
                xcrun otool -L "$app/$name" > "$work/$name.libs"
                if grep -q '/SwiftUI.framework/' "$work/$name.libs"; then exit 1; fi
            fi
            # 通过标记之后仍可能发生导航回写，确保进程没有崩溃或重复执行验收。
            sleep 2
            if ! kill -0 "$pid" 2>/dev/null || [[ "$(grep -c 'PASS: Modora Swift 5' "$output")" != 1 ]]; then
                echo "Unstable client after completion: $name" >&2
                exit 1
            fi
            echo "PASS $name $*: Swift 5 discovery, injection, routing and reload"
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
