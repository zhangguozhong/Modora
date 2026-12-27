#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SRCROOT="$PWD" BUILT_PRODUCTS_DIR="$tmp"
sh ModoraMacros/build.sh
build() {
    xcrun swiftc -O -I "$tmp" -L "$tmp" -Xlinker -rpath -Xlinker "$tmp" \
        -load-plugin-library "$tmp/libModoraMacros.dylib" "$@"
}
library() {
    local name=$1
    shift
    build -emit-library -emit-module -module-name "$name" -emit-module-path "$tmp/$name.swiftmodule" \
        -o "$tmp/lib$name.dylib" "$@"
}
library ModoraRegistry ModoraRegistry/*.swift
sources=(); while IFS= read -r -d "" file; do sources+=("$file"); done < <(find ModoraCore -name "*.swift" -print0)
library ModoraCore "${sources[@]}" -lModoraRegistry
check() {
    build -Xlinker -dead_strip -lModoraRegistry -lModoraCore App/Features/*.swift Tests/Verify.swift "$@" -o "$tmp/check"
    "$tmp/check"
}
check
cat > "$tmp/Extra.swift" <<'SWIFT'
import ModoraCore
@SubApp final class TemporaryFeature: SubApplication {}
SWIFT
check -D EXTRA "$tmp/Extra.swift"
rm "$tmp/Extra.swift"
check
build -parse-as-library -c Tests/Archive.swift -o "$tmp/archive.o"
xcrun ar rcs "$tmp/libFeature.a" "$tmp/archive.o"
build -parse-as-library -Xlinker -dead_strip -lModoraRegistry -lModoraCore -lFeature -Xlinker -ObjC Tests/Regression.swift -o "$tmp/regression"
"$tmp/regression"
Tools/check.sh --binary "$tmp/regression" Tests/Archive.swift
bash Tests/StaticChecks.sh "${DERIVED_FILE_DIR:-$PWD/.work}/ModoraChecks/checkGraph"
build -parse-as-library -lModoraRegistry Tests/BadRecord.swift -o "$tmp/bad"
"$tmp/bad"
build -parse-as-library -Xlinker -dead_strip -lModoraRegistry -lModoraCore -lFeature Tests/Regression.swift -o "$tmp/without-objc"
if Tools/check.sh --binary "$tmp/without-objc" Tests/Archive.swift >"$tmp/check.log" 2>&1; then
    echo "Linker retained registration even without -ObjC, checking runtime"
    "$tmp/without-objc"
else
    grep -q 'found 0 bytes' "$tmp/check.log" || { cat "$tmp/check.log"; exit 1; }
    echo "PASS: missing archive record blocked"
fi
swift test --disable-automatic-resolution --scratch-path .work/spm -j 5
