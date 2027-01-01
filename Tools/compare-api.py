#!/usr/bin/env python3
"""检查公开符号及跨模块扩展。允许增量 API，禁止静默移除、改变签名或收紧协议要求。"""
import json
from pathlib import Path
import argparse


def load(folder):
    symbols, edges = {}, set()
    if not (folder / f"{folder.name}.symbols.json").is_file():
        raise SystemExit(f"缺少主符号图 {folder}")
    for path in folder.glob("*.symbols.json"):
        graph = json.loads(path.read_text())
        cases = set()
        for symbol in graph["symbols"]:
            key = symbol["identifier"]["precise"]
            if symbol["kind"]["identifier"] == "swift.enum.case":
                cases.add(key)
            # 不比较路径、注释、行号或图中元素的输出顺序。
            symbols[key] = {field: symbol.get(field) for field in (
                "accessLevel", "declarationFragments", "availability", "swiftGenerics", "swiftExtension"
            )}
            # 同模块内把成员移动到原类型的无约束扩展，只改变声明位置。
            # 使用原类型的精确身份匹配，跨模块扩展、where 条件和未知字段仍按完整签名比较。
            ext = symbol.get("swiftExtension")
            if ext and ext.get("extendedModule") == folder.name and set(ext) == {"extendedModule", "typeKind"}:
                if ext["typeKind"] in ("swift.class", "swift.struct", "swift.enum"):
                    symbols[key]["swiftExtension"] = None
            # 存储属性 private(set) 与计算属性在客户端都显示为只读 { get }。
            # Swift 会把后者的 get 单列为 keyword。只合并这一种等价尾缀，
            # 保留 set、async、throws 和类型标识等所有其它片段。
            parts = symbols[key]["declarationFragments"]
            if (parts and len(parts) >= 3 and parts[-3]["kind"] == "text"
                    and parts[-3]["spelling"].endswith(" { ") and parts[-2:] == [
                {"kind": "keyword", "spelling": "get"},
                {"kind": "text", "spelling": " }"},
                    ]):
                parts[-3]["spelling"] += "get }"
                del parts[-2:]
        for edge in graph["relationships"]:
            if edge["kind"] == "memberOf" and edge["source"] in cases:
                edges.add(("caseOf", edge["source"], edge["target"]))
            if edge["kind"] in {"requirementOf", "inheritsFrom", "conformsTo", "defaultImplementationOf"}:
                edges.add((edge["kind"], edge["source"], edge["target"]))
    return symbols, edges


def changes(before, after):
    old, previous = before
    new, current = after
    for key, signature in old.items():
        if key not in new:
            yield f"删除公开声明 {key}"
        elif signature != new[key]:
            yield f"公开签名改变 {key}: {signature} -> {new[key]}"
    for edge in previous - current:
        yield f"移除公开关系 {edge}"
    for kind, source, target in current - previous:
        if kind == "requirementOf" and target in old:
            yield f"已有协议新增要求 {source} -> {target}"
        if kind == "caseOf" and target in old:
            yield f"已有枚举新增分支 {source} -> {target}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--migration", type=Path)
    args = parser.parse_args()
    base, candidate = args.base, args.candidate
    old, new = load(base), load(candidate)
    if args.migration:
        # 仅过滤旧图中已批准移除的节点。默认实现和协议要求同名，必须以关系区分，
        # 避免把仍需保留的协议要求也排除掉。合成成员随所属类型一并移除。
        rules = json.loads(args.migration.read_text()).get(base.name, {})
        defaults = {src for kind, src, _ in old[1] if kind == "defaultImplementationOf"}
        retired = set()
        for graph in base.glob("*.symbols.json"):
            for symbol in json.loads(graph.read_text())["symbols"]:
                name = ".".join(symbol["pathComponents"])
                key = symbol["identifier"]["precise"]
                # 仅对审核过的可写计算属性转存储属性进行比较。只移除旧图明确的
                # 同步 get/set 后缀，若新属性丢失 setter 或改变类型仍会报告差异。
                if name in rules.get("storedProperties", []):
                    parts = old[0][key]["declarationFragments"]
                    if [part["spelling"] for part in parts[-5:]] == [" { ", "get", " ", "set", " }"]:
                        del parts[-5:]
                if name in rules.get("removed", []) or (
                    key in defaults and name in rules.get("removedDefaults", [])
                ):
                    retired.add(key)
        retired.update(key for key in old[0] if key.partition("::SYNTHESIZED::")[2] in retired)
        if retired.intersection(new[0]):
            raise SystemExit(f"{base.name} 仍包含已退役的公开声明")
        old = ({k: v for k, v in old[0].items() if k not in retired},
               {edge for edge in old[1] if edge[1] not in retired})
    errors = sorted(changes(old, new))
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"PASS API {base.name}: {len(old[0])} -> {len(new[0])}")
