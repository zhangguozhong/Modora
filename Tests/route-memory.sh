#!/bin/bash
# 两个参数分别为重构前后的本地性能构建目录，均应含静态核心库、注册器和匹配的宏插件。
# 可复用 route-performance.sh 输出目录下的 after，脚本不做网络解析。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .work
out=$(mktemp -d "$PWD/.work/memory.XXXXXX")
echo "Results: $out"
for name in before after; do
    if [[ "$name" == before ]]; then dir=$1; else dir=$2; fi
    dir=$(cd "$dir" && pwd)
    xcrun swiftc -O -whole-module-optimization -parse-as-library -I "$dir" -L "$dir" \
        -load-plugin-library "$dir/libModoraMacros.dylib" -lModoraCore -lModoraRegistry \
        Tests/RouteMemory.swift -o "$out/$name"
done
python3 - "$out" "${3:-5}" "${4:-4}" <<'PY'
import csv, pathlib, statistics, subprocess, sys
root, samples, cycles = pathlib.Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
with (root/'memory.csv').open('w') as stream:
    out = csv.writer(stream)
    out.writerow(['count','sample','mode','init_bytes','live_heap_delta','peak_rss','idle_growth','released'])
    for count in [1000,2000,5000]:
        rows = {'before': [], 'after': []}
        for i in range(samples):
            for mode in list(rows)[::(-1 if i%2 else 1)]:
                values = list(map(int,subprocess.check_output([root/mode,str(count),cycles],timeout=90,text=True).split()))
                assert values[-1] == count * int(cycles)
                out.writerow([count,i,mode,*values])
                rows[mode].append(values)
        for mode, values in rows.items():
            print(count, mode, *map(statistics.median,zip(*values)))
PY
