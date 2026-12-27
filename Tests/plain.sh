#!/bin/bash
# 直接从源码构建核心库，无需 UI 框架或外部测试产物。
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=${SWIFTC:-$(xcrun -f swiftc)}
v=$("$compiler" --version | awk '/Swift version/{for(i=1;i<NF;i++) if($i=="version") print $(i+1)}' | cut -d. -f1,2)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# 显式指定时让插件、注册器与调用方切换到同一套旧版类表格式。
flags=(-sdk "$(xcrun --sdk macosx --show-sdk-path)")
if [[ "${MODORA_TEST_CLASSLIST:-0}" == 1 ]]; then
    export SWIFT_ACTIVE_COMPILATION_CONDITIONS=MODORA_TEST_CLASSLIST
    flags+=(-DMODORA_TEST_CLASSLIST)
fi
SRCROOT="$PWD" BUILT_PRODUCTS_DIR="$tmp" sh ModoraMacros/build.sh
for module in ModoraRegistry ModoraCore; do
    sources=()
    while IFS= read -r -d "" file; do sources+=("$file"); done < <(find "$module" -name "*.swift" -print0)
    "$compiler" "${flags[@]}" -I "$tmp" -load-plugin-library "$tmp/libModoraMacros.dylib" \
        -emit-module -module-name "$module" -emit-module-path "$tmp/$module.swiftmodule" \
        -emit-library -static "${sources[@]}" -o "$tmp/lib$module.a"
done
modes=(5)
if (( ${v%%.*} >= 6 )); then modes+=(6); fi
for mode in "${modes[@]}"; do
    "$compiler" "${flags[@]}" -swift-version "$mode" -O -I "$tmp" -L "$tmp" -load-plugin-library "$tmp/libModoraMacros.dylib" \
        -parse-as-library -lModoraRegistry -lModoraCore Tests/PlainSwift.swift -o "$tmp/plain-$mode"
    "$tmp/plain-$mode"
    xcrun otool -L "$tmp/plain-$mode" > "$tmp/plain-$mode.libs"
    if grep -q '/SwiftUI.framework/' "$tmp/plain-$mode.libs"; then exit 1; fi
done

# Swift 6 客户端可以导入以 Swift 5 模式编译的库，无法覆盖核心库自身的并发诊断。
# 使用同一工具链与本地插件另外生成静态库，让编译器执行完整的数据隔离检查。
if (( ${v%%.*} >= 6 )); then
    core_sources=()
    while IFS= read -r -d "" file; do
        core_sources+=("$file")
    done < <(find ModoraCore -name "*.swift" -print0)
    "$compiler" "${flags[@]}" -swift-version 6 -strict-concurrency=complete \
        -whole-module-optimization -parse-as-library -module-name ModoraCore \
        -I "$tmp" -load-plugin-library "$tmp/libModoraMacros.dylib" \
        -emit-library -static "${core_sources[@]}" -o "$tmp/libModoraCoreStrict.a"
    echo "PASS: ModoraCore, Swift 6 strict concurrency"
fi
