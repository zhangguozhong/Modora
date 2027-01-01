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

# 使用相同的编译条件和源码校验工具与真实运行时，不靠拼接 Swift 文件模拟跨模块身份。
xcrun swiftc -package-name Modora -parse-as-library -I "$d" -load-plugin-library "$d/libModoraMacros.dylib" \
    -module-name ModoraDeepLink -emit-module -emit-module-path "$tmp/ModoraDeepLink.swiftmodule" \
    -emit-library -static ModoraDeepLink/*.swift -o "$tmp/libModoraDeepLink.a"
for scenario in VALID OWNER UNBOUND CYCLE MISSING LIFETIME ROUTE LINK LEGACY; do
    echo "Product parity: $scenario"
    folder="$tmp/$scenario"
    mkdir -p "$folder/lists"
    export MODORA_CHECK_DIR="$folder"
    export SWIFT_ACTIVE_COMPILATION_CONDITIONS="$scenario"
    for module in Contracts First Second App; do
        file="$PWD/Tests/Fixtures/Product/$module.swift"
        echo "$file" > "$folder/lists/$module.txt"
        PRODUCT_MODULE_NAME="$module" Examples/Targets/check.sh catalog
        if [[ $module != App ]]; then
            xcrun swiftc -parse-as-library -D "$scenario" -I "$folder" -I "$d" -I "$tmp" \
                -load-plugin-library "$d/libModoraMacros.dylib" -emit-module -emit-object \
                -module-name "$module" -emit-module-path "$folder/$module.swiftmodule" "$file" -o "$folder/$module.o"
        fi
    done
    modora_compile_probe "$d" -D "$scenario" -module-name App -I "$folder" -I "$tmp" \
        Tests/Fixtures/Product/App.swift "$folder"/*.o "$tmp/libModoraDeepLink.a" -o "$folder/host"
    "$folder/host" > "$folder/actual"
    status=0
    Examples/Targets/check.sh audit --combined \
        --actual "$folder/actual" 2>"$folder/log" || status=$?
    cat "$folder/log"
    case "$scenario" in
        UNBOUND) expected="missing application owner Contracts.Shop" ;;
        VALID|OWNER) test "$status" -eq 0; continue ;;
        CYCLE) expected='cycle: Contracts.A -> Contracts.B -> Contracts.A' ;;
        MISSING) expected='missing service Contracts.B' ;;
        LIFETIME) expected='lifetime (session -> page)' ;;
        ROUTE) expected='duplicate route Contracts.Page' ;;
        LINK|LEGACY) expected='ambiguous DeepLink' ;;
    esac
    test "$status" -eq 1
    grep -Fq "$expected" "$folder/log"
    grep -Eq 'swift:[0-9]+:[0-9]+: error:' "$folder/log"
    if grep -Fq "$PWD" "$folder/audit.json"; then exit 1; fi
    if [[ $scenario == LINK || $scenario == ROUTE || $scenario == UNBOUND ]]; then
        status=0
        Tools/modora audit "$folder"/catalogs/{Contracts,First,Second,App}.json --strict --complete --actual "$folder/actual" || status=$?
        test "$status" -eq 3
    fi
done
python3 Tests/ScopeParity.py "$tmp/parity" "$d"
