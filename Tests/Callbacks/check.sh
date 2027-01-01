#!/bin/bash
# 在独立模块中同时验证尾随闭包、KeyPath 和枚举推导；每个反例都要求产生对应类型诊断。
set -euo pipefail
cd "$(dirname "$0")/../.."
dst=$1
source Tests/modules.sh
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
modes=(5)
if xcrun swiftc --version | grep -Eq 'Swift version ([6-9]|[1-9][0-9]+)\.'; then modes+=(6); fi
for mode in "${modes[@]}"; do
    flags=(-swift-version "$mode" -strict-concurrency=complete -I "$dst")
    xcrun swiftc "${flags[@]}" -parse-as-library -emit-module -emit-module-path "$dst/CallbackContracts.swiftmodule" \
        -emit-library -static -module-name CallbackContracts Tests/Callbacks/Contracts.swift -o "$dst/libCallbackContracts.a"
    modora_compile_probe "$dst" "${flags[@]}" -Xlinker -rpath -Xlinker "$dst" -lCallbackContracts Tests/Callbacks/Client.swift -o "$dst/callback"
    "$dst/callback" "${MODORA_CALLBACK_ITERATIONS:-300}"
    # 在真实客户端同时验证默认重建、保留模式及最后一次资源释放。
    modora_compile_probe "$dst" "${flags[@]}" -Xlinker -rpath -Xlinker "$dst" \
        Tests/Navigation/Retention.swift -o "$dst/retention"
    "$dst/retention" "${MODORA_RETENTION_ITERATIONS:-1000}"
    while IFS='|' read -r code pattern; do
        cat >"$dst/Negative.swift" <<SWIFT
import ModoraRouter
import CallbackContracts
@MainActor func check(_ m: ModoraManager, _ r: ModuleRouter) { $code }
SWIFT
        if xcrun swiftc "${flags[@]}" -typecheck "$dst/Negative.swift" >"$dst/error.log" 2>&1; then
            echo "unexpected success: $code" >&2; exit 1
        fi
        grep -Eq "error: .*$pattern" "$dst/error.log" || { cat "$dst/error.log"; exit 1; }
    done <<'CASES'
r.emit(Single.self,value:77)|String
r.emit(Multi.self,callback: \.change,value:true)|String
m.open(Single()){ (n:Int) in }|String
r.emit(Events.self,value:.other)|other
r.emit(Multi.self,callback: \.missing)|missing
CASES
done
# 优化后的客户端也必须输出固定诊断，不透传任意业务错误的描述。
modora_compile_probe "$dst" -Xlinker -rpath -Xlinker "$dst" Tests/Callbacks/RequiredFailure.swift -o "$dst/failure"
python3 - "$dst/failure" <<'PY'
import subprocess, sys
p = subprocess.run([sys.argv[1]], capture_output=True, timeout=15)
assert p.returncode < 0 and b"@Injected<Credential> [resolutionFailed]" in p.stderr, p.stderr[:400]
assert b"private-diagnostic-sentinel" not in p.stderr
print("PASS required service failure diagnostics")
PY
