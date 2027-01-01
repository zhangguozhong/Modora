#!/bin/bash
# 在同一 SDK、相同编译参数下比较已发布版本与当前源码。基线来自本地 Git，
# 不修改工作树、不运行包解析器。可传入上一个发布标签或明确的基线提交。
set -euo pipefail
cd "$(dirname "$0")/.."
source Tests/modules.sh
base=${1:-$(git describe --tags --abbrev=0 --match '[0-9]*.[0-9]*.[0-9]*' HEAD^)}
commit=$(git rev-parse --verify "$base^{commit}")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/base"
git archive "$commit" | tar -xf - -C "$tmp/base"
# 对照组保留标签中的全部 Swift 源码和宏实现，仅统一宿主构建工具，兼容旧 Xcode 的 lipo。
cp ModoraMacros/build_plugin.py "$tmp/base/ModoraMacros/"
modules=("${modora_modules[@]}" ModoraUIKit ModoraSwiftUI Modora ModoraDeepLink ModoraTesting)
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
arch=$(uname -m)
# 部署下限取自包清单，防止项目升级后检查仍按旧系统构建。
minimum=$(sed -nE 's/.*\.iOS\(\.v([0-9_]+)\).*/\1/p' Package.swift | tr _ .)
test -n "$minimum"
flags=(-sdk "$sdk" -target "$arch-apple-ios$minimum-simulator")
build() (
    cd "$1"
    local dst=$2 module file
    mkdir "$dst"
    SRCROOT="$PWD" BUILT_PRODUCTS_DIR="$dst" sh ModoraMacros/build.sh
    for module in "${modules[@]}"; do
        # 可选产品首次出现时只有新版本有符号图。既有产品缺失仍须失败。
        if [[ "$dst" == "$tmp/old" && ! -d "$module" && ! -e "$module.podspec" ]]; then continue; fi
        local sources=()
        while IFS= read -r file; do sources+=("$file"); done < <(find "$module" -name '*.swift' | LC_ALL=C sort)
        xcrun swiftc "${flags[@]}" -parse-as-library -package-name Modora -I "$dst" \
            -load-plugin-library "$dst/libModoraMacros.dylib" -module-name "$module" \
            -emit-module -emit-module-path "$dst/$module.swiftmodule" "${sources[@]}"
    done
)
echo "API baseline $base ($commit)"
build "$tmp/base" "$tmp/old"
build "$PWD" "$tmp/new"
# 仅跨主版本时读取经过审核的迁移清单。同一主版本始终完整比较，包括协议默认实现。
major() {
    sed -nE "s/^[[:space:]]*s\.version[[:space:]]*=[[:space:]]*['\"]([0-9]+)\..*/\1/p" "$1/Modora.podspec"
}
previous=$(major "$tmp/base")
current=$(major "$PWD")
test -n "$previous" && test -n "$current"
migration=()
if [[ "$previous" != "$current" ]]; then
    migration=(--migration "Documentation/API-$previous-to-$current.json")
fi
# 分别检查每个模块，防止把一个声明移动到另一个模块后，完整入口仍可见而单独导入失效。
for module in "${modules[@]}"; do
    for variant in old new; do
        if [[ "$variant" == old && ! -f "$tmp/old/$module.swiftmodule" ]]; then continue; fi
        dir="$tmp/$variant/$module"
        mkdir "$dir"
        # 仅提取第三方可见声明。二进制模块还包含 package 成员，直接比较会误报内部调整。
        xcrun swift-symbolgraph-extract "${flags[@]}" -module-name "$module" -I "$tmp/$variant" \
            -minimum-access-level public -output-dir "$dir"
    done
    if [[ ! -d "$tmp/old/$module" ]]; then continue; fi
    python3 Tools/compare-api.py "$tmp/old/$module" "$tmp/new/$module" ${migration[@]+"${migration[@]}"}
done

# 二进制符号图不表示转导出。先对照同工具链下的旧版源码，再校验冻结清单。
python3 Tools/public-api.py "$tmp/old" "$tmp/base" "$tmp/previous.txt" --write ${migration[@]+"${migration[@]}"}
python3 Tools/public-api.py "$tmp/new" "$PWD" "$tmp/previous.txt"
baseline=Documentation/PublicAPI.txt
if [[ "${MODORA_WRITE_API:-0}" == 1 ]]; then
    python3 Tools/public-api.py "$tmp/new" "$PWD" "$baseline" --write
else
    python3 Tools/public-api.py "$tmp/new" "$PWD" "$baseline" --exact
fi
