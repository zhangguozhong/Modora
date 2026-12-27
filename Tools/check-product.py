"""检查已构建的 App，包括内嵌 framework 和扩展的各架构依赖。"""
from pathlib import Path
import re
import subprocess
import sys

# 薄 Mach-O 与通用二进制的文件头。比较两种字节序，不依赖可执行权限或扩展名。
MAGIC = {0xFEEDFACE, 0xFEEDFACF, 0xCAFEBABE, 0xCAFEBABF}
HOST = re.compile(r"^(?:lib)?(?:ModoraMacros(?:-tool)?|SwiftSyntax\w*|SwiftCompilerPlugin\w*|"
                  r"SwiftLibraryPluginProvider|SwiftInProcPluginServer)(?:\.|$)")


def verify(app):
    if not app.is_dir() or app.suffix != ".app":
        sys.exit(f"error: 找不到应用产物 {app}")
    checked = 0
    for item in app.rglob("*"):
        if HOST.match(item.name):
            sys.exit(f"error: 安装包内含宿主插件或编译器库 {item}")
        if item.is_symlink() or not item.is_file():
            continue
        with item.open("rb") as stream:
            header = stream.read(4)
        if not any(int.from_bytes(header, order) in MAGIC for order in ("little", "big")):
            continue
        deps = subprocess.check_output(["xcrun", "otool", "-arch", "all", "-L", item], text=True)
        for line in deps.splitlines():
            if line.startswith("\t") and HOST.match(Path(line.strip().split(" (compatibility")[0]).name):
                sys.exit(f"error: {item} 链接了宿主库 {line.strip()}")
        checked += 1
    if not checked:
        sys.exit(f"error: 未发现 Mach-O 文件 {app}")
    print(f"PASS: {app.name} 已检查 {checked} 个二进制文件，未发现宿主插件依赖")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: check-product.py path/to/Product.app [...]")
    for argument in sys.argv[1:]:
        verify(Path(argument))
