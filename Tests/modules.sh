#!/bin/bash
# 直接使用本机工具链构建非 UI 模块。source 后从待测版本的源码根目录调用，
# 也可由 Python 脚本通过 bash Tests/modules.sh <产物目录> <swiftc 参数...> 编译探针。
# 调用方负责提供独立、空的输出目录，避免 Swift 从同名旧产物加载接口。

# 顺序与真实依赖一致。旧基线只有 Registry 和 Core，不能混入当前工作树的功能库。
modora_modules=(ModoraRegistry ModoraCore ModoraPresentation ModoraModule ModoraRouter ModoraService)
modora_libs=(-lModoraModule -lModoraRouter -lModoraService -lModoraPresentation -lModoraCore -lModoraRegistry)

# 每次测试独占一个新目录。日志、报告及 CSV 放在根层，编译文件仅写到约定的子路径。
# 只在主脚本安装 EXIT 清理，绝不按前缀扫描历史目录，也不碰调用方传入的基准库。
modora_test_workspace() {
    local prefix=$1
    mkdir -p "$PWD/.work"
    out=$(mktemp -d "$PWD/.work/$prefix.XXXXXX") || return 1
    [[ -n "$out" && -d "$out" ]] || return 1
    readonly out
    echo "Results: $out"
    if [[ "${MODORA_KEEP_TEST_BUILDS:-0}" != 1 ]]; then
        trap 'rm -rf -- "$out/objects" "$out/before" "$out/after" "$out/base"' EXIT
    fi
    exec 2> >(tee "$out/stderr.log" >&2)
}

modora_build_modules() (
    set -euo pipefail
    local dst=$1 kind=$2 module file compiler
    shift 2
    compiler=${SWIFTC:-$(xcrun -f swiftc)}
    export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    mkdir -p "$dst"
    SRCROOT="$PWD" BUILT_PRODUCTS_DIR="$dst" sh ModoraMacros/build.sh
    local modules=("${modora_modules[@]}")
    if [[ ! -d ModoraPresentation && ! -d ModoraModule && ! -d ModoraRouter && ! -d ModoraService ]]; then
        modules=(ModoraRegistry ModoraCore)
    fi
    for module in "${modules[@]}"; do
        local sources=()
        while IFS= read -r file; do sources+=("$file"); done < <(find "$module" -name '*.swift' | LC_ALL=C sort)
        if (( ${#sources[@]} == 0 )); then
            echo "缺少 $module 的 Swift 源文件" >&2
            exit 1
        fi
        local output
        case "$kind" in
            static) output=(-static -o "$dst/lib$module.a") ;;
            dynamic)
                output=(-L "$dst" -o "$dst/lib$module.dylib")
                case "$module" in
                    ModoraCore) output+=(-lModoraRegistry) ;;
                    ModoraPresentation|ModoraService) output+=(-lModoraCore) ;;
                    ModoraModule) output+=(-lModoraCore -lModoraPresentation) ;;
                    ModoraRouter) output+=(-lModoraCore -lModoraPresentation -lModoraRegistry) ;;
                esac ;;
            *) echo "未知库类型 $kind" >&2; exit 2 ;;
        esac
        # 仅库之间共享 package 访问级别。下游的测试程序按第三方客户端编译，
        # 防止意外调用内部接口，掩盖某个模块未正确公开声明的问题。
        "$compiler" "$@" -package-name Modora -parse-as-library -I "$dst" \
            -load-plugin-library "$dst/libModoraMacros.dylib" -emit-module -module-name "$module" \
            -emit-module-path "$dst/$module.swiftmodule" -emit-library "${sources[@]}" "${output[@]}"
    done
)

# 以实际传入的静态产物判断布局。历史快照和拆分版可在一次比较中交替运行。
modora_compile_probe() (
    set -euo pipefail
    local dst=$1 compiler
    shift
    compiler=${SWIFTC:-$(xcrun -f swiftc)}
    export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    local libs=("${modora_libs[@]}")
    if [[ ! -f "$dst/ModoraPresentation.swiftmodule" ]]; then
        libs=(-lModoraCore -lModoraRegistry -DMODORA_LEGACY_CORE)
    fi
    "$compiler" -O -whole-module-optimization -parse-as-library -I "$dst" -L "$dst" \
        -load-plugin-library "$dst/libModoraMacros.dylib" "${libs[@]}" "$@"
)

# CocoaPods 的默认入口及其依赖各自产出静态 framework。编译时 Swift 需要
# 解析完整的重导出链，链接时还须包含各自的实现和由宏生成的注册项。
modora_pod_flags() {
    local module
    modora_search=()
    modora_link=(-Xlinker -ObjC)
    for module in Modora "${modora_modules[@]}"; do
        modora_search+=(-F "$1/$module")
        modora_link+=(-framework "$module")
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    modora_compile_probe "$@"
fi
