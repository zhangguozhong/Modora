#!/bin/bash
# 在真实的四个 Swift 模块上验证跨目标装配。可以传入已编译的本地静态模块以复用缓存。
set -euo pipefail
cd "$(dirname "$0")/.."
source Tests/modules.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
d=${1:-"$tmp/modules"}
if [[ $# == 0 ]]; then modora_build_modules "$d" static -whole-module-optimization; fi
d=$(cd "$d" && pwd)
SWIFT_TARGET=$(xcrun swiftc -print-target-info | python3 -c 'import json,sys;print(json.load(sys.stdin)["target"]["triple"])')
export SWIFT_TARGET CONFIGURATION=Release
for module in Contracts Provider Caller; do
    xcrun swiftc -O -parse-as-library -I "$d" -I "$tmp" -load-plugin-library "$d/libModoraMacros.dylib" \
        -emit-module -emit-object -module-name "$module" -emit-module-path "$tmp/$module.swiftmodule" \
        "Examples/Targets/$module.swift" -o "$tmp/$module.o"
done
for variant in full partial; do
    objects=("$tmp/Contracts.o" "$tmp/Caller.o")
    if [[ $variant == full ]]; then objects+=("$tmp/Provider.o"); fi
    modora_compile_probe "$d" -module-name App -I "$tmp" Examples/Targets/App.swift "${objects[@]}" -o "$tmp/$variant"
done
"$tmp/full" > "$tmp/full.txt"
"$tmp/partial" --manifest > "$tmp/partial.txt"
# 限定名调用与短名注册可在编译器内正确匹配，工具不能仅凭字符串差异报告缺失。
sed 's/Contracts.Login.self/Login.self/' Examples/Targets/Provider.swift > "$tmp/Short.swift"
xcrun swiftc -parse-as-library -I "$d" -I "$tmp" -load-plugin-library "$d/libModoraMacros.dylib" \
    -emit-object -module-name Provider "$tmp/Short.swift" -o "$tmp/Short.o"
modora_compile_probe "$d" -module-name App -I "$tmp" Examples/Targets/App.swift \
    "$tmp/Contracts.o" "$tmp/Caller.o" "$tmp/Short.o" -o "$tmp/short"
"$tmp/short" > "$tmp/short.txt"
diff "$tmp/full.txt" "$tmp/short.txt"
python3 Tests/TargetCatalog.py "$tmp"
