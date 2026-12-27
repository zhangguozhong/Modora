#!/bin/bash
# 在临时工程改动业务类和宏模板，既检查插件是否重编，也确认新展开内容最终进入 App。
# 不编辑原工程，不运行 App，不签名，不依赖 SwiftPM 或 CocoaPods。
set -euo pipefail
cd "$(dirname "$0")/.."
workspace=$(mktemp -d)
trap 'rm -rf "$workspace"' EXIT
source Tests/modules.sh
cp -R App "${modora_modules[@]}" ModoraMacros ModoraSwiftUI ModoraUIKit Tools UITests project.yml "$workspace/"
cd "$workspace"
xcodegen generate

build() {
    local scenario=$1 expected=$2
    /usr/bin/time -p xcodebuild -project ModoraDemo.xcodeproj -scheme ModoraDemo \
        -configuration Debug -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath dd ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" \
        CODE_SIGNING_ALLOWED=NO build >"$scenario.log" 2>&1 || {
        tail -40 "$scenario.log" >&2
        return 1
    }
    grep -q "ModoraMacros: $expected " "$scenario.log"
    echo "$scenario $expected $(grep '^real ' "$scenario.log")"
}

build clean BUILT
build unchanged HIT
if grep -q '^SwiftCompile ' unchanged.log; then
    echo "未修改源码时仍然触发 Swift 编译" >&2
    exit 1
fi
echo 'extension Radio { func probeValue() -> Int { 1 } }' >> App/Features/Radio.swift
build business HIT
grep -q '^SwiftCompile .*Radio.swift' business.log

# 持续两次改动宏，以最终产物中的标记判断调用方是否错误复用了旧对象。
for marker in First Second; do
    python3 - "$marker" <<'PY'
from pathlib import Path
import re
import sys
file = Path("ModoraMacros/Implementation/Modules/SubAppMacro.swift")
text, count = re.subn(r'literal: (?:"First_" \+ )?className\(type\)',
                      f'literal: "{sys.argv[1]}_" + className(type)', file.read_text())
assert count == 1
file.write_text(text)
PY
    build "$marker" BUILT
    strings dd/Build/Products/Debug-iphonesimulator/ModoraDemo.app/ModoraDemo > "$marker.txt"
    grep -q "$marker"_Radio "$marker.txt"
done
build final HIT
