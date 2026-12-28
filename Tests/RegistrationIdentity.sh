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
