"""动态生成类型集合，隔离注册和预热成本，交替复用两套本地静态库。"""
import atexit
import csv
import os
import pathlib
import statistics
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parent
work = root.parent / ".work"
work.mkdir(exist_ok=True)
output = pathlib.Path(tempfile.mkdtemp(dir=work, prefix="scale."))
print(output, flush=True)
sizes = [(0, 0), (0, 10), (0, 100), (0, 1000), (1, 0), (10, 0), (100, 0), (500, 0)]
tags = range(max(max(pair) for pair in sizes))
source = output / "Probes.swift"
source.write_text("\n".join(f"enum Tag{i} {{}}" for i in tags)
                  + "\n@MainActor let probes: [any Probe.Type] = [\n"
                  + "".join(f"Unit<Tag{i}>.self,\n" for i in tags) + "]\n")
before, after = sys.argv[1:]
# 仅删除本次生成的可执行文件，输入目录、性能数据和诊断源码留在原处。
if os.environ.get("MODORA_KEEP_TEST_BUILDS") != "1":
    for name in ("before", "after"):
        atexit.register((output / name).unlink, missing_ok=True)
programs = [output / "before", output / "after"]
for p, binary in zip([before, after], programs):
    product = pathlib.Path(p).resolve()
    subprocess.run(["bash", root / "modules.sh", product, root / "ScalePerformance.swift",
                    source, "-o", binary], check=True)
with (output / "scale.csv").open("w", newline="") as stream:
    writer = csv.writer(stream, lineterminator="\n")
    writer.writerow(["modules", "services", "round", "version", "perform_ns", "reconnect_ns"])
    for modules, services in sizes:
        samples = [[], []]
        for i in range(-1, 11):
            for j in ((1, 0) if i % 2 else (0, 1)):
                row = subprocess.check_output([programs[j], str(modules), str(services), "1000"],
                                              text=True, timeout=90).split()
                if i >= 0:
                    writer.writerow([modules, services, i, j, *row])
                    samples[j].append(float(row[1 if modules else 0]))
        print(modules, services, *map(statistics.median, samples), flush=True)
