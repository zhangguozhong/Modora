"""从公开 README 组装消费者，复用 Examples/verify.sh 的本地构建结果。"""
import argparse
import json
from pathlib import Path
import platform
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PRODUCTS = ROOT / ".work/integration"


def examples(legacy=False):
    def extract(name):
        return re.findall(r"```swift\n(.*?)```", (ROOT / name).read_text(), re.S)

    blocks = extract("README.md")
    assert blocks == extract("README.en.md"), "中英文 Swift 示例不一致"
    assert len(blocks) == 15, "示例结构变化，请同步检查覆盖范围"

    # 仅按文档的兼容说明处理旧编译器，不能给新项目悄悄补齐缺失的隔离修饰符。
    if legacy:
        blocks = [b.replace("nonisolated enum OrderRoutes", "enum OrderRoutes") for b in blocks]
    (_, route, ui, simple, native, coordinator, profile, wire, nav, delegate,
     group, path, stack, service, host) = blocks
    order, root = ui.split("@MainActor\nstruct OrdersRoot:")
    controller, scene = native.split("@MainActor\nfinal class SceneDelegate:")
    return {
        "Route": route, "Profile": profile, "UIKitOrders": controller,
        "SwiftUIOrders": order, "Scene": "import Modora\nimport UIKit\n@MainActor\nfinal class SceneDelegate:" + scene,
        "Root": "import SwiftUI\nimport Modora\n@MainActor\nstruct OrdersRoot:" + root,
        "Stack": path + stack, "Coordinator": coordinator + wire,
        "Delegate": nav + delegate,
        "Simple": "import SwiftUI\n@main struct Client: App {\n" + simple + "}\n",
        "App": "import SwiftUI\n@main struct Client: App { var body: some Scene {\n" + group + "} }\n",
        "Service": service + host
    }


def check(directory, flags, legacy, host_flags=()):
    directory.mkdir()
    files = examples(legacy)

    def compile_target(name, sources, imports=None, module=False):
        args = flags + ["-module-name", name, "-I", str(directory)]
        if not module:
            args.extend(host_flags)
        if module:
            args += ["-emit-module", "-emit-module-path", str(directory / (name + ".swiftmodule"))]
        else:
            args += ["-typecheck"]
        for key in sources.split():
            source = directory / (key + ".swift")
            source.write_text((imports or {}).get(key, "") + files[key])
            args.append(str(source))
        subprocess.run(args, check=True)

    compile_target("SimpleClient", "Route SwiftUIOrders Root Simple")
    compile_target("StackClient", "Route SwiftUIOrders Root Stack App")
    compile_target("NativeClient", "Route UIKitOrders Scene Coordinator Profile Delegate")
    compile_target("ServiceClient", "Service")
    # 独立模块只通过公开声明协作。Profile 为原生业务，不应依赖订单实现或框架。
    assert re.findall(r"^import (\w+)", files["Profile"], re.M) == ["UIKit"]
    assert re.findall(r"^import (\w+)", files["Route"], re.M) == ["ModoraRouter"]
    compile_target("OrderContracts", "Route", module=True)
    compile_target("Profile", "Profile", module=True)
    contract = "import OrderContracts\n"
    for provider in ["UIKitOrders", "SwiftUIOrders"]:
        compile_target(provider, provider, {provider: contract}, module=True)
    compile_target("NativeHost", "Scene Coordinator Delegate", {
        "Scene": contract + "import UIKitOrders\n",
        "Coordinator": contract + "import Profile\n"
    })
    compile_target("StackHost", "Root Stack App", {
        "Root": contract + "import SwiftUIOrders\n", "Stack": contract
    })


def dependencies():
    """对照本地发布清单检查安装片段，完全离线，不触发包解析。"""
    spec = (ROOT / "Modora.podspec").read_text()
    version = re.search(r"s.version = '([^']+)'", spec)[1]
    home = re.search(r"s.homepage = '([^']+)'", spec)[1]
    repo = home + ".git"
    specs = home.rsplit("/", 1)[0] + "/leo-podspecs.git"
    for name in ("README.md", "README.en.md"):
        text = (ROOT / name).read_text()
        package = re.findall(r"```swift\n(.*?)```", text, re.S)[0].strip()
        if package != f'.package(url: "{repo}", exact: "{version}")' or f"\n{repo}\n" not in text:
            raise SystemExit(f"{name} 的 SwiftPM 地址或版本与 podspec 不符")
        pods = re.findall(r"```ruby\n(.*?)```", text, re.S)
        expected = f"pod 'Modora', '{version}'"
        if (len(pods) != 2 or expected not in map(str.strip, pods[0].splitlines())
                or f"source '{specs}'" not in pods[0]
                or "source 'https://cdn.cocoapods.org/'" not in pods[0]
                or pods[1].strip() != expected + ", :subspecs => %w[Module Router Service]"):
            raise SystemExit(f"{name} 的 Pod 源、版本或子规格不符")
        for snippet in pods:
            subprocess.run(["ruby", "-c", "-"], input=snippet, text=True,
                           check=True, stdout=subprocess.DEVNULL)
    print("PASS README SwiftPM and Podfile declarations")


def archive_test(directory, flags, libraries, swift, device):
    """让独立静态业务库经历真实的 Release 链接，再在指定的模拟器执行宿主。"""
    directory.mkdir()
    files = examples(swift < (6, 2))
    (directory / "Contract.swift").write_text(files["Route"])
    (directory / "Order.swift").write_text("import OrderContracts\n" + files["SwiftUIOrders"])
    compiler = flags + ["-O", "-swift-version", "6" if swift >= (6, 0) else "5", "-I", str(directory)]
    for module, source in [("OrderContracts", "Contract.swift"), ("Orders", "Order.swift")]:
        subprocess.run(compiler + ["-module-name", module, "-emit-module", "-emit-object", source],
                       cwd=directory, check=True)
    archive = directory / "libOrders.a"
    subprocess.run(["xcrun", "libtool", "-static", "-o", archive, "Order.o"],
                   cwd=directory, check=True)
    # 业务库保持默认隔离，宿主单独启用 MainActor。避免直接将 Order.o 传给链接器。
    client = ROOT / "Tests/Readme/ArchiveClient.swift"
    if swift >= (6, 2):
        compiler += ["-default-isolation", "MainActor"]
    modes = {
        "omitted": [],
        "default": [archive],
        "ObjC": ["-Xlinker", "-ObjC", archive],
        "force_load": ["-Xlinker", "-force_load", "-Xlinker", archive],
    }
    for mode, link in modes.items():
        binary = directory / mode
        subprocess.run(compiler + ["-Xlinker", "-dead_strip", client, "Contract.o"]
                       + link + libraries + ["-o", binary], cwd=directory, check=True)
        result = subprocess.check_output(["xcrun", "simctl", "spawn", device, binary],
                                         text=True, timeout=30).strip()
        print(directory.name, mode, result, flush=True)
        # 省略归档必须失败，确保测试未被其他注册污染。普通链接和 -ObjC 是否抽取
        # 目标文件因工具链而异，只记录实测值。定向加载必须真正完成导航。
        accepted = {"ORDER_OPENED", "ORDER_NOT_REGISTERED"}
        if mode == "omitted":
            accepted = {"ORDER_NOT_REGISTERED"}
        elif mode == "force_load":
            accepted = {"ORDER_OPENED"}
        if result not in accepted:
            raise SystemExit(f"{mode} 注册结果异常: {result}")


def require(path):
    if not path.exists():
        raise SystemExit(f"缺少本地示例产物 {path}。请检查 Examples/verify.sh 的构建结果，"
                         "补齐后重新运行 python3 Tests/Readme/check.py。本检查不会下载依赖。")
    return path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", help="额外执行静态归档检查，指定已启动模拟器的 UDID")
    args = parser.parse_args()
    dependencies()

    def output(*args):
        return subprocess.check_output(args, text=True).strip()

    compiler = ["xcrun", "--sdk", "iphonesimulator", "swiftc"]
    version = re.search(r"Swift version (\d+)\.(\d+)", output("xcrun", "swiftc", "--version"))
    swift = tuple(map(int, version.groups()))
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    base = compiler + ["-sdk", sdk, "-target", platform.machine() + "-apple-ios15.0-simulator",
                       "-warnings-as-errors", "-parse-as-library"]
    spm = PRODUCTS / "ModoraPackageExample/Build/Products"
    pods = PRODUCTS / "ModoraPodExample/Build/Products"
    # 读取实际构建设置，不能按目录排序猜测插件版本。多个 Xcode 的缓存可以共存。
    settings = json.loads(require(PRODUCTS / "ModoraPodExample.settings").read_text())
    xcode = next(row["buildSettings"]["XCODE_VERSION_ACTUAL"] for row in settings
                 if row["target"] == "ModoraPodExample")
    plugin = pods / "ModoraPlugins" / xcode / "libModoraMacros.dylib"
    require(plugin)
    require(spm / "Release/ModoraMacros")
    products = spm / "Release-iphonesimulator"
    require(products / "Modora.swiftmodule")
    require(pods / "Release-iphonesimulator/Modora/Modora.framework")
    # 复用已有 Pod 模块清单生成 -F 参数。真实链接单独指定二进制，防止 -ObjC 污染普通链接对照。
    pod_paths = output(
        "bash", "-ec",
        'cd "$1"; source Tests/modules.sh; printf "%s\\n" Modora "${modora_modules[@]}"',
        "readme", str(ROOT)
    ).splitlines()
    frameworks = []
    pod_libraries = []
    for module in pod_paths:
        directory = pods / "Release-iphonesimulator" / module
        framework = directory / (module + ".framework")
        require(framework / "Modules" / (module + ".swiftmodule"))
        frameworks.extend(["-F", str(directory)])
        pod_libraries.append(require(framework / module))
    packages = {
        "SwiftPM": ["-I", str(spm / "Release-iphonesimulator"), "-load-plugin-executable",
                    str(spm / "Release/ModoraMacros") + "#ModoraMacros"],
        "CocoaPods": frameworks + ["-load-plugin-library", str(plugin)]
    }
    modes = [("5", [])]
    if swift >= (6, 0):
        modes.append(("6", []))
    if swift >= (6, 2):
        modes.append(("6", ["-default-isolation", "MainActor"]))
    with tempfile.TemporaryDirectory() as tmp:
        for package, flags in packages.items():
            for mode, extra in modes:
                label = package + "-" + mode + ("-MainActor" if extra else "")
                check(Path(tmp) / label, base + flags + ["-swift-version", mode] + extra, swift < (6, 2))
                print("PASS README", label, flush=True)
            if swift >= (6, 2):
                check(Path(tmp) / (package + "-mixed"), base + flags + ["-swift-version", "6"],
                      False, ["-default-isolation", "MainActor"])
                print("PASS README", package, "mixed host MainActor", flush=True)
            if args.simulator:
                if package == "SwiftPM":
                    require(products / "Modora.o")
                    libraries = sorted(products.glob("Modora*.o"))
                else:
                    libraries = pod_libraries
                archive_test(Path(tmp) / (package + "-archive"), base + flags,
                             libraries, swift, args.simulator)


if __name__ == "__main__":
    main()
