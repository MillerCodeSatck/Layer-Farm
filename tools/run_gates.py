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
    python -X utf8 tools/run_gates.py --audit      # 只做清单↔源码对账

== 为什么还要和源码对账 ==

清单是本文件手写的，分发在 `src/ui/p1_verify.gd` 的 `dispatch()` 里，两处
**没有编译期约束**。真实后果在实测里见过一次：给游戏传一个不存在的参数

    godot --headless --path . -- --verify-nonsense

游戏照常启动、**不退出、不报错**——它只是没匹配上任何分支，然后开始像
正常游戏一样跑。于是：

  · 参数拼错一个字（`--verify-line-vs-non`）→ 卡到 120 秒超时才 FAIL，
    报出来的是"超时"，人往"门禁卡死了"方向查；
  · 新加门禁时清单写了、`dispatch` 漏写一行 → 同上，而且是**静默的**，
    它长得跟"门禁跑得慢"一模一样。

所以启动时先对账：清单里每个 `gate` 参数的参数名，必须在
`p1_verify.gd` 里真的有一个 `args.has("...")` 或 `begins_with("...=")`
接住它。对不上就直接退出码 2 并指出是哪一条。这比"跑到超时再猜"便宜得多，
也正是这个仓库一贯的做法：把静默失败变成响亮失败。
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

# "门禁痕迹"：用来在超时后区分"门禁卡住"和"参数压根没被接住"。
#
# 只看 `[tag]` 形状不够——正常启动也会打 `[save] 验收模式：跳过读档`、
# `[layout] viewport_rect=...`，那两个正是"游戏在正常跑"的证据，恰好是
# 我们要排除的情况。所以只认确定属于门禁的行：失败字样、逐项 ✓/✗、
# 以及各门禁自己打的结论词（通过 / OK / PASS）。
RE_GATE_TRACE = re.compile(
    RE_FAIL_LINE.pattern
    + r"|(✓)"
    + r"|(结论)"
    + r"|(\[OK)"          # 部分门禁的逐项前缀
    + r"|(\bPASS\b)"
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



# --- 清单 ↔ 源码对账 ---------------------------------------------------------
#
# 分发点在 `src/ui/p1_verify.gd` 的 `dispatch()`，两种写法：
#     if args.has("--verify-clock"):              # 无值参数
#     if a.begins_with("--verify-tier="):         # 带 =N 的参数
# 这里不是要"解析 GDScript"，只是把源码里所有被引号包起来的 `--verify-*` /
# `--print-*` 参数名抓出来当集合用。抓多了不要紧（比如注释里提到的名字也会
# 被抓到），抓少了才会误报——所以用宽松正则，宁可放过不可错杀。
VERIFY_SRC = os.path.join("src", "ui", "p1_verify.gd")

# 认定参数名的两种写法，都限定在字符串字面量里：
#     "args.has(\"--verify-clock\")"       → 无值参数
#     "\"--verify-tier=\""                → 带值参数（begins_with）
RE_ARG_LITERAL = re.compile(r'"(--[a-z0-9][a-z0-9-]*)(=?)"')

# ⚠ 必须只扫 `dispatch()` 的函数体，且剔掉注释行。
#
# 踩过：第一版扫整个文件，结果源码里 `"--verify-clock"` 出现 3 次，
# 头两次在文件开头的注释示例里。注释里写一句
#     # 旧的 --verify-foo 已删除
# 就会让对账认为 `--verify-foo` 还有人接——恰恰是最该报出来的情况。
RE_DISPATCH = re.compile(r"^func\s+dispatch\s*\(", re.M)


def _dispatch_body(src: str) -> str:
    """截出 `dispatch()` 的函数体。找不到返回空串（由调用方报错）。"""
    m = RE_DISPATCH.search(src)
    if not m:
        return ""
    rest = src[m.end():]
    # 下一个顶格 `func` 或文件结束就是边界。GDScript 缩进是 tab，
    # 顶格的 `func` 只可能是新的顶层函数。
    nxt = re.search(r"^func\s", rest, re.M)
    body = rest[: nxt.start()] if nxt else rest
    # 剔注释：`dispatch` 里不该有行尾注释藏参数名，但防一手。
    lines = [ln for ln in body.splitlines() if not ln.lstrip().startswith("#")]
    return "\n".join(lines)


def audit_cli_args() -> list:
    """返回对不上的 (门禁名, 参数) 列表。空列表 = 对账通过。"""
    path = os.path.join(ROOT, VERIFY_SRC)
    try:
        with open(path, encoding="utf-8") as f:
            src = f.read()
    except OSError as e:
        sys.stderr.write("读不到 %s：%s\n" % (VERIFY_SRC, e))
        return [("<源码不可读>", str(e))]

    body = _dispatch_body(src)
    if not body:
        return [("<找不到 dispatch()>", VERIFY_SRC)]

    # 源码里认领的参数名集合：无值形态与带值形态分别记。
    taken = set()
    taken_prefixed = set()
    for name, eq in RE_ARG_LITERAL.findall(body):
        if eq:
            taken_prefixed.add(name)      # begins_with("--xxx=")
        else:
            taken.add(name)               # args.has("--xxx")


    missing = []
    for gate_name, kind, args in GATES:
        if kind not in ("gate", "script"):
            continue
        for a in args:
            if not a.startswith("--"):
                continue
            # 清单里 `--verify-tier=2` 要被源码的 begins_with("--verify-tier=")
            # 接住；清单里 `--verify-clock` 要被 args.has("--verify-clock") 接住。
            if "=" in a:
                base = a.split("=", 1)[0]
                if base not in taken_prefixed and base not in taken:
                    missing.append((gate_name, a))
            else:
                if a not in taken and a not in taken_prefixed:
                    missing.append((gate_name, a))
    return missing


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
    ("docs-anchors",      "py",     ["tools/docs_check/check_anchors.py"]),
    ("balance-parity",    "gate",   ["--verify-balance-parity"]),
    ("printer-niche",     "py",     ["tools/balance_sim/printer_niche_sim.py", "--verify"]),
    ("demand-matrix",     "py",     ["tools/balance_sim/demand_matrix_sim.py", "--verify"]),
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
    # S4 灰盒 spike（第 2 轮：同色成组拆除 + 误击报废）—— 第 1 轮因「1 块 1 击」
    # 在难度 4/5 超时/超击被故意摘掉，第 2 轮改交互模型后 bench 通过、接回。
    # 判据：GDD §10.1 耗时 3—8 秒 + ROADMAP spike 指标 ≤5 击。
    ("postproc-bench",    "gate",   ["--verify-postproc-bench"]),
    # S4 待后处理态（ROADMAP S4 第二条新门禁）：`SAVE_VERSION` 1→2 的语义变化
    # 靠它钉住——`postproc_pending` 存进去再读回来仍为 true，且 is_idle() 为 false。
    ("postproc-state",    "gate",   ["--verify-postproc-state"]),
    # S4 主流程接入：打完 → 待后处理（不结算）→ 玩家拆完 → 才结算。
    # `postproc-state` 钉存档语义；这条钉**接线**（`_process` 的 finished 分支
    # 真的走 `_begin_postproc()` 而不是直接结算）。
    ("postproc-flow",     "gate",   ["--verify-postproc-flow"]),
    # S2 改造模组：枚举所有组合，断言**存在**协同对（收益 > 两者单装之和）
    # 与冲突对（收益 < 任一单装）——GDD §5.1 的设计意图，没有就成了纯数值升级。
    ("mod-synergy",       "gate",   ["--verify-mod-synergy"]),
    # S3 技能树：在 S1 × S5 × S2 的收益矩阵上，三条路径的最优策略 argmax
    # 必须互不相同（否则某条路径只是数值更强，切片的核心假设失效）。
    ("skill-paths",       "py",     ["tools/balance_sim/skill_paths_sim.py", "--verify"]),
    # S6 UI 改动：旧 ModBox/SkillBox 已删、商店/技能树独立浮窗可开且非模态、
    # 产线面板选中列高 5%~10%。
    ("ui-windows",        "gate",   ["--verify-ui-windows"]),
]


def run_one(godot: str, kind: str, args: list) -> tuple:
    """返回 (rc, out, timed_out)。`timed_out=True` 时 rc 固定为 -1。"""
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
        return p.returncode, out, False
    except subprocess.TimeoutExpired as e:
        # 超时的两种成因要分开报，否则诊断会把人带偏：
        #   (a) 参数根本没被 dispatch 接住 → 游戏一直跑，永远不退出
        #   (b) 门禁自己卡住了（await 等不到）→ 已经打了开头但没打结论
        # 区分办法：看这段输出里有没有**任何**门禁痕迹（结论行 / 逐项 ✓✗）。
        # 一点痕迹都没有，说明那条命令压根没进业务代码。
        raw = decode(e.stdout or b"") + decode(e.stderr or b"")
        if not RE_GATE_TRACE.search(raw):
            return -1, raw + "\n[run_gates] 超时（%ds）且**无任何门禁输出**：" \
                              "参数可能没被 dispatch 接住（见 --audit），而非门禁卡死" % TIMEOUT_S, True
        return -1, raw + "\n[run_gates] 超时（%ds），已终止" % TIMEOUT_S, True


def judge(rc: int, out: str) -> tuple:
    """返回 (是否通过, 原因)。原因只在 FAIL 时有意义。"""
    if rc != 0:
        return False, "退出码 %d" % rc
    for ln in out.splitlines():
        if RE_FAIL_LINE.search(ln):
            return False, "退出码 0 但汇总行报失败：%s" % ln.strip()
    return True, ""


# 门禁自己打的「通过」结论行。**只在超时兜底里用**，正常退出路径仍看退出码。
# 形状照抄各门禁真实打的字：
#   结论：通过 / 结论=OK / 结论 = OK / 全部通过
RE_PASS_LINE = re.compile(
    r"(结论\s*[=:：]\s*(通过|OK))"
    r"|(结论[=:：]?\s*通过)"
    r"|(全部通过)"
)


def judge_timeout(out: str) -> tuple:
    """超时**但门禁已经打出「通过」结论**时的兜底判定。返回 (是否通过, 原因)。

    == 为什么需要这条 ==

    `--verify-repair-no-filament` 等门禁是 `await` 协程：最后一行 `print(结论：通过)`
    紧跟着 `get_tree().quit(0)`。Godot 在 `--headless` 下偶发 quit 不生效
    （进程在跑完所有逻辑、打完结论行之后仍不退出）——

        2026-12-16 实测（同一份代码连跑两次）：
          第 1 次 25/25 通过，用时 102.9s
          第 2 次 24/25，repair-no-filament 120s 超时；
                 它的日志里**已经**有 `[repair] 结论：通过`，
                 且 `[repair] 恢复空窗…` 那一行的数字也正常。

    这类种卡死**不是门禁失败**：断言全跑完、结论行已打出。若按超时直接判红，
    全量门禁会随机 24/25，人会开始不信这张表——比误报更伤（见文件头「为什么判定
    不只是看退出码」那段）。

    == 为什么只认「结论行」而不是「有输出」 ==

    超时 + 有输出 是两件坏事的共同症状：
      (a) 门禁跑完但退不出（本条要放过）
      (b) 门禁写到一半卡死（**必须判红**）
    区分它们的只有一件事：**结论行有没有出现**。所以只认固定的结论字样；
    只要输出里还有任何失败字样（RE_FAIL_LINE），一律判红——先判红再判绿。
    """
    for ln in out.splitlines():
        if RE_FAIL_LINE.search(ln):
            return False, "超时且汇总行报失败：%s" % ln.strip()
    for ln in out.splitlines():
        if RE_PASS_LINE.search(ln):
            return True, ""
    return False, "超时且没有「通过」结论行（门禁可能卡在半路）"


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

    # 清单 ↔ 源码对账。默认每轮都做（20 项也才一次读文件），
    # 因为"漏跑一条门禁"恰恰是没人会主动去查的那种失败。
    missing = audit_cli_args()
    if missing:
        sys.stderr.write("\n门禁清单与 %s 对不上——下列参数没有任何分支接住：\n" % VERIFY_SRC)
        for gate_name, a in missing:
            sys.stderr.write("  · %-20s %s\n" % (gate_name, a))
        sys.stderr.write(
            "\n在 %s 的 dispatch() 里补上对应分支，或把该门禁从 run_gates.py 的 GATES 里删掉。\n"
            % VERIFY_SRC)
        return 2

    if "--audit" in argv:
        n = sum(1 for g in GATES if g[1] in ("gate", "script"))
        print("对账通过：%d 条门禁参数全部能在 %s 里找到分发分支。" % (n, VERIFY_SRC))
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
        rc, out, timed_out = run_one(godot, kind, args)
        if timed_out:
            # 超时但门禁已经打出「通过」结论 → 见 judge_timeout 的说明（Godot 偶发 quit 不生效）
            ok, why = judge_timeout(out)
            if ok:
                why = "超时但结论行已出（退出码 -1）"
        else:
            ok, why = judge(rc, out)
        dt = time.time() - t0
        line = "[%s] %-20s %6.1fs" % ("PASS" if ok else "FAIL", name, dt)
        if not ok:
            line += "  <- " + why
        elif timed_out:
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
