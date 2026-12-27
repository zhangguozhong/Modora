#!/bin/bash
# 覆盖普通静态库的按需链接。宏生成的业务记录在客户端内，不能靠 -ObjC 加载整库。
set -euo pipefail
cd "$(dirname "$0")/.."
source Tests/modules.sh
compiler=${SWIFTC:-$(xcrun -f swiftc)}
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
# 支持旧工具链。Swift 6 及以上同时覆盖两种客户端模式。
versions=(5)
wmo_version=5
major=$("$compiler" --version | awk '/Swift version/ {split($0,v,"Swift version "); print int(v[2])}')
if (( major >= 6 )); then
    versions+=(6)
    wmo_version=6
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

check_client() {
    local name=$1 module api
    shift
    local dir="$dst/$version-$name" source="Tests/Linkage/$name.swift"
    local flags=(-swift-version "$version" -parse-as-library -I "$dir" -load-plugin-library "$dst/libModoraMacros.dylib")
    local archives=() missing=()
    mkdir "$dir"
    # 只暴露实际依赖的接口，按绝对路径链接静态库，避免从公共搜索目录自动补齐其他模块。
    for module in "$@" ModoraPresentation ModoraCore ModoraRegistry; do
        ln -s "$dst/$module.swiftmodule" "$dir/"
        archives+=("$dst/lib$module.a")
    done
    "$compiler" "${flags[@]}" -O -Xlinker -dead_strip "$source" "${archives[@]}" -o "$dir/client"

    # 复用客户端原有的 import，逐个核对缺失成员的诊断，其他编译错误不能代替。
    case "$name" in
        Router) missing=(start service startupMetrics subApps) ;;
        Inline) missing=(service) ;;
        Prewarm) missing=(canOpen service routeProviders) ;;
        Lazy) missing=(canOpen) ;;
    esac
    {
        grep '^import ' "$source"
        echo '@MainActor func unavailable(_ manager: ModoraManager) {'
        for api in "${missing[@]}"; do echo "    _ = manager.$api"; done
        echo '}'
    } > "$dir/Unavailable.swift"
    if "$compiler" "${flags[@]}" -typecheck "$dir/Unavailable.swift" > "$dir/errors" 2>&1; then
        echo "$name 意外暴露了未选择的 API" >&2
        exit 1
    fi
    for api in "${missing[@]}"; do
        grep -Fq "has no member '$api'" "$dir/errors" || { cat "$dir/errors"; exit 1; }
    done
    echo "Swift $version $mode $name"
    "$dir/client"
}

# 两种归档布局各构建一次，由四个客户端共享。两种 Swift 语言模式都验证客户端行为。
for mode in non-wmo wmo; do
    dst="$tmp/$mode"
    if [[ "$mode" == non-wmo ]]; then
        modora_build_modules "$dst" static -O -swift-version 5 -no-whole-module-optimization
    else
        modora_build_modules "$dst" static -O -swift-version "$wmo_version" -whole-module-optimization
    fi
    for version in "${versions[@]}"; do
        check_client Router ModoraRouter
        check_client Inline ModoraModule ModoraRouter
        check_client Prewarm ModoraModule
        check_client Lazy ModoraModule ModoraService
    done
done
echo "PASS: 静态库按需链接"
