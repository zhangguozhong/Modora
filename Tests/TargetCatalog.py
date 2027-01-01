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

# 旧目录允许继续核对注册身份，但不能把缺少构造边的目录当成完整产品图。
collect("Caller")
collect("Provider")
legacy = json.loads(files[1].read_text())
for key in ("graphVersion", "fileCount", "facts"):
    del legacy[key]
files[1].write_text(json.dumps(legacy))
assert any("legacy" in item for item in audit(3)["unverified"])
collect("Provider")
broken = json.loads(files[1].read_text())
broken["facts"].pop()
files[1].write_text(json.dumps(broken))
assert "invalid dependency graph" in audit(2)["errors"][0]
collect("Provider")

# 多级临时工厂继承实际调用者约束。即使已从无约束的根访问过，也要复查会话持有者。
collect("Contracts", "public struct A {}\npublic struct B {}\npublic struct C {}\npublic struct Z {}")
collect("Provider", """
@BizModule final class Cache {
    static var factories: [ServiceFactory] {
        [.typed(Contracts.Z.self, scope: .session, constructor: { (_: Contracts.A) in Contracts.Z() })]
    }
}
@Service(Contracts.C.self, scope: .page) final class Backend {}
""")
collect("Caller", """
@BizModule final class Cache {
    static var factories: [ServiceFactory] {
        [.typed(Contracts.A.self, scope: .transient, constructor: { (_: Contracts.B) in Contracts.A() }),
         .typed(Contracts.B.self, scope: .transient, constructor: { (_: Contracts.C) in Contracts.B() })]
    }
}
""")
# 先确认模块归属本身就会阻止长寿命缓存持有临时工厂。再隔离验证非模块工厂的寿命传播。
assert any("session -> transient" in e for e in audit(1)["errors"])
variant = json.loads(files[2].read_text())
for fact in variant["facts"]:
    fact["moduleProvider"] = False
files[2].write_text(json.dumps(variant))
assert any("Contracts.Z -> Contracts.A -> Contracts.B -> Contracts.C" in e for e in audit(1)["errors"])
print("PASS: legacy catalogs, graph integrity and inherited lifetime")

# 运行时列表、同名实例属性都不能伪装成已生效的注册项。
collect("Provider", """
@BizModule final class Cache {
    static var factories: [ServiceFactory] {
        if enabled { return [.typed(Contracts.Z.self, scope: .session, constructor: { (_: Contracts.B) in Contracts.Z() })] }
        return []
    }
    static var provides: [Any.Type] { externalList }
}
@Service final class Backend {
    var factories: [ServiceFactory] { [.typed(Contracts.A.self, scope: .session, constructor: Contracts.A.init)] }
}
""")
dynamic = json.loads(files[1].read_text())
assert dynamic["opaque"] and dynamic["providers"] == ["Backend"]
# 手写映射若需要运行时求值，不能假定没有路径。
collect("Provider", '@Registered final class Cache: DeepLinkMapping { static var pattern: String { dynamicPath } }')
assert json.loads(files[1].read_text())["opaque"]
for absent in (True, False):
    collect("App")
    source_list = root / "empty-list.txt"
    if not absent:
        source_list.write_text("")
    run("catalog", "--module", "App", "@" + str(source_list), "--report", files[-1], expected=2)
    assert json.loads(files[-1].read_text())["status"] == "failed"
print("PASS: conditional providers, unrelated instance members, manual links and stale reports")

# 只改变另一份声明的可分析性。动态路径和未知消费边都不会提供 Absent。
probe = root / "Evidence.swift"
catalog = root / "Evidence.json"
manifest = root / "evidence.txt"
source = """import ModoraService
protocol Absent {}
struct Client { @Injected var value: any Absent }
"""
def evidence(extra, identities, expected, combined=True, legacy=False):
    probe.write_text(source + extra)
    manifest.write_text("".join("Evidence." + name + "\n" for name in identities))
    run("catalog", "--module", "Evidence", probe, "--report", catalog)
    if legacy:
        old = json.loads(catalog.read_text())
        old["graphVersion"] = 2
        del old["hasUnknownServiceProviders"]
        catalog.write_text(json.dumps(old))
    report = root / "evidence-report.json"
    run("audit", catalog, "--actual", manifest, "--strict", "--report", report,
        "--combined" if combined else "--complete", expected=expected)
    return json.loads(report.read_text())


dynamic = '@Registered final class Links: DeepLinkMapping { static var pattern: String { "/test" } }'
result = evidence(dynamic, ["Links"], 1)
assert result["sites"][0]["status"] == "missing" and result["unverified"]
assert evidence(dynamic, ["Links"], 3, legacy=True)["sites"][0]["status"] == "unverified"
for decl in ("@Service(chooseContract()) final class Links {}",
             "@Registered final class Links: DeepLinkMapping, ServiceProviding {}",
             "@BizModule final class Links { static var factories: [ServiceFactory] { load() } }"):
    assert evidence(decl, ["Links"], 3)["sites"][0]["status"] == "unverified"
# 工厂的提供类型已知，仅构造函数不透明时不能遮蔽其他缺失项。
result = evidence("""struct Known {}
@BizModule final class Links {
    static var factories: [ServiceFactory] {
        [.typed(Known.self, scope: .page, constructor: Known.init)]
    }
}""", ["Links"], 1)
assert result["sites"][0]["status"] == "missing"
source = "final class Shop: SubApplication {}\n"
for owner in ("", "(nil)", "(Shop.self)", "(Other.Shop.self)", "(chooseOwner())"):
    declaration = "@RouteProvider" + owner + " enum Group {}"
    expected = 0 if owner in ("", "(nil)") else 1 if owner == "(Shop.self)" else 3
    report = evidence(declaration, ["Group"], expected)
    if expected == 1:
        assert "missing application owner Evidence.Shop" in report["errors"][0]
        evidence(declaration, ["Group"], 3, combined=False)
assert "chooseOwner" not in catalog.read_text()
print("PASS: scoped evidence, legacy catalogs and route ownership")

# 两个不同的 Target：链接模板未知不得影响服务使用点或构造边。
# 替换为未知提供者后，两种缺失都需要退回待核实。
source = """import ModoraService
struct Absent {}
struct Root {}
struct Client { @Injected var missing: Absent }
@BizModule final class Factory {
    static var factories: [ServiceFactory] {
        [.typed(Root.self, scope: .page, constructor: { (_: Absent) in Root() })]
    }
}
"""
# 跨 Target 的缺失边必须在汇总阶段判断。显式使用独立契约目标。
collect("Contracts", "public struct Absent {}")
collect("Caller", source.replace("struct Absent {}", "import Contracts")
        .replace(": Absent", ": Contracts.Absent"))
manifest.write_text("Caller.Factory\nProvider.Links\n")
for provider, status in [(dynamic, 1), ("@Registered final class Links {}", 3)]:
    collect("Provider", provider)
    report = audit(status, files[:3], manifest)
    if status == 1:
        assert len(report["errors"]) == 2 and all("missing service Contracts.Absent" in e for e in report["errors"])
    else:
        assert not report["errors"] and report["sites"][0]["status"] == "unverified"
print("PASS: cross-target unknown provider versus unrelated dynamic pattern")

# 手写映射可能在另一文件通过协议扩展额外提供服务。扩展顺序、模块限定名和
# 本地类型别名都不应导致“必选服务缺失”的误报。
probe.write_text("import ModoraService\nstruct Backend {}\nstruct Page { @Injected var api: Backend }\n"
                 + dynamic + "\ntypealias MappingAlias = Links\n")
extension = root / "Extension.swift"
manifest.write_text("Evidence.Links\n")
for spelling in ("Links", "Evidence.Links", "MappingAlias"):
    extension.write_text(f"extension {spelling}: ServiceProviding {{}}")
    run("catalog", "--module", "Evidence", extension, probe, "--report", catalog)
    assert audit(3, [catalog], manifest)["sites"][0]["status"] == "unverified"
print("PASS: manual link with service conformance in a different file")

# 旧版可能将计算元类型当成实现类注册。即使 opaque 为假也不能证明缺失。
source = "import ModoraService\nprotocol Reading {}\nstruct Reader { @Injected var item: any Reading }\n"
assert evidence("@Service final class Backend {}", ["Backend"], 3, legacy=True)["sites"][0]["status"] == "unverified"
# 宏展开后的成员名解析受组内或扩展中的别名影响，不得误用同名顶层注册。
source = "@SubApp final class Shop: SubApplication {}\nfinal class Missing: SubApplication {}\n"
for decl in ("enum Routes { typealias Shop = Missing }", "enum Routes {}\nextension Routes { typealias Shop = Missing }"):
    report = evidence("@RouteProvider(Shop.self) " + decl, ["Routes", "Shop"], 3)
    assert any("unresolved application owner" in issue for issue in report["unverified"])
print("PASS: legacy evidence and shadowed application owners")
