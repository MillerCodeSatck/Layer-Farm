"""GDD 结构校验：表格列数一致性、内部链接、转义残留、关键内容与过时表述。

用法（从仓库根目录）：
    python tools/docs_check/check_structure.py

SPDX-License-Identifier: GPL-3.0-or-later
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parents[2]
gdd_path = root / "docs" / "GDD.md"
text = gdd_path.read_text(encoding="utf-8")
lines = text.splitlines()
issues = []

# 1. 表格列数一致
in_code = False
i = 0
tables = 0
while i < len(lines):
    s = lines[i].strip()
    if s.startswith("```"):
        in_code = not in_code
        i += 1
        continue
    if not in_code and s.startswith("|") and i + 1 < len(lines) \
            and re.match(r"^\|[\s:|-]+\|$", lines[i + 1].strip()):
        cols = s.count("|") - 1
        tables += 1
        j = i + 2
        while j < len(lines) and lines[j].strip().startswith("|"):
            c = lines[j].strip().count("|") - 1
            if c != cols:
                issues.append(f"L{j+1}: 表格列数 {c} != 表头 {cols}")
            j += 1
        i = j
        continue
    i += 1
print(f"表格数: {tables}")

# 2. 相对链接有效
for m in re.finditer(r"\]\((?!https?:|mailto:)([^)#]+)(#[^)]*)?\)", text):
    target = m.group(1).strip()
    if target and not (gdd_path.parent / target).exists():
        issues.append(f"断链: {target}")

# 3. 转义残留
for pat in (r"\\\*", r"\\---"):
    for m in re.finditer(pat, text):
        issues.append(f"L{text[:m.start()].count(chr(10))+1}: 转义残留 {m.group(0)}")

# 4. 关键内容抽检
checks = {
    "版本 V3.1": "V3.1 · 与实现对齐",
    "四选一参数": "四选一实测参数",
    "订单九宫格": "九宫格实测",
    "超时 35%": "reward_base × 35%",
    "测试策略": "### 7.3 测试策略",
    "验收参数": "### 12.5 验收参数",
    "三条体验问题": "下一步让它变成什么",
    "B.1 记录": "### B.1 V3.0 → V3.1",
}
for k, v in checks.items():
    ok = v in text
    print(f"  {k}: {'OK' if ok else 'MISSING'}")
    if not ok:
        issues.append(f"缺少：{k}")

# 5. 不应残留的过时表述
stale = {
    "手动 `workflow_dispatch`（仓库尚无 Godot 工程）": "CI 早已自动触发",
    "数值为**初始假设**": "数值已实测校准，应写具体值",
}
for s, why in stale.items():
    if s in text:
        issues.append(f"过时表述 '{s}'：{why}")

print()
if issues:
    print(f"问题 {len(issues)} 条:")
    for x in issues:
        print("  -", x)
    sys.exit(1)
print("GDD 校验通过")
