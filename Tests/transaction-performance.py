"""用两份本地 Release 构建交替测量操作、解析和窗口重连，不调用依赖解析。"""
import argparse
import atexit
import csv
import os
import pathlib
import random
import statistics
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent
COLUMNS = {
    "isolated": ["perform_ns", "phase_ns", "reconnect_ns", "active_reconnect_ns"],
    "existing": ["resolve_ns", "perform_ns", "can_open_ns"],
}


def compile_probe(product, source, binary):
    subprocess.run([
        "bash", ROOT / "modules.sh", product,
        ROOT / source, "-o", binary,
    ], check=True)


def compare(directory, case, programs, rounds, rng):
    # 两轮预热后，按 AB、BA 交替执行，配对抵消机器负载随时间变化的影响。
    samples = [[], []]
    with (directory / (case + ".csv")).open("w", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["round", "version", *COLUMNS[case]])
        for i in range(-2, rounds):
            for j in ((1, 0) if i % 2 else (0, 1)):
                values = subprocess.check_output([programs[j]], timeout=90, text=True)
                row = list(map(float, values.split()))
                if len(row) != len(COLUMNS[case]) or min(row) <= 0:
                    raise ValueError(values)
                if i >= 0:
                    samples[j].append(row)
                    writer.writerow([i, j, *row])
    median = statistics.median
    for name, x, y in zip(COLUMNS[case], *[zip(*rows) for rows in samples]):
        changes = [100 * (v / u - 1) for u, v in zip(x, y)]
        boot = sorted(median(rng.choices(changes, k=rounds)) for _ in range(4000))
        print(case, name, *[round(v, 3) for v in
              (median(x), median(y), median(changes), boot[100], boot[-101])])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=pathlib.Path)
    parser.add_argument("after", type=pathlib.Path)
    parser.add_argument("--rounds", type=int, default=60)
    parser.add_argument("--stress", type=int, default=10000)
    args = parser.parse_args()
    if min(args.rounds, args.stress) <= 0:
        parser.error("轮数必须大于零")
    products = [args.before.resolve(), args.after.resolve()]
    work = ROOT.parent / ".work"
    work.mkdir(exist_ok=True)
    output = pathlib.Path(tempfile.mkdtemp(dir=work, prefix="transaction."))
    print("Results", output, flush=True)
    rng = random.Random(7)
    # 仅删除本次生成的可执行文件，输入目录、性能数据和诊断源码留在原处。
    if os.environ.get("MODORA_KEEP_TEST_BUILDS") != "1":
        for name in ("before", "after", "stress"):
            atexit.register((output / name).unlink, missing_ok=True)
    programs = [output / "before", output / "after"]
    for product, program in zip(products, programs):
        compile_probe(product, "TransactionPerformance.swift", program)
    compare(output, "isolated", programs, args.rounds, rng)
    compare(output, "existing", [p / "RESOLUTION" for p in products], args.rounds, rng)
    binary = output / "stress"
    compile_probe(products[1], "TransactionStress.swift", binary)
    for windows in (2, 5, 10):
        subprocess.run([binary, str(args.stress), str(windows)], check=True)


if __name__ == "__main__":
    main()
