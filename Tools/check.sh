#!/bin/bash
# Usage: check.sh --graph source.swift ... | check.sh --binary path source.swift ...
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cache="${DERIVED_FILE_DIR:-$here/../.work}/ModoraChecks"
mkdir -p "$cache"
host="$(dirname "$(xcrun -f swiftc)")/../lib/swift/host"
checker="$cache/checkGraph"
toolchain=$(xcrun swiftc --version 2>&1)
if [[ ! -f "$cache/toolchain" || "$(cat "$cache/toolchain")" != "$toolchain" ]]; then
    rebuild=1
else
    rebuild=0
fi
if [[ "$rebuild" = 1 || ! -x "$checker" || "$here/CheckGraph.swift" -nt "$checker" || "$host/libSwiftSyntax.dylib" -nt "$checker" ]]; then
    # 多个 Target 可能同时启动检查。每个进程独立编译后再原子替换，避免执行半份文件。
    temporary=$(mktemp "$cache/check.XXXXXX")
    trap 'rm -f "$temporary"' EXIT
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" xcrun --sdk macosx swiftc -I "$host" -L "$host" \
        -Xlinker -rpath -Xlinker "$host" "$here/CheckGraph.swift" -o "$temporary"
    mv "$temporary" "$checker"
    echo "$toolchain" > "$cache/toolchain"
fi
export SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path)}"
mode=$1
shift
case "$mode" in
    --binary) binary=$1; shift ;;
    --graph) ;;
    *) exit 2 ;;
esac
[[ $# -gt 0 ]] || exit 2
case "${MODORA_GRAPH_MODE:-}" in
    manifest|graph|catalog) exec "$checker" "$@" ;;
esac
if [[ "$mode" == --graph ]]; then
    expected=$("$checker" "$@")
    echo "Validated source graph: $expected registrations"
    exit 0
fi
archs=$(xcrun lipo -archs "$binary")
for arch in $archs; do
    # 每个切片分别求值，避免使用宿主架构判断 iOS 模拟器和设备的条件编译。
    if [[ -n "${LLVM_TARGET_TRIPLE_OS_VERSION:-}" ]]; then
        export SWIFT_TARGET="$arch-${LLVM_TARGET_TRIPLE_VENDOR:-apple}-$LLVM_TARGET_TRIPLE_OS_VERSION${LLVM_TARGET_TRIPLE_SUFFIX:-}"
    fi
    expected=$("$checker" "$@")
    echo "Validated source graph: $expected registrations"
    size=$(xcrun otool -arch "$arch" -l "$binary" | awk '
        $1 == "sectname" { found=($2 == "__modora_v1") }
        found && $1 == "segname" { found=($2 == "__DATA") }
        found && $1 == "size" {print $2; found=0}')
    # Before Swift 6.3 each declaration emits a private NSObject subclass.
    # Limit matches to class-list records. Reject similarly named unrelated
    # classes when the superclass symbol is available (strip can remove it).
    if [[ -z "$size" ]]; then
        anchors=$(xcrun otool -arch "$arch" -ov "$binary" | awk '
            /^Contents of / { classes = ($0 ~ /,__objc_classlist\)/); next }
            !classes { next }
            $1 == "superclass" { parent = (NF < 3 || $NF ~ /ModoraRegistrationAnchor/); next }
            $1 == "name" && parent && $NF ~ /^_TtC.*__modoraEntry_/ { seen[$NF]=1 }
            END { print length(seen) }')
        if (( anchors == expected )); then
            echo "Verified $arch: $anchors Mach-O class-list registrations"
            continue
        elif (( anchors != 0 )); then
            echo "error: $arch expected $expected registrations, found $anchors Mach-O class-list registrations" >&2
            exit 1
        fi
    fi
    bytes=$(( ${size:-0} ))
    if (( bytes != expected * 16 )); then
        echo "error: $arch expected $expected registry records, found $bytes bytes. Check target membership and -ObjC." >&2
        exit 1
    fi
    echo "Verified $arch: $expected records"
done
