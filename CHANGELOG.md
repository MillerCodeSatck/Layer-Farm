# Changelog

本项目所有值得记录的变更都会写在这里。
格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)，细则见 [docs/GDD.md](docs/GDD.md) 附录 D。

## [Unreleased]

### UI 改为 4 列产线面板（2026-12）

**问题**：P6 之后玩家能买机器，但界面只在末尾写"产线 N 条"。
多买的机器在画面上不可见——你看不到它们在打什么、还剩多久。

**设计稿**（按用户给的版式）：

```
打印机1还剩 --h   打印机2还剩 --h   打印机3还剩 --h   打印机4还剩 --h
【订单类型】还需 --h 【订单类型】还需 --h 【订单类型】还需 --h 【订单类型】还需 --h
还剩耗材--卷   还有--￥
```

新增 `src/ui/line_panel.gd`，`p1_demo.gd` 只负责喂数据：
末购的列写"未购买"，保持列宽稳定，买机器时其他列不会左右跳。

**连带改动**：产线上限 2 → 4，与面板列数对齐。
面板列数多于上限的话会有两列永远空着，玩家读不出"还能买几台"。

**截图核对抓出两个 bug**：

1. **主产线从来没进 `_state.lines`。** `init_first_line()` 只在验收脚本里调过，
   `_ready()` 里漏了。结果第一版面板把打印机 1 也显示成"未购买"，
   4 列全空。
2. **后台产线只在主产线停摆时推进。** `_advance_extra_lines()` 写在
   `_job == null` 分支里，等于"主产线一开工，后台机器就冻住"。
   截图表现为打印机 2/3/4 全部停在 3.0h 不动。
   单元测试当时全绿——它们直接推任务，不经过 `_process`。

为此新增 `--verify-lines-run`：跑真实主循环 240 帧，比较首末剩余时间。
**已做变异验证**：删掉 `_process` 里的那行调用，打印机 2/3/4 立刻报【冻结】、验收失败。

**顺带清理**：状态栏不再重复面板已有的订单名与倒计时
（同一局两处显示同一个数字，玩家会误以为有两个订单）。

测试 402 项。

### P6 商店与产能（2026-12）

**问题**：P5 让余额能涨，但一分钱都花不出去。

**改动**：新增 `shop_item.gd` / `shop.gd` / `production_line.gd`，
三件商品（机器 ¥900 / 硬化喷嘴 ¥420 / 耗材 ¥120）。

**验收中抓到两个 bug**：

1. 硬化喷嘴曾遍历**所有**产线，等于"给一台机换喷嘴 = 全农场变强"，
   多买机器的意义被抹平。改为只作用于第一条产线。
2. 耗材只扣数、**不阻止开工**——料耗到 0 也照常打，
   补料那 ¥120 等于白设计。新增 `Shop.can_start_job()`，
   主产线与后台产线都受约束，买料后自动复工。

**实测对比**（`--verify-line-vs-none`，20 游戏小时）：

```
不买    1 条线  6 单  净赚 967 元      48.4 元/游戏小时
买机    2 条线 11 单  净赚 422 元     111.1 元/游戏小时（未扣机器钱）
每小时多赚 62.7 元 -> 回收 900 元需 14.3 游戏小时（≈24 分钟现实时间）
```

测试 375 项。

### GDD V3.1 —— 与实现对齐（2026-12）

本轮**不改任何玩法数值**，只把已实现的事实写回文档。

### Added
- GDD §10.2「订单结算实测」：九宫格矩阵、结算规则、超时压到 35% 的推导、三种时间量的区分。
- GDD §7.3「测试策略」：解释为何不用 GUT，列出 7 条防回归断言及其防的具体 bug。
- GDD §12.5「验收参数」：9 个开发参数及每个存在的原因。
- GDD 附录 B.1：V3.0 → V3.1 逐章改动记录。
- `tools/docs_check/check_numbers.py`：校验 GDD 里 23 个玩法数字与源码一致。
- `tools/docs_check/check_structure.py`：校验表格列数、内部链接、转义残留、过时表述。
- CI 新增 `Check docs match code` 步骤——改了数值忘改文档会直接红灯。

### Changed
- GDD 版本 V3.0 → V3.1。
- §6.1 `orders` 字段表改为落地后版本：`deadline_h` 改 float、新增 `early_bonus_per_hour`、
  划掉 4 个未实现字段并注明原因。
- §4.1 新增四选一实测参数表。
- §7.1 补 `core/` 实际文件清单；§12.3 CI 描述从"手动触发 + GUT"改为实际双 job 配置。
- §10.1 判据表加「状态」列，区分已达成与未验证。
- §1.1 用三条体验问题对照当前进度，明确指出"下一步变成什么"尚未实现。
- 修正 §4.1 残留的"数值为初始假设"（数值已实测校准）。

### Added
- 项目仓库初始化，采用 GPL-3.0-or-later 许可。
- `docs/GDD.md`（V3.0 合并稿）：以 V2.0 单人+AI 方案为骨架，保留 V1.0 的市场与竞品判断；统一路线图口径；新增发行与社区策略、合规与本地化、仓库约定、数值验收判据。
- `docs/ROADMAP.md`：里程碑与 backlog。
- `docs/STYLE_GUIDE.md`：视觉、文案、代码风格与 AI 资产审核清单。
- `docs/AI_ASSET_LEDGER.md`：AI 与第三方资产台账模板。
- `.github/workflows/ci.yml`：gdlint + headless 导入 + GUT 单测（当前手动触发）。
- `.github/ISSUE_TEMPLATE/`：`bug` / `balance` / `feature` 三类模板。
- **原型 P1 工程骨架**：`project.godot`（Godot 4，GL Compatibility）、输入映射。
- **原型 P1 演出**：`src/ui/layer_stack_view.gd`（2.5D 逐层堆叠 + "炒面"失败演出）。
- **原型 P1 逻辑**：`src/core/print_job.gd`（逐层失败判定、可复现 RNG）、`src/core/print_speed_tier.gd`（三档速度）。
- **原型 P1 数据**：`data/prototype/{printer,model}_p1.tres`，字段口径对齐 GDD §6.1。
- **平衡工具**：`tools/balance_sim/p1_tier_sim.py`（蒙特卡洛档位对比）、`solve_overdrive.py`（参数反解）。
- **单测**：`tests/test_print_job.gd`（GUT）。

### Changed
- 历史计划书 `README1.md`、`README2.md` 归档至 `docs/archive/`，内容保持原样。
- 仓库公开地址写入 README、GDD §9.2、ROADMAP；Issue 模板中的 Discussions 链接改为真实地址。
- 新增 `CONTRIBUTING.md`。
- **过载档失败率倍率 2.2× → 7.5×**（GDD §4.1）：模拟证明 2.2× 时过载期望产出是标准档的 1.45—1.73 倍，属"无脑最优"。
- **原型打印时长 0.045 秒/层 → 60 秒/层**（整单 3 小时）：原参数使整单仅 8 秒，按小时定义的失败率完全失效。

### Fixed
- `PrintJob` 未注入 RNG 时拒绝推进，避免在不确定随机源下产生不可复现的平衡数据。

### Notes
- 暂不进行商业发行；里程碑构建通过 GitHub Releases 分发。
- 尚无 Godot 工程，暂无可用构建。
- 仓库已公开：https://github.com/MillerCodeSatck/Layer-Farm

## [0.0.0] - 2026-11

- 仓库建立，仅含文档。
