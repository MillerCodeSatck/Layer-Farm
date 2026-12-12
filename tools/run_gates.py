# SPDX-License-Identifier: GPL-3.0-or-later
"""跑全部验收门禁 + 单测 + 文档校验，输出一张表，失败时非零退出。

== 为什么需要这个脚本 ==

在这之前，17 条门禁要人工一条条敲。后果不是"麻烦"，是**没人跑全**：
改一次 `_process` 只跑三条相关的，剩下十四条靠"应该没影响吧"。

G6 要把 1358 行验收代码搬出 `p1_demo.gd`，那是一次性改动 17 条门禁的
所在位置。没有"一条命令跑全部并给非零退出码"的东西，搬家时漏跑三条
不会有任何东西报错——搬完了也看不出来。

== 为什么判定不只是看退出码 ==

体检发现 4 条门禁算出了结论、却用无参 `quit()`（= 退出码 0）退出：

    --verify-shop-runtime      没额外产线 -> 打印 FAIL -> 退 0
    --verify-settle-ttl        结算文字没消失 -> 打印 FAIL -> 退 0
    --verify-debug-restart     断言不成立 -> 打印 FAIL -> 退 0
    --verify-balance-parity    JSON 非法 -> 直接 quit()，连计数都没加

只看退出码的话，这四条**永远绿**。所以这里做双重判定：非零退出码
或输出里出现失败字样，都算 FAIL。后者是兜底——真正的修复在那 4 个函数里
（已改），这里留着是因为将来还会有人写出同样形状的代码，而
"兜住"比"又漏一个"便宜。

== 用法 ==

    python -X utf8 tools/run_gates.py              # 跑全部
    python -X utf8 tools/run_gates.py save clock   # 只跑名字含这些词的
    python -X utf8 tools/run_gates.py --list       # 只列清单
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Godot 可执行文件：环境变量优先，其次试几个常见位置。
GODOT_CANDIDATES = [
    os.environ.get("GODOT", ""),
    r"D:\godot\Godot_v4.7.2-stable_win64.exe",
    r"D:\Godot\Godot_v4.7.2-stable_win64.exe",
    r"C:\Program Files\Godot\Godot_v4.7.2-stable_win64.exe",
    "godot",
]

# 单条门禁的超时（秒）。有 `await` 的门禁挂了会卡死整轮，
# 120 秒足够跑完最慢的 --verify-lines-run（240 帧 ≈ 4 秒）。
TIMEOUT_S = 120

# 失败字样：只在**汇总行**上匹配，不看全文。
#
# 为什么不全文匹配：「失败」是个常用词，它大量出现在**门禁名**里——
#   [OK  ] 基础失败率 0.06        （check_numbers）
#   [OK  ] 换喷嘴倍率 0.70
# 全文匹配会让 docs-numbers 这种全绿的门禁判 FAIL。误报一次，人就
# 开始不信这张表了，比漏报更伤。
#
# 各门禁的结论一律打印在固定形状的汇总行上，只认它们：
#   结论：通过 / 结论=OK / 结论 = OK / 结论=FAIL / 全部通过 / 全部 XX
RE_FAIL_LINE = re.compile(
    r"(结论\s*[=:：]\s*(FAIL|失败))"
    r"|(结论[=:：]?\s*失败)"
    r"|(全部\s*\d+\s*项.*不一致)"     # check_numbers 的失败汇总
    r"|(✗)"                          # 逐项打叉，必然是断言没成立
    r"|(【冻结】)"
    r"|(失败明细)"
)


def decode(b: bytes) -> str:
    """Godot 的 stdout 是 UTF-8，但 Windows 上管道会按码页转一道。

    实测（`--headless` + 重定向）：字节流本身是 UTF-8，直接解就行。
    先试严格 UTF-8，失败再退 GBK（控制台直接跑的情况），
    最后兜底 replace——乱码一行也比整个汇总脚本崩掉好。
    """
    if not b:
        return ""
    for enc in ("utf-8", "gbk"):
        try:
            return b.decode(enc)
        except UnicodeDecodeError:
            continue
    return b.decode("utf-8", "replace")


def find_godot() -> str:
    for c in GODOT_CANDIDATES:
        if not c:
            continue
        # 含路径分隔符（或 Windows 的 .exe）就按路径用 isfile 校验；
        # 否则当作命令名交给 PATH 找。两边都对：
        #   Linux 上 GODOT=/home/runner/godot/Godot_v4.7.2-stable_linux.x86_64
        #   Windows 上 GODOT=D:\godot\Godot_v4.7.2-stable_win64.exe
        if os.path.sep in c or c.endswith(".exe"):
            if os.path.isfile(c):
                return c
            continue
        found = shutil.which(c)
        if found:
            return found
    # 提示要按平台分开：写死 `set GODOT=...` 在 Linux 上是一条错命令，
    # 而这里正是"找不到东西"的场合——再给一条不能用的命令最糟。
    if os.name == "nt":
        hint = "  set GODOT=D:\\godot\\Godot_v4.7.2-stable_win64.exe"
    else:
        hint = "  export GODOT=/path/to/Godot_v4.7.2-stable_linux.x86_64"
    sys.stderr.write("找不到 Godot。请设置环境变量 GODOT 指向可执行文件，例如：\n%s\n" % hint)
    sys.exit(2)



# --- 清单 -------------------------------------------------------------------
# (名字, 类型, 参数)
#   类型 "gate"   -> godot --headless --path . -- <args>
#   类型 "script" -> godot --headless --path . -s <args>
#   类型 "py"     -> python -X utf8 <args>
#
# 名字就是给人看的短标识，用来在命令行里筛选。
GATES = [
    ("unit",              "script", ["tests/run_tests.gd"]),
    ("docs-numbers",      "py",     ["tools/docs_check/check_numbers.py"]),
    ("docs-structure",    "py",     ["tools/docs_check/check_structure.py"]),
    ("balance-parity",    "gate",   ["--verify-balance-parity"]),
    ("save-roundtrip",    "gate",   ["--verify-save-roundtrip"]),
    ("filament-e2e",      "gate",   ["--verify-filament-e2e"]),
    ("repair-no-filament", "gate",  ["--verify-repair-no-filament"]),
    ("clock",             "gate",   ["--verify-clock"]),
    ("shop",              "gate",   ["--verify-shop"]),
    ("shop-runtime",      "gate",   ["--verify-shop-runtime"]),
    ("line-vs-none",      "gate",   ["--verify-line-vs-none"]),
    ("lines-run",         "gate",   ["--verify-lines-run"]),
    ("nozzle-isolation",  "gate",   ["--verify-nozzle-isolation"]),
    ("tier",              "gate",   ["--verify-tier=2"]),
    ("select",            "gate",   ["--verify-select=2"]),
    ("settle-ttl",        "gate",   ["--verify-settle-ttl"]),
    ("debug-restart",     "gate",   ["--verify-debug-restart"]),
    ("hud",               "gate",   ["--verify-hud"]),
    ("orders",            "gate",   ["--verify-orders"]),
    ("fail-rate",         "gate",   ["--print-fail-rate"]),
]


def run_one(godot: str, kind: str, args: list) -> tuple:
    if kind == "py":
        cmd = [sys.executable, "-X", "utf8"] + args
    elif kind == "script":
        cmd = [godot, "--headless", "--path", ROOT, "-s"] + args
    else:
        cmd = [godot, "--headless", "--path", ROOT, "--"] + args

    try:
        p = subprocess.run(cmd, cwd=ROOT, capture_output=True, timeout=TIMEOUT_S)
        # stdout / stderr 分开解再拼：Godot 混着往两个流写，
        # 合并成一条管道会出现"半行 A、半行 B"的交错。
        out = decode(p.stdout) + decode(p.stderr)
        return p.returncode, out
    except subprocess.TimeoutExpired as e:
        return -1, decode(e.stdout or b"") + "\n[run_gates] 超时（%ds），已终止" % TIMEOUT_S


def judge(rc: int, out: str) -> tuple:
    """返回 (是否通过, 原因)。原因只在 FAIL 时有意义。"""
    if rc != 0:
        return False, "退出码 %d" % rc
    for ln in out.splitlines():
        if RE_FAIL_LINE.search(ln):
            return False, "退出码 0 但汇总行报失败：%s" % ln.strip()
    return True, ""


def main(argv: list) -> int:
    # 自己的 stdout 也要锁成 UTF-8：Windows 上默认按 cp936 编码，
    # 打印中文门禁名会 UnicodeEncodeError 直接崩。
    # `python -X utf8` 能解决，但不能指望每个人都记得加。
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except (AttributeError, OSError):
        pass

    filters = [a for a in argv[1:] if not a.startswith("--")]
    if "--list" in argv:
        for name, kind, args in GATES:
            print("%-20s %-7s %s" % (name, kind, " ".join(args)))
        return 0

    selected = [g for g in GATES if not filters or any(f in g[0] for f in filters)]
    if not selected:
        sys.stderr.write("没有匹配 %s 的门禁\n" % filters)
        return 2

    godot = find_godot()
    print("Godot : %s" % godot)
    print("共 %d 项\n" % len(selected))

    results = []
    t_all = time.time()
    for name, kind, args in selected:
        t0 = time.time()
        rc, out = run_one(godot, kind, args)
        ok, why = judge(rc, out)
        dt = time.time() - t0
        line = "[%s] %-20s %6.1fs" % ("PASS" if ok else "FAIL", name, dt)
        if not ok:
            line += "  <- " + why
        print(line, flush=True)
        results.append((name, ok, why, out))

    total = time.time() - t_all
    failed = [r for r in results if not r[1]]
    print("\n" + "-" * 60)
    print("%d/%d 通过，用时 %.1fs" % (len(results) - len(failed), len(results), total))

    if failed:
        print("\n失败明细：")
        for name, _ok, why, out in failed:
            print("\n=== %s （%s）===" % (name, why))
            # 只打末尾 40 行：门禁输出是"逐项 ✓/✗"，结论在最后。
            # 全打会被 575 条单测日志冲满，反而看不到失败在哪。
            tail = [ln for ln in out.splitlines() if ln.strip()][-40:]
            for ln in tail:
                print("  " + ln)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
