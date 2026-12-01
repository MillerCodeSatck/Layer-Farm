# 层积农场 · Layer Farm

> 3D 打印农场题材的养成 / 模拟经营游戏。由单人开发，AI 工具链辅助。
> 从一台二手入门机，到一片在深夜依然安静运转的机器田野。

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

---

## 这是什么

真实世界里，"3D 打印农场"已经是一个产业：把几十上百台打印机塞进一间屋子，接单、排产、通宵打印、早上收菜。行业里管启动打印叫**种菜**，收成品叫**收菜**，热门模型叫**经济作物**，打印失败叫**炒面**。

《层积农场》把这套语言直接做成游戏的养成语法——不是教你 3D 打印，而是让你体验"机器跑着就是在挣钱"。

## 核心循环

```
接单 → 排产 → 打印（2.5D 逐层演出 · 可加速但有风险）→ 收菜/后处理
     → 质检 → 交付 → 声誉与资金 → 买设备 / 装模组 / 点技能 → 回到接单
```

三条设计支柱：**收菜手感**、**中期取舍**、**生长感**。
一条铁律：**增长必须改变"玩的方式"，而不只是"玩的量"。**

## 当前状态

| 项 | 状态 |
|-|-|
| 设计文档 | ✅ GDD v3.0 |
| 仓库 | ✅ 已公开：https://github.com/MillerCodeSatck/Layer-Farm |
| 引擎工程 | ✅ Godot 4 工程骨架 |
| **原型 P1** | ✅ **2.5D 层积演出 + 三档速度 + 炒面失败（待实机手感验收）** |
| 平衡模拟 | ✅ 蒙特卡洛工具，过载档倍率已校准（2.2× → 7.5×） |
| 可发布构建 | ⏳ 无（需先实机验收） |

> **暂不进行商业发行。** 本项目以公开仓库形式开发，里程碑构建通过 GitHub Releases 分发。

## 文档

| 文档 | 内容 |
|-|-|
| [docs/GDD.md](docs/GDD.md) | **游戏设计文档（唯一基线）** |
| [docs/ROADMAP.md](docs/ROADMAP.md) | 里程碑与 backlog |
| [docs/STYLE_GUIDE.md](docs/STYLE_GUIDE.md) | 视觉 / 文案 / 代码风格、AI 资产审核清单 |
| [docs/AI_ASSET_LEDGER.md](docs/AI_ASSET_LEDGER.md) | AI 与第三方资产台账 |
| [CHANGELOG.md](CHANGELOG.md) | 版本变更记录 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 参与方式、反馈优先级、准入闸门 |
| [docs/archive/](docs/archive/) | 历史计划书（V1.0 立项稿、V2.0 修订稿） |

## 路线图（概览）

| 阶段 | 时长 | 目标 |
|-|-|-|
| 原型 | 4—6 周 | 验证 2.5D 层积演出与"炒面"失败博弈 |
| 垂直切片 | 10—12 周 | 验证三条技能路径的取舍、后处理小游戏耐玩度 |
| EA Alpha | 4—5 个月 | 首个公开构建（GitHub Releases） |
| EA 迭代 | 4—6 个月 | 自动化深化、本地模型导入、平衡 |
| 1.0 | 2—3 月 | 完整结局 + 第二张地图 |

## 如何运行

需要 **Godot 4.4+**（GDScript，无需 .NET 版）。

```bash
git clone https://github.com/MillerCodeSatck/Layer-Farm.git
cd Layer-Farm
godot --path .        # 运行原型 P1：2.5D 层积打印演示
```

操作：`1` 标准 / `2` 过载 / `3` 静默 / `R` 重打 / `Esc` 退出。

### 没装 Godot？

两个纯 Python 工具可在无引擎环境下验证核心假设：

```bash
# 1) 视觉：复刻演出构图，输出 PNG（验证"从底板长出来"是否成立）
python tools/preview/render_stack_preview.py --out preview_stack.png

# 2) 数值：蒙特卡洛比较三档速度的期望产出（验证过载档是否是有张力的赌注）
python tools/balance_sim/p1_tier_sim.py --runs 20000
```

![prototype P1 preview](preview_stack.png)

> 上图为预览渲染器输出：左上 18%、右上 100%、左下过载档 62%、右下炒面失败。

## 参与与反馈

- 发现崩溃或逻辑错误 → 使用 `bug` 模板提 Issue
- 觉得某个阶段节奏拖沓 / 重复 → 使用 `balance` 模板提 Issue（这是本项目最关心的反馈）
- 想法与建议 → `feature` 模板或 Discussions

外部代码贡献目前**待启用**（见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 GDD §11.4）。反馈优先级与准入闸门也写在那里。

## 许可证

本项目以 **GNU General Public License v3.0 or later** 发布，详见 [LICENSE](LICENSE)。

- 你可以自由使用、修改、分发本项目的代码与数据；
- 分发衍生作品时必须同样以 GPL-3.0 开源，并提供对应源码；
- 第三方素材（字体、音效等）遵循各自许可证，记录在 [docs/AI_ASSET_LEDGER.md](docs/AI_ASSET_LEDGER.md)。

引擎为 [Godot Engine](https://godotengine.org/)（MIT 许可）。
