#!/usr/bin/env python3
"""从当前 SDK 的公开符号图生成可读 API 清单。保留显式声明和转导出，排除编译器合成的 SDK 扩展。"""
from pathlib import Path
import argparse
import json
import re


def inventory(root, source):
    result = set()
    for graph in root.glob("*/*.symbols.json"):
        module = graph.parent.name
        for item in json.loads(graph.read_text())["symbols"]:
            if "::SYNTHESIZED::" in item["identifier"]["precise"]:
                continue
            fragments = item.get("declarationFragments", [])
            declaration = " ".join("".join(f["spelling"] for f in fragments).split())
            path = ".".join(item["pathComponents"])
            result.add(f"{module} | {path} | {declaration}")
    for module in root.iterdir():
        if not module.is_dir() or not (source / module.name).is_dir():
            continue
        for file in (source / module.name).rglob("*.swift"):
            for target in re.findall(r"^\s*@_exported\s+import\s+(\w+)", file.read_text(), re.M):
                result.add(f"{module.name} | @_exported import {target}")
    if not result:
        raise SystemExit("未读取到公开声明")
    return result


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("root", type=Path)
parser.add_argument("source", type=Path)
parser.add_argument("baseline", type=Path)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--write", action="store_true")
mode.add_argument("--exact", action="store_true", help="冻结当前版本，同时拒绝未经审核的新增声明")
parser.add_argument("--migration", type=Path)
args = parser.parse_args()
items = inventory(args.root, args.source)
if args.migration:
    # 只对旧版临时清单应用迁移规则，当前版本的冻结清单不能跳过检查。
    if not args.write:
        parser.error("迁移仅用于生成上一版本的对照清单")
    rules = json.loads(args.migration.read_text())
    # 与符号图的跨版本规则一致。存储属性不会显示显式可写访问器。
    items = {re.sub(r" \{ get set \}$", "", line)
             if line.split(" | ")[1] in rules.get(line.split(" | ")[0], {}).get("storedProperties", [])
             else line for line in items}
    items = {line for line in items if line.split(" | ")[1] not in
             rules.get(line.split(" | ")[0], {}).get("removed", [])}
if args.write:
    args.baseline.write_text("".join(line + "\n" for line in sorted(items)))
else:
    expected = set(args.baseline.read_text().splitlines())
    missing = expected - items
    if missing:
        raise SystemExit("冻结清单中的 API 缺失或改变\n" + "\n".join(sorted(missing)))
    # 跨版本允许兼容扩展，候选版本则要防止内部符号意外公开。
    if args.exact and items - expected:
        raise SystemExit("冻结清单之外的新增 API\n" + "\n".join(sorted(items - expected)))
print(f"PASS public API inventory: {len(items)}")
