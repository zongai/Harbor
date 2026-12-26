#!/usr/bin/env python3
"""校验 project.pbxproj：每个 fileRef / group child 都有 PBXFileReference 或 PBXVariantGroup 定义。"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PBX = ROOT / "Harbor.xcodeproj" / "project.pbxproj"

# id 后可选 /* comment */，再 = {isa = PBXFileReference|PBXVariantGroup
DEF_RE = re.compile(
    r"(5C01[0-9A-Fa-f]+)\s*(?:/\*[^*]*\*/\s*)?= \{isa = (PBXFileReference|PBXVariantGroup)"
)


def main() -> int:
    text = PBX.read_text(encoding="utf-8")
    file_refs_used = set(re.findall(r"fileRef = (5C01[0-9A-Fa-f]+)", text))
    defined: set[str] = set()
    for m in DEF_RE.finditer(text):
        defined.add(m.group(1))

    children_ids: set[str] = set()
    for block in re.findall(r"children = \(([^)]+)\)", text):
        children_ids.update(re.findall(r"5C01[0-9A-Fa-f]+", block))

    missing_refs = sorted(file_refs_used - defined)
    missing_children = sorted(children_ids - defined)

    ok = True
    if missing_refs:
        ok = False
        print("ERROR: PBXBuildFile fileRef 缺少 PBXFileReference/PBXVariantGroup 定义:")
        for i in missing_refs:
            print(f"  {i}")
    if missing_children:
        ok = False
        print("ERROR: PBXGroup children 缺少定义:")
        for i in missing_children:
            print(f"  {i}")

    if ok:
        print(
            f"OK: fileRef={len(file_refs_used)} defined={len(defined)} "
            f"children={len(children_ids)}"
        )
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
