#!/bin/bash
# UI tests only on a simulator. The device build never signs or installs.
set -euo pipefail
cd "$(dirname "$0")"
# 优先按当前 SDK 匹配已安装的运行时。直接取列表末项可能让旧 XCTest
# 控制跨代系统，造成 URL 交付失败。显式指定设备时仍允许跨版本回归。
target="${SIMULATOR_ID:-}"
if [[ -z "$target" ]]; then
    selection=$(python3 - <<'PYTHON'
import json, os, pathlib, plistlib, re, subprocess

def version(value):
    return tuple(map(int, value.split(".")[:2]))

# 只读取已安装的设备和 SDK，保留本机或调用方显式指定的开发环境。
devices = json.loads(subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"]
))["devices"]
phones = []
for key, rows in devices.items():
    match = re.search(r"\.iOS-(\d+)-(\d+)", key)
    if not match:
        continue
    runtime = tuple(map(int, match.groups()))
    if runtime >= (17, 0):
        phones.extend((runtime, d["state"] == "Booted", d["udid"])
                      for d in rows if d["name"].startswith("iPhone"))
if not phones:
    raise SystemExit("Install an iPhone simulator (iOS 17+).")

sdk = version(subprocess.check_output(
    ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], text=True
))
developer = ""
if os.getenv("GITHUB_ACTIONS") == "true" and not os.getenv("DEVELOPER_DIR"):
    # 运行器有多套 Xcode 时优先使用有配套模拟器的最新版本，不修改系统设置。
    tools = []
    for app in pathlib.Path("/Applications").glob("Xcode*.app"):
        root = app / "Contents/Developer"
        info = root / "Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk/SDKSettings.plist"
        if info.is_file() and (root / "usr/bin/xcodebuild").exists():
            candidate = version(plistlib.loads(info.read_bytes())["Version"])
            if any(runtime == candidate for runtime, _, _ in phones):
                tools.append((candidate, str(root)))
    if tools:
        sdk, developer = max(tools)
phone = max(phones, key=lambda row: (row[0] == sdk, row[0] <= sdk, row))
print(phone[2] + "|" + developer)
PYTHON
)
    target=${selection%%|*}
    developer=${selection#*|}
    if [[ -n "$developer" ]]; then export DEVELOPER_DIR="$developer"; fi
fi
echo "Testing with simulator $target"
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

# 普通验证只跑 Demo。发布验证在同一套 Xcode 下串行执行，避免两个 App
# 争抢前台导致系统转场被打断。只查找已安装的模拟器，不安装运行时。
if [[ "${MODORA_RELEASE_CHECKS:-0}" == core ]]; then
    xcrun simctl bootstatus "$target" -b
    SIMULATOR_ID="$target" bash Tests/Navigation/check.sh --core
elif [[ "${MODORA_RELEASE_CHECKS:-0}" == 1 ]]; then
    export SIMULATOR_ID="$target"
    if [[ -z "${IPAD_SIMULATOR_ID:-}" ]]; then
        IPAD_SIMULATOR_ID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if not any(d["udid"] == sys.argv[1] for d in devices):
        continue
    pads = [d for d in devices if d["name"].startswith("iPad")]
    if pads:
        print(max(pads, key=lambda d: d["state"] == "Booted")["udid"])
        break
else:
    sys.exit("未验证双窗口，请通过 IPAD_SIMULATOR_ID 指定可用的 iPad 模拟器")
' "$target")
    fi
    export IPAD_SIMULATOR_ID
    xcrun simctl bootstatus "$SIMULATOR_ID" -b
    xcrun simctl bootstatus "$IPAD_SIMULATOR_ID" -b
    bash Tests/Navigation/check.sh
    # 标签作业随后还会校验工作树。不同 CocoaPods 版本可能改写锁文件，
    # 因此只在发布 CI 中使用本次提交的独立源码副本，绝不重置用户目录。
    if [[ "${GITHUB_ACTIONS:-}" == true && "${GITHUB_REF_TYPE:-}" == tag ]]; then
        stage=$(mktemp -d)
        trap 'rm -rf "$stage"' EXIT
        git archive HEAD | tar -xf - -C "$stage"
        cd "$stage"
    fi
    bash Examples/verify.sh
    bash Tests/UIKitContracts.sh
    python3 Tests/Readme/check.py --simulator "$SIMULATOR_ID"
fi
