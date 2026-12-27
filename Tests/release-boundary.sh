#!/bin/bash
# 使用 route-performance.sh --build-only 生成的本地 after 目录，不解析包或下载工具链。
set -euo pipefail
cd "$(dirname "$0")/.."
products=${1:?请提供优化构建目录}
rounds=${2:?请提供正整数轮数}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
compiler="${SWIFTC:-$(xcrun -f swiftc)}"
major=$("$compiler" --version | awk '/Swift version/{for(i=1;i<NF;i++) if($i=="version") print int($(i+1))}')
modes=(5)
if (( major >= 6 )); then
    modes+=(6)
fi
for mode in "${modes[@]}"; do
    "$compiler" -sdk "$(xcrun --sdk macosx --show-sdk-path)" -O -whole-module-optimization -swift-version "$mode" -parse-as-library \
        -I "$products" -L "$products" -load-plugin-library "$products/libModoraMacros.dylib" \
        -lModoraCore -lModoraRegistry Tests/ReleaseBoundaryStress.swift -o "$tmp/boundary"
    echo "Swift $mode"
    "$tmp/boundary" "$rounds"
done
