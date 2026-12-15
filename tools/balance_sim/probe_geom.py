"""从 .3mf 的网格几何量出每个模型的尺寸（研究用）。

.3mf 的切片元数据是空的（slice_info.config 只有 205 字节壳），
所以层数/耗材只能从网格算：**变换后**的包围盒高度 / 层高 = 层数。

== 为什么必须应用 transform ==
item transform 常带缩放和旋转（三角洲：1.05 缩放 + 90° 旋转）。
不应用就会得到 90 度躺平的高度 = 宽度，层数全错。

== 3mf 的两层变换 ==
  ① component transform：`<component p:path="/3D/Objects/object_1.model" ... transform="..."/>`
     把子网格变到父对象空间
  ② build item transform：`<item objectid="2" transform="..."/>`
     把整组放到盘面上
  最终：p_盘面 = item_t * comp_t * p_顶点

用法：python -X utf8 tools/balance_sim/probe_geom.py

⚠ 输入 data/modles/*.3mf 是**本地参考资料**（.gitignore 忽略了 *.3mf），
  不随仓库分发；clone 后本脚本会没有输入可量。
"""
from __future__ import annotations

import glob
import math
import pathlib
import re
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]

LAYER_HEIGHT_RE = re.compile(r'"layer_height":\s*"([\d.]+)"')
FIRST_LAYER_RE = re.compile(r'"initial_layer_print_height":\s*"([\d.]+)"')
LICENSE_RE = re.compile(r'<metadata name="License">([^<]*)</metadata>')
TITLE_RE = re.compile(r'<metadata name="Title">([^<]*)</metadata>')
DESIGNER_RE = re.compile(r'<metadata name="Designer">([^<]*)</metadata>')


def parse_m(s: str) -> list[float]:
    v = [float(x) for x in s.split()]
    if len(v) != 12:
        raise ValueError(f"transform 不是 12 个数: {s!r}")
    return v


def mat_mul(a: list[float], b: list[float]) -> list[float]:
    """4x3 仿射矩阵相乘（第 4 列隐含 0,0,0,1）。a*b 表示先 b 后 a。"""
    r = [0.0] * 12
    for i in range(3):
        for j in range(3):
            r[i * 3 + j] = (a[i * 3 + 0] * b[0 * 3 + j]
                            + a[i * 3 + 1] * b[1 * 3 + j]
                            + a[i * 3 + 2] * b[2 * 3 + j])
        r[i * 3 + 3] = 0.0  # placeholder，下面填平移
    # 平移分量：a 的平移 + a 的旋转部分 * b 的平移
    for i in range(3):
        r[9 + i] = (a[9 + i]
                    + a[i * 3 + 0] * b[9 + 0]
                    + a[i * 3 + 1] * b[9 + 1]
                    + a[i * 3 + 2] * b[9 + 2])
    return r


def xform(m: list[float], p: tuple[float, float, float]) -> tuple[float, float, float]:
    x, y, z = p
    return (
        m[0] * x + m[1] * y + m[2] * z + m[9],
        m[3] * x + m[4] * y + m[5] * z + m[10],
        m[6] * x + m[7] * y + m[8] * z + m[11],
    )


def probe(path: pathlib.Path, lines: list[str]) -> None:
    z = zipfile.ZipFile(path)
    names = z.namelist()
    lines.append(f"\n=== {path.name}")

    dm = z.read("3D/3dmodel.model").decode("utf-8", errors="ignore")
    ps = z.read("Metadata/project_settings.config").decode("utf-8", errors="ignore")
    m = LAYER_HEIGHT_RE.search(ps)
    lh = float(m.group(1)) if m else None
    lic = LICENSE_RE.search(dm)
    tit = TITLE_RE.search(dm)
    des = DESIGNER_RE.search(dm)
    lines.append(f"  Title={tit.group(1) if tit else '?'}  License={lic.group(1) if lic else '?'}"
                 f"  Designer={des.group(1) if des else '?'}")

    # ① object -> component 列表（每个 component 有自己的 transform + 网格路径）
    # 用块解析，避免正则跨块
    resources = re.search(r'<resources>(.*?)</resources>', dm, re.S)
    obj_comp: dict[str, list[tuple[str, list[float]]]] = {}
    if resources:
        for om in re.finditer(r'<object\s+id="(\d+)"[^>]*>(.*?)</object>', resources.group(1), re.S):
            oid, inner = om.group(1), om.group(2)
            comps = []
            for cm in re.finditer(r'<component\s+[^>]*p:path="([^"]+)"[^>]*transform="([^"]+)"', inner):
                comps.append((cm.group(1).lstrip("/"), parse_m(cm.group(2))))
            obj_comp[oid] = comps

    # ② build items：先抓整个 <item .../>，再分别抽属性（属性顺序不定：
    #    `<item objectid="2" p:UUID="..." transform="..." printable="1"/>`）
    items = []
    build = re.search(r'<build[^>]*>(.*?)</build>', dm, re.S)
    if build:
        for itm in re.finditer(r'<item\b[^>]*>', build.group(1)):
            tag = itm.group(0)
            oid_m = re.search(r'objectid="(\d+)"', tag)
            tr_m = re.search(r'transform="([^"]+)"', tag)
            if oid_m and tr_m:
                items.append((oid_m.group(1), parse_m(tr_m.group(1))))

    all_min = [1e30, 1e30, 1e30]
    all_max = [-1e30, -1e30, -1e30]
    nverts = 0
    for oid, item_t in items:
        comps = obj_comp.get(oid, [])
        for mp, comp_t in comps:
            full_t = mat_mul(item_t, comp_t)  # 先 comp，再 item
            if mp not in names:
                # 也可能是 3D/Objects/ 下
                cand = [n for n in names if n.endswith(mp.split("/")[-1])]
                if not cand:
                    lines.append(f"  ⚠ 找不到网格 {mp}")
                    continue
                mp = cand[0]
            data = z.read(mp).decode("utf-8", errors="ignore")
            verts = re.findall(r'<vertex\s+x="([^"]+)"\s+y="([^"]+)"\s+z="([^"]+)"', data)
            if not verts:
                continue
            nverts += len(verts)
            for vx, vy, vz in verts:
                p = xform(full_t, (float(vx), float(vy), float(vz)))
                for i in range(3):
                    if p[i] < all_min[i]:
                        all_min[i] = p[i]
                    if p[i] > all_max[i]:
                        all_max[i] = p[i]

    if nverts == 0:
        lines.append("  (没有可用的顶点)")
        return

    size = [all_max[i] - all_min[i] for i in range(3)]
    lines.append(f"  顶点数={nverts}  变换后包围盒 mm: x={size[0]:.1f} y={size[1]:.1f} z={size[2]:.1f}")
    lines.append(f"  layer_height={lh}")
    if lh:
        lines.append(f"  层数 ≈ {math.ceil(size[2] / lh)}  (高度 {size[2]:.1f}mm / {lh}mm)")
    ph = re.search(r'"printable_height":\s*"(\d+)"', ps)
    if ph:
        lines.append(f"  打印机高度上限={ph.group(1)}mm")


def main() -> int:
    lines = ["# 从 .3mf 网格量尺寸（变换叠加）"]
    files = sorted(glob.glob(str(ROOT / "data" / "modles" / "**" / "*.3mf"), recursive=True))
    for f in files:
        try:
            probe(pathlib.Path(f), lines)
        except Exception as e:  # noqa: BLE001
            lines.append(f"\n=== {pathlib.Path(f).name}: 异常 {type(e).__name__}: {e}")
    out = ROOT / "_geom.txt"
    out.write_text("\n".join(lines), encoding="utf-8")
    print("wrote", out, len(files))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
