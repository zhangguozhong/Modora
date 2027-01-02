"""从公开 README 组装消费者，复用 Examples/verify.sh 的本地构建结果。"""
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
        "Delegate": nav + "\n@MainActor final class Delegate: NSObject, UINavigationControllerDelegate {\n"
                    "let modora = ModoraManager()\n" + delegate + "}\n",
        "Simple": "import SwiftUI\n@main struct Client: App {\n" + simple + "}\n",
        "App": "import SwiftUI\n@main struct Client: App { var body: some Scene {\n" + group + "} }\n",
        "Service": service + host
    }


def check(directory, flags, legacy):
    directory.mkdir()
    files = examples(legacy)

    def compile_target(name, sources, imports=None, module=False):
        args = flags + ["-module-name", name, "-I", str(directory)]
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


def main():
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
    settings = json.loads((PRODUCTS / "ModoraPodExample.settings").read_text())
    xcode = next(row["buildSettings"]["XCODE_VERSION_ACTUAL"] for row in settings
                 if row["target"] == "ModoraPodExample")
    plugin = pods / "ModoraPlugins" / xcode / "libModoraMacros.dylib"
    if not plugin.is_file() or not (spm / "Release/ModoraMacros").is_file():
        raise SystemExit("缺少当前工具链的示例产物，请先检查 Examples/verify.sh 的本地构建结果")
    frameworks = output(
        "bash", "-ec",
        'cd "$1"; source Tests/modules.sh; modora_pod_flags "$2"; printf "%s\\n" "${modora_search[@]}"',
        "readme", str(ROOT), str(pods / "Release-iphonesimulator")
    ).splitlines()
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


if __name__ == "__main__":
    main()
