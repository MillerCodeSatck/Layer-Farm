# Changelog

本项目所有值得记录的变更都会写在这里。
格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)，细则见 [docs/GDD.md](docs/GDD.md) 附录 D。

## [Unreleased]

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
