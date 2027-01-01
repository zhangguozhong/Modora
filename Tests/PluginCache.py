"""离线宿主插件回归。每次在独立目录破坏测试副本，不触碰用户的构建缓存。"""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def exercise(work):
    source = work / "ModoraMacros"
    shutil.copytree(ROOT / source.name, source)
    nested = work / "Pod Host" / "Pods"
    nested.mkdir(parents=True)
    script = nested / "../../ModoraMacros/build.sh"
    output = work / "Build Products/libModoraMacros.dylib"
    manifest = output.with_suffix(".resp")

    def run(flags="", fail=False, **changes):
        env = dict(os.environ, SCRIPT_OUTPUT_FILE_0=str(output),
                   SWIFT_ACTIVE_COMPILATION_CONDITIONS=flags, **changes)
        result = subprocess.run(["sh", script], env=env, capture_output=True, text=True)
        assert (result.returncode != 0) == fail, result.stderr
        return result.stderr if fail else result.stdout

    # 多个构建者争用相同的新输出。后到者进入临界区后必须复查缓存状态。
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda _: run(), range(8)))
    assert sum("BUILT" in line for line in results) == 1
    assert sum("HIT" in line for line in results) == 7
    stamp = output.stat().st_mtime_ns
    assert "HIT" in run("DEBUG MODORA_COCOAPODS")
    assert output.stat().st_mtime_ns == stamp
    print("PASS: 8 路并发、相对路径与空格、无关条件命中和时间戳稳定")

    for flags in ["MODORA_TEST_CLASSLIST", "MODORA_TEST_OBJC", ""]:
        assert "BUILT" in run(flags)
        assert "HIT" in run(flags)
    assert "BUILT" in run(XCODE_PRODUCT_BUILD_VERSION="test-build")
    assert "BUILT" in run()
    file = source / "Implementation/Modules/SubAppMacro.swift"
    times = file.stat()
    file.write_text(file.read_text() + "\n// 保留时间戳的源码修改\n")
    os.utime(file, ns=(times.st_atime_ns, times.st_mtime_ns))
    assert "BUILT" in run()
    extra = file.parent / "Extra.swift"
    extra.write_text("struct Extra {}")
    assert "BUILT" in run()
    # 同名文件迁移目录也必须失效，避免增量构建只比较文件名。
    moved = source / "Implementation/Routing" / extra.name
    extra.rename(moved)
    assert "BUILT" in run()
    moved.unlink()
    assert "BUILT" in run()
    print("PASS: 条件切换、工具链标识、内容修改及文件增删")

    output.write_bytes(b"broken")
    assert "BUILT" in run()
    manifest.write_bytes(b"\xff")
    assert "BUILT" in run()
    output.unlink()
    assert "BUILT" in run()
    manifest.unlink()
    assert "BUILT" in run()
    previous = output.read_bytes(), manifest.read_bytes()
    extra.write_text('#error("invalid fixture")')
    failure = run(fail=True)
    assert "invalid fixture" in failure and "xcrun swiftc --version" in failure
    extra.unlink()
    entry = source / "ModoraCompilerPlugin.swift"
    original = entry.read_text()
    entry.write_text(original.replace("SubAppMacro.self", "MissingMacro.self"))
    failure = run(fail=True)
    assert "MissingMacro" in failure and "注册列表" in failure
    entry.write_text(original)
    assert previous == (output.read_bytes(), manifest.read_bytes())
    assert "HIT" in run()
    print("PASS: 插件和摘要损坏或丢失、编译失败和缺失导出均未覆盖可用产物")

    bad = work / "Bad.app"
    bad.mkdir()
    shutil.copy(output, bad)
    result = subprocess.run(["python3", ROOT / "Tools/check-product.py", bad], capture_output=True)
    assert result.returncode and output.name.encode() in result.stderr
    print("PASS: 拒绝内嵌宿主插件的安装包")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        exercise(Path(folder))
