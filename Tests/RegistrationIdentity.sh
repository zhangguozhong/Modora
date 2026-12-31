#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '#if true\n@Registered final class A {}\n#else\n@Registered final class B {}\n#endif\n' > "$tmp/Conditional.swift"
Tools/check.sh --graph "$tmp/Conditional.swift" | grep -q '1 registrations'
echo 'Fixture.A' > "$tmp/expected"
echo 'Fixture.B' > "$tmp/actual"
if Tools/modora verify "$tmp/expected" "$tmp/actual" > "$tmp/log" 2>&1; then exit 1; fi
grep 'Fixture.A' "$tmp/log"
grep 'Fixture.B' "$tmp/log"
Tools/modora verify "$tmp/expected" "$tmp/expected"
cat >"$tmp/Scopes.swift" <<'SWIFT'
@BizModule final class Root: BizModule {
    static var factories: [ServiceFactory] {
        [
            ServiceFactory(Long.self, scope: .application, build: { r in try r.resolve(Short.self) }),
            ServiceFactory(Short.self, scope: .page, make: { Short() })
        ]
    }
}
SWIFT
if Tools/modora validate "$tmp/Scopes.swift" > "$tmp/diagnostic" 2>&1; then exit 1; fi
grep 'lifetime' "$tmp/diagnostic"
SWIFT_ACTIVE_COMPILATION_CONDITIONS=ENABLE_LINK Tools/modora manifest --module Fixture "$tmp/Conditional.swift" | grep -x 'Fixture.A'

# 基线来自独立审核。目标同时从源码列表和最终镜像消失时，仅比较这两者无法发现遗漏。
printf 'Fixture.A\nFixture.Other\n' > "$tmp/baseline"
if Tools/modora verify "$tmp/expected" "$tmp/expected" --baseline "$tmp/baseline" --report "$tmp/report"; then exit 1; fi
python3 - "$tmp/report" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
assert r["status"] == "failed" and r["source"]["missing"] == ["Fixture.Other"]
PY
for bad in "" "Fixture.A Fixture.A" "Fixture.A Fixture.Other"; do
    printf '%s\n' $bad > "$tmp/actual"
    if Tools/modora verify "$tmp/expected" "$tmp/actual" --report "$tmp/report"; then exit 1; fi
done
cat > "$tmp/Typed.swift" <<'SWIFT'
typealias Input = Fixture.Middle
struct Outer { init(_ middle: Input) {} }
struct Middle { init(_ leaf: Leaf) {} }
struct Leaf { init() {} }
@BizModule final class Root: BizModule {
    static var factories: [ServiceFactory] { [
        .typed(Outer.self, scope: .application, constructor: Outer.init),
        ServiceFactory.typed(Middle.self, scope: .transient, constructor: Middle.init),
        .typed(Leaf.self, scope: .page, constructor: Leaf.init)
    ] }
}
SWIFT
check_graph() {
    Tools/modora graph --module Fixture "$tmp/Typed.swift" --output "$tmp/graph" --report "$tmp/report"
}
if check_graph; then exit 1; fi
python3 - "$tmp/report" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
assert r["status"] == "failed" and not r["unverified"]
assert ["Middle"] in r["dependencies"].values() and ["Leaf"] in r["dependencies"].values()
assert "lifetime:" in r["errors"][0] and "/var/" not in str(r)
PY
sed -i '' 's/scope: .application/scope: .page/' "$tmp/Typed.swift"
check_graph
grep -q '"status": "passed"' "$tmp/report"
sed -i '' 's/constructor: Leaf.init/constructor: { (_: Outer) in Leaf() }/' "$tmp/Typed.swift"
if check_graph; then exit 1; fi
grep -q 'cycle:' "$tmp/report"
test ! -e "$tmp/graph"
sed -i '' 's/_: Outer/_: Absent/' "$tmp/Typed.swift"
if check_graph; then exit 1; fi
grep -q 'missing service Absent' "$tmp/report"
Tools/modora validate --partial --module Fixture "$tmp/Typed.swift" --report "$tmp/report"
grep -q '"status": "incomplete"' "$tmp/report"
sed -i '' 's/{ (_: Absent) in Leaf() }/dynamicFactory/' "$tmp/Typed.swift"
check_graph
grep -q 'constructor: Leaf' "$tmp/report"
if Tools/modora verify "$tmp/expected" "$tmp/nonexistent" --report "$tmp/report"; then exit 1; fi
grep -q '"status": "failed"' "$tmp/report"
echo "PASS registration baseline, typed edges and failure reports"

# 模块工厂本身可卸载，与共享缓存寿命同名也不能绕过模块边界。
cat >"$tmp/Typed.swift" <<'SWIFT'
struct A { init(_ dependency: B) {} }
struct B { init() {} }
@BizModule final class Owner: BizModule {
    static var factories: [ServiceFactory] { [
        .typed(A.self, scope: .session, constructor: A.init),
        .typed(B.self, scope: .session, constructor: B.init)
    ] }
}
SWIFT
if check_graph; then exit 1; fi
grep -q 'module provider B' "$tmp/report"
sed -i '' 's/scope: .session/scope: configuredScope/g' "$tmp/Typed.swift"
check_graph
grep -q '"status": "incomplete"' "$tmp/report"
echo '@BizModule final class Owner: BizModule { static var factories: [ServiceFactory] { makeFactories() } }' > "$tmp/Typed.swift"
check_graph
grep -q 'dynamic factory list' "$tmp/report"
mkdir "$tmp/first" "$tmp/second"
echo '@BizModule final class Owner: BizModule { @Injected var model: Missing }' > "$tmp/first/Same.swift"
echo '@BizModule final class Owner: BizModule {}' > "$tmp/second/Same.swift"
if MODORA_GRAPH_PARTIAL=1 Tools/modora graph "$tmp/first/Same.swift" "$tmp/second/Same.swift" --report "$tmp/report"; then exit 1; fi
grep -q 'missing service Missing' "$tmp/report"
echo '@BizModule final class Owner: BizModule { static var factories: [ServiceFactory] { FactoryCatalog.all } }' > "$tmp/Typed.swift"
check_graph
grep -q '"status": "incomplete"' "$tmp/report"
cat > "$tmp/Typed.swift" <<'SWIFT'
protocol Contract {}
typealias Alias = any Contract
struct Consumer { init(_ service: Alias) {} }
@Service(Contract.self, scope: .application) final class Provider: Contract {}
@BizModule final class Owner: BizModule {
    static var factories: [ServiceFactory] {
        [.typed(Consumer.self, scope: .session, constructor: Consumer.init)]
    }
}
SWIFT
check_graph
grep -q '"status": "passed"' "$tmp/report"
sed -i '' 's/service: Alias/service: External.Box<Int>/' "$tmp/Typed.swift"
check_graph
grep -q 'external dependency: External.Box<Int>' "$tmp/report"
echo "PASS module ownership, partial inputs, aliases and opaque factories"
src="$tmp/Typed.swift"
if Tools/modora verify "$src" "$src" --baseline "$src" > "$tmp/error" 2>&1; then exit 1; fi
grep -q '审核基线' "$tmp/error"
