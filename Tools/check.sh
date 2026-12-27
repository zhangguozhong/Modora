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
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" xcrun --sdk macosx swiftc -I "$host" -L "$host" \
        -Xlinker -rpath -Xlinker "$host" "$here/CheckGraph.swift" -o "$checker"
    echo "$toolchain" > "$cache/toolchain"
fi
mode=$1
shift
case "$mode" in
    --binary) binary=$1; shift ;;
    --graph) ;;
    *) exit 2 ;;
esac
[[ $# -gt 0 ]] || exit 2
expected=$("$checker" "$@")
echo "Validated source graph: $expected registrations"
[[ "$mode" == --binary ]] || exit 0
archs=$(xcrun lipo -archs "$binary")
for arch in $archs; do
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
