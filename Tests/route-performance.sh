#!/bin/bash
# 只读取本地基准标签，使用 Xcode 自带的编译器和 SwiftSyntax，不拉取依赖。
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
# 默认比较最近的本地发布标签，避免使用还没有分组配置的早期探针接口。
revision=${1:-$(git describe --tags --abbrev=0 --match '[0-9]*.[0-9]*.[0-9]*' HEAD)}
rounds=${2:-21}

mkdir -p .work
out=$(mktemp -d "$root/.work/routes.XXXXXX")
echo "Results: $out"
source Tests/modules.sh

build() (
    cd "$1"
    local dst=$2
    shift 2
    modora_build_modules "$dst" static -O -whole-module-optimization
    for mode in "$@";do
        modora_compile_probe "$dst" -D"$mode" \
            "$root/Tests/RoutePerformance.swift" -o "$dst/$mode"
    done
)
# 从本地源码快照复测时，两次使用同一份测试程序，不需要历史 Git 标签。
if [[ "$revision" == "--build-only" ]]; then
    build "${2:-$root}" "$out/after" LEGACY AUTOMATIC INDEPENDENT STATIC RESOLUTION
    exit 0
fi
git rev-parse --verify "$revision^{commit}" >/dev/null
mkdir "$out/base"
# 按该提交实际存在的目录取源，兼容只有 Core 的旧标签与拆分后的标签。
paths=()
while IFS= read -r path; do paths+=("$path"); done < <(git ls-tree -d --name-only "$revision" -- ModoraMacros "${modora_modules[@]}")
git archive "$revision" "${paths[@]}" | tar -x -C "$out/base"
build "$out/base" "$out/before" LEGACY
build "$root" "$out/after" LEGACY AUTOMATIC INDEPENDENT STATIC RESOLUTION
python3 - "$out" "$rounds" "${3:-}" <<'PY'
import csv, pathlib, statistics, subprocess, sys
path = pathlib.Path(sys.argv[1])
modes = ['before/LEGACY','after/LEGACY','after/AUTOMATIC','after/INDEPENDENT','after/STATIC' ]
if sys.argv[3]:
    modes.append(str(pathlib.Path(sys.argv[3]).resolve()))
samples = {mode: [] for mode in modes}
with (path/'samples.csv').open('w') as output:
    writer = csv.writer(output)
    writer.writerow(['round','mode','init_ns','first_ns','open_ns','access_ns'])
    for i in range(-1, int(sys.argv[2])):
        # 各组轮换起始位置，每次新建进程，排除首轮预热。
        offset = i % len(modes)
        for mode in modes[offset:]+modes[:offset]:
            row = list(map(float, subprocess.check_output([path/mode], text=True).split()))
            assert len(row) == 4
            if i >= 0:
                samples[mode].append(row)
                writer.writerow([i,mode,*row])
for mode,rows in samples.items():
    print(mode, 'median ns', *(round(statistics.median(v),3) for v in zip(*rows)))
rows = []
with (path/'apis.csv').open('w') as output:
    writer = csv.writer(output)
    writer.writerow(['round','resolve_ns','perform_ns','canOpen_ns'])
    for i in range(-1, int(sys.argv[2])):
        row = list(map(float, subprocess.check_output([path/'after/RESOLUTION'], text=True).split()))
        if i >= 0:
            rows.append(row)
            writer.writerow([i,*row])
print('resolve perform canOpen median ns', *(round(statistics.median(v),3) for v in zip(*rows)))
PY
