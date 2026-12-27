#!/bin/bash
# UI tests only on a simulator. The device build never signs or installs.
set -euo pipefail
cd "$(dirname "$0")"
target="${SIMULATOR_ID:-$(xcrun simctl list devices available -j | python3 -c '
import sys,json
devices = [d for version, rows in json.load(sys.stdin)["devices"].items() if ".iOS-" in version and int(version.split(".iOS-")[1].split("-")[0]) >= 17 for d in rows if d["name"].startswith("iPhone")]
devices.sort(key=lambda d: d["state"] == "Booted")
print(devices[-1]["udid"] if devices else "")')}"
[[ -n "$target" ]] || { echo "Install an iPhone simulator (iOS 17+)." >&2; exit 1; }
derived=.build
if [[ "${MODORA_TEST_CLASSLIST:-0}" == 1 ]]; then derived=.work/ios-classlist; fi
build() {
    if [[ "${MODORA_TEST_CLASSLIST:-0}" == 1 ]]; then
        set -- -derivedDataPath "$derived" 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MODORA_TEST_CLASSLIST' "$@"
    else
        set -- -derivedDataPath "$derived" "$@"
    fi
    xcodebuild -project ModoraDemo.xcodeproj -scheme ModoraDemo "$@"
}
build -destination "platform=iOS Simulator,id=$target" -parallel-testing-enabled NO test
build -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
build -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
python3 Tools/check-product.py "$derived"/Build/Products/Release-{iphonesimulator,iphoneos}/ModoraDemo.app
