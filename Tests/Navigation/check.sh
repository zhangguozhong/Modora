#!/bin/bash
# 显式传入已启动的模拟器。独立临时 bundle 不覆盖宿主应用或已有测试数据。
set -euo pipefail
cd "$(dirname "$0")/../.."
source Tests/modules.sh
modora_test_workspace navigation
build="$out/objects"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
target="$(uname -m)-apple-ios16.0-simulator"
modora_build_modules "$build" static -swift-version "${MODORA_NAV_SWIFT_VERSION:-5}" -whole-module-optimization -sdk "$sdk" -target "$target"
run_probe() (
    set -eu
    device=$1
    shift
    bundle="local.modora.verification.$(uuidgen)"
    app="$build/Probe.app"
    mkdir -p "$app"
    python3 - "$bundle" "$app" <<'PY'
import sys, plistlib
with open(sys.argv[2]+'/Info.plist','wb') as fp:
    plistlib.dump(dict(UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes":True,"UISceneConfigurations":{}},
        UIDeviceFamily=[1,2],CFBundleExecutable="Probe",CFBundleIdentifier=sys.argv[1],CFBundleName="Probe",
        CFBundlePackageType="APPL",CFBundleVersion="1",CFBundleShortVersionString="1.0",UILaunchScreen={},
        MinimumOSVersion="16.0",CFBundleSupportedPlatforms=["iPhoneSimulator"]), fp)
PY
    SDKROOT="$sdk" xcrun swiftc -swift-version "${MODORA_NAV_SWIFT_VERSION:-5}" -sdk "$sdk" -target "$target" -package-name Modora -parse-as-library -I "$build" -L "$build" \
        -load-plugin-library "$build/libModoraMacros.dylib" "${modora_libs[@]}" "$@" -o "$app/Probe"
    codesign -s - -f "$app"
    xcrun simctl install "$device" "$app"
    trap 'xcrun simctl uninstall "$device" "$bundle"' EXIT
    xcrun simctl launch "$device" "$bundle"
    report="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents/report"
    for i in {1..240}; do
        if grep -Eq 'DONE|ERROR|^FAIL ' "$report" 2>/dev/null; then break; fi
        sleep 1
    done
    # 在卸载模拟器应用前保存每个探针的完整输出，失败时同样保留。
    tee -a "$out/report.log" < "$report"
    grep -q DONE "$report" && ! grep -Eq 'FAIL|ERROR' "$report"
)
# 同包回归测试能够模拟确认阶段重入，外部 API 由独立 SPM 和 Pod 示例验证。
ui=(ModoraUIKit/Navigation/*.swift ModoraSwiftUI/{ModuleControllerView,ModuleHostView}.swift ModoraSwiftUI/Navigation/*.swift)
# 单独编译，避免普通页面的测试策略扩展影响旧版默认保护策略。
run_probe "${SIMULATOR_ID:?}" -DMIXED_NAVIGATION "${ui[@]}" Tests/Navigation/{Adapters,Existing,ManagedSegment,MixedNavigation}.swift
if [[ "${1:-}" == --mixed ]]; then exit 0; fi
run_probe "${SIMULATOR_ID:?}" "${ui[@]}" Tests/Navigation/Regression/*.swift
# 合并请求只执行核心导航事务。完整发布验证继续检查原生适配器和双窗口。
if [[ "${1:-}" == --core ]]; then exit 0; fi
run_probe "$SIMULATOR_ID" "${ui[@]}" Tests/Navigation/{Adapters,Existing,ManagedSegment}.swift
if [[ -n "${IPAD_SIMULATOR_ID:-}" ]]; then
    run_probe "$IPAD_SIMULATOR_ID" "${ui[@]}" Tests/Navigation/Windows.swift
fi
