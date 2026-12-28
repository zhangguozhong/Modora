#!/usr/bin/env python3
"""用外部 SwiftPM 工程验证七种选择。只读取已锁定、已在本地解析的 SwiftSyntax。"""
from pathlib import Path
from itertools import combinations
import json
import os
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".work" / "spm-combinations"
FEATURES = ("Module", "Router", "Service")


def run(*args):
    subprocess.run(args, check=True, cwd=WORK)


def main():
    # 客户端与框架拥有不同的包身份，无法访问 package 成员，也不会直接依赖宏实现。
    WORK.mkdir(parents=True, exist_ok=True)
    os.environ.update(GIT_ALLOW_PROTOCOL="file")
    lock = ROOT / "Package.resolved"
    if not lock.exists():
        raise SystemExit("请先在本地准备框架的 Package.resolved 与依赖缓存")
    shutil.copy2(lock, WORK / lock.name)
    targets = []
    clients = {}
    selections = [c for n in range(1, len(FEATURES)+1) for c in combinations(FEATURES,n)]
    selections += [("Testing",), ("DeepLink",), ("Testing","DeepLink"), ("DeepLink","Module","Service","Testing")]
    for selected in selections:
        name = "Client" + "".join(x[0] for x in selected)
        folder = WORK / "Sources" / name
        folder.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / "Tests/Combination.swift", folder)
        deps = ", ".join(f'.product(name: "Modora{x}", package: "Modora")' for x in selected)
        flags = ", ".join(f'.define("WITH_{x.upper()}")' for x in selected)
        targets.append(f'.executableTarget(name: "{name}", dependencies: [{deps}], swiftSettings: [{flags}])')
        clients[name] = set(selected)
    (WORK / "Package.swift").write_text(
        "// swift-tools-version: 5.9\nimport PackageDescription\n"
        'let package = Package(name: "Consumers", platforms: [.macOS(.v12)], '
        f'dependencies: [.package(name: "Modora", path: {json.dumps(str(ROOT))})], '
        'targets: [\n' + ',\n'.join(targets) + '])\n'
    )
    build = ["swift", "build", "--disable-automatic-resolution", "-j", "4"]
    # 禁止 SwiftPM 在新客户端目录下载远端预构建包，缺少源码缓存直接失败。
    help_text = subprocess.check_output(["swift", "build", "--help"], text=True)
    if "--disable-experimental-prebuilts" in help_text:
        build.append("--disable-experimental-prebuilts")
    for name, selected in clients.items():
        run(*build, "--product", name)
        out = WORK / ".build/debug"
        listing = out / f"{name}.product/Objects.LinkFileList"
        if not listing.exists():
            # 新版 SwiftPM 使用 Xcode 构建系统，以合并后的模块对象文件参与链接。
            listing, = (WORK / ".build/out").rglob(f"{name}.LinkFileList")
        links = listing.read_text()
        actual = set(re.findall(r"/Modora(\w+)\.(?:build/|o\b)", links))
        expected = {"Registry", "Core"} | selected
        if "DeepLink" in selected:
            expected.add("Router")
        if expected & {"Module", "Router"}:
            expected.add("Presentation")
        if actual != expected:
            raise SystemExit(f"{name} 实际链接 {actual}，预期 {expected}")
        run(out / name)
        print("PASS SPM", name, sorted(actual), flush=True)


if __name__ == "__main__":
    main()
