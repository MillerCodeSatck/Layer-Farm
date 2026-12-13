# SPDX-License-Identifier: GPL-3.0-or-later
"""校验 Markdown 内部链接（锚点）是否真的指向某个标题。

== 为什么需要这个 ==
文档里写了 `[G8](#g8--机型数值是全局单值)` 这种跨节引用。锚点写错时
**渲染出来是一个点不动的链接**，但不会有任何工具报错——GitHub 上看起来
和正常链接一模一样，只有点下去才发现跳到页首。

切片规划一次性新增了 10 个 `###` 小节和大量交叉引用，正是最容易写错的时候。

== 算法（与 GitHub 的 slug 规则一致）==
1. 去掉行首 `#`，转小写；
2. 去掉除「字母/数字/连字符/下划线/空格」之外的字符（**中文保留**，
   标点 `·` `——` `（` `）` `，` 等全部丢掉）；
3. 空格转 `-`；
4. 重名标题追加 `-1`、`-2`。

代码块内的 `#` 不算标题（本项目文档里 `#` 注释只出现在 ``` 围栏中）。

用法：python -X utf8 tools/docs_check/check_anchors.py
退出码 0 = 全部有效，1 = 有坏锚点。
"""

import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))

FILES = ["README.md", "CHANGELOG.md", "CONTRIBUTING.md",
         "docs/ROADMAP.md", "docs/GDD.md", "docs/STYLE_GUIDE.md"]

# 围栏代码块开头（``` 或 ~~~）
RE_FENCE = re.compile(r"^\s*(```|~~~)")
# ATX 标题
RE_HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
# 指向本文件的锚点：[文字](#anchor)
RE_LINK = re.compile(r"\[[^\]]*\]\(#([^)\s]+)\)")


def slug(text: str) -> str:
    """按 GitHub 的规则把标题文本转成锚点。"""
    s = text.strip().lower()
    # 只保留字母、数字、中文、空格、连字符、下划线
    s = re.sub(r"[^\w\s\u4e00-\u9fff-]", "", s, flags=re.UNICODE)
    # \w 在中文字符串里会保留中文，但也会保留下划线——GitHub 保留它
    return s.replace(" ", "-")


def collect_anchors(path: str) -> list:
    """返回该文件所有标题生成的锚点（含重名后缀）。"""
    anchors = []
    seen = {}
    in_fence = False
    with open(path, encoding="utf-8") as f:
        for line in f:
            if RE_FENCE.match(line):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            m = RE_HEADING.match(line)
            if not m:
                continue
            base = slug(m.group(2))
            if base in seen:
                seen[base] += 1
                anchors.append("%s-%d" % (base, seen[base]))
            else:
                seen[base] = 0
                anchors.append(base)
    return anchors


def collect_links(path: str) -> list:
    """返回 (行号, 锚点) 列表，跳过代码围栏内的内容。"""
    out = []
    in_fence = False
    with open(path, encoding="utf-8") as f:
        for i, line in enumerate(f, 1):
            if RE_FENCE.match(line):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            for anchor in RE_LINK.findall(line):
                out.append((i, anchor))
    return out


def main() -> int:
    bad = 0
    total = 0
    for rel in FILES:
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            continue
        anchors = set(collect_anchors(path))
        links = collect_links(path)
        total += len(links)
        for lineno, anchor in links:
            if anchor not in anchors:
                bad += 1
                print("[BAD ] %s:%d  #%s" % (rel, lineno, anchor))

    print("共检查 %d 个内部链接" % total)
    if bad:
        print("%d 个锚点指向不存在的标题" % bad)
        return 1
    print("全部锚点有效")
    return 0


if __name__ == "__main__":
    sys.exit(main())
