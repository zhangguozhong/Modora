#!/bin/bash
# 只读取本地基准标签，使用 Xcode 自带的编译器和 SwiftSyntax，不拉取依赖。
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
revision=${1:-0.5.0}
rounds=${2:-21}

mkdir -p .work
out=$(mktemp -d "$root/.work/routes.XXXXXX")
echo "Results: $out"


build() (
    cd "$1"
    local dst=$2
    shift 2
    mkdir -p "$dst"
    export SRCROOT="$PWD" BUILT_PRODUCTS_DIR="$dst"
    sh ModoraMacros/build.sh
    compile() {
        xcrun swiftc -O -whole-module-optimization -I "$dst" -L "$dst" \
            -load-plugin-library "$dst/libModoraMacros.dylib" "$@"
    }
    for module in ModoraRegistry ModoraCore; do
        files=()
        while IFS= read -r source;do files+=("$source");done < <(find "$module" -name '*.swift' | LC_ALL=C sort)
        compile -emit-module -emit-module-path "$dst/$module.swiftmodule" -emit-library -static \
            -module-name "$module" "${files[@]}" -o "$dst/lib$module.a"
    done
    for mode in "$@";do
        compile -D"$mode" -lModoraCore -lModoraRegistry -parse-as-library \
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
git archive "$revision" ModoraCore ModoraMacros ModoraRegistry | tar -x -C "$out/base"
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
