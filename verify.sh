#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
source Tests/modules.sh
modora_build_modules "$tmp" dynamic -O
bash Tests/core-contracts.sh "$tmp"
bash Tests/Callbacks/check.sh "$tmp"
build() {
    xcrun swiftc -O -I "$tmp" -L "$tmp" -Xlinker -rpath -Xlinker "$tmp" \
        -load-plugin-library "$tmp/libModoraMacros.dylib" "$@"
}
check() {
    build -Xlinker -dead_strip "${modora_libs[@]}" App/Features/*.swift Tests/Verify.swift "$@" -o "$tmp/check"
    "$tmp/check"
}
check
cat > "$tmp/Extra.swift" <<'SWIFT'
import ModoraModule
@SubApp final class TemporaryFeature: SubApplication {}
SWIFT
check -D EXTRA "$tmp/Extra.swift"
rm "$tmp/Extra.swift"
check
build -module-name ArchiveFeature -parse-as-library -c Tests/Archive.swift -o "$tmp/archive.o"
xcrun ar rcs "$tmp/libFeature.a" "$tmp/archive.o"
build -parse-as-library -Xlinker -dead_strip "${modora_libs[@]}" -lFeature -Xlinker -ObjC Tests/Regression.swift -o "$tmp/regression"
MODORA_MANIFEST="$tmp/actual" "$tmp/regression"
Tools/modora manifest --module ArchiveFeature Tests/Archive.swift --output "$tmp/expected"
Tools/modora verify --strict "$tmp/expected" "$tmp/actual"
Tools/modora doctor --strict --module ArchiveFeature --actual "$tmp/actual" Tests/Archive.swift
bash Tests/RegistrationIdentity.sh
bash Tests/TargetCatalog.sh
Tools/check.sh --binary "$tmp/regression" Tests/Archive.swift
bash Tests/StaticChecks.sh "${DERIVED_FILE_DIR:-$PWD/.work}/ModoraChecks/checkGraph"
build -parse-as-library -lModoraRegistry Tests/BadRecord.swift -o "$tmp/bad"
"$tmp/bad"
build -parse-as-library -Xlinker -dead_strip "${modora_libs[@]}" -lFeature Tests/Regression.swift -o "$tmp/without-objc"
if Tools/check.sh --binary "$tmp/without-objc" Tests/Archive.swift >"$tmp/check.log" 2>&1; then
    echo "Linker retained registration even without -ObjC, checking runtime"
    "$tmp/without-objc"
else
    grep -q 'found 0 bytes' "$tmp/check.log" || { cat "$tmp/check.log"; exit 1; }
    echo "PASS: missing archive record blocked"
fi
bash Tests/linkage.sh
swift test --disable-automatic-resolution --scratch-path .work/spm -j 5
