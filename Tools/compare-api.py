#!/usr/bin/env python3
"""检查公开符号及跨模块扩展。允许增量 API，禁止静默移除、改变签名或收紧协议要求。"""
import json
from pathlib import Path
import sys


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
    base, candidate = map(Path, sys.argv[1:])
    old, new = load(base), load(candidate)
    errors = sorted(changes(old, new))
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"PASS API {base.name}: {len(old[0])} -> {len(new[0])}")
