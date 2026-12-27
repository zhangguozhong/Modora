"""对两次本地构建轮换采样，目录必须包含同一版基准编译的可信产物。"""
from pathlib import Path
import csv
import statistics
import subprocess
import sys
import tempfile

if len(sys.argv) != 4:
    sys.exit("用法：python3 Tests/compare-routes.py 旧版目录 新版目录 轮数")
roots = [Path(v).resolve() for v in sys.argv[1:3]]
rounds = int(sys.argv[3])
out = Path(tempfile.mkdtemp(prefix="comparison.", dir=roots[1].parent))
print(out, flush=True)
for name in ("INDEPENDENT", "STATIC", "RESOLUTION"):
    series = [[], []]
    with (out / (name + ".csv")).open("w") as file:
        writer = csv.writer(file)
        fields = (["resolve", "perform", "canOpen"] if name == "RESOLUTION"
                  else ["init", "first", "open", "access"])
        writer.writerow(["round", "variant"] + [v + "_ns" for v in fields])
        for i in range(-1, rounds):
            for idx in ([0, 1] if i % 2 == 0 else [1, 0]):
                line = subprocess.check_output([roots[idx] / name], text=True, timeout=30)
                values = list(map(float, line.split()))
                assert len(values) == len(fields)
                if i >= 0:
                    series[idx].append(values)
                    writer.writerow([i, ("before", "after")[idx], *values])
    for rows in series:
        print(name, *(round(statistics.median(col), 3) for col in zip(*rows)), flush=True)
