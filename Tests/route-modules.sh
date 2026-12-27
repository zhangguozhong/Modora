#!/bin/bash
# 复用示例安装校验生成的静态 Pod，先编译调用方，再编译业务实现。只在指定模拟器运行。
set -euo pipefail
cd "$(dirname "$0")/.."
products="$PWD/.work/integration/ModoraPodExample/Build/Products"
source Tests/modules.sh
modora_pod_flags "$products/Release-iphonesimulator"
if [[ -n "${MODORA_TEST_PLUGIN:-}" ]]; then
    plugins=("$MODORA_TEST_PLUGIN")
else
    plugins=("$products"/ModoraPlugins/*/libModoraMacros.dylib)
fi
[[ -f "${plugins[0]}" && ${#plugins[@]} -eq 1 ]] || { echo "请先运行 Examples/verify.sh "; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
for version in 5 6; do
    dir="$work/$version"
    mkdir -p "$dir"
    flags=(-sdk "$sdk" -target "$(uname -m)-apple-ios17.0-simulator" -swift-version "$version" -I "$dir" "${modora_search[@]}" -load-plugin-library "${plugins[0]}")
    for module in Contracts Caller Feature; do
        xcrun --sdk iphonesimulator swiftc "${flags[@]}" -parse-as-library -module-name "$module" -emit-module -emit-module-path "$dir/$module.swiftmodule" -c "Tests/RouteModules/$module.swift" -o "$dir/$module.o"
    done
    xcrun --sdk iphonesimulator swiftc "${flags[@]}" "$dir"/*.o "${modora_link[@]}" -o "$dir/check"
    xcrun simctl spawn "${SIMULATOR_ID:-booted}" "$dir/check"
    # 错误的输出类型必须在宏展开后无法编译，不能退化成运行时才检查。
    sed 's/request: CardRequest/request: PageRequest/' Tests/RouteModules/Feature.swift > "$dir/Invalid.swift"
    if xcrun --sdk iphonesimulator swiftc "${flags[@]}" -typecheck "$dir/Invalid.swift" >"$dir/errors" 2>&1; then
        echo '错误输出未被拒绝'; exit 1
    fi
    grep -q 'PageDisplaying\|PageRequest.Output' "$dir/errors" || { cat "$dir/errors"; exit 1; }
done
