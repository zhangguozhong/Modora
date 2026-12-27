#!/bin/bash
# 仅查询 Xcode 索引设置，无需签名或连接设备。可传入 -workspace 和 -scheme 检查 Pod 宿主。
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -eq 0 ]]; then
    set -- -project ModoraDemo.xcodeproj -scheme ModoraDemo
fi

# 同一插件在每个 Swift 文件的编译参数中都会出现。先去重，再跨 SDK 比较完整路径。
index_plugin() {
    local destination="$1"
    shift
    xcodebuild "$@" -configuration Debug -destination "$destination" -showBuildSettingsForIndex |
        python3 -c '
import re, sys
paths = set(re.findall(r"\"([^\"\n]+/libModoraMacros\.dylib)\"", sys.stdin.read()))
if len(paths) != 1:
    sys.exit(f"索引参数应包含唯一的 Modora 宏插件路径，实际为 {paths}")
print(paths.pop())
'
}

device=$(index_plugin 'generic/platform=iOS' "$@")
simulator=$(index_plugin 'generic/platform=iOS Simulator' "$@")
if [[ "$device" != "$simulator" ]]; then
    printf '真机和模拟器加载了不同位置的插件\n%s\n%s\n' "$device" "$simulator" >&2
    exit 1
fi
printf '索引插件路径一致 %s\n' "$device"
