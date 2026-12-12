# SPDX-License-Identifier: GPL-3.0-or-later
"""把 build/ 下的产物打成发布用的 zip，并校验压缩包结构完整。

== 为什么还要自己写这一层 ==

Windows 自带 `Compress-Archive`，但实测在这台机器上压 73 MB 的 Linux 可执行
文件会写出**截断的 zip**：文件头是合法的 `PK\\x03\\x04`，整个文件里却找不到
EOCD（`PK\\x05\\x06`），尾部是残数据。`Expand-Archive` 直接报「找不到中央
目录结尾记录」。

它不报错——退出码 0，文件也在（15 MB）。只有真去解压才发现。

标准库 `zipfile` 在本机同样不可用：这台机器的 python 是 MinGW/UCRT 构建
（3.14.8），`ZipFile.write()` 处理 109 MB 输入时**进程直接消失**——不抛异常、
不落输出、连 `finally` 都不执行。缩小到单条 `z.write()` 复现；不是内存问题
（同尺寸写入在小文件上正常）。所以这里不碰 `zipfile` 的写路径。

打包交给 `tar`（bsdtar 3.8.9，C 实现），Python 只做**读**的校验：扫尾部找
EOCD、断言它落在 ZIP 规范位置 `size-22`，再让 tar 回列出条目。读是安全的。

== 用法 ==

    python -X utf8 tools/pack_release.py            # 打 Windows + Linux
    python -X utf8 tools/pack_release.py windows    # 只打指定的平台
"""

from __future__ import annotations

import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIST = os.path.join(ROOT, "build", "dist")

# (平台标识, 源文件相对 build/ 的路径, zip 里的文件名)
TARGETS = [
    ("windows", os.path.join("windows", "LayerFarm.exe"), "LayerFarm.exe"),
    ("linux", os.path.join("linux", "LayerFarm.x86_64"), "LayerFarm.x86_64"),
]

EOCD = b"PK\x05\x06"
EOCD_MIN = 22          # 无注释时 EOCD 是 22 字节


def version() -> str:
    """从 project.godot 的 `config/version` 读版本号。

    ⚠ 不要把版本号再抄一份到本文件：export_presets.cfg 里的
    `application/file_version` 也是手写的，两者已经可能不一致。
    """
    with open(os.path.join(ROOT, "project.godot"), encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line.startswith("config/version="):
                return line.split("=", 1)[1].strip().strip('"')
    sys.stderr.write("project.godot 里找不到 config/version\n")
    return "0.0.0"


def check_zip(path: str, arcname: str) -> str:
    """返回空串表示结构完好，否则返回原因。只读，不解压全部内容。"""
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        head = f.read(4)
        if head[:2] != b"PK":
            return "不是 zip（头 4 字节 %r）" % head
        # EOCD 在最靠后的 64KB 内（zip 注释上限），从尾部反查。
        tail_len = min(size, 65536 + EOCD_MIN)
        f.seek(size - tail_len)
        tail = f.read(tail_len)

    idx = tail.rfind(EOCD)
    if idx < 0:
        return "找不到 EOCD（zip 被截断）"
    eocd_pos = size - tail_len + idx
    if eocd_pos != size - EOCD_MIN:
        return "EOCD 位置 %d 异常（应为 %d）" % (eocd_pos, size - EOCD_MIN)

    # tar 能列出条目 = 中央目录可正常解析。
    r = subprocess.run(["tar", "-t", "-f", path],
                       capture_output=True, text=True)
    names = r.stdout.split()
    if r.returncode != 0 or arcname not in names:
        return "tar 无法解析（rc=%d, 条目=%r）" % (r.returncode, names)
    return ""


def pack(platform: str, src_rel: str, arcname: str, ver: str) -> bool:
    src = os.path.join(ROOT, "build", src_rel)
    if not os.path.isfile(src):
        sys.stderr.write("缺产物：build/%s（先跑导出）\n" % src_rel)
        return False

    os.makedirs(DIST, exist_ok=True)
    out = os.path.join(DIST, "LayerFarm-v%s-%s-x86_64.zip" % (ver, platform))
    if os.path.exists(out):
        os.remove(out)

    # `-a` 按扩展名选格式；cwd 设成产物目录，让 zip 里只有裸文件名，
    # 解压出来不会多套一层 build/windows/。
    r = subprocess.run(["tar", "-a", "-c", "-f", out, arcname],
                       cwd=os.path.dirname(src), capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write("FAIL  tar 打包失败：%s\n" % (r.stderr.strip() or r.returncode))
        return False

    name = os.path.basename(out)
    err = check_zip(out, arcname)
    if err:
        sys.stderr.write("FAIL  %s  %s\n" % (name, err))
        return False

    print("OK    %s  %.1f MB -> %.1f MB" % (
        name, os.path.getsize(src) / 1048576.0, os.path.getsize(out) / 1048576.0))
    return True


def main(argv: list) -> int:
    want = [a.lower() for a in argv[1:] if not a.startswith("-")]
    ver = version()
    ok = True
    for platform, src, arc in TARGETS:
        if want and platform not in want:
            continue
        ok = pack(platform, src, arc, ver) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
