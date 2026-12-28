#!/usr/bin/env python3
"""在本地验证待发布源码、SPM 产品和全部 Pod 的版本约束。不会写入远端、创建标签或修改索引。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def output(*args, cwd=ROOT):
    return subprocess.check_output(args, text=True, cwd=cwd).strip()


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def dependencies(spec):
    yield from spec.get("dependencies", {}).items()
    for item in spec.get("subspecs", []):
        yield from dependencies(item)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="正式打包时要求指定的 Git 标签指向干净的当前提交")
    args = parser.parse_args()
    os.environ.update(COCOAPODS_DISABLE_STATS="true", GIT_ALLOW_PROTOCOL="file")
    version = re.search(r"s\.version\s*=\s*'([^']+)'", (ROOT / "Modora.podspec").read_text())[1]
    require(re.fullmatch(r"\d+\.\d+\.\d+", version), "需要三段数字版本")
    if args.tag:
        require(args.tag == version, "标签与 Pod 版本不符")
        require(not output("git", "status", "--porcelain"), "正式打包要求干净的工作树")
        require(output("git", "rev-parse", f"refs/tags/{version}^{{commit}}") ==
                output("git", "rev-parse", "HEAD"), "标签未指向当前提交")
    folder = ROOT / ".work" / "release"
    folder.mkdir(parents=True, exist_ok=True)
    result = Path(tempfile.mkdtemp(prefix=f"Modora-{version}-", dir=folder))
    archive = result / f"Modora-{version}.zip"
    output("bash", "Tools/package.sh", str(archive))
    with tempfile.TemporaryDirectory() as workspace:
        with zipfile.ZipFile(archive) as bundle:
            require(bundle.testzip() is None, "源码包校验失败")
            require(not any(set(Path(n).parts) & {".git", ".work", "Pods", "DerivedData", ".build"}
                            or n.endswith((".dylib", ".xcuserstate")) for n in bundle.namelist()), "包含构建缓存或插件")
            bundle.extractall(workspace)
        source = Path(workspace) / "Modora"
        package = json.loads(output("swift", "package", "dump-package", cwd=source))
        products = {item["name"] for item in package["products"]}
        frozen = (source / "Documentation/PublicAPI.txt").read_text().splitlines()
        exported = {line.split()[-1] for line in frozen if line.startswith("Modora | @_exported import ")}
        optional = products - exported - {package["name"]}
        require(optional == {"ModoraTesting", "ModoraDeepLink"} and products == exported | optional | {package["name"]}, "公开产品与入口导出不一致")
        for doc in ("README.md", "README.en.md"):
            text = (source / doc).read_text()
            require(f'exact: "{version}"' in text and f"pod 'Modora', '{version}'" in text, f"{doc} 版本错误")
            require(not re.search(r"/Users/|/var/folders/|DerivedData/", text), "文档含本机私有路径")
        specs = {}
        for path in source.glob("*.podspec"):
            item = json.loads(output("pod", "ipc", "spec", path.name, cwd=source))
            name = item["name"]
            require(path.stem == name and item["version"] == version and item["source"]["tag"] == version,
                    f"{name} 与发布版本不符")
            specs[name] = item
        for name, item in specs.items():
            for dep, constraints in dependencies(item):
                require(dep.split("/")[0] in specs and
                        (dep.startswith(name + "/") or constraints == [version]), f"{name} 依赖约束错误 {dep}")
            target = result / "Specs" / name / version
            target.mkdir(parents=True)
            (target / f"{name}.podspec.json").write_text(json.dumps(item, ensure_ascii=False, indent=2) + "\n")
        for project in (ROOT / "Examples").glob("*/Podfile.lock"):
            versions = re.findall(r"^  - (Modora\w*)(?:/\w+)? \(([\d.]+)\)", project.read_text(), re.M)
            require({name for name, _ in versions} == set(specs) - optional and all(v == version for _, v in versions),
                    f"{project} 依赖锁未同步")
    checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
    (result / "SHA256SUMS").write_text(f"{checksum}  {archive.name}\n")
    print(f"PASS {version}, {len(products)} SPM products, {len(specs)} podspecs")
    print(result)


if __name__ == "__main__":
    main()
