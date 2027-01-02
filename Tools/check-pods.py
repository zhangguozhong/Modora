#!/usr/bin/env python3
"""离线验证七种 Modora 组合。默认运行安装、静态 framework 编译和 macOS 客户端。"""
import argparse
import itertools
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".work/pods08"
FEATURES = ("Module", "Router", "Service")
COMBINATIONS = [c for n in range(1, 4) for c in itertools.combinations(FEATURES, n)]


def run(*args, cwd, log):
    with (cwd / log).open("w") as stream:
        result = subprocess.run(args, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f"{cwd / log}\n{(cwd / log).read_text()[-2000:]}")


def dependencies(selection):
    names = ["Registry", "Core", *selection]
    if "DeepLink" in selection:
        names.extend(["Router", "Presentation"])
    if "Router" in selection or "Module" in selection:
        names.append("Presentation")
    return sorted({"Modora" + name for name in names})


def client(selection):
    return "Client" + "".join(feature[0] for feature in selection)


def install(folder, selections, repo):
    folder.mkdir()
    # 单独的声明只向 CocoaPods 提供各实现 Pod 的本地来源。消费者只写入口，
    # 这样入口漏写依赖时不会被 Podfile 直接补齐，链接清单会立刻暴露错误。
    sources = sorted({dep for sel in selections for dep in dependencies(sel)})
    lines = [
        f"source '{repo.as_uri()}'",
        "install! 'cocoapods', :integrate_targets => false",
        "platform :osx, '12.0'",
        "use_frameworks! :linkage => :static",
        "target 'LocalSources' do",
        *[f"  pod '{name}', :path => '../source'" for name in sources],
        "end",
    ]
    for selection in selections:
        lines.append(f"target '{client(selection)}' do")
        if len(selection) == 1:
            lines.append(f"  pod 'Modora/{selection[0]}', :path => '../source'")
        else:
            lines.append(f"  pod 'Modora', :subspecs => %w[{' '.join(selection)}], :path => '../source'")
        lines.append("end")
        # 两种声明分别交给 CocoaPods 解析，逐一核对生成的链接清单和插件参数。
        lines.append(f"target '{client(selection)}Direct' do")
        lines.extend(f"  pod 'Modora{name}', :path => '../source'" for name in selection)
        lines.append("end")
    (folder / "Podfile").write_text("\n".join(lines) + "\n")
    run("pod", "install", "--no-repo-update", cwd=folder, log="install.log")
    project = (folder / "Pods/Pods.xcodeproj/project.pbxproj").read_text()
    if project.count('name = "[CP-User] Build Modora host macro plugin";') != 1:
        raise SystemExit(f"宿主宏构建阶段不唯一，请检查 {folder}")
    support = folder / "Pods/Target Support Files"
    for name in sources:
        config = (support / name / f"{name}.release.xcconfig").read_text()
        if "-package-name Modora" not in config or "-load-plugin-library" not in config:
            raise SystemExit(f"{folder} 的 {name} 缺少包访问权限或宏编译参数")
    for selection in selections:
        for suffix in ("", "Direct"):
            check_client(support, folder, selection, suffix)


def check_client(support, folder, selection, suffix):
    name = "Pods-" + client(selection) + suffix
    config = (support / name / f"{name}.release.xcconfig").read_text()
    linked = sorted(re.findall(r'-framework "(Modora\w*)"', config))
    if linked != dependencies(selection):
        raise SystemExit(f"{folder} 的 {name} 链接错误，实际得到 {linked}")
    if "-package-name" in config or config.count("-load-plugin-library") != 1:
        raise SystemExit(f"{name} 业务 target 的 Swift 参数错误")
    print("PASS", folder.name, name, *linked, flush=True)


# 业务侧只导入功能模块。真实宏展开能同时检查 Registry 的构建、转导出及符号可见性。
def build(folder, selections):
    products = folder / "built"
    run("xcodebuild", "-project", "Pods/Pods.xcodeproj", "-alltargets", "-parallelizeTargets",
        "-configuration", "Release", "-sdk", "macosx", "-jobs", "3",
        "-disableAutomaticPackageResolution", "-skipPackageUpdates",
        "ARCHS=" + platform.machine(), "ONLY_ACTIVE_ARCH=YES", "CODE_SIGNING_ALLOWED=NO",
        f"SYMROOT={products}", f"OBJROOT={folder / 'intermediates'}", "build",
        cwd=folder, log="build.log")
    plugin, = (products / "ModoraPlugins").glob("*/libModoraMacros.dylib")
    # 按每个客户端的真实链接清单指定搜索目录，不将整个构建目录暴露给 swiftc。
    for selection in selections:
        name = client(selection)
        flags = ["@" + str(plugin.with_suffix(".resp")), "-load-plugin-library", plugin]
        for dep in dependencies(selection):
            flags.extend(["-F", products / "Release" / dep, "-framework", dep])
        source = folder / f"{name}.swift"
        source.write_text((ROOT / "Tests/Combination.swift").read_text())
        flags.extend("-DWITH_" + name.upper() for name in selection)
        run("xcrun", "swiftc", "-O", "-parse-as-library", "-Xlinker", "-ObjC", "-Xlinker", "-dead_strip",
            *flags, source, "-o", folder / name, cwd=folder, log=name + ".log")
        subprocess.run([folder / name], check=True)
        # 对每个未选功能再尝试一次导入，避免搜索路径意外暴露同一工程的其他产物。
        for missing in set(FEATURES + ("DeepLink","Testing")).difference(dep[6:] for dep in dependencies(selection)):
            bad = folder / f"{name}Missing{missing}.swift"
            bad.write_text(f"import Modora{missing}\n")
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", *flags, bad],
                                    cwd=folder, capture_output=True, text=True)
            if not result.returncode or f"no such module 'Modora{missing}'" not in result.stderr:
                raise SystemExit(f"{bad} 没有按预期拒绝导入\n{result.stderr}")
        print("PASS", folder.name, name, "宏展开、运行与未选模块隔离", flush=True)


def build_test_job(folder, selections):
    # 只清理本次 CLI 新建的客户端。发布验收会单独调用 build 并复用产物，
    # 不在 build 内部回收，也不遍历其他测试批次或删除 Pods、源码快照及日志。
    try:
        build(folder, selections)
    finally:
        if os.environ.get("MODORA_KEEP_TEST_BUILDS") != "1":
            for name in ("intermediates", "built"):
                path = folder / name
                if path.is_dir() and not path.is_symlink():
                    shutil.rmtree(path)
            for selection in selections:
                (folder / client(selection)).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install-only", action="store_true", help="仅检查安装和生成的 Xcode 配置")
    parser.add_argument("--isolated", action="store_true", help="额外为每种组合生成独立工程")
    args = parser.parse_args()
    WORK.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(dir=WORK))
    print(stage, flush=True)
    os.environ.update(COCOAPODS_DISABLE_STATS="true", GIT_ALLOW_PROTOCOL="file",
                      CP_HOME_DIR=str(stage / "home"), CP_CACHE_DIR=str(stage / "cache"))
    # 空索引仅用于阻止 CocoaPods 初始化默认 CDN。所有依赖只从本地源码解析。
    repo = stage / "home/repos/local"
    subprocess.run(["git", "init", "-q", repo], check=True)
    subprocess.run(["git", "-C", repo, "remote", "add", "origin", repo.as_uri()], check=True)
    # 隔离源码快照，避免 CocoaPods 递归扫描仓库中的构建缓存、旧产物和其他测试工程。
    snapshot = stage / "source"
    snapshot.mkdir()
    for spec in [*ROOT.glob("Modora*.podspec"), ROOT / "LICENSE"]:
        shutil.copy2(spec, snapshot)
    for name in [*dependencies(FEATURES + ("DeepLink","Testing")), "ModoraMacros"]:
        shutil.copytree(ROOT / name, snapshot / name)
    selections = COMBINATIONS + [("Testing",), ("DeepLink",), ("Testing","DeepLink"), ("DeepLink", "Module","Service","Testing")]
    jobs = [(stage / "matrix", selections)]
    if args.isolated:
        jobs.extend((stage / client(c), [c]) for c in selections)
    for folder, selections in jobs:
        install(folder, selections, repo)
        if not args.install_only:
            build_test_job(folder, selections)


if __name__ == "__main__":
    main()
