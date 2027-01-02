#!/bin/bash
# 使用已启动的模拟器和已有 SwiftPM 对象文件。每次测试使用独立标识，退出时仅卸载本次宿主。
set -euo pipefail
cd "$(dirname "$0")/../.."
device=${1:-booted}
products="$PWD/.work/integration/ModoraPackageExample/Build/Products/Release-iphonesimulator"
id="org.modora.recipes.test-$(uuidgen)"
work=$(mktemp -d)
installed=no
cleanup() {
    if [[ $installed == yes ]]; then xcrun simctl uninstall "$device" "$id" || echo "卸载失败 $id" >&2; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
app="$work/Recipes.app"
mkdir "$app"
xcrun --sdk iphonesimulator swiftc -parse-as-library -warnings-as-errors -swift-version 6 \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$(uname -m)-apple-ios15.0-simulator" \
    -I "$products" "$products"/Modora*.o Examples/Recipes/*.swift Tests/Recipes/UITest.swift -o "$app/Recipes"
cat > "$app/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>Recipes</string>
<key>CFBundleName</key><string>Recipes</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$app"
xcrun simctl install "$device" "$app"
installed=yes
result="$(xcrun simctl get_app_container "$device" "$id" data)/Documents/result"
xcrun simctl launch "$device" "$id"
for ((i=0; i<150; i++)); do
    if [[ -s "$result" ]]; then
        cat "$result"
        grep -q '^PASS' "$result"
        exit
    fi
    sleep 0.2
done
echo "模拟器未返回测试结果" >&2
exit 1
