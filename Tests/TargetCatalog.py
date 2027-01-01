"""针对真实链接清单构造反例。所有写入均在调用者的临时目录中。"""
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
example = Path("Examples/Targets")
modules = ["Contracts", "Provider", "Caller", "App"]
actual = root / "full.txt"
files = [root / (name + ".json") for name in modules]


def run(*args, expected=0, **env):
    result = subprocess.run(["Tools/modora", *args], capture_output=True, text=True,
                            env=dict(os.environ, **env))
    assert result.returncode == expected, (args, result.returncode, result.stderr)
    return result.stderr


def collect(name, source=None, **env):
    src = example / (name + ".swift")
    if source:
        src = root / src.name
        src.write_text(source)
    dst = root / (name + ".json")
    return run("catalog", "--module", name, src, "--report", dst, **env)


def audit(expected=0, inputs=files, binary=actual, complete=True):
    dst = root / "report.json"
    flags = ["--complete"] if complete else []
    run("audit", *inputs, "--actual", binary, "--strict", *flags, "--report", dst, expected=expected)
    report = json.loads(dst.read_text())
    assert report["status"] == {0: "passed", 1: "failed", 2: "failed", 3: "incomplete"}[expected]
    return report


for name in modules:
    collect(name)
report = audit()
assert [s["status"] for s in report["sites"]] == ["matched", "optional", "matched"]
assert "Provider.Cache" in report["registrations"] and "Caller.Cache" in report["registrations"]
assert audit(1, binary=root / "partial.txt")["binary"]["missing"] == ["Provider.Backend", "Provider.Cache"]
assert audit(3, complete=False)["unverified"]
copy = root / "duplicate.json"
copy.write_bytes(files[0].read_bytes())
assert "duplicate target" in audit(2, files + [copy])["errors"][0]
copy.write_text("{}")
audit(2, [copy])
collect("App", CONFIGURATION="Other")
audit(2)
collect("App", SWIFT_TARGET="arm64-apple-ios17.0-simulator")
audit(2)
collect("App")

# 不把使用点当成构造边，否则普通页面内按需使用会改变工厂依赖图。
source = (example / "Caller.swift").read_text() + """
#if BROKEN
final class Page {
    @Injected<Contracts.Avatar> var missing
    @ThirdParty.Injected var unrelated: Contracts.Avatar
    @LazyInjected(Contracts.Avatar.self) var deferred
}
#endif
"""
collect("Caller", source, SWIFT_ACTIVE_COMPILATION_CONDITIONS="OTHER")
assert len(audit()["sites"]) == 3
diagnosis = collect("Caller", source, SWIFT_ACTIVE_COMPILATION_CONDITIONS="BROKEN")
report = audit(1)
line = source[:source.index("@Injected<")].count("\n") + 1
assert f"Caller.swift:{line}:5:" in diagnosis
assert [s["status"] for s in report["sites"]][-2:] == ["missing", "deferred"]
assert len(report["sites"]) == 5 and len(report["errors"]) == 1
assert str(root) not in json.dumps(report)
assert audit(3, complete=False)["sites"][-2]["status"] == "unverified"
collect("Caller")
provider = (example / "Provider.swift").read_text()
collect("Provider", provider.replace("Contracts.Login.self", "Login.self"))
assert audit(3)["sites"][0]["status"] == "unverified"
collect("Provider")
collect("Caller", source + """
class Generic<T> { @Injected<T> var value:T }
struct Uncertain { @Injected var field: Box</* private-note */Int> }
""", SWIFT_ACTIVE_COMPILATION_CONDITIONS="")
assert "private-note" not in files[2].read_text()
assert audit(3)["sites"][-1]["status"] == "unverified"
collect("Caller", source.replace("@Service\nfinal class Cache", "@Service(Contracts.Login.self)\nfinal class Cache"),
        SWIFT_ACTIVE_COMPILATION_CONDITIONS="")
assert "duplicate service" in audit(1)["errors"][0]
# 外部别名与动态工厂未解析时，不得把另一模块内真实存在的服务误判为缺失。
collect("Caller")
collect("Provider", provider.replace("Contracts.Login.self", "Contracts.LoginAlias.self"))
collect("Contracts", (example / "Contracts.swift").read_text() + "\npublic typealias LoginAlias = Login\n")
assert audit(3)["sites"][0]["status"] == "unverified"
collect("Contracts")
collect("Provider", provider.replace("@Service(Contracts.Login.self)", "@BizModule")
        .replace("let name", "static var factories: [ServiceFactory] { dynamicFactories() }\n    let name"))
assert audit(3)["sites"][0]["status"] == "unverified"
collect("Provider")
collect("Caller", (example / "Caller.swift").read_text() + """
struct Injected<T> {}
struct Business { @Injected var other: Contracts.Avatar }
""")
assert audit(3)["sites"][-1]["status"] == "unverified"
# 统一入口重导出的包装器与独立产品适用相同规则。未选中的第三方包装器不能参与。
original = (example / "Caller.swift").read_text()
umbrella = (original.replace("import ModoraService", "import Modora")
            .replace("ModoraService.OptionalInjected", "Modora.OptionalInjected")
            .replace("@Injected", "@Modora.Injected").replace("@LazyInjected", "@Modora.LazyInjected"))
collect("Caller", umbrella)
assert [s["status"] for s in audit()["sites"]] == ["matched", "optional", "matched"]
collect("Caller", umbrella + "\nclass Page { @Modora.Injected var value: any Contracts.Avatar }")
assert audit(1)["sites"][-1]["status"] == "missing"
# 有相同顶层服务名时也不能猜测泛型参数或嵌套声明的身份。
collect("Caller", original + """
class Generic<Cache> { @Injected var value: Cache }
class Owner { class Cache {}; @Injected var value: Cache }
class Container { typealias Cache = Contracts.Avatar; @Injected var value: Cache }
""")
assert [s["status"] for s in audit(3)["sites"][-3:]] == ["unverified"] * 3
# 已注册对象的外部边可以跨 Target 匹配。漏掉提供者则保留诊断。
collect("Caller", original.replace("@Service\nfinal class Cache {}", """
@BizModule final class Cache: BizModule { @Injected var login: any Contracts.Login }
"""))
assert audit()["sites"][0]["status"] == "matched"
collect("Provider", provider.replace("@Service(Contracts.Login.self)", "@Service"))
assert audit(1)["unverified"]
print("PASS: ordinary injection, conditional branches, qualified identities and multi-target linking")
