#!/bin/bash
# 使用 route-performance.sh --build-only 生成的本地 after 目录，不解析包或下载工具链。
set -euo pipefail
cd "$(dirname "$0")/.."
products=${1:?请提供优化构建目录}
rounds=${2:?请提供正整数轮数}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
source Tests/modules.sh
compiler="${SWIFTC:-$(xcrun -f swiftc)}"
major=$("$compiler" --version | awk '/Swift version/{for(i=1;i<NF;i++) if($i=="version") print int($(i+1))}')
modes=(5)
if (( major >= 6 )); then
    modes+=(6)
fi
for mode in "${modes[@]}"; do
    modora_compile_probe "$products" -swift-version "$mode" \
        Tests/ReleaseBoundaryStress.swift -o "$tmp/boundary"
    echo "Swift $mode"
    "$tmp/boundary" "$rounds"
    if [[ -f "$products/ModoraModule.swiftmodule" ]]; then
        modora_compile_probe "$products" -swift-version "$mode" Tests/EntryStress.swift -o "$tmp/entry"
        "$tmp/entry" "$rounds" "${3:-8}"
        if [[ -f Tests/IsolationStress.swift ]]; then
            modora_compile_probe "$products" -swift-version "$mode" Tests/IsolationStress.swift -o "$tmp/isolation"
            "$tmp/isolation" "$((rounds+1))" "${3:-8}"
        fi
        modora_compile_probe "$products" -swift-version "$mode" Tests/EntryScene.swift -o "$tmp/scene"
        "$tmp/scene"
    fi
done
