# 参与 Layer Farm

感谢你愿意看看这个项目。本仓库由**单人开发 + AI 工具链**推进，所以下面的规则不是官僚流程，而是为了让一个人的时间花在最有价值的地方。

---

## 1. 最有价值的反馈

按价值从高到低：

1. **中期重复感** —— 你第 10—30 天在做什么重复的事？这是本作最大的设计风险（见 [GDD §10](docs/GDD.md#10-风险登记表) 风险 3）。请用 `balance` 模板提 Issue。
2. **"收菜"手感** —— 看机器打印、收成品、拆支撑的过程爽不爽。
3. **崩溃与存档问题** —— 用 `bug` 模板。
4. 新想法 —— 用 `feature` 模板。请先描述**问题**，再提方案。

> Issue 不等于承诺。所有采纳项先进入 [ROADMAP](docs/ROADMAP.md) 的 backlog，再按准入闸门评估。

## 2. 准入闸门（重要）

任何新系统的唯一准入问题：

> **它是否改变玩家在第 10—30 天做出的决策？**

- 是 → 有可能进当前版本
- 否（只是内容量 / 表现 / 便利性） → 进 backlog，不会进当前版本

这条规则来自 GDD §8.2，用来对抗单人项目最大的风险：范围蔓延。

## 3. 代码贡献

**当前状态：待启用。** 在项目进入垂直切片之前，我不太可能合并外部代码 PR——API 与数据结构仍在每天变化，合并成本高于收益。

若将来开放：

1. 先开 Issue 对齐范围，再动手。
2. 遵守 [docs/STYLE_GUIDE.md](docs/STYLE_GUIDE.md)：GDScript、Tab 缩进、类型标注、SPDX 头、数值不硬编码。
3. 提交信息用 Conventional Commits（`feat:` `fix:` `data:` `balance:` `docs:` `art:` `chore:` `test:`）。
4. 代码必须通过 CI。
5. **许可**：提交即表示你同意以 **GPL-3.0-or-later** 授权你的贡献。

## 4. 素材贡献

- 不接受来源不明的素材。AI 生成物必须在 [AI_ASSET_LEDGER](docs/AI_ASSET_LEDGER.md) 登记工具与日期。
- 许可证必须与 GPL-3.0 兼容（允许：CC0、CC BY、CC BY-SA、OFL、MIT；**不接受** CC BY-NC 或"仅个人使用"）。
- 不得包含真实品牌商标、真实打印机外观复制、真实设计师姓名影射（见 GDD §11.1）。

## 5. 本地开发

```bash
git clone https://github.com/MillerCodeSatck/Layer-Farm.git
cd Layer-Farm
# 需要 Godot 4（GDScript 为主）
godot --path .
```

Godot 工程尚未落地，当前仓库只有文档与配置。

## 6. 沟通

- Issue：具体问题
- Discussions：长线讨论、devlog
- 请保持技术讨论的克制与具体：说清楚"你做了什么、看到什么、期望什么"。

## 7. 原型 P1 怎么跑

需要 **Godot 4.4+**（GDScript，无需 .NET 版；实机验证使用 4.7.2）。

```bash
git clone https://github.com/MillerCodeSatck/Layer-Farm.git
cd Layer-Farm
godot --path .            # 直接运行 P1 演示
```

操作：`1` 标准 / `2` 过载 / `3` 静默 / `R` 重打 / `Esc` 退出。

### 测试

单元测试**不依赖任何第三方 addon**（有意不用 GUT，保证 clone 即可跑）：

```bash
godot --headless --path . -s tests/run_tests.gd
```

退出码 `0` = 通过。新增逻辑请同步在 `tests/run_tests.gd` 里加断言。

### 无引擎验证

```bash
# 视觉：复刻演出构图，输出 PNG
python tools/preview/render_stack_preview.py --out preview_stack.png

# 数值：GDD §10.1 判据（过载/标准期望产出比须落在 1.08—1.20）
python tools/balance_sim/p1_tier_sim.py --runs 20000 --spl 60 --fail-rate 0.06
python tools/balance_sim/solve_overdrive.py --base-fail 0.06   # 反解合适倍率
```

> `tools/preview` 与 `src/ui/layer_stack_view.gd` 必须保持同构：改一个就要改另一个，
> 否则预览会骗人（P1 期间已因曲线不一致返工过一次）。

---

**许可**：本项目以 [GPL-3.0-or-later](LICENSE) 发布。
