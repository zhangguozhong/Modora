#!/bin/bash
# 只复用本地 SwiftPM 与两个示例的构建产物，不在检查过程中下载依赖。
set -euo pipefail
cd "$(dirname "$0")/../.."
source Tests/modules.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mac="$PWD/.work/spm/debug"
products="$PWD/.work/integration"
modora_pod_flags "$products/ModoraPodExample/Build/Products/Release-iphonesimulator"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
# SwiftPM 内部 target 可能只输出目标文件。优先使用产品静态库，缺少时使用对应目标文件。
libs=()
for name in Modora ModoraUIKit ModoraSwiftUI "${modora_modules[@]}"; do
    if [[ -f "$mac/lib$name.a" ]]; then
        libs+=("-l$name")
    else
        libs+=("$mac/$name.o")
    fi
done
for version in 5 6; do
    xcrun swiftc -parse-as-library -warnings-as-errors -swift-version "$version" \
        -I "$mac" -L "$mac" "${libs[@]}" \
        Examples/Recipes/{Checkout,CitySelection,SessionUpdates,WindowServices}.swift Tests/Recipes/Checks.swift \
        -o "$work/check"
    "$work/check"
    for package in SwiftPM Pod; do
        if [[ "$package" == SwiftPM ]]; then
            flags=(-I "$products/ModoraPackageExample/Build/Products/Release-iphonesimulator")
        else
            flags=("${modora_search[@]}")
        fi
        xcrun swiftc -typecheck -warnings-as-errors -swift-version "$version" \
            -target "$(uname -m)-apple-ios15.0-simulator" -sdk "$sdk" "${flags[@]}" Examples/Recipes/*.swift
        echo "PASS $package Swift $version"
    done
done
