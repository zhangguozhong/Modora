#!/bin/bash
# 使用已安装的完整 Xcode，保证宿主宏和目标 SDK 来自同一环境。相同编译器版本只跑一次。
set -euo pipefail
cd "$(dirname "$0")/.."
seen=" "
for developer in "$(xcode-select -p)" /Applications/Xcode*.app/Contents/Developer; do
    [[ -x "$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ]] || continue
    export DEVELOPER_DIR="$developer"
    version=$(xcrun swiftc --version | awk '/Swift version/{for(i=1;i<=NF;i++) if($i=="version") print $(i+1)}' | cut -d. -f1,2)
    [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] || exit 1
    if (( ${version%%.*} < 5 || (${version%%.*} == 5 && ${version#*.} < 9) )); then continue; fi
    [[ "$seen" != *" $version "* ]] || continue
    seen="$seen$version "
    xcodebuild -version
    xcrun swiftc --version
    bash Tests/plain.sh
done
[[ "$seen" != " " ]] || { echo "未找到匹配的本地 Xcode" >&2; exit 1; }
echo "PASS Swift compilers:$seen"
