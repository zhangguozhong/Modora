#!/bin/bash
# 每个 Target 把真实 Swift 输入清单交给 catalog。构建目录由宿主按产品、配置、
# 平台和架构隔离；清单与报告分开放，避免旧产品的 JSON 参与本次检查。
set -euo pipefail
tool=${MODORA_TOOL:-"$(cd "$(dirname "$0")/../.." && pwd)/Tools/modora"}
root=${MODORA_CHECK_DIR:?provide a product-specific check directory}
mkdir -p "$root/catalogs" "$root/lists"
case "${1:-}" in
    catalog)
        module=${PRODUCT_MODULE_NAME:?missing module name}
        list="$root/lists/$module.txt"
        # 使用与最终编译一致的顺序。每行一个绝对路径，允许文件名包含空格。
        # 不在脚本里递归搜索源码，也不自行猜测参与编译的 Target。
        exec "$tool" catalog --module "$module" "@$list" --report "$root/catalogs/$module.json"
        ;;
    audit)
        # 必须等产品链接并导出实际注册身份后执行。由调用方选择完整性承诺；
        # 多解析器或手动装配场景不可默认所有静态路由同时启用。
        shift
        exec "$tool" audit "$root"/catalogs/*.json --strict --source-lists "$root/lists" \
            --report "$root/audit.json" "$@"
        ;;
    *) echo "Usage: $0 catalog | audit --actual FILE [--complete|--combined]" >&2; exit 2 ;;
esac
