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

### Changed
- 历史计划书 `README1.md`、`README2.md` 归档至 `docs/archive/`，内容保持原样。
- 仓库公开地址写入 README、GDD §9.2、ROADMAP；Issue 模板中的 Discussions 链接改为真实地址。

### Notes
- 暂不进行商业发行；里程碑构建通过 GitHub Releases 分发。
- 尚无 Godot 工程，暂无可用构建。
- 仓库已公开：https://github.com/MillerCodeSatck/Layer-Farm

## [0.0.0] - 2026-11

- 仓库建立，仅含文档。
