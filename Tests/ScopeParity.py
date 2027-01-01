"""同一组 Swift 声明对照单目标、多目标和真实容器。只生成一次代码，不按组合反复编译。"""
import itertools
from pathlib import Path
import subprocess
import sys

work, libs = map(Path, sys.argv[1:])
work.mkdir()
# 这是独立的预期表。瞬时根没有实际持有者，嵌套瞬时及可卸载模块另有专项夹具。
scopes = ("application", "scene", "session", "module", "page", "transient")
allowed = {
    "application": {"application", "transient"},
    "scene": {"application", "scene", "transient"},
    "session": {"application", "scene", "session", "transient"},
    "module": set(scopes) - {"page"},
    "page": set(scopes),
    "transient": set(scopes),
}
children = "import ModoraService\n"
parents = "import ModoraService\nimport ModoraModule\n"
checks = []
failures = set()
for i, scope in enumerate(scopes):
    children += f"@Service(scope: .{scope}) public final class Child{i} {{ public init() {{}} }}\n"
for i, j in itertools.product(range(len(scopes)), repeat=2):
    suffix = f"{i}_{j}"
    accepted = scopes[j] in allowed[scopes[i]]
    if not accepted:
        failures.add(f"Root{suffix}")
    parents += f"""
struct Root{suffix} {{}}
@BizModule final class Parent{suffix}: BizModule {{
    static var factories: [ServiceFactory] {{
        [.typed(Root{suffix}.self, scope: .{scopes[i]},
                 constructor: {{ (_: Leaves.Child{j}) in Root{suffix}() }})]
    }}
}}
"""
    checks.append(f"try check([Parent{suffix}.self, Leaves.Child{j}.self], {str(accepted).lower()})")
host = """
import ModoraRegistry
@main struct Host {
    @MainActor static func check(_ types: [Any.Type], _ expected: Bool) throws {
        let manager = ModoraManager(types: types)
        do {
            try manager.validateServiceGraph()
            precondition(expected, String(describing: types))
        } catch ModoraError.lifetimeMismatch {
            precondition(!expected, String(describing: types))
        }
    }
    @MainActor static func main() throws {
        %s
        print(ModoraTypeRegistry.snapshot.registrationNames.joined(separator: "\\n"))
    }
}
""" % "\n".join(checks)
leaf, root, single = (work / f"{m}.swift" for m in ("Leaves", "Roots", "Single"))
leaf.write_text(children)
root.write_text("import Leaves\n" + parents + host)
single.write_text(children + parents.replace("Leaves.", ""))
obj = work / "Leaves.o"
subprocess.run(["xcrun", "swiftc", "-I", libs, "-load-plugin-library", libs / "libModoraMacros.dylib",
                "-parse-as-library", "-emit-object", "-emit-module", "-module-name", "Leaves",
                "-emit-module-path", work / "Leaves.swiftmodule", leaf, "-o", obj], check=True)
binary = work / "host"
subprocess.run(["bash", "Tests/modules.sh", libs, "-module-name", "Roots", "-I", work,
                root, obj, "-o", binary], check=True)
actual = work / "actual"
actual.write_bytes(subprocess.check_output([binary]))
# 两个检查器的诊断格式不同，按错误边的根类型比较，不能只断言都返回错误。
def compare(*args):
    result = subprocess.run(["Tools/modora", *args], text=True, capture_output=True)
    lines = [line for line in result.stderr.splitlines() if "lifetime" in line]
    assert result.returncode == 1 and len(lines) == len(failures), result.stderr
    for name in failures:
        assert sum(name in line for line in lines) == 1, result.stderr


compare("validate", single, "--strict")
catalogs = []
for src in (leaf, root):
    catalogs.append(src.with_suffix(".json"))
    subprocess.run(["Tools/modora", "catalog", "--module", src.stem, src, "--report", catalogs[-1]], check=True)
compare("audit", *catalogs, "--actual", actual, "--combined", "--strict")
print(f"PASS: {len(checks)} lifetime pairs across both checkers and runtime")
