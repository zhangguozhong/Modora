"""Demo / Pod 共用的 Mac 宏插件构建器。缓存仅在当前构建目录内复用。"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
MODULE = ROOT.name
# 只向宿主传递会改变注册格式的标志。SDK、DEBUG 和业务条件不能引起双端反复编译。
FORMATS = ("MODORA_TEST_OBJC", "MODORA_TEST_CLASSLIST")


def capture(*args):
    return subprocess.check_output(args, text=True).strip()


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(131072), b""):
            checksum.update(block)
    return checksum.hexdigest()


def identity(path):
    # 编译器和 SDK 可能有数百 MB。使用真实路径和文件身份，避免每次构建读取整个工具链。
    info = path.stat()
    return str(path.resolve()), info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def fingerprint(compiler, sdk, host, sources, flags, output):
    # 目录增删、只改内容但保留时间戳、切换工具链或替换宿主库都应使旧结果失效。
    files = [ROOT / "build.sh", Path(__file__).resolve(), ROOT / "ModoraCompilerPlugin.swift", *sources]
    inputs = {
        "sources": [(str(p.relative_to(ROOT)), digest(p)) for p in files],
        "compiler": identity(compiler),
        "sdk": identity(sdk),
        "settings": identity(sdk / "SDKSettings.plist"),
        "host": [identity(p) for p in sorted(host.glob("libSwift*.dylib"))],
        "architecture": platform.machine(),
        "toolchain": os.getenv("TOOLCHAINS"),
        "xcode": os.getenv("XCODE_PRODUCT_BUILD_VERSION"),
        "flags": flags,
        "output": str(output),
    }
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def response(key, checksum):
    # 同一路径的 dylib 连续更新时，Swift 增量驱动可能仍然跳过宏消费者。
    # 使用只含十六进制摘要的条件作为编译参数。源码或实际产物改变时显式使调用方失效。
    # 清单同时是响应文件，严格比对全部字节，防止额外参数混入。
    return f"-DMODORA_PLUGIN_INPUT_{key}\n-DMODORA_PLUGIN_BINARY_{checksum}\n".encode()


def matches(output, manifest, key):
    # 始终检查实际产物。即便输出仍存在，截断、错误覆盖或上次提交中断也不能算命中。
    try:
        return (output.is_file() and not output.is_symlink() and output.stat().st_size > 0
                and manifest.is_file() and not manifest.is_symlink()
                and manifest.stat().st_size == len(response(key, key))
                and manifest.read_bytes() == response(key, digest(output)))
    except FileNotFoundError:
        return False


def validate(plugin):
    # 用 SPM 入口声明的宏集合校验动态库，不额外维护第二份业务或宏类型名单。
    # 元数据检查验证导出类型，实际协议分发由编译器展开测试覆盖。
    # 旧版 lipo 将 -verify_arch 后的所有参数视为架构名，输入文件必须放在它前面。
    subprocess.run(["xcrun", "lipo", plugin, "-verify_arch", platform.machine()], check=True)
    symbols = subprocess.check_output(["xcrun", "nm", "-gU", plugin])
    names = subprocess.check_output(["xcrun", "swift-demangle"], input=symbols).decode()
    entry = (ROOT / "ModoraCompilerPlugin.swift").read_text()
    entry = re.sub(r"//[^\n]*|/\*.*?\*/", "", entry, flags=re.S)
    expected = set(re.findall(r"\b(\w+)\s*\.self\b", entry))
    found = set(re.findall(r"type metadata accessor for " + re.escape(MODULE) + r"\.(\w+)$",
                           names, flags=re.M))
    if not expected or expected - found:
        raise RuntimeError(f"插件导出与 SPM 宏列表不一致，缺少 {sorted(expected - found)}")


def build(output):
    compiler = Path(capture("xcrun", "--sdk", "macosx", "-f", "swiftc"))
    sdk = Path(capture("xcrun", "--sdk", "macosx", "--show-sdk-path"))
    host = compiler.parent.parent / "lib/swift/host"
    conditions = os.getenv("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split()
    flags = ["-D" + flag for flag in FORMATS if flag in conditions]
    manifest = output.with_suffix(".resp")
    sources = sorted((ROOT / "Implementation").rglob("*.swift"))
    if not sources:
        raise RuntimeError("没有找到宏实现源码")
    key = fingerprint(compiler, sdk, host, sources, flags, output)
    if matches(output, manifest, key):
        print(f"{MODULE}: HIT {key[:12]}")
        return

    # 编译和校验全部在临时目录完成。失败保留上次成功的文件，但向构建系统返回失败。
    with tempfile.TemporaryDirectory(prefix=".modora-", dir=output.parent) as directory:
        plugin = Path(directory) / output.name
        command = [compiler, *flags, "-sdk", sdk, "-emit-library", "-module-name", MODULE,
                   "-I", host, "-L", host, "-Xlinker", "-rpath", "-Xlinker", host,
                   *sources, "-Xlinker", "-install_name", "-Xlinker", output, "-o", plugin]
        subprocess.run(command, env=dict(os.environ, SDKROOT=str(sdk)), check=True)
        validate(plugin)
        current = sorted((ROOT / "Implementation").rglob("*.swift"))
        if fingerprint(compiler, sdk, host, current, flags, output) != key:
            raise RuntimeError("编译期间输入发生变化，请重新构建")
        stamp = Path(directory) / manifest.name
        stamp.write_bytes(response(key, digest(plugin)))
        # 同一文件系统内逐个原子替换。若两次替换之间中断，下一次摘要核对会拒绝旧清单。
        os.replace(plugin, output)
        os.replace(stamp, manifest)
        print(f"{MODULE}: BUILT {key[:12]}")


def main():
    name = os.getenv("SCRIPT_OUTPUT_FILE_0")
    output = Path(name) if name else Path(os.environ["BUILT_PRODUCTS_DIR"]) / f"lib{MODULE}.dylib"
    if output.name != f"lib{MODULE}.dylib":
        raise RuntimeError(f"宏模块名与输出名称不匹配 {output}")
    output.parent.mkdir(parents=True, exist_ok=True)
    # 以最终输出为锁粒度，先锁再检查。进程退出由内核释放锁，不删除锁文件以免分裂锁域。
    with output.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        build(output.absolute())


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError, KeyError) as error:
        # 保留编译器原始输出，不主动清缓存或下载工具链。根据失败阶段提示排查入口。
        if isinstance(error, subprocess.CalledProcessError):
            print(f"note: {MODULE} 请核对 xcode-select -p、xcrun swiftc --version 与目标 Xcode 的 SwiftSyntax 是否一致", file=sys.stderr)
        elif isinstance(error, (KeyError, OSError)):
            print(f"note: {MODULE} 请检查构建环境、插件输出路径和写入权限", file=sys.stderr)
        else:
            print(f"note: {MODULE} 请核对宏源码、注册列表和插件输出名称后重新构建", file=sys.stderr)
        sys.exit(f"error: {MODULE} {error}")
