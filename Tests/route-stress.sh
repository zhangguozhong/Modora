#!/bin/bash
# 两个参数分别为重构前后的本地性能构建目录，均应含静态核心库、注册器和匹配的宏插件。
# 可复用 route-performance.sh 输出目录下的 after，脚本不做网络解析。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .work
out=$(mktemp -d "$PWD/.work/stress.XXXXXX")
echo "Results: $out"
for name in before after; do
    if [[ "$name" == before ]]; then dir=$1; else dir=$2; fi
    dir=$(cd "$dir" && pwd)
    xcrun swiftc -O -whole-module-optimization -parse-as-library -I "$dir" -L "$dir" \
        -load-plugin-library "$dir/libModoraMacros.dylib" -lModoraCore -lModoraRegistry \
        Tests/RouteStress.swift -o "$out/$name"
done
python3 - "$out" "${3:-9}" "${4:-300}" <<'PY'
import csv, pathlib, statistics, subprocess, sys
path, rounds, loops = pathlib.Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
with (path/'stress.csv').open('w') as out:
    writer = csv.writer(out)
    writer.writerow(['count','round','mode','open_ns','release_ns'])
    for size in [0,100,500,1000,2000]:
        rows = {'before': [],'after': []}
        for i in range(-1,rounds):
            for mode in list(rows)[::(-1 if i%2 else 1)]:
                sample = list(map(float,subprocess.check_output([path/mode,str(size),loops],text=True,timeout=60).split()))
                if i>=0:
                    rows[mode].append(sample)
                    writer.writerow([size,i,mode,*sample])
        for mode, values in rows.items():
            print(size,mode,*(round(statistics.median(col)/scale,3) for col,scale in zip(zip(*values),[1000,1000000])))
PY
