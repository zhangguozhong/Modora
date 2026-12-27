#!/bin/bash
# 两个参数分别为重构前后的本地性能构建目录，均应含静态核心库、注册器和匹配的宏插件。
# 可复用 route-performance.sh 输出目录下的 after，脚本不做网络解析。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .work
out=$(mktemp -d "$PWD/.work/service.XXXXXX")
echo "Results: $out"
for name in before after; do
    if [[ "$name" == before ]]; then dir=$1; else dir=$2; fi
    dir=$(cd "$dir" && pwd)
    flags=(-O)
    if [[ "$name" == after || "${MODORA_BOTH_STANDALONE:-0}" == 1 ]]; then flags+=(-DSTANDALONE); fi
    xcrun swiftc "${flags[@]}" -whole-module-optimization -parse-as-library -I "$dir" -L "$dir" \
        -load-plugin-library "$dir/libModoraMacros.dylib" -lModoraCore -lModoraRegistry \
        Tests/ServicePerformance.swift -o "$out/$name"
done
python3 - "$out" "${3:-21}" "${4:-1000}" <<'PY'
import csv, os, pathlib, statistics, subprocess, sys
root, rounds, count = pathlib.Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
samples = {'before': [], 'after': []}
with (root/'service.csv').open('w') as stream:
    writer = csv.writer(stream)
    writer.writerow(['round','mode','first_ns','cached_ns','direct_first_ns','direct_cached_ns'])
    for i in range(-1, rounds):
        for mode in list(samples)[::(-1 if i%2 else 1)]:
            values = list(map(float, subprocess.check_output([root/mode, count], timeout=90, text=True).split()))
            assert len(values) == (4 if mode == 'after' or os.environ.get('MODORA_BOTH_STANDALONE') == '1' else 2)
            if i >= 0:
                writer.writerow([i,mode,*values])
                samples[mode].append(values)
for mode, rows in samples.items():
    print(mode, *map(statistics.median, zip(*rows)))
PY
