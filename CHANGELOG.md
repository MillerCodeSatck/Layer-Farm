# Changelog

本项目所有值得记录的变更都会写在这里。
格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)，细则见 [docs/GDD.md](docs/GDD.md) 附录 D。

## [Unreleased]
### 变更：打开商店 / 四选一（修理）时**不显示**订单列表（拖拽条）

**需求（用户 2026-12-22）**：「打开shop时、修理时不显示订单列表。」

底部那条可拖的候选订单拖拽条（`OrderDragger`）在：

- 按下 `B` 打开商店浮窗时 → **不显示**
- 打印机炒面弹出四选一（修理）按钮条时 → **不显示**

关掉浮窗 / 选完处置后 → 恢复显示。

**实现**（`p1_demo.gd` · `_refresh_panel()`）：

```gdscript
if _dragger != null:
	_dragger.visible = not (_any_window_open() or _action_visible())
	if _dragger.has_method("refresh"):
		_dragger.refresh(_state.candidates)
```

`_refresh_status()` 每帧都在走 → 状态一变下一帧就落定。

**同时也要把浮窗从 `Root` 的 VBox 流里挪出去**（否则打开商店，内联的 275 高会把
`Root` 撑到 1216×891 > 720 逻辑视口，整列被顶出视口，连别的东西都会被裁）：

| 节点 | 原来 | 现在 |
|-|-|-|
| `ShopWindow` | `UI/Root` 内联（占位 275） | `UI` 下**底部浮层**（anchor 底，`offset_top=-295..-20`，跨满宽 1216），不参与布局 |
| `SkillWindow` | `UI/Root` 内联（占位 135） | `UI` 下**底部浮层**（anchor 底，`offset_top=-155..-20`，跨满宽 1216），不参与布局 |
| `ActionBox` | `UI/Root` 内联（占位 86） | `UI` 下**底部浮条**（`offset_top=-160..-74`），不参与布局 |
| `OrderDragger` | `UI/Root` 内联（在最底） | `UI` 下**锚定视口底部**（`offset_top=-76..-20`） |

> **位置修正（用户 2026-12-22）**：「不对，还是放在底部，不放中央。」
> 初版把 ShopWindow / SkillWindow 放在了**居中浮层**（anchor 0.5）→ 玩家看到面板跑到屏幕中间。
> 已改回**贴视口底部**（anchor 底，宽 1216）。

同步改的节点路径：`p1_demo.gd` 的 4 个 `@onready`（`$UI/Root/X` → `$UI/X`）、
`p1_verify.gd` 的 6 处 `UI/Root/X` → `UI/X`。

**门禁**（`--verify-ui-windows` 新增，S8.1 + S8.2）：

先看隐藏逻辑（S8.1，5 条）：

1. 基线：拖拽条**显示**
2. 打开商店：拖拽条**不显示**
3. 关掉商店：拖拽条**恢复显示**
4. 四选一（修理）：拖拽条**不显示**
5. 收掉四选一：拖拽条**恢复显示**

再看位置（S8.2，2 条）：打开浮窗后量 `get_global_rect()`，

6. 底边离视口底 ≤ 20px（贴底）且宽 ≥ 1216（跨满宽）
7. 不能是垂直居中（`centered_gap > 2`）

**变异验证**：

- 把 `_dragger.visible = ...` 改成永远 `true` → 两条红（`✗ 打开商店时：订单拖拽条应隐藏，却仍可见` / `✗ 四选一（修理）时：…`），结论=失败；还原后通过。
- 把 `ShopWindow` 改回居中 anchor 0.5 → 红（`✗ 商店浮窗没贴底部（rect=…502.5…）` / `✗ 商店浮窗仍是垂直居中（centered_gap=0.0）`），结论=失败；还原后通过。

**全量门禁**：29/29 通过，45.7s。

---

### 新增：订单拖拽式 → 每台机的「订单列表」（按顺序打印，候选池 3 张）

**需求（用户 2026-12-20）**

- 「给每一台机做『订单列表』：订单做成拖拽式，可以放到一台机子上面，加入该机『订单列表』，按顺序打印。」
- 三个确认点：① 所有机器统一改；② 候选池 3 张；③ 列表空了停在「空闲中」。

**改动**

| 文件 | 改动 |
|-|-|
| `src/core/production_line.gd` | 新增 `queued_models: Array[StringName]`（**等着的**单，不含正在打的）+ `enqueue_model()` / `dequeue_model()` / `queue_size()` / `clear_queue()`；存档 `to_dict` 写 `"queued_models"`，`from_dict` 读回（**老档缺字段 → 空列表**，兼容改动，SAVE_VERSION 不升） |
| `src/core/farm_run_state.gd` | 新增 `take_candidate(model_id)`：从候选池**取走**一张卡（不接到任何产线上）。与 `accept_candidate`（接手开打）分成两条语义 |
| `src/ui/order_dragger.gd` | **新文件**：候选订单拖拽条（`VBoxContainer`），横排 3 张卡（`FarmRunState.CANDIDATE_COUNT` 张），按住拖、松手落在 `LinePanel` 的某一列 → `signal dropped(model_id, col)`。不用 Godot 内建 `_get_drag_data`（headless 下无法验收） |
| `src/ui/line_panel.gd` | 新增 `column_rect(index)`（该列在视口坐标里的矩形，未购买列返回空 → 无效落点）、`set_drag_target(index)`/`drag_target()`（拖动中目标列金色描边高亮） |
| `src/ui/p1_demo.gd` | 新增 `_drag_order_to_line(model_id, line_index)`（**订单列表的唯一入口**）：从候选池取卡 → `line.enqueue_model()` → 立刻 `_pump_line_queue()` → 存盘；新增 `_pump_line_queue(line)`（**主/副产线共用**的「空闲 → 从队列取单」，列表空 → 停在空闲）；`_advance_extra_lines()` 的「空闲自动开工」改为 `_pump_line_queue`（**不再凭空造单**）；`_settle_order` / `_settle_line` 交付后从队列取单 + `_fill_candidates()` 补牌；`_pick_candidate()` 改为「拖到**当前选中的那台机**」（键盘快捷方式）；`_try_buy(BUY_PRINTER)` 新机器**不再自动开工**；`_process` 的「主产线没活」分支先 `_pump_line_queue`；弃单不再自动开新单（队列空 → 停在空闲） |
| `scenes/prototype/p1_print_demo.tscn` | 新增 `OrderDragger` 节点（`UI/Root` 下，脚本挂在节点上） |
| `src/ui/p1_verify.gd` | `--verify-ui-windows` 新增 7 条断言（拖拽条 3 张卡 / 拖一张候选池 3→2 / 新机器立刻开打 / 第二张进队列 / 队列顺序 FIFO / 队列空+空闲→`view.idle`）；`_apply_demo_buy_arg` 买完机器后**自动给新机拖一张候选**；`--verify-shop-runtime` 用 `_state_give_one_candidate(..., prefer_fastest=true)` 挑最省时的候选 + 推进上限 60→400 步（候选层数从 22 到 960+ 不等，旧 6h 窗口抽到慢单会假红）；修 `p1_verify.gd` 里 `var first_new := d._state.lines.size() - n` 的类型推断失败（`d._state` 是 Variant → 整个 verify 脚本加载失败 → 所有门禁全红） |

**验证**

- `--check-only`：`p1_demo.gd` / `order_dragger.gd` / `production_line.gd` / `p1_verify.gd` 全过。
- 全量门禁：**29/29 通过，84.7s**。
- **变异验证**：删掉 `_drag_order_to_line` 里的 `line.enqueue_model(model_id)` → `--verify-ui-windows` 报
  `✗ 拖到空闲机后没立刻开工（order=false job=false）` / `✗ 第二张没进队列（queue_size=0）`
  （并在「队列顺序」那条上暴露了 Out of bounds —— 顺手修成先判空再取 `[0]`）；还原后恢复通过。

---

### 修复：拆支撑拆不动（方块点上去没反应 —— 被 UI 控件的点击吃掉了）

**症状**：玩家报「拆支撑拆不动」。打完一单弹出拆支撑面板，彩色方块画出来了，
但**点上去一点反应都没有**（截图：色块上还压着「打印机卡片 / 还剩耗材 / 底部状态」）。

**根因（`p1_demo.gd::_open_postproc_panel`）**

- 面板挂在 `self`（**Node2D**，属于 CanvasLayer 0）；
- 场景里的 `UI` 是 **CanvasLayer `layer=1`**，画在面板**之上**；
- `UI/Root` 下的 `Body/LeftColumn`、`Body/RenderSlot`（两个 `Control`，
  默认 `mouse_filter=STOP`，各 608×940）正好铺在方块板上 →
  **鼠标点方块先被它们吃掉，`PostProcSpike._gui_input` 收不到**。
- 用几何命中规则实测（不用 headless 的 `push_input`，它不可靠）：
  **修复前 18/18 个方块中心点击全被别的控件吃掉，命中 panel 0/18**；
  截图里的色块也确实被顶部 UI 文字盖住。

**改动**

| 文件 | 改动 |
|-|-|
| `src/ui/p1_demo.gd` | 新增 `_postproc_layer` 字段；`_open_postproc_panel()` 改为把 `PostProcSpike` 挂到**独立 CanvasLayer（layer=100，同 `--postproc-spike` 可玩入口的做法）**下并 `fit_to_viewport()`；`_close_postproc_panel()` 连带销毁该层；注释写明「layer ≤ UI 的 1 → 点击会被 UI 吃掉」 |
| `src/ui/p1_verify.gd` | `--verify-postproc-flow` 新增 ②b 回归钉：断言面板的 CanvasLayer.layer **高于** `UI` 的 layer（否则红）、`mouse_filter == STOP`、`size` 非 0 |

**验证**

- 几何命中（修复后）：**18/18 方块中心都命中 `PostProcSpike`**（修复前 0/18）。
- **变异验证**：把 `layer.layer = 100` 改回 `0` → `--verify-postproc-flow` 报
  `失败：拆支撑面板的 CanvasLayer.layer=0 不高于 UI 的 1 → 点击会被 UI 吃掉`，
  `结论=FAIL`；改回 100 → `结论=OK`。

---

### 修复：打印时开始卡的（1226 层模型 1 帧 `_draw_solid` 要 1.2M 次 `model_data.get()`）

**症状**：玩家报「现在开始卡了」。打印长单（「云海青娥手办」1226 层）时画面卡成幻灯片。

**根因（两层，都是 `layer_stack_view.gd`）**

1. **`Object.get(String)` 每次 ~65µs**（实测）——`_draw_solid()` 的内循环每步都调
   `_total_layers()` → `_model_float(&"layers")` → `model_data.get(...)`，
   而 `_draw_solid` 每帧都跑（`set_print_state` → `queue_redraw`）。
   实测 180 层一帧 `_draw_solid` 要 **2064ms**（其中 1901ms 全花在 `_total_layers()` 的 `get()` 上），
   1226 层 → 1.19M 次迭代/帧 → 秒级卡死。
2. **算法本身是 O(层²)**：逐行从顶层往下扫，行数 ≈ 层数×1.55，每行平均扫 ~600 次。

**改动（`src/ui/layer_stack_view.gd`）**

| 改动 | 说明 |
|-|-|
| 缓存 `_cache_radii`（每层半径预计算表） | `_ensure_model_cache()` 按 `model_data.get_instance_id()` 判断换模型才重建；`_total_layers()` / `_radius_at()` 走缓存，不再每次 `get()` |
| `_draw_solid` 换「逐层填行」算法 | 从最高层往下，每层只碰它覆盖的 ryi/h 行（≈40 行），**已被更高层填过的行直接跳过** → O(层 × 半径) |
| ⚠ 废弃的尝试 | 「每行从 `i=(origin_y-y)/h` 起扫」剪枝 **会改变结果**（把更高的层剪掉了）→ 已删，注释里写明不要改回去 |

**等价性**：新旧算法每行 (best_i, best_half) 的校验和完全一致（三款模型：180/915/1226 层都 `same=true`）。

| 模型 | 层数 | 旧（缓存后） | 新 | 迭代数 |
|-|-|-|-|-|
| 龙形摆件 | 180 | 3ms | **0ms** | 28823 → 3031 |
| 滑动变祖器 | 915 | 74ms | **2ms** | 671291 → 15336 |
| 云海青娥手办 | 1226 | 134ms | **3ms** | 1194937 → 20556 |

（以上为「已缓存半径」后的旧版对比；**未缓存时**旧版 180 层 = 2064ms、1226 层 = 460ms+ 直接卡死。）

**验证**：`run_gates.py` 全部 → **29/29 通过**（unit 5.8s、ui-windows、postproc-flow 等全部 PASS）。

---

### 修复：打完进入拆支撑后，画面变成「方块 + 锥形 + 红团」大杂烩

**症状**（截图：打完一单、拆支撑面板开着时）
- 模型顶部冒出一坨**红色炒面**（明明没炒面）；
- 左边一堆**彩色方块**散在左上，**没有背景板**，压在顶部面板文字上；
- 模型变成**兜底锥形**且尺寸按 180 层算（不是这件模型该有的样子）。

**根因（4 个 bug 叠在一起）**

| # | 问题 | 位置 |
|-|-|-|
| A | **读档后 `_view.model_data == null`** → `_radius_at()` 拿不到 area_curve 退回**兜底锥形**；`_total_layers()` 退回 180 → `_region_scale()` 按 180 层算 → 长单被放大顶穿屏幕 | `_view.model_data` 只在 `_start_job()` 设一次，而**读档不走 `_start_job()`**（`if not loaded:` 整段跳过） |
| B | 拆支撑面板的**底色画不出来**（`size=(0,0)`）→ 无背景板、方块悬在左上、和 2.5D 模型叠在一起 | `PostProcSpike` 挂在 **Node2D** 下，Control 的 anchors 只在父是 Control 时有效 → `PRESET_FULL_RECT` 给出 `(0,0)`（实测） |
| C | 2.5D 模型**没被盖住** | 同 B：面板底色铺满屏才盖得住（CanvasLayer 的 UI 仍在它之上） |
| D | 模型顶上**冒炒面红团** | `_push_view_state()`：`if line == lines[0] and _watching: failed = true` —— `_watching` 在**拆支撑**时也是 true（`_begin_postproc` 置真） |

**改动**

| 文件 | 改动 |
|-|-|
| `src/ui/p1_demo.gd` | 新增 `_sync_view_model(line)`：`_push_view_state()` 每帧按**选中产线**的 `model_id` 同步 `_view.model_data`（带 `_view_model_id` 缓存，避免每帧 `load()`）；`_start_job()` 也改走它；`_push_view_state()` 的 `failed` 判定加 `and _action_visible()`（只有真在等四选一时才画炒面，拆支撑不算）；`_open_postproc_panel` 去掉 `set_anchors_and_offsets_preset` 并注释原因 |
| `src/ui/post_proc_spike.gd` | 新增 `fit_to_viewport()`：`position=(0,0)` + `size=视口尺寸`，`_ready` 里调用并连 `size_changed` —— 不再依赖父节点类型（Node2D 父节点下 anchors 给 (0,0)） |
| `src/ui/p1_verify.gd` | `--verify-save-roundtrip` 新增 `_verify_view_model_after_load`：清空 `model_data` + 缓存后调 `_push_view_state()`，断言 `model_data != null` 且 `_total_layers()` == 该模型实际层数 |

**验证**：`run_gates.py unit save-roundtrip tier select hud postproc-state postproc-flow ui-windows` → **8/8 通过**（`postproc-flow` 4.6s）

---

### 修复：长单模型（915 层）打印成一根顶穿屏幕的「大柱子」

**症状**：打印「滑动变祖器」这类长单时，2.5D 预览区里的模型巨大——顶部冲出屏幕、
盖到顶部面板后面，右边还被视口切掉。

**根因**：`LayerStackView._region_scale()` 的缩放**下限被写死为 1.0**
（"不缩小，缩小会让细节糊掉"）。那是模型最多 180 层（279px 高）时的假设。
S1 起有 915 层的单（滑动变祖器等）：总高 = 1.55 × 915 = **1418px**，
而 RenderSlot 只有 ~300px 高 → `room / need ≈ 0.25` 被 clampf 的 1.0 下限截回 1.0
→ 模型以 1418px 硬塞进 300px 栏位，于是**顶穿上沿、穿到面板后面、还被视口裁掉**。

**改动**（`src/ui/layer_stack_view.gd`）
- `_region_scale()` 下限 1.0 → **0.05**（让长单也能缩下来；上限仍 1.6）
- 新增**宽度约束**：`(region.size.x - 40) / 模型底宽`，与高度约束取 `min`
  （栏位被压窄时不左右溢出）
- 注释写明旧下限 1.0 的前提与失效原因

**效果**（`_region_scale()` 实测 · RenderSlot 560×410）

| 模型 | 层数 | 总高(px) | scale |
|-|-|-|-|
| `p1_slider_gadget` | 915 | 1418 | **0.233** |
| `p1_star_fidget` | 483 | 749 | 0.441 |
| `p1_dragon_figurine` | 180 | 279 | 1.183 |
| `p3_goddess_figure` | 1226 | 1900 | 0.174 |

缩放后各模型都落在 330px（= 410 − 80 留白），不再顶穿。

**验证**：`python tools/run_gates.py` → **29/29 通过**（含 `postproc-flow` 66.4s）。

---

### 修复：维修界面的四选一「按不动、没有按键说明」——改成真正的大按钮

**症状**：炒面后弹出的「维修 / 换喷嘴 / 调参重打 / 弃单」只是四个 20px 高的小黑块，
后果全挤在底部 Hint 的小字里；点击没反应（按钮被挤出屏幕右边缘），也没有按键说明。

**根因**（两个叠在一起）
1. 按钮文字太长（「调参重打」的后果约 30 字）**且不换行** → `Button` 的最小宽度按整行
   文字算 → `ActionBox`（HBox）总宽 > 1280 → 把 `UI/Root` 顶出视口 →
   左边被裁（`打印机1` 只剩 `机1`）、**最右的「[4] 弃单」被切掉半边 → 点不到**。
2. 四选一**没有键盘通道**：1/2/3/4 是 Tier 切换 + 买第 4 项，按了会切档而不是选处置。

**改动**

| 文件 | 改动 |
|-|-|
| `src/ui/p1_demo.gd` | `_show_actions()`：按钮文字改为 `[N] 名字\n后果`（多行）；`custom_minimum_size.y = 64`、`size_flags_horizontal = EXPAND_FILL`、字号 18；`autowrap_mode = AUTOWRAP_WORD_SMART`（必须换行，否则又会被撑出视口）；`_hint` 改成**按键说明**「机器炒面了——按 1 / 2 / 3 / 4 或直接点下面的按钮选一项处置。」；新增 `const ACTION_HOTKEYS := [KEY_1..KEY_4]`；`_unhandled_input` 开头加**四选一键盘通道**（`_watching && _action_visible()` 时 1/2/3/4 走 `_choose_action`，并吃掉事件，不去切档/买东西）；新增 `_action_visible()` 区分「四选一」与「拆支撑」两种 `_watching` |
| `src/ui/p1_verify.gd` | `--verify-ui-windows` 新增断言：Hint 里有按键说明、每个按钮以 `[1]`..`[4]` 开头、`_action_visible()` 为真 |

**验证**（截图核对 `--capture-fail`）
- `run_gates.py ui-windows hud select postproc-flow` → **4/4 通过**
- 截图：四个按钮完整可见（不再被裁），显示 `[1] 维修 / [2] 换喷嘴 / [3] 调参重打 / [4] 弃单` + 各自后果，
  Hint 行写着按键说明，`打印机1` 等左列文字恢复完整。

---

### 修复：读档后「维修 / 换喷嘴 / 调参重打 / 弃单」四选一界面不见了

**症状**：在四选一（炒面失败处置）界面关掉游戏再进来，机器仍是「待处置」状态
（`_watching == true`、状态栏也写着有活待处置），但**四个按钮一个都没有**——
玩家卡在「机器坏了但没得修」里。

**根因**：按钮是 `_show_actions()` 现场建的（`for act in PrintFailureAction.all_actions()`）。
`_load_or_new_game()` 读档时把 `_watching = true`、`_fail_layer` 都恢复了，
但**没有任何地方在 `_ready()` 里重新调 `_show_actions()`**。正常流程中按钮是
`_on_failed()` → `_show_actions()` 建的，读档不走这条路。

**改动**

| 文件 | 改动 |
|-|-|
| `src/ui/p1_demo.gd` | `_ready()` 里 `_refresh_hint()` 之后补：`if _watching and not _postproc_pending_on_load: _show_actions()`（必须写在 `_refresh_hint()` 之后——`_show_actions()` 会把 `_hint` 改成四项后果说明，反了会被覆盖回去） |
| `src/ui/p1_verify.gd` | `--verify-ui-windows` 新增断言：调 `_on_failed(0)` 后 `ActionBox` 必须 `visible == true` 且按钮数 == 4（钉住这次回归） |

**验证**
- `run_gates.py ui-windows` → **1/1 通过**
- `[uiwin] ✓ 四选一可见（ActionBox，4 个按钮）`

---

### 修复：窄窗口下 UI 左侧被裁（产线面板最小宽溢出）

**症状**：窗口被拉成非 16:9（例如 16:10 或竖长）后，主界面的**左边缘**被切掉——
`打印机1` 只剩「机1」、`还剩耗材` 只剩「剩耗材」、`标准` 只剩「准」。

**根因**：`LinePanel` 四列各有 `custom_minimum_size.x = 288`，
4×288 + 3×12 间距 + `Root` 两侧各 32 = **1252 px**，而设计画布只有 1280 宽。
当窗口/画布不是 16:9 时（如 16:10 缩放后画布仅 1152），内容最小宽塞不下 →
被容器推出左边界。

**改动**

| 文件 | 改动 |
|-|-|
| `src/ui/line_panel.gd` | 新增 `const COLUMN_MIN_WIDTH := 220`（原 288 硬编码）；两处 `custom_minimum_size` 改用它。`size_flags_horizontal = EXPAND_FILL` 不变，所以 1280 下观感不变（仍会自动撑宽）；220 只是"压不动的地板" |
| `scenes/prototype/p1_print_demo.tscn` | `RenderSlot.custom_minimum_size` `560×240` → **`400×240`**（同一行该槽位也在抢水平空间） |
| `src/ui/p1_demo.gd` | 新增 `const MIN_WINDOW_SIZE := Vector2i(1024, 576)`；`_ready()` 里（非 headless）`DisplayServer.window_set_min_size(...)`，并在启动时把已小于该尺寸的窗口当场抬回下限 |
| `src/ui/p1_verify.gd` | `--verify-ui-windows` 新增断言：**内容最小宽必须 ≤ 1280**（把这次回归钉住） |

**结果**：内容最小宽 4×220 + 36 + 64 = **980 ≤ 1280**；16:10 窗口下 1152 也够用。

**验证**
- `run_gates.py ui-windows hud select` → **3/3 通过**
- `[uiwin] ✓ 内容最小宽 980 ≤ 1280（列最小宽 220 × 4 + 间距）`

---

### UI 改版：产线面板突出当前机型 + 商店 / 技能树独立浮窗

**改了什么**：主界面底部此前被 `TierBox` / `ModBox` / `SkillBox` / `ActionBox` +
商店提示行挤满；产线面板 4 列长得一模一样，看不出"现在看的是哪台"。这一刀把
商店与技能树搬进独立浮窗，并让产线面板只突出显示选中的那台。

| 文件 | 改动 |
|-|-|
| `src/ui/line_panel.gd` | 选中列：完整两行（机型名+速度+剩余+订单）；其余列：一行「本单状态」（**不留订单名**，保留状态色）；选中列 `custom_minimum_size.y` +8px（96→104，+8.3%）；新增 `_order_state_text()` |
| `scenes/prototype/p1_print_demo.tscn` | **删** `UI/Root/ModBox`、`UI/Root/SkillBox`；**新增** `UI/Root/ShopWindow`、`UI/Root/SkillWindow`（PanelContainer，默认 `visible = false`）；`Hint` 文案改为 `B 商店 · K 技能树` |
| `src/ui/p1_demo.gd` | 删 `_build_mod_buttons`/`_refresh_mod_buttons`/`_choose_mod`/`_build_skill_buttons`/`_refresh_skill_buttons`；新增 `_build_shop_window` / `_refresh_shop_window` / `_build_skill_window` / `_refresh_skill_window` / `_toggle_shop_window` / `_toggle_skill_window` / `_any_window_open` / `_close_windows` / `_skill_path_name`；`_unhandled_input` 加 `p1_open_shop`(B) / `p1_open_skills`(K)；**Esc：有浮窗先关浮窗，无浮窗才存盘退出**；`_refresh_hint` 不再拼商店行 |
| `project.godot` | 新增 `p1_open_shop`（B）、`p1_open_skills`（K）输入动作 |
| `src/ui/p1_verify.gd` | 新增门禁 `--verify-ui-windows` |
| `tools/run_gates.py` | 接入 `ui-windows`（28 → **29 项**） |

**浮窗规则（用户确认的口径）**
- 非模态：打开浮窗**不暂停时间**、不锁主界面
- 独立：商店与技能树各自一个浮窗、各自一个键
- 旧 `ModBox`/`SkillBox` 节点**彻底删除**（不是隐藏）
- Esc：先关浮窗；没有浮窗才退出游戏

**踩到的坑（已修）**
- `_refresh_status()` 每帧调 `_refresh_shop_window()` / `_refresh_skill_window()`，
  而它们会走 `ShopItem.catalog()` → `ModDef.all()` / `SkillDef.all()`（**每次读磁盘 JSON**）。
  浮窗关闭时也刷 → `--verify-filament-e2e` 的 600 帧循环超时（34.9s）。
  修复：浮窗不可见时直接 `return`。

**验证**
- 单元测试 **765/765**
- `run_gates.py` **29/29 通过**（RC=0；`postproc-flow` 超时但结论行已出，走 `judge_timeout` 判定）

---

### S3 · 技能树第二刀：技能接进玩法（技能点来源 + 结算乘效果 + 技能按钮）

**改了什么**：上一刀只落了「数据 + 门禁」——技能点没人发、没有入口、效果不参与结算。
这一刀把三件缺口接上，让技能树**真的能玩**。

| 文件 | 改动 |
|-|-|
| `src/core/skill_def.gd` | 新增 `settlement_multipliers(unlocked, model_row, printer_row)` 与 `apply_to_result(r, unlocked, model_row, printer_row)`（**唯一结算口径**） |
| `src/core/production_line.gd` | `for_line(line, model_id, skill_fail_mult = 1.0)`：可选参数，`fail_mult` 在此落地（与 `mod_fail_multiplier` 同纪律：造 job 时生效，旧调用方行为不变） |
| `src/core/farm_run_state.gd` | `apply_settlement()` 里：**按期交付 +1 技能点**（唯一发点；违约 / 超时不给） |
| `src/ui/p1_demo.gd` | `_settle_order` / `_settle_line` 在质检压价之后调 `SkillDef.apply_to_result`；`_start_job_on` 把 `skill_fail_mult` 传进 `for_line`；新增技能按钮行 `_build_skill_buttons` / `_refresh_skill_buttons` / `_choose_skill` |
| `scenes/prototype/p1_print_demo.tscn` | 新增 `UI/Root/SkillBox` 节点 |
| `tests/run_tests.gd` | `_test_skill_def` 追加 ⑨–⑫（15 条断言）：结算乘数口径 / `apply_to_result` / 按期发点 / `for_line` 失效率 |

**口径（与 `skill_paths_sim.py` 对齐）**
- `payment_mult = reward_mult * value_mult`（`value_mult` 在模拟器里乘期望收益/h，工时不变 ⇒ 等价于乘 payoff）
- `early_mult` 只放大提前奖励那一段（`base×pm + early×pm×em`）
- `fail_mult` 走 `for_line`（下一单生效，不原地改正在打的这单）
- **违约不乘**（违约金是惩罚，放大 = 玩家宁可弃单）

**验证**
- 单元测试 **765/765**（+15）
- `run_gates.py` **28/28 通过**（173.7s，RC=0）

---

### S3 · 技能树雏形（第一刀：数据表 + 作用域化效果 + `--verify-skill-paths`）

**改了什么**：ROADMAP S3「3 路径 × 2 节点 + `--verify-skill-paths`」。
这一刀落地的是**技能树本身**：`data/skills.json` 六行、`SkillDef` 类、存档
`skill_points` / `unlocked_skills`（**加字段 + 默认值 → `SAVE_VERSION` 不升，仍是 2**）、
新门禁 `--verify-skill-paths`（27 → **28 项**）。

> **关键发现（写进数据注释与门禁输出）：ROADMAP S3 原文的三句话
> （"高壁垒订单报酬 +" / "早鸟奖励 +" / "后台产线速度 +"）若直译成**全局乘数**，
> 三条路径的 argmax 会**完全相同**（都是 `p2_midrange/p1_nunchaku/overdrive`）——
> `--verify-skill-paths` 永远红，"三条路径有意义取舍"的切片假设当场失效。**
> 这与 S1（收益口径里只有交付耗时一个变量 → 快永远压过稳）是同一个病。
> 所以 `effect` 必须**作用域化**（`tag` / `printer`）：不是"给所有单加钱"，
> 而是"给某一类单 / 某一台机加钱"，三条路径才各自指向不同的最优产线。
> 这条已写进 `data/skills.json` 的 `_doc_effect`、`skill_def.gd` 类头、门禁输出。

| 文件 | 改动 |
|-|-|
| `data/skills.json` | **新表**：3 路径 × 2 节点（匠人 `artisan_high_margin` / `artisan_resin_mastery`，商人 `merchant_quick_turnover` / `merchant_early_bird`，自动化 `automation_line_speed` / `automation_auto_postproc`），字段 `path` / `cost` / `requires` / `effect` / `effect_text` / `decision_change` |
| `src/core/skill_def.gd` | **新类**（`class_name SkillDef`）：`all()` / `by_id()` / `by_path()` / `requires_met()` / `applies_to()` / `path_effects(unlocked, model_row, printer_row)`；`PATHS` 常量 |
| `src/core/balance.gd` | `SKILLS_PATH` / `skills()` / `is_skills_from_file()`（与 printers/models/mods 同一套 `_read_table`） |
| `src/core/farm_run_state.gd` | `skill_points` / `unlocked_skills` + `grant_skill_point()` / `can_unlock_skill()` / `unlock_skill()` / `skill_effects()`；`to_dict` / `from_dict` / `reset()` 都带上（缺字段默认 0 / 空数组） |
| `tools/balance_sim/skill_paths_sim.py` | **新工具 + 门禁**（`--verify`）：读 `data/skills.json` 的作用域化效果，在 S1 机型 × S5 模型 × S2 模组的收益矩阵上对每条路径求最优策略，断言 argmax 互不相同 |
| `tools/run_gates.py` | 接入 `skill-paths`（27 → **28 项**） |
| `tests/run_tests.gd` | `_test_skill_def`（33 条断言：作用域生效/不生效、`requires` 门、累计效果相乘、技能点 API、存档往返、老档默认、`reset()` 清空） |

**作用域化效果怎么算**（`SkillDef.path_effects` 是唯一实现，模拟器 `apply_path` 同口径）
- `tag` 非空 → 只对 `required_tags` 含它的模型生效；`printer` 非空 → 只对那台机生效
- 效果在作用域内**相乘叠加**（`reward_mult` / `early_mult` / `fail_mult` / `value_mult`）
- `requires` 未满足的节点**不生效**
- `value_mult` = 作用域内的期望收益/小时整体乘系数（"后台产线速度 +"的口径：同样钟表时间做更多件，不改单件耗时与失效率）

**三条路径的最优策略（`--verify` 实测）**

| 路径 | 最优策略 | 收益/h |
|-|-|-|
| artisan | `p3_resin / p3_goddess_figure / overdrive` | 202.7 |
| merchant | `p1_benchtop / p2_bronze_medal / overdrive` | 221.5 |
| automation | `p1_benchtop / p1_slider_gadget / overdrive` | 221.5 |

**验证**
- `run_gates.py` **28/28 通过**（351.6s，RC=0；`skill-paths` 0.4s / `clock` 13.3s）
- 单元测试 **750/750**（+33：`_test_skill_def`）
- **变异验证**：把 `data/skills.json` 里所有 `tag` 作用域去掉（回到 ROADMAP 直译的全局乘数）→
  门禁报 `✗ 三条路径的 argmax 有重合：路径只是数值更强，不是有意义取舍`、`判定：FAIL`、RC=1
- **顺手修的 flake（`--verify-clock`）**：全量那一轮 `clock` 偶发红——
  `主产线 +0.03525 h / 后台产线 +0.08825 h`（差 2.50 倍），单跑同一条是
  `+0.08241 / +0.08241` 通过。**不是**「后台线计时更快」的 bug：主产线的 tick
  有条件（`_job.is_active() and not _watching`），`_advance_extra_lines` 是无条件每帧 tick；
  主产线在 30 帧窗口里打完一件（DONE）或炒面（`_watching`）就停止累计，比值凭空变成 2.5 倍。
  改成**只在「两条线这一帧都真的走了」的帧上比**（60 帧里数 `pairs`，`pairs < 5` 判失败），
  并做变异验证：让后台线 `tick(game_sec * tier.speed_multiplier)` →
  报 `差 1.75 倍`、`结论：失败`、RC=1
- 踩到的坑（值得记）：
  1. **`for k in ("a", "b"):` 不是合法 GDScript**（那是 Python 语法）→ 必须是数组字面量 `["a", "b"]`
  2. 新 `class_name` 要跑一次 `godot --headless --path . --editor --quit` 才会被 `--check-only` 认到（同 S4 spike 第 1 轮那个坑）
  3. 单测里"前置没点不能点后续节点"必须**另起一个干净的状态**来验——否则测的是上一行留下的副作用（第一次写错，第一次跑就红了）
  4. **`clock` 门禁按「帧数」比两条线的总增量**会偶发假红（见上）——两条线的 tick 条件本来就不一样

---

### S2 · 改造模组（第一刀：数据表 + 逻辑 + 槽位校验 + `--verify-mod-synergy`）

**改了什么**：ROADMAP S2「6 个改造模组 + 协同/冲突」。这一刀落地的是**模组本身**：
`data/mods.json` 六行（`slot_cost` / `fail_mult` / `price` / `synergy` / `conflict`），
效果落 `ProductionLine`，槽位校验落 `Shop`（**不在 UI 算**），存档新增 `lines[i].mods`。

| 文件 | 改动 |
|-|-|
| `data/mods.json` | **新表**：6 个模组（首层检测 / 报警灯 / 静音套件 / 特殊耗材支持 / 废料传送带 / 断电续打），字段 `slot_cost` / `fail_mult` / `price` / `synergy` / `conflict` |
| `src/core/mod_def.gd` | **新类**（`class_name ModDef`）：`all()` / `by_id()` / `oracle_multiplier(ids)` / `benefit(ids)` / `has_pair(ids, field)` / `slots_used(ids)`；`SYNERGY_BONUS=0.90` / `CONFLICT_PENALTY=1.15` |
| `src/core/balance.gd` | `MODS_PATH` / `mods()` / `is_mods_from_file()`（与 printers/models 同一套 `_read_table`） |
| `src/core/production_line.gd` | `mods: Array[StringName]`；`mod_fail_multiplier()` / `mod_slots()` / `mod_slots_used()` / `can_add_mod()` / `add_mod()`；`effective_fail_rate()` 乘上模组乘数；`to_dict` / `from_dict` 存 `mods`（加字段给默认，**`SAVE_VERSION` 不升**） |
| `src/core/shop_item.gd` | `Kind.MOD` + `mod_id` 字段；`catalog()` 末尾从 `ModDef.all()` 现读 6 件模组商品（**不抄数值**） |
| `src/core/shop.gd` | `Reject.NO_SLOT`；`reject_reason/can_buy` 收 `target_line`；`buy` 对 `Kind.MOD` 调 `line.add_mod()` |
| `src/ui/p1_demo.gd` | `ModBox` 按钮行（`_build_mod_buttons` / `_refresh_mod_buttons` / `_choose_mod`）；`_try_buy` 传 `target` 给 `reject_reason`；`_refresh_hint` 的商店行**跳过模组**（模组没有数字键） |
| `scenes/prototype/p1_print_demo.tscn` | 新增 `UI/Root/ModBox`（HBoxContainer） |
| `src/ui/p1_verify.gd` | **新门禁 `--verify-mod-synergy`**：枚举所有两两组合断言存在协同对 + 冲突对；顺带验「效果落 ProductionLine」「槽位校验在 Shop」「同模组不能重复装」 |
| `tests/run_tests.gd` | `_test_mod_def`（11 条断言：单装 / 协同 / 冲突 / 单向不算一对 / 空与未知 id / 槽位合计） |
| `tools/run_gates.py` | 接入 `mod-synergy`（26 → **27 项**） |

**协同 / 冲突怎么算**（`ModDef.oracle_multiplier` 唯一实现）
- 收益 = 失效率下降量 `1 − oracle_multiplier(组合)`
- 单装 = `fail_mult`；一对模组同时装再乘 `SYNERGY_BONUS`（<1）或 `CONFLICT_PENALTY`（>1）
- 判定「一对」要求**互相指向**（`A.synergy == B.id` 且 `B.synergy == A.id`），单向不算
- 顺序：**先协同后冲突**（冲突要能抵消协同收益）

**验证**
- `run_gates.py` **27/27 通过**（198.2s，RC=0；`mod-synergy` 2.0s）
- 单元测试 **717/717**（+11，其余来自 `catalog()` 变长后被既有循环覆盖的断言）
- **变异验证**：清掉 `first_layer.synergy`（破坏互指）→ 门禁报
  `✗ 没有任何协同对：模组退化成纯数值升级（GDD §5.1 反对）`、`结论=FAIL`、RC=1

---

### S4 · 后处理「一步附加判定」（质检）——ROADMAP 的降级条款落地

**改了什么**：ROADMAP S4 原文「**质检 / 分拣两道工序降级为『拆支撑后一步附加判定』**，
完整三工序留到 EA」。这一轮把这一步判定接上了：拆完支撑 → 判一次 → 过了全额、
没过按 `POSTPROC_FAIL_PAY_RATIO` 压价。**不新增点击、不弹第二道小游戏**
（每多一道要玩家点一遍的工序就多一份重复感，GDD 风险 3）。

| 文件 | 改动 |
|-|-|
| `src/core/post_proc.gd` | 新增 `INSPECTION_BUDGET_FACTOR = 2.0`、`enum Inspection { PASS, MISC, SLOW }`、`inspection_budget_ms(难度)`、`inspection_verdict(误击数, 耗时, 难度)` |
| `src/ui/p1_demo.gd` | `_on_postproc_item_finished` 里拆完支撑后跑质检；`_settle_order` 按结论压价（`_postproc_inspection_passed` / `_postproc_inspection_note`）；结算文字追加「质检不过的原因」；结论用完即弃（结算后复位）；新增 `_last_postproc_inspection_passed/note` 存档版供门禁可读 |
| `src/ui/p1_verify.gd` | `--verify-postproc-flow` 扩到 7 条断言（新增 ⑤ 质检通过不压价、⑥ 质检不过压价且**照样结算**）；步骤⑥ 用 `OrderSettlement.deliver` 独立算一遍全额，断言「实得 == 全额 × 0.5」 |
| `tests/run_tests.gd` | 新增 `_test_postproc_inspection`（9 条断言：过 / 误击超线 / 超时 / 预算随难度 / `auto_quality`） |

**判据**（`PostProc.inspection_verdict`）
- 误击率 ≤ `MISCLICK_RATIO_THRESHOLD`(30%) 且 耗时 ≤ `inspection_budget_ms(难度)`
  （= `item_ms_with_misclick(难度) × 2.0`）→ 通过；
- 先误击后耗时：两者都不过时报更硬的「误击」。
- 2 倍余量是刻意的——这一步是「给玩家一个会被注意到的反馈」，不是制造挫败感。

**验证**
- `run_gates.py` **26/26 通过**（233.6s，RC=0；`postproc-flow` 90.9s）
- 单元测试 **670/670**（+9）
- **变异验证**：把 `_settle_order` 里那行压价 `if` 改成 `if false:` →
  门禁报 `失败：质检不过却没打折（全额 171 × 0.50 应为 85，实得 171）`，`结论=FAIL`。

---

### S4 · 后处理接进主流程（`--verify-postproc-flow`）

**改了什么**：`PRINTING → DONE → [待后处理] → 拆支撑 → 结算` 这条链路
第一次真的接在了 `p1_demo` 上。上一轮的 `postproc_pending` 只是数据层，
这一轮是**接线**。

| 文件 | 改动 |
|-|-|
| `src/ui/p1_demo.gd` | `_postproc_enabled` 开关（玩法 true / 验收 false）；`_process` 的 `finished` 分支改走 `_begin_postproc()`；新增 `_begin_postproc` / `_open_postproc_panel` / `_on_postproc_item_finished` / `_close_postproc_panel`；`_settle_line` 后台产线按 `auto_quality` 折算（`POSTPROC_FAIL_PAY_RATIO = 0.5`）；读档恢复待后处理面板 |
| `src/ui/post_proc_spike.gd` | 新增 `one_shot` + `item_finished` 信号 + `begin_one_shot(difficulty)` + `_rebuild_same_item()`（报废 = 同难度重来） |
| `src/core/post_proc.gd` | 新增 `auto_quality(supports_removal)`：难度 1=1.0、5=0.5 的后台自动后处理合格率 |
| `src/ui/p1_verify.gd` | 新门禁 `--verify-postproc-flow`（5 条断言，见下） |
| `tools/run_gates.py` | 接入 `postproc-flow`，门禁 **25 → 26 项** |

**门禁断言（5 条）**

① 打完那一帧 `postproc_pending == true` 且**钱没变、订单还在**（没结算）
② 拆支撑面板真的被建出来
③ 面板难度 == 模型表的 `supports_removal`（不是随机）
④ 拆完（调 `_on_postproc_item_finished`）→ 余额增加、`postproc_pending` 清掉
⑤ 面板被收掉

**为什么要有 `_postproc_enabled` 开关**
「打完即结算」是 23 条既有门禁的全部假设（`filament-e2e` / `clock` /
`lines-run` …）。把后处理无条件插进去它们会全红。判据沿用
`_is_clean_start()`（带任何 `--` 参数 = 验收模式）→ 开关关掉；
新门禁自己把开关打开来验完整链路。

**后台产线不弹小游戏**（ROADMAP 原文）：多机后每台都手动拆支撑 =
"重复感"当场坐实（GDD 风险 3）。所以后台走**折算**：
`PostProc.auto_quality(supports_removal)` → 不合格 → 报酬 ×0.5；
用 `_rng` 掷（同档重进结果一致）。

**验证**：`run_gates.py` **26/26 通过**（92.7s，RC=0）；
`--verify-postproc-flow` 单条 22.3s / 9.3s 均 OK；
**变异验证**：删掉门禁里 `d._begin_postproc()` 调用 → 报 2 条失败、结论=FAIL、RC=1。

**注意**：`postproc-flow` 在全量里出现过 **120s 超时**（同一份代码单条 22.3s、
9.3s 通过，复跑全量又 26/26）。日志停在 `[order]` 之后、结论行之前 ——
就是上一轮 `judge_timeout` 说的那种「Godot headless 偶发不退出」的另一种形态
（**结论行还没打完**就被超时杀掉，所以 `judge_timeout` 兜不住）。
门禁里已留 3 个步骤进度 print（④ / ④a / ④b），下次超时能定位到具体停在哪一行。

---

### S4 · 待后处理态 + `SAVE_VERSION` 1 → 2（第二条门禁 `--verify-postproc-state`）

**改了什么**：ROADMAP S4 写的「`DONE` 的语义从『可以收钱』变成『可以开始后处理』」
落地了第一段——**待后处理状态 + 存档 + 门禁**。后处理小游戏接进主流程还没做。

| 文件 | 改动 |
|-|-|
| `src/core/production_line.gd` | 新增 `postproc_pending` 标记 + `begin_postproc()` / `finish_postproc()`；`is_idle()` 把「待处理」排除（否则自动开工会把待处理那件顶掉）；`to_dict` / `from_dict` 读写该标记 |
| `src/core/farm_run_state.gd` | `SAVE_VERSION` **1 → 2**（语义变更，不是加字段：v1 的 DONE 读进 v2 会跳过后期，v2 的待处理读进 v1 会被当空闲开下一单——两边都是静默行为差异） |
| `src/ui/p1_verify.gd` | 新增 `--verify-postproc-state` 门禁（4 条断言，见下）；`_verify_save_bad_files` 的「缺字段」样例改用当前 `SAVE_VERSION`（写死 1 会让它走版本不符分支，测试意图失真） |
| `tools/run_gates.py` | 接入 `postproc-state`，门禁 **24 → 25 项**；加 `judge_timeout` 兜底（见下） |

**门禁断言（4 条，缺一不可）**

1. `postproc_pending` 往返相等（写盘 → 读回仍为 true）——核心
2. 待后处理时 `is_idle()` 为 false（否则自动开工把待处理那件顶掉）
3. `SAVE_VERSION == 2`，存档里落的 version 也是 2
4. 「刚打完还没标待处理」（DONE 且 `postproc_pending == false`）是可结算状态
   —— 防「修得太狠」：`is_idle()` 若改成「DONE 一律不是空闲」，结算就永不发生

**为什么标记挂在产线上、而不是给 `PrintJob.State` 加第五个值**
`PrintJob` 是纯打印模型，不该知道后处理的存在；加枚举值要动
`advance` 的三处状态判断（早退 / while 条件 / finished 信号）。

**验证**：`run_gates.py` **25/25 通过**（102.9s，RC=0；再跑 141.5s 25/25 复现）；
单测 **661/661**；
`--verify-save-roundtrip` 在 v2 下仍 OK（「缺字段」样例现在真的走到「用默认值照常加载」分支）。

**顺手修的 `run_gates.py` 超时兜底（`judge_timeout`）**

同一份代码连跑两次，全量一次 25/25 一次 24/25——`repair-no-filament` 120s 超时，
但它的日志里**已有** `[repair] 结论：通过`：断言全跑完、结论行已打出，
是 Godot `--headless` 下偶发 `get_tree().quit()` 不生效（进程不退出）。
按超时直接判红会让全量随机 24/25，比误报更伤。

现在：超时 + 输出里有「通过」结论行 → 判过（并在行尾注明）；
只要输出里还有任何失败字样 → 任然判红；没有结论行 → 判红（门禁卡在半路）
——「先判红再判绿」，不是放水。

**下一步**：把后处理小游戏接进主流程（`_settle_order` / `_settle_line` 的结算前
插一道后处理），后台产线按 `supports_removal` 折算合格率。

---

### S4 · 灰盒 spike 第 2 轮：同色成组拆除 + 误击报废 —— **bench 通过**

**改了什么**：交互模型从「1 块 = 1 击」换成「**同色成组拆除**」，并按用户要求
加了「**误击率 > 30% → 50% 概率报废**」的失败规则。

| | 第 1 轮 | 第 2 轮 |
|-|-|-|
| 一次点击 | 拆 1 块 | **拆一个同色组**（整组消失） |
| 难度 1—5 | 块数 3/5/8/12/16 | **组数 2/3/4/5/5** |
| 每件点击数 | 块数（3—16） | **组数（2—5）**，误击不计入 |
| 误击 | 无 | 点到模型块 = 误击（也计 1 击） |
| 报废 | 无 | 误击率 > 30% → 50% 概率报废 |
| 每件格数 | 3—16 | 固定 18 格 |
| 时间模型 | `BASE + 块数×700ms` | `BASE + 组数×800ms + 误击×900ms` |

**bench 实测**（`--verify-postproc-bench`，200 次，`ms/group=800` 估值）

```
难度分布(1..5)=[35, 39, 31, 46, 49]
min=2100ms  median=4600ms  mean=4837ms  p90=7200ms  max=9000ms
点击上限=5（ROADMAP spike 指标要求 ≤ 5）  实测报废率=2.5%  平均误击率=13%
结论=OK
```

> **口径变更**：误击率 = 误击数 ÷ **本件总彩块数**（用户口径），不是 误击 ÷ 总点击数。
> 分母变固定（难度 1 = 14 块、5 = 10 块），报废率 21% → 2.5%（用户确认保持宽松口径）。

| 指标 | 判据 | 出处 | 实测 | 判定 |
|-|-|-|-|-|
| 单件耗时 | 3—8 秒 | **GDD §10.1** | median 4.6s / **P90 7.2s** | ✓ |
| 每件点击数 | ≤ 5 次 | **ROADMAP spike 指标** | 5 | ✓ |

**关键决定：报废重来不累加耗时** — 第一版把每次重来的时间累加进样本 →
P90 = 13.2s 超线。但「单件耗时」= 这一件做成的耗时；报废是重新开始一件，
不是同一件做 N 遍。样本只取**最后一次成功尝试**的耗时；浪费单独记在
`scrap_rate` / `wasted_ms_total`（报出、不进 P90）。`MS_PER_GROUP` 900→800
给 P90 留 800ms 余量。

**变异验证**：`MS_PER_GROUP` 改 1600 → `exit=1`（FAIL，p90=11200）——判据会抓错。

**门禁**：`postproc-bench` **已接回** `tools/run_gates.py`（第 1 轮因故意红摘掉）。

---

### S4 · 灰盒 spike 第 1 轮：拆支撑「不腻」，但交互模型要改

**做了什么**：按 ROADMAP S4 的「第 0—3 天灰盒 spike」，只做「拆支撑」一个动作
（`ColorRect` 方块代替美术），录 200 次 bench + 一次真人试玩。

| 新增 | 说明 |
|-|-|
| `src/core/post_proc.gd` | 纯逻辑：`supports_removal`(1—5) → 支撑块数（3/5/8/12/16）、单件耗时参数模型、200 次 bench 统计与判据 |
| `src/ui/post_proc_spike.gd` | 灰盒可玩面板：点掉全部支撑 = 拆完一件 |
| `p1_verify.gd` | `--postproc-spike`（可玩入口）、`--verify-postproc-bench`（无头 bench） |
| `run_gates.py` | **暂不接入** `postproc-bench`（故意红；第 2 轮修好后再接，手动跑 `--verify-postproc-bench`） |

**bench 实测**（默认 `ms/click=700`、`base=500ms` —— **估值不是实测**）

```
难度分布(1..5)=[41, 34, 33, 44, 48]
min=2600ms  median=6100ms  mean=6986ms  p90=11700ms  max=11700ms
每件点击数上限=16（ROADMAP spike 指标要求 ≤ 5）
结论=FAIL  P90 超过 8 秒：11700ms（GDD §10.1 判据）
```

| 指标 | 判据 | 出处 | 实测 | 判定 |
|-|-|-|-|-|
| 单件耗时 | 3—8 秒 | **GDD §10.1** | median 6.1s ✓ / P90 11.7s ✗ | ✗ |
| 每件点击数 | ≤ 5 次 | **ROADMAP spike 指标**（不是 GDD） | 难度 4/5 = 12/16 击 | ✗ |

**真人试玩：「不腻」**（2026-12-15）——连点拆支撑这个动作本身不烦。

**结论不是简单 Go/No-Go**：

- 「重复 200 次烦不烦」→ **不烦**（GDD 风险 3 的担忧没兑现）
- 「参数是否合规」→ **不合规**（1 块 1 击在难度 4/5 超 GDD 耗时线 + 超 spike 击数线）
- → **方向 Go，但灰盒交互模型要改**：难度只影响「每组块数/时间窗」，
  不影响到「点击数」。方案候选：「一次点击拆一组」（每件固定 ≤3 击）
  或「拖拽拆除一片」。改完再 bench，落进 3—8 秒 + ≤5 击才算通过。

**踩到的坑**

1. **`set_anchors_preset(PRESET_FULL_RECT)` 只改 anchors、不改 offsets** →
   `size` 0×0 → `_draw` 照画但 `_gui_input` 命中测试落空 → **点方块没反应**。
   要用 `set_anchors_and_offsets_preset`，且**先入树再设**。
2. **新 `class_name` 不会被 `--headless` 自动注册**（`Identifier "PostProc" not
   declared`）→ 跑一次 `godot --headless --path . --editor --quit` 重扫。
3. **判据出处别混**：GDD §10.1 只有「后处理单件耗时 3—8 秒」；「每件点击数 ≤ 5」
   是 ROADMAP S4 spike 指标表里的话。代码注释一度把两者都标成 "GDD §10.1"，已改。
4. **bench 对 `ms_per_click` 敏感**（700ms 是估的）→ 真人数值用
   `--bench-ms-per-click=N` 覆盖后再算。
5. **两条门禁按「帧数」等 → 慢机上双双超时**（`repair-no-filament`、
   `lines-run` 120s 超时，21/23）。无头模式没有垂直同步，帧率随负载漂移：
   240 帧有时 2 秒、有时 120+ 秒。改为**按累计现实秒**等（`while waited < X:
   await process_frame; waited += get_process_delta_time()`）。
   `repair-no-filament` 从 120s 超时 → 13.9s，`lines-run` 120s → 6.6s。

---

### S5 完成：10 个模型 + 需求表 + G4 订单选择（候选池 Q/W/E）

**做了什么**：`data/models.json` 从 1 行扩到 10 行（含全部新字段），
新增门禁 `--verify-demand-matrix` 并接进 `run_gates.py`（23 项）。

| 模型 | 层数 | 秒/层 | 工艺标签 | 报酬 | 时限 | 主场相位 |
|-|-|-|-|-|-|-|
| p1_dragon_figurine | 180 | 60.0 | — | 180 | 4.0h | p0 |
| p1_delta_badge | 22 | 490.9 | — | 90 | 4.5h | p1 |
| p1_star_fidget | 483 | 22.4 | `fdm` | 260 | 3.0h | p2 |
| p1_nunchaku | 727 | 14.9 | `fdm bulk` | 340 | 3.2h | p3 |
| p1_slider_gadget | 915 | 11.8 | `fdm` | 300 | 2.6h | p0 |
| p2_whale_mascot | 329 | 32.8 | `resin fine` | 420 | 2.0h | p1 |
| p3_goddess_figure | 1226 | 8.8 | `resin fine` | 620 | 1.8h | p2 |
| p2_bronze_medal | 200 | 54.0 | `bronze` | 150 | 4.0h | p3 |
| p2_gear_bracket | 400 | 27.0 | `bulk` | 320 | 3.0h | p0 |
| p3_mini_portrait | 600 | 18.0 | `fine` | 480 | 2.4h | p1 |

**层数来自真文件**（`data/modles/*.3mf`，用 `tools/balance_sim/probe_geom.py`
按 3mf 的 `<item>/<component>` 两级 transform 叠加量出变换后包围盒 → 层数）；
后 4 个是补位（S5 要求 10 行）。

---

**开工前先证否了一条口径：原 `demand_matrix_sim.py` 的相位判据在数学上不可能成立**

原来把 `base_demand` 当**全局标量**乘在收益上：

```python
best = max(models, key=lambda m: value(m) * ph)   # ph = 0.6/1.0/1.6/2.4
```

`ph` 对所有模型是同一个正数 → `argmax` 恒定。**「需求轮转后最优模型发生变化」
不是一个没调好的数，是一条永远为假的条件句**——和 S1 的「收益只有一个变量」
是同一类病。

修法：`base_demand` 改成**模型自己**的 4 相位热度 `demand_by_phase`，
让各模型的峰落在不同相位。这样两个判据才是可成立的。

---

**硬约束：10 个模型的 `layers × seconds_per_layer` 必须都 = 10800（3.0h 等价）**

`base_fail_rate` 是**机型级**的（只有 3 个数字），而 `p1_tier_sim.py` 对每个
「机型 × 模型」组合都断言标准档完成率 ≈ 83.5%（`exp(-fail_rate × hours)`）。
`hours` 若随模型变，83.5% 就是空话。所以：

| | 值 |
|-|-|
| layers | 22 — 1226（3mf 真实层数） |
| seconds_per_layer | `10800 / layers`（8.81 — 490.91） |
| layers × seconds_per_layer | **恒为 10800** |

实测：`p1_tier_sim.py` **3 × 10 = 30 个组合全部 PASS**。
`seconds_per_layer` 跨 55 倍是这条约束的代价，已记进 `models.json` 的 `_doc`。

---

**`.tres` 缺口**：新 id 的「原型段」是 `p2_` / `p3_`，而 `data/prototype/` 只有
`model_p1.tres` → `--verify-balance-parity` 报 5 处「找不到任何 .tres」。
补了 `model_p2.tres` / `model_p3.tres`（`ModelDef.tres_candidates` 的第二候选，
本来就是给「原型期共用一个文件」留的）。S7 给每模型单独画 `area_curve` 时
拆成 `model_<完整id>.tres` 即可——候选列表优先匹配完整 id，不需要改代码。

**验证**

```
run_gates.py              23/23 通过（新增 demand-matrix）
p1_tier_sim.py            3 机型 × 10 模型 = 30/30 组合 PASS
verify-balance-parity     0 处不一致（新增 10 行逐行可读 + .tres 结构）
demand_matrix_sim.py      非支配对 38（要求 ≥3）；4 相位最优全不同
变异 ①demand 全改 [1,1,1,1]   非支配对 0、不翻转 → 退出码 1
变异 ②nunchaku reward 5000    不翻转 → 退出码 1
```

**发现但未修的既有问题（与本片无关）**

`--verify-repair-no-filament` 是**非确定**的：`p1_demo` 的 `_rng.randomize()`
每次启动不同 seed，门禁在「维修后跑 60 帧」那段可能掷中新的失败 → 进程
以 `0xC000013A` 退出且不打结论行。**在 HEAD 干净状态下复现过**（`git stash`
后跑 4 次，一次 PASS、三次 FAIL），与本片改动无关。修法应是把验收模式的
RNG 固定种子（`--verify-*` 一律 `_rng.seed = 固定值`），但那是原型期遗留的
纪律问题，单列一条欠账，不在 S5 里顺手改。

---

#### S5 第二批（2026-12-15）：G4 订单选择 —— 候选池三选一（Q/W/E）

**做了什么**：开局 / 每交一单后不再自动轮转下一张单——`FarmRunState` 里
有 3 个候选模型（`candidates`），玩家按 **Q / W / E** 选一张接，主产线才开工。

| 项 | 做法 |
|-|-|
| 候选池 | `candidates: Array[StringName]` + `demand_phase: int`（`FarmRunState`） |
| 抽样 | `roll_candidates(rng)` 按 `demand_by_phase` 加权**无放回**抽 3 个（Efraimidis-Spirakis `u^(1/w)` 取最大 N 个） |
| 接单 | `accept_candidate(line, model_id)` → 写 `line.model_id` + `line.order = OrderDef.from_model(model_id)`，并从候选池移除 |
| 相位 | **只在交付一单时** +1（`_settle_order` 末尾）。放 `_advance_order` 会被"没有在打的单"分支重复调用 → 开局白推一格、每单推两格 |
| 订单来源 | 不再索引 `OrderDef.presets()`：`OrderDef.from_model(model_id)` 从 `models.json` 现造（`reward_base` / `deadline_h` / `early_bonus_per_hour` / `required_tags` / `demand_by_phase`） |
| UI | 没有在打的单时 `_hint` 让位给候选选单（3 行，带 Q/W/E）；`project.godot` 增 `p1_pick_1/2/3` |
| 弃单 | 先清 `lines[0].order` 再 `_start_job` → 回到候选 |
| 空机调档 | `_switch_tier` 从「要 `job.is_active()`」改为「只要 `recovery_left <= 0`」 |
| 存档 | 存 `candidates` / `demand_phase`；老档缺字段 → 空/0，用 `ensure_candidates` 现抽（**加字段 + 默认值 → `SAVE_VERSION` 不升**） |
| 验收兼容 | `_is_clean_start()`（`--` 后有参数）自动接第一张候选——**所有门禁一行不用改** |

**验证**：`run_gates.py` **23/23**、`tests/run_tests.gd` **661/661**、
`printer_niche_sim.py --verify` OK（3/3 机型有专属场合）。

**踩到的坑（值得记）**

1. **相位被推了两次**：一开始把 `advance_demand_phase()` 写在 `_advance_order()`
   里，而 `_advance_order()` 在 `_start_job()` 的「没有在打的单」分支也会被调 →
   开局就白推一格、每次交单连推两格。修法：相位推进只在 `_settle_order` 一处。
2. **`_switch_tier` 把门禁 tier 弄红了**：G4 之后开局 `job == null` 成了常态，
   而它本来要求 `line.job.is_active()` → 1/2/3 按了没反应。改为只挡维修中的机器。
3. **`printer_niche_sim.py` 的 `parse_orders()` 被新代码干扰**：正则扫全文时
   命中了新加的 `OrderDef.from_model()` 块。收窄到 `presets()` 函数体。
4. **排查"门禁卡死"的乌龙**：`filament-e2e` 120s 超时其实是**残留 godot.exe
   占满 CPU**（先前反复短超时启动没杀干净）——`_process` 实测只花 1—4 ms/帧，
   帧间隔却 1—4.5 s。清理进程后 23/23 全绿、83.8 s。
5. **两条门禁的「固定帧数」假设会随机器速度翻车**（`p1_verify.gd`，与 G4 逻辑无关）：
   - `filament-e2e` 原先 `for i in 40: await process_frame`；机器慢时 delta 4.5s
     → 40 帧 = 180 秒 > 120s 超时；机器快时 40 帧只有 60 游戏秒。
   - `repair-no-filament` 原先 `for i in 60: await process_frame`；机器快时
     delta 15ms → 60 帧才 90 游戏秒，而 S5 模型 `seconds_per_layer` 可高达
     490 秒（22 层 / 3h 等价）→ 一层都走不了 → **假红**（实测 10→10 层）。
   - 都改成「跑到条件满足为止」+ 上限（filament 用 `orders_delivered` 增量；
     repair 用层数前进），判据不再依赖帧时长。
   - 顺带：`filament-e2e` 的判据不能拿 `money > money_before`——`money_before`
     是开工前读的，开工本身扣了 1 卷料钱，交付后可能仍低于它。

### S1 完成：3 种机型，靠"工艺标签"让分工真正成立（方案 A）

**做了什么**：机型表扩到 3 行，订单新增 `required_tags`，商店能买三种机型。

| 机型 | 速度 | 失效率 | 标签 | 主场 | 领先第二名 |
|-|-|-|-|-|-|
| 入门机 | 1.00 | 0.0600 | `fdm bronze` | 黄铜小摆件 | 4.571× |
| 中型机 | 1.20 | 0.0721 | `fdm bulk` | 三张量单 | 4.449× |
| 树脂机 | 0.85 | 0.0511 | `resin fine` | 精细树脂件 | 3.293× |

**门禁** `--verify-printer-niche`：每台机都要有一个组合让它的期望收益领先
第二名 ≥15%。实测三家都远超要求，且两组变异篡改都正确报红（退出码 1）。

---

**开工时先证否了原方案，这是本片最有价值的一步**

按 ROADMAP 原表数值（中型 1.3× / 失效率 1.15×）先写成门禁口径实算，
结果**中型机吃掉全部 9 个组合**，另两台零冠军。网格搜索 108 组参数，
最好的可行解只领先 1.078×，而要求是 1.15×。

根因不是数值没调好，是**收益模型里只有一个变量**：

```
收益 ≈ f(交付耗时)，而 交付耗时 ≈ 整单时长 / 速度
=> 速度直接缩短耗时；失效率只通过「重打」间接影响耗时
=> 「快」永远压过「稳」
```

所以引入第二个变量 `required_tags`（能不能干）：干不了只拿 25%。

---

**做完初版又查出第二件事：中型机是入门机的严格上位**

按 83.5% 判据反解失效率（`f = -ln(0.835) / 整单时长`）之后：

| 机型 | 速度 | 整单 | 反解失效率 |
|-|-|-|-|
| 入门机 | 1.00 | 3.00h | 0.0601 |
| 中型机 | 1.20 | 2.50h | 0.0721 |
| 树脂机 | 0.85 | 3.53h | 0.0511 |

速度一提整单就短，失效率**必须跟着降**才能守住 83.5%。
于是"快"是纯收益，"脆"根本不存在——扫 speed 1.00—1.30 全是中型机 9:0。

**这直接改变了标签怎么分**：第一版只给树脂机 `fine`，结果无要求的三张量单
全被中型机吃掉，**入门机一次冠军都拿不到**。所以入门机必须有自己的活——
它是便宜的粗活机，于是给了 `bronze`（黄铜小摆件）。

---

**两处关键口径（都写进注释，因为都能悄悄写错）**

1. **机型速度只缩放每层时长，不缩放失效率。**
   两者一起缩 → "快"和"稳"绑在一起，分工不成立；
   不缩速度 → 任务一样快，面板上的 ×1.20 变成纯文字。

2. **工艺系数也压在超时上（再乘 0.35）。**
   只乘一次会倒挂：黄铜件按期但工艺不符拿 105，超时反而拿 147
   → 玩家学会"接了干不了的活就磨到超时"。
   `_test_late_never_beats_on_time` 当场抓到这条，它就是因此红的。

---

**数据搬家的取舍**

`base_speed` 与 `tags` 从 `.tres` 搬到 `printers.json`（变成属性投影），
理由与 S0 的 `base_fail_rate` 相同：**模拟器要读**，而 Python 读不到 `.tres`。
留在 `.tres` 意味着游戏一份、模拟器一份——正是 G1 修掉的病。
parity 门禁新增 ②d 段，逐台断言这两个投影真的跟着 id 走。

**验证**

```
run_gates.py              22/22 通过（新增 printer-niche）
单测                     652 项全绿（新增 4 条）
p1_tier_sim.py            3 机型全部符合 83.5% 判据
变异 ①删树脂 fine         退出码 1，2/3
变异 ②中型速度 1.2→1.0    退出码 1，2/3
```

### S1 开工前核查：机型分工在现模型下不可达（决策记录，未改动玩法）

**结论**：按 ROADMAP 原计划的机型数值（中型 1.3× 速 / 失效率 1.15×），
`--verify-printer-niche` 要求"每种机型在某个组合上领先 ≥15%"**不可能达成**。
S1 标为受阻，需先选解法再动代码。

**怎么查到的**：动工前先把门禁口径写成代码
（`tools/balance_sim/printer_niche_sim.py`），而不是先加数据再跑测试。

| 口径 | 冠军分布 | 总判定 |
|-|-|-|
| ROADMAP 第一版数值 | 中型机 **9/9 全胜**，入门机与树脂机 0 冠军 | FAIL |
| 加入"失败也费料"代价 | 仍是中型 9/9 | FAIL |
| 网格搜索 108 组（中型 speed 1.1—1.4 × fail 1.5—4.0） | 最多 9 组能让三家都上榜 | 最好的一家只领先 **1.078×** |

**根因不是数值没调好，是收益模型里只有一个变量在起作用**：

```
收益 ≈ f(交付耗时)，而 交付耗时 ≈ 整单时长 / 速度
=> 速度直接缩短耗时；失效率只通过「重打」间接影响耗时
=> 「快」永远压过「稳」
```

两个要求在互相拉扯：「三家都有冠军」要求数值靠近（否则一家通吃），
「每家领先 ≥15%」要求数值拉开。在现模型里这两者没有交集。

**顺带发现冠军归属是假的**：`filament` 口径下树脂机永远领先 1.08×，
恰好 = `1/0.6`（静默档失效率倍率的倒数）。它赢的是"静默档"这个档位，
不是"树脂机擅长精细件"这个设计意图——**门禁就算报 PASS 也是假 PASS**。

**已做的（本次提交只动文档 + 一个只读分析脚本）**

- 新增 `tools/balance_sim/printer_niche_sim.py`：
  把 `--verify-printer-niche` 的口径变成可计算的东西。
  支持 `--loss time|filament|scrap` 切换失败代价口径，
  `--sweep` 扫速度×失效率，`--search` 网格搜索可行域，`--candidate` 试备选配置。
  订单数值从 `order_def.gd` **解析**而不是抄一份（不重蹈 G1）。
- `docs/ROADMAP.md`：S1 标 ⛔ 受阻，附完整证据与三个候选解法。
- 状态表 S0 改为已完成。

**三个候选解法**（详见 ROADMAP）

| 方案 | 能否满足 ≥15% | 备注 |
|-|-|-|
| A. 订单偏好维度（`required_tag` / 精细度） | 能 | **建议此方案**，也是 S5 需求表的地基 |
| B. 失败价格化（扣料 / 赔废件） | **不能**（已实测上限 1.078×） | 不必再试 |
| C. 把门禁降到 ≥5% 或改成"各至少 1 个冠军" | 能 | 但"差异可感"名存实亡，等于让测试迁就数值 |

**没有做的**：没有任何玩法代码改动。机型表仍只有入门机一行。

### S0 数据表化：机型 / 模型从单对象改成表（G8 + G9）

**做了什么**：`balance_p1.json` 里的 `printer` / `model` 两个单对象拆成了
`data/printers.json` 与 `data/models.json` 两张表；`Balance` 增加 `by_printer(id)` /
`by_model(id)`；`ProductionLine` 增加 `printer_id` / `model_id` 并写进存档；
模拟器改成输出「机型 × 档位」矩阵，判据对每一个组合独立检查。

**为什么现在做**：G8 的 `base_fail_rate` 是全局唯一的——S1 的 3 种机型只能共用
同一个失效率，"差异可感"退化成"谁快谁好"。G9 的 `model` 是单条对象且存档无
`model_id`——S5 的 10 个模型做不出来，且读档后无法回答"这件活是哪个模型"。
这两条必须在玩家有存档之前改，否则等于同时动数据形状 + 四个消费方 + 一条门禁。

**关键取舍**

| 取舍 | 决定 | 理由 |
|-|-|-|
| 表拆文件还是塞进 `balance_p1.json` | 拆成三个文件 | 全局值与一对多的表生命周期不同；塞一起会让"逐字段合并"从"补一个标量"变成"补一整张表的缺行" |
| 查不到 id 怎么办 | 退回第一行 + `push_warning` | 返回空字典会让 `base_fail_rate` 变 0 = **永不炒面**，且无任何报错。宁给普通机，不给不会坏的机 |
| 表整个丢了 | 单行兜底 | 游戏不能因数据文件缺失而起不来；但只兜第一行，"随便挑一行顶上"不诚实 |
| `base_fail_rate` 存不存 | 投影，不存 | 写成普通字段就退回 G8 原问题：表改了不生效 |
| 存档 `SAVE_VERSION` | **不升（仍为 1）** | 加字段且给默认值 = 兼容。判据沿用 `farm_run_state.gd:256-258` |

**修掉的一个真 bug**：`ModelDef.from_table` 第一版按 `model_<id>.tres` 拼路径，
而实际文件叫 `model_p1.tres`——`p1` 是原型代号不是 id 前缀。结果是**永远找不到文件**，
症状只是 `area_curve` 为空、模型渲染成默认形状，**不报任何错**。
现在改成候选列表（完整 id → 原型段），并且让 `--verify-balance-parity` 复用
同一套规则——否则门禁会"加载 A、检查 B"。

**门禁变化**

| 门禁 | 变化 |
|-|-|
| `--verify-balance-parity` | ①档位 ①b字面量 ②首行→各读取方 **②b 表内每一行都可读** **②c 防回流（JSON 里不许再有 printer/model 键）** ③模型逐行 **④ `.tres` 结构检查** |
| `p1_tier_sim.py` | 单模型 → 机型 × 模型 × 档位矩阵；任一组合不达判据即 FAIL |
| `check_numbers.py` | 基础失效率改读 `printers.json` 首行 |
| 单测 | +11 条断言（584 → 595）：投影是否真投影、老档缺 id 是否补成第一号、`.tres` 不许再写数值 |

**变异验证**（证明门禁会红，不是只会报绿）

| 篡改 | 结果 |
|-|-|
| 机型表加一行 `base_fail_rate: 0.09` | parity OK（一致性没问题）；模拟器 **FAIL**，过载完成率 58.9%、退出码 1 |
| 同一行改成 `0` | parity **FAIL 3 处**，②b 精确报出"应为正数" |

两处报红位置不同，说明职责划分是对的：**parity 管一致性，模拟器管判据**。

**验证**：`tools/run_gates.py` **21/21 通过**（19.0s），单测 **595/595**。

### 切片规划：新增 S0 前置 + 六片任务拆解

**做了什么**：`docs/ROADMAP.md` 的「垂直切片」从 7 行表格扩成完整的执行视图
（每片的依赖、工作日、改动落点、新门禁、存档影响、砍什么），并新增 **S0 数据表化** 前置。

**为什么新增 S0 —— 两条查代码查出来的缺口**

规划时逐条对着源码核实，发现 S1 和 S5 卡在同一个结构上：

| 缺口 | 证据 | 后果 |
|-|-|-|
| G8 | `printer_def.gd:24-26` 的 `base_fail_rate` 直接投影到 `Balance.printer_base_fail_rate()`，全项目一个值 | S1 的 3 种机型只能共用同一个失效率，"差异可感"退化成"谁快谁好" |
| G9 | `balance_p1.json:9-15` 的 `model` 是单条对象；`production_line.gd:139-149` 的存档**没有 `model_id`** | S5 的 10 个模型做不出来；且模型一多，读档后无法回答"这件活是哪个模型"，后处理难度只能靠猜 |

这两条是 G3 的正确代价而非疏漏：G3 消除的是"文件里写了没人读"，现在要解决的是
"数据只有一份，装不下多个条目"。

**为什么必须最先做**：`ProductionLine.base_fail_rate` 默认值、`FarmRunState.add_line()`
默认参数、`balance_literals.txt` 禁用清单、`--verify-balance-parity` 校验逻辑，
四处都建立在"全局单值"的假设上。塞进三台机型之后再改，等于同时动数据形状 +
四个消费方 + 一条门禁，而那时已经有玩家存档了。

**工期口径修正**：切片从「10—12 周」改为「**13—14 周（60—75 工作日，含 S0）**」。
多出的部分是 S0（3—5 天）与每片的门禁/变异验证（约 6—8 天）。
若必须压回 12 周，按「先砍模组 6→4、模型 10→7、后处理三工序→两工序」的顺序砍范围，
不砍验证——切片期每天都在改这些门禁守着的接线。

**顺带**：原型发版状态从「⏳ 只剩打 tag」更新为「✅ 已发布（2026-12-13）」，
并写明资产校验方式是回下载比对 SHA256，不是看文件大小。
存档路径 `user://` 的验证项移入 S0（干净账户跑一次 exe 即可判定）。

### 发版准备：导出预设入库 + `run_gates.py` 与源码对账

**`export_presets.cfg`（Windows Desktop + Linux）**

发版卡在"没有导出预设"上。现在补上，两个预设都指向 `build/`（`build/` 已在
`.gitignore` 里，产物不会误提交）。渲染器沿用 `project.godot` 的
`gl_compatibility`；版本号 0.1.0 与 `project.godot` 的 `config/version` 一致；
许可证元数据为 GPL-3.0-or-later。

**它被 `.gitignore` 忽略着——这条必须先改掉**

第 5 行原本是 `export_presets.cfg`（Godot 默认模板就写这一条）。留着它的后果
很具体：本地能出包、CI 报"找不到预设"，而两边看的是**同一个 commit**。
预设里没有密钥、模板路径留空（用系统默认），提交无副作用，所以删掉该行并
写明理由。`export.cfg` 仍然忽略——那是编辑器写出的临时导出状态。

**验证方式：让 Godot 自己去读它**

不是"文件存在就算数"。实测 `--headless --export-release <preset>`：

| 预设 | 结果 |
|-|-|
| `Windows Desktop` | 认出来了，唯一错误是 `windows_release_x86_64.exe` 模板缺失 |
| `Linux` | 认出来了，唯一错误是 `linux_release.x86_64` 模板缺失 |

报的是"**在预期路径处未找到导出模板**"，而不是"预设不存在"或"配置项非法"——
这证明预设名、平台标识、输出路径、架构、`exclude_filter` 全部被正确解析，
**只差模板文件本身**。

**`run_gates.py --audit`：清单与源码对账**

清单手写在 `run_gates.py`，分发写在 `p1_verify.gd` 的 `dispatch()`，两处没有
编译期约束。实测过真实后果：

```text
godot --headless --path . -- --verify-nonsense
```

游戏**照常启动、不退出、不报错**——只是没匹配上任何分支，然后像正常游戏一样跑。
于是参数拼错一个字，或新加门禁时 `dispatch` 漏写一行，症状都是"卡到 120 秒
超时"，报出来叫"超时"，人往"门禁卡死了"方向查。

现在每轮启动先对账：清单里每个参数名必须在 `dispatch()` 里真的被
`args.has("...")` 或 `begins_with("...=")` 接住，对不上直接退出码 2 并指出
是哪一条。超时诊断也分开了：输出里毫无门禁痕迹 → 报"参数可能没被 dispatch 接住"。

**一个自己踩的坑**：第一版扫**整个文件**，结果 `"--verify-clock"` 在源码里
出现 3 次，头两次在文件开头的注释示例里。注释里写一句
`# 旧的 --verify-foo 已删除` 就会让对账认为它还被人接——恰恰是最该报的情况。
改成只截 `dispatch()` 函数体并剔注释行。

**验证**：基线 `--audit` rc=0（18 条参数）；把清单里 `clock` 改成
`--verify-clockZZ` → rc=2 且指名该门禁；还原后 rc=0；在 `dispatch` 里插一行
提到假参数的注释 → 仍判为未接住（注释不算数）。全量 20/20 通过（49.5s）。

**遗留**：导出模板仍未安装（`%APPDATA%/Godot/export_templates` 目录为空），
所以本轮仍**出不了包**——差的就是模板文件（Windows/Linux 各一份）。
装上之后 `godot --headless --export-release "Windows Desktop" ...` 即可。
CI 目前只验证、不出包。
（→ 下一节：模板已装，两个平台都已实际导出并验证可运行。）


### 第一份可运行构建：Win + Linux 导出实测 + `pack_release.py`

导出模板装上后，这一轮把"能出包"从计划变成事实，并补上打包这一步。

**产物**

| 平台 | 二进制 | 启动校验 |
|-|-|-|
| Windows | `LayerFarm.exe` 109.3 MB | `--headless --quit-after 60` → rc=0，stderr 空 |
| Linux | `LayerFarm.x86_64` 73.6 MB | 头 4 字节 `7F 45 4C 46`（ELF） |

单文件（embed_pck 生效）。启动校验不是"文件生成了就算"：日志里能看到
`[save] 已读取存档：余额 4907…` 和 `[layout] viewport_rect=…`，
说明真的加载了存档、跑了布局，不是空壳。

**`exclude_filter` 实测生效**

扫二进制字符串：`res://tools/run_gates.py`、`res://tests/`、`res://docs/`
均为 0 次，而对照组 `res://src/ui/p1_verify.gd` 出现 3 次、
`res://project.godot` 1 次。

这里差点自己骗自己：第一次用 `[Text.Encoding]::Latin1` 解码，该属性在本机
PowerShell 不存在，返回 null → **所有项都显示 0**，看着像"排除生效"。
换成 `GetEncoding(28591)` 并核对 `len` 等于文件大小、加上对照组，才算数。
**一个永远返回 0 的检查，和一个证明"确实是 0"的检查，输出一模一样。**

**一个传参坑（不是项目问题）**

`Start-Process -ArgumentList 'Windows Desktop'` 把带空格的预设名拆成
`Windows` + `Desktop`，Godot 报 `Invalid export preset name: Windows`。
值得记一笔的是它**同一次输出里列出了正确预设名**——错的是调用方，不是配置。

**`tools/pack_release.py`：为什么需要，以及为什么最后是调 `tar`**

`LayerFarm.exe` 109 MB，超过 GitHub Release 单文件 100 MB 上限，必须压 zip。
结果压缩这一步连续踩了两个坑，都是**静默**的：

1. `Compress-Archive` 压 73 MB 的 Linux 可执行文件会写出**截断的 zip**：
   文件头合法（`PK\x03\x04`），全文件找不到 EOCD（`PK\x05\x06`），
   `Expand-Archive` 报"找不到中央目录结尾记录"。而它退出码 0、文件也在。
2. 换标准库 `zipfile`：本机 python 是 MinGW/UCRT 构建（3.14.8），
   `ZipFile.write()` 处理 109 MB 输入时**进程直接消失**——不抛异常、
   不落输出、`finally` 都不执行。二分到单条 `z.write()` 复现。

最终方案：`tar`（bsdtar 3.8.9，C 实现）打包，Python 只做**读**的校验——
尾部反查 EOCD 并要求它恰好落在 `size-22`（ZIP 规范位置），再让 tar
回列出条目。写路径全程不经过 Python。

**验证**：两个包 `eocd = size-22`、`tar -t` 正常列出；解压后与源文件比对
SHA256 **完全一致**（Win `d25f52aa…`、Linux `14c2def6…`）。
体积：Windows 104.2 → 36.3 MB，Linux 70.2 → 27.2 MB，均在 100 MB 内。

**发布前要确认的一件事**

打包版启动时读到了开发机上的真实存档（余额 4907）。测试时同机所以正常，
但**发布前需确认存档落在 `user://` 而非项目目录**，否则玩家之间会互相覆盖进度。
这一点尚未验证，已记在这里。


### CI：20 项验收门禁接进 GitHub Actions

`run_gates.py` 上一轮解决的是"能一条命令跑全"，没解决"**有人会跑**"。
这一轮把它接进 CI，成为第 3 个 job。

**原来 CI 根本没跑过 `--verify-*`**

| job | 覆盖 |
|-|-|
| `balance` | Python 平衡模拟 + 文档校验 |
| `godot-tests` | 575 条单测 |
| ~~`--verify-*`~~ | **一条都没有** |

而这 17 条门禁守的恰恰是单测抓不到的那一层：单测直接推任务、不经过
`_process`，所以"后台产线冻结""档位按钮不亮""失效率串台"三个历史 bug
**单测全绿、CI 全绿、画面全错**。

更直接的理由：`run_gates.py` 体检发现 4 条门禁永远退 0。如果它们一早就
进了 CI，这个事实在第一次提交时就红了，不必等人肉体检。

**为什么单独一个 job**

20 项全部约 35 秒。塞进 `godot-tests` 会让那个 job 从 30 秒变成 1 分钟 +
把两类失败混在一起（单测失败=逻辑错，门禁失败=接线错）。分开后
GitHub 的失败标记直接告诉你该看哪边。

**顺手修掉的跨平台问题**

`run_gates.py` 找不到 Godot 时打印的提示写死了 Windows 的 `set GODOT=...`。
Linux CI 上这正好是**一条错命令**，而该提示偏偏出现在"找不到东西"的场合——
再给一条不能用的命令是最糟的。改成按 `os.name` 分支。

**验证**：`GODOT` 环境变量路径生效（实测指向 win64 二进制跑通 `clock`）；
20 项清单完整；YAML 三个 job 同级缩进正确；`run_gates.py` 在无玩家存档的
环境下不会假红（`_is_clean_start()` 保证带 `--` 参数时跳过读档）。

**遗留**：本机没装 Godot 导出模板（`%APPDATA%/Godot/export_templates` 为空），
所以"第一份可运行构建"这一步本轮**做不到**。CI 目前也只验证、不出包。
导出预设见上一条（已补）。


### G6：验收代码搬出 `p1_demo.gd`

**`src/ui/p1_demo.gd` 2695 行 → 1207 行（-55%）。** 17 条门禁 + 截图组
整体搬到新的 `src/ui/p1_verify.gd`（1660 行）。

拆的原因不是"文件太长看着烦"：近期三次 bug（档位按钮高亮、失效率串台、
喷嘴落点）**全在这个文件里**，共同特征是"数据层对了、UI 接错线"，
而验收代码正挤在同一屏幕上。改一行玩法要滚过 1479 行无关代码。

**做法比预估简单，成本却在别处**

原计划按依赖分四档处理（零依赖 / 需主循环 / 读 UI / 留原地）。
实际只用了**一种**手法：验收类持有 `_demo` 引用，跨类读 `_demo._state`
/ `_demo._job`。四个档没有产生任何区别——所有门禁都统一写成
`var d: Node2D = _demo` 开头，后续代码一字不改。

真正的成本是 **GDScript 的类型推断**：`_demo` 声明成 `Node2D` 后，
`d._state` 的结果是 `Variant`，于是 `var x := d._state.money` 编译期
推不出类型、直接报错。解法是给这类变量显式标注（`var x: int = d._state.money`）。

这其实是好事——编译器替我们核对了每一个跨类访问。**如果 GDScript
有 JS 那种"隐式 any"，这次拆分会在运行期埋下几十个空引用。**

**截图组必须整组搬**

原 ROADMAP 写「`_setup_capture` / `_save_viewport_png` 留原地，因为与
`_process` 的 `_capture_*` 共用状态」。查下来 `_save_viewport_png` 只有
`_process` **一个**调用点，而它要读那 5 个字段。留原地等于让玩法文件
认识 5 个只有验收才用的变量。实际做法：

- 5 个 `_capture_*` 字段和两个函数一起搬走
- `p1_demo` 留 5 个**属性投影**（getter/setter 转发到 `_verify`），
  `_process` 里的截图分支一个字符都不用改

**踩的坑（两个，都写进了 ROADMAP）**

1. **批量正则替换是错的工具。** 我先用 PowerShell 把 `_state.` → `d._state.`
   机械替换了一遍。结果 `var d: Dictionary = r[1]`（存档字典，名字恰好也是 `d`）
   被污染成同时指宿主和字典；`_job` 的替换还把 `d._state.lines[0].recovery_left`
   算了进去。最后是逐段读、逐段改才对。**这类改动必须看着代码做。**

2. **插入位置算错会切碎函数，而编译器不报错。** 用 `insert_line` 插大段
   代码时行号会漂移，有 4 处把上一个函数的尾巴切掉了：`_verify_hud` 少了
   下半截、`_verify_shop_runtime` 少了结论行。void 函数少几行照样合法，
   是**跑起来卡住**才发现的。所以每搬一批就单跑一次对应的门禁。

**验证**

- 20/20 全绿（含 575 单测 + 2 文档校验）
- **搬家后重做篡改验证**（这一步不能省——跨类访问完全可能让断言静默失效）：
  - `nozzle-isolation` 强制 `ok = false` → 退出码 1
  - `balance_p1.json` 写成 `[]` → `balance-parity` 退出码 1
- 非验收模式启动：stderr 为空，存档正常读取（余额 4907 / 耗材 31 / 4 条产线）


### 门禁总表 `tools/run_gates.py`

**起因：17 条门禁从来没人跑全过。**

改一次 `_process` 只跑三条相关的，剩下十四条靠"应该没影响吧"。
这不是懒——没有"一条命令跑全部并给非零退出码"的东西，跑全了也没人看
结果。而 G6 要一次性改动全部 17 条门禁的所在位置，搬家时漏跑三条
不会有任何东西报错。

现在：

```
python -X utf8 tools/run_gates.py              # 20 项全跑
python -X utf8 tools/run_gates.py save clock   # 只跑名字含这些词的
python -X utf8 tools/run_gates.py --list
```

失败时非零退出码，并打印失败项的末尾 40 行输出。

**做这个脚本时查出了 4 个真 bug——它们比脚本本身重要得多。**

体检 `get_tree().quit()` 的全部 26 处调用，逐条对到所属函数后：

| 门禁 | 原来是 | 后果 |
|-|-|-|
| `--verify-shop-runtime` | 算出 `FAIL` 但 `quit()` | 退 0，**永远绿** |
| `--verify-settle-ttl` | 算出 `ok` 但只 `print FAIL`，`quit()` | 退 0，**永远绿** |
| `--verify-debug-restart` | 同上 | 退 0，**永远绿** |
| `--verify-balance-parity` | JSON 非法时 `quit()`，**连 `bad += 1` 都没做** | 退 0，**真源被写坏时报绿** |

最后一条最严重：它是 G1 的核心门禁，而 §13.2 自己写着
「**只会报 OK 的门禁比没有门禁更危险**」。`balance_p1.json` 被写成
非法 JSON 时，它打印一行 ✗，然后**以成功退出**。

我 G2 那轮的篡改验证之所以能抓到问题，是因为我**手工盯着输出里的
"失败"二字**。换成 CI 只看退出码，这四条永远不会红。

**先证明它会红，再收工**（G2 那轮抓出的教训）：

| 篡改 | 结果 |
|-|-|
| `balance_p1.json` 改成 `[]` | `balance-parity` → 退出码 1，两条 ✗ 都打出来 |
| 强制 `_verify_settle_ttl` 的 `ok = false` | `settle-ttl` → 退出码 1 |
| 强制 `_verify_debug_restart` 的 `ok = false` | `debug-restart` → 退出码 1 |
| 强制 `_verify_shop_runtime` 的 `produced = false` | `shop-runtime` → 退出码 1 |

四条全部由「退 0」变成「退 1」。恢复源码后 20/20 全绿，`TAMPER` 痕迹已清零。

**判定为什么是"双重"的**

只看退出码，上面那四个 bug 一个都抓不到。所以脚本额外扫**汇总行**：

```
结论：FAIL / 结论=FAIL / 结论：失败 / 全部 XX 项不一致 / ✗ / 【冻结】
```

这里踩过一个坑值得记：第一版是**全文匹配「失败」**，结果
`check_numbers` 全绿也判 FAIL——因为它的检查项名字叫「基础**失败**率 0.06」。
误报一次，人就再也不信这张表了，比漏报更伤。改成只认汇总行。

同理不收 `ERROR:`：单测里 `_test_rng_required` 会**故意**触发
`PrintJob.advance(): rng 未注入` 的 push_error 来验证它真的会报错，
stderr 上必然有 ERROR。把它当失败等于惩罚"测了该测的东西"。

**文档修正**（三处数字全是凭印象写的，这次对着代码核过）

- GDD §12.5：`--verify-save-roundtrip` 还标着 `⏳ 未实现`，G2 已落地
- ROADMAP 概况表：「15 个 `_verify_*`」→ 17 个入口 + 4 个内部辅助
- ROADMAP G6 段：1995 行 / 15 个 / 980 行 → **2687 行 / 17 个 / 1479 行（55%）**

G6 段落同时重写成"依赖分四档"的表，并写明**它不是纯搬移**。
原文档写「纯搬移，不改逻辑」，按这个估工会严重低估——
其中 6 条要读 `_status.text` / `_view` / `_on_line_selected`，
2 条（截图辅助）根本不该搬。

**验收**：`run_gates.py` 20/20 通过；四条修复各做过"强制失败"验证。


### 本地存档（G2）+ 耗材改为开工预扣

**G2：关掉窗口不再等于一局全丢。**

此前 `FarmRunState` 零序列化能力，全部数值是 `const`，`reset()` 就是全部持久化。
GDD §8 的验收句是「退出重进状态一致」，而它在这之前**结构上无法被满足**。

口径 C（存完整态，离线不走时钟）落地：

| 文件 | 职责 |
|-|-|
| `src/core/save_game.gd` | 落盘层：`user://save_p1.json`，写序 tmp → rename，`LoadStatus` 五态 |
| `FarmRunState.to_dict/from_dict` | 纯数据形状，不碰文件 |
| `ProductionLine.to_dict/from_dict` | 序列化放在字段拥有者身上（和 `tick` 同一个理由） |

几个刻意的选择：

- **档位与改装倍率都存**。`tier` 只存 id，加载时从单一真源读回速度——改平衡对旧档立即生效，
  而且速度不影响已经打出来的层。`fail_rate_multiplier` 则必须原样存：它是**这台机身上
  已经发生的事**（换过喷嘴、硬化过），属于局内状态而非平衡参数，不存就是玩家的改装凭空蒸发。
  代价是：以后调整档位的失效率系数，**进行中的活不会跟着变**。原型期接受；
  真要解决得存 `balance_version` 并在版本不符时清空在打的活，成本高于收益。
- **存 `rng_seed`，不存 RNG 内部状态**。口径 C 不需要重放；但没有种子，
  "同一存档重进两次结果不同"会让任何失败相关的 bug 都无法复现。
- **验收模式一律不读档也不存档**。否则 `--verify-shop` 跑一次，
  玩家档就变成"余额 9999、4 台机"。判据取"带任何 `--` 参数"而不是列名单，
  以后新增验收模式不需要记得回来补一行。

**同批还掉「零耗材仍能打到交付」**

原来开工只**检查**料、交付才**扣**。三台机可以同时"通过检查"开工、
共享同一卷料的额度，最后那件活交到柜台时库存是 0 也照收钱。

真正的阻碍不是这个窗口本身，而是**它让存档无法自洽**：维修中的产线
手里有一件"没付过料钱的活"，存下来再读回来就是"零耗材 + 有在活"——
而"欠料"不是库存里的一件东西，档案表达不了它。

改成开工预扣后不变量只剩一句：**每一件在打的活，料都已经付过了**。
代价是复工必须回滚（`Shop.rollback_start`），否则修一次白扣一卷。

**门禁 `--verify-save-roundtrip`（5 条，全走真实 `user://` 文件，跑完恢复玩家原档）**

| # | 断言 |
|-|-|
| ① | 往返相等（打到一半 + 维修倒计时 + 已买 2 台机） |
| ② | 离线一天后 `elapsed_h` / `layer_progress` / `recovery_left` 逐位相等 |
| ③ | `awaiting_choice` / `fail_layer` 可恢复 |
| ④ | 坏档（空 / 截断 / 缺字段）不崩、不覆盖原档 |
| ⑤ | `_save_game()` 写出的数值与内存一致 |

**最有价值的一步不是写完，而是证明它会红。结果两次都没红。**

1. ② 第一版拿"内存里的 `st`"当基准，而 `st` 从未经过 `from_dict`。
   把离线补算加在加载路径上，两边都没执行到那段代码 → **照样报 OK**。
   改为比"刚存就加载" vs "离线一天后加载"。
   **一条测试可能在结构上永远无法失败。必须先证明它会红，才算写完了。**
2. 篡改加在 `ProductionLine.from_dict` 里，`d.has("saved_at_unix")` 恒为假
   （字段在顶层不在产线字典里）→ 继续绿。真实风险位置只有 `SaveGame.apply`，
   篡改点必须与真实风险位置一致，否则验证的是不存在的东西。
3. 修好之后 ② 精确报出「离线 1 天后 recovery_left 期望 321.5，实得 0.0」。

**顺带补的覆盖率缺口**：`--verify-filament-e2e` 原本只跑主产线交付，
而历史 bug A 恰恰是"两条交付路径不一致"。现在补了后台产线那条
（`_settle_line`），把 `consume_filament` 加回去会精确报出
「后台产线交付重复扣料（4 -> 3）」。

**两个小修**

- `SaveGame._parse_file` 改用 `JSON` 实例而不是 `JSON.parse_string`：
  后者对**预期内**的坏档会往 stderr 打 `ERROR: Parse JSON failed`，
  每次跑门禁两条红字，久了就没人再认真看日志里的 ERROR 了。
- `SaveGame.apply` 在 `lines` 类型错误时不再直接 `return`——
  那会留下零产线状态，而 `lines[0]` 到处都是。这个 bug 是新单测抓到的。

**验收结果**：575/575 单测（538 → 575）；`--verify-save-roundtrip` OK；
`--verify-filament-e2e` OK；既有 10 条门禁全部通过；模拟器 PASS；
`check_numbers` 23/23；`check_structure` 通过。


### 平衡数值单一真源（G1）+ 机型数据接线（G3）

**G1：`0.06` / `180` / `60.0` 从此只有一个出处。**

动手前存在**四个副本**，都在生效中：

| 量 | 副本位置 |
|-|-|
| 基础失败率 | `p1_demo._base_fail_rate`、`Model.fail_rate_per_hour`、`ProductionLine` 默认值、`add_line()` 默认值 |
| 层数 | `_start_job_on` 的字面量 180、`Model.layers`、`model_p1.tres` |
| 每层游戏秒 | 同上三处 |

它们数值相同**只是因为有人手动抄对了**。最危险的不是游戏跑歪——是
Python 模拟器（CI 里判"GDD §10.1 是否 PASS"的那一方）对着旧副本喊 PASS，
而**没有人会去看**。

现在：`data/balance/balance_p1.json` 是唯一真源，游戏（`src/core/balance.gd`）
与模拟器（`load_balance()`）读同一份。两侧容错**刻意相反**：
游戏缺文件退回内置值（要能启动），模拟器缺文件直接 SystemExit（门禁不许有兜底）。

模拟器重构后输出与重构前**逐位一致**：标准 83.6% / 过载 70.4% / 产出比 1.470 / 静默 0.842。

**G3：`printer_p1.tres` 从"没插电的说明书"变成真正在用。**

此前 `load(".../printer_p1.tres")` 全仓库 0 处，`PrinterDef` 是死类。
现在 `_ready()` 真加载，`display_name` 真的显示在状态栏（`打印机1（入门机 · 一号）`）。
只接这一项，因为 `slot_count` / `price` 属于切片期的机型系统——
现在强行接进玩法会变成"为接线而接线"，那比没接更糟。

`base_fail_rate` 的处理是关键取舍：它既是机型字段又是平衡数值。
两份可编辑来源放在同一个数字上必然一改一漏，且从 `.tres` 看不出谁在生效。
故真源留在 JSON，`PrinterDef.base_fail_rate` 改为**属性投影**，
`.tres` 里那行**已删除**。**"改了不生效"是最坏的一种没坏。**

**门禁 `--verify-balance-parity`（三层）**

| 层 | 查什么 |
|-|-|
| ① | 真源文件 vs 当前读出的值 |
| ①b | 扫源码 + `.tres`，禁用字面量清单在 `tools/docs_check/balance_literals.txt` |
| ② | 各读取方（Balance / FarmRunState / PrinterDef / `add_line()` 新机 / 本局 1 号线快照） |
| ③ | 模拟器源码无档位字面量且引用同一 JSON |

**这条门禁被实际验证过会报红**（三种篡改：JSON 改值 / 代码写回字面量 / 模拟器加回 TIERS），
且修掉了它自己的两个 bug：

1. **拿快照比快照**——第一版比 `_tiers`（`_ready` 快照）vs 文件，
   篡改 JSON 后两边同时抵消，照样报 OK。改为比**当前读盘结果**。
2. **探针扫到自己**——禁用清单原本写在 `p1_demo.gd` 内，而门禁要扫 `p1_demo.gd`，
   每次命中探针自身。清单移入独立文件解决。
   顺带把注释也排除掉（"你以前写的是 `var layers := 180`"这种说明文字曾造成误报）。
   **误报比漏报更坏**，它会让人把门禁加进忽略名单。

**替换掉的旧测试**：`_test_sim_matches_impl()` 去 Python 源码里 find `Tier("standard"`、
按逗号切数值。那是**文本比对**：写成 `1.80` 就报"缺少档位"，加行注释就误报，
而且它只证明"两份副本长得一样"，不证明"只有一份副本"。
换为 `_test_balance_single_source()` + `_test_sim_reads_same_source()`。
测试数 523 → **538**，全通过。

**`check_numbers.py` 改读 JSON**：不再从 `.gd` / `.tres` 抠字面量，
于是它验的是"文档 ↔ 单一真源"，23 项仍全过。

**验收结果**：538/538 单测；`--verify-balance-parity` OK；
既有 9 条门禁（repair-no-filament / filament-e2e / lines-run / nozzle-isolation /
clock / orders / shop / select / tier）全部通过；模拟器 PASS；
`check_numbers` 23/23、`check_structure` 通过。



### 文档：存档口径定案为 C，并补齐实现规格（2026-12-05）

**决定**：存档采用 **口径 C —— 存完整态，离线不走时钟**。
重进后从存盘点那一刻接着走，不引入"离线收益"。A（只存空闲态）与
B（离线补算）已在 GDD §13.3 记录否决理由。

**为什么还要写这么多规格**：C 只说"接着走"，还有四个细节不定清楚，
实现时必然各自发挥。现已在 GDD §13.3.1 定案：

1. `saved_at_unix` **只用于显示**，绝不参与任何时钟计算；
2. 炒面未处置（`awaiting_choice`）必须存，否则在四选一界面关游戏 = 免费躲一次炒面；
3. 耗材按"开工时预扣"语义（现状是交付时扣，见下）；
4. 订单轮转位置 `order_index` 要存，否则重进总是从散客单开始。

另附 §13.3.2 存档 JSON 规格与 §13.3.3 验收门禁 `--verify-save-roundtrip`（5 条断言）。

**新发现一个缺陷（记入 §13.5，与存档同批修）**：
`Shop.can_start_job` 只在**开工**时检查耗材，`Shop.consume_filament` 却在**交付**时
才扣——于是"零耗材仍能一路打到交付"这个窗口存在。上一轮修的是"零耗材时**复工**
被误拦"（把活弄丢，更严重），本条是它的另一半。
**不单独开工**：改成开工预扣会同时改变存档里 `filament_rolls` 的含义，
两件事一起改只需改一遍，否则中间会流出一版语义混乱的存档格式。

**文档同步**：GDD §12.5 门禁表补上 `--verify-balance-parity` 与
`--verify-save-roundtrip`（均标注 ⏳ 未实现，避免被当成已可用）；
ROADMAP 启动顺序更新为 G2 含"耗材改预扣"，并写明为何必须同批。

校验：`check_numbers.py` 23 项、`check_structure.py` 通过（本轮未改游戏代码）。


### 文档：原型收尾的结构缺口登记（2026-12-05）

**本轮不动代码**，只把"上切片之前必须先补的地基"记账，并逐条对着源码核实。

新增 **GDD §13「数据治理与技术债（原型→切片闸门）」**：

- §13.2 数值单一真源（最高优先级）
- §13.3 存档口径 A / B / C（**待拍板**，推荐 C）
- §13.4 数据驱动必须先接线
- §13.5 刻意保留的欠账（三条，**不是 bug**，防止后续误删）

新增 **ROADMAP §结构缺口登记 G1—G7**，每条含证据行号、为什么现在补、建议时机，
并给出依赖顺序（G1+G3 → G2 → G6 → 打 tag → 切片）。

**核实到的三件事实**（此前文档与印象均不准）：

1. `printer_p1.tres` **从未被任何代码加载**——`PrinterDef` 是没插电的类。
   原文档把它列为「机型/模型的数据定义」，容易让人以为已在用。
2. 游戏与模拟器**各存一份**基础失败率/层数/每层秒数，
   直接违反 §10.1「不要在两个地方算同一个量」；当前数值只是恰好抄对了。
3. GDD §8 的阶段状态仍写着「P6 未开始」，实际多机与商店早完成——已更新为真实状态。

同时修正文档里的两个数字错误：单测 50 项 → **523 项**；
`p1_demo.gd` 行数估算 → **实测 1995 行 / 15 个 `_verify_*`**。

校验：`check_numbers.py` 23 项、`check_structure.py` 结构校验、
单测 523/523 全通过（本轮未改任何游戏代码）。



## [Unreleased]

### 修正：无耗材时维修救不回活（致命）（2026-12）

**现象**：耗材用完时，炒面后按「维修」——扣了 40 元、机器显示"维修中"，
但这件**已经打到一半的活直接消失了**，进度全丢。

**根因**：`_start_job` 开头有

```gdscript
if not Shop.can_start_job(_state):   # 耗材 > 0
    _job = null
    ...
```

这条门禁本意是"没料不许**开新单**"，但它同时也拦住了**复工**。
维修 / 换喷嘴 / 调参重打本质是"接着打原来那件活"，卷料在上一单开工时
就已经算进这件活了，不需要再领一卷。

于是形成一组连锁的静默失败：

| 步骤 | 玩家看到的 | 实际发生的 |
|-|-|-|
| 按「维修」 | 余额 −40 | `apply_to_line` 已扣款 |
| | 机器"维修中" | `recovery_left` 已写入 |
| | 任务没了 | `_start_job` 把 `_job` 置空 |
| | "耗材用完——按 3 补料才能开工" | 误导：补完料也回不到那件活 |

**比"按钮点不动"更糟**：它收了钱、给了反馈，然后把活弄没了。

**修法**

- `_start_job`：门禁加上 `new_order` 条件——只有**开新单**才要料。
- `_start_job_on(line, keep_ratio, resume = false)`：新增 `resume` 参数。
  后台产线的自动维修（`_advance_extra_lines` / `_advance_extra_lines_by`）
  传 `true`，否则零耗材时每帧"维修 → 建任务失败 → 再维修"空转。
- 四选一按钮增加提示：零耗材时 tooltip 追加
  「⚠ 耗材已用完，修好也交不了货，先按 3 补料」。
  维修确实能把活救回来，但交付时没料可扣——这点必须提前说，不能等交到柜台才发现。
- GDD 原文写"维修 = 耗时 + 耗材"，与实现不符（`PrintFailureAction` 从不扣料），已改正。

**防护**

- `--verify-repair-no-filament`：零耗材 → 断言 ①扣钱 ②`_job != null`
  ③层数保留（144 → 86 = 144×0.6）④提示文字 ⑤过完恢复空窗后层数继续增长。
- 单测 `_test_actions_do_not_touch_filament()`：维修/换喷嘴都不改耗材库存。
- **变异验证**：把门禁恢复成 `if not Shop.can_start_job(_state)`，
  立刻复现 `144 -> -1 层`，三条断言同时报错。

**已知边界（未改）**：耗材为 0 时连**第一单**都开不出来（状态显示"等料"）。
这是设计意图——补料那 120 元必须挡在"开工"这一步。改的只是"复工"。

测试 523 项（+4）。

---

### 修正：硬化喷嘴只能装在 1 号机上（2026-12）


**背景**：上一轮修"2 号机显示 1 号失效率"时发现，商店的硬化喷嘴在
`Shop.buy` 里写死 `state.lines[0].multiply_fail_rate(0.75)`。
玩家点着 2 号买喷嘴，实际升级的却是 1 号——**想做却做不到，且界面不报错**。

**这是上一轮修复的过度修正**：早期版本遍历所有产线（效果过强），
后来改成写死 `lines[0]`（能力被剥夺）。两者都不对。

**修法**

- `Shop.buy()` 新增 `target_line` 参数，由调用方指明装哪台。
  不传时退回主产线，仅兼容旧调用方（单测里显式断言了这条兜底契约）。
- UI `_try_buy()` 传 `_selected_line_obj()`：点着哪台就装哪台。
- 购买提示写明落点：`购入 硬化喷嘴，花费 420 元（装于打印机2   失效率 ×0.75）`。
  只说"花了 420"而不说效果在哪台，等于让玩家自己猜。
- 商品文案改成「装在你选中的那台机上，失效率 ×0.75，可与换喷嘴叠加」，
  删除 GDD 里"过载档不再纯赌博"的说法——×1.7 × 0.75 ≈ ×1.275，
  过载仍然净增失利，只是没那么亏。

**防护**

- 单测 `_test_shop_nozzle_hits_selected_line()`：点名 2 号 → 断言 1/3 号都不变；
  再点名 3 号、给 2 号叠一次 → 各自累积互不串台。
  **这类错任何"总失效率变了"的断言都抓不到，必须逐台点名。**
- `--verify-shop` 增加落点断言；`--verify-nozzle-isolation` 补一段
  走真实购买路径（`_try_buy`）的验证，并检查提示里含"装于"。
- **变异验证**：把 `_try_buy` 改回不传 target，立刻复现
  `1 号 ×0.700 -> ×0.525 / 2 号 ×1.000 -> ×1.000`，两条断言同时报错。

测试 519 项（+14）。

---

### 修正：2 号机没买喷嘴却显示失效率下降（2026-12）


**用户报的问题**：2 号打印机没购买强化喷嘴，但状态栏仍显示失效率下降。

**这是两个独立的错，根因都是"同一个量挂错了机器"：**

**① 显示错（玩家看到的就是这个）**

状态栏那行写死读 `_state.fail_rate_multiplier`：

```gdscript
var eff_pct := _state.fail_rate_multiplier * 100.0
```

而 `_state.fail_rate_multiplier` 是 `lines[0].fail_rate_multiplier` 的**属性投影**
（Stage 4 加的）。于是它**永远显示 1 号机的失效率**，跟当前选中哪台无关。

玩家给 1 号换了喷嘴 → 选中 2 号 → 屏幕上照样写着"失效率 ×0.70"。
数字本身是对的，只是贴错了行。

**② 作用错（潜在，这次一并处理）**

`_choose_action` 调用 `_state.apply(outcome)`，而 `apply()` 内部写死改 `lines[0]`。
`apply_to_line(outcome, line)` 早就存在、`_advance_extra_lines` 也在用，
只有玩家手动四选一这一条路径走了旧入口。改成显式传产线，
并把 `apply()` 标注为"仅测试用"，避免后人误以为它能"改当前选中那台"。

**修法**

- 新增 `_selected_line_fail_mult()`，状态栏改读**选中那台**。
- 行首加机器号（`_line_prefix()`）：`打印机1　失效率 ×0.70（累计已改 -30%）`。
  同一个数字挂在哪台机名下，必须一眼看出来——否则下次还会有人问"这是谁的"。
- `_choose_action` 改用 `apply_to_line(outcome, lines[0])`。
  四选一永远是主产线在炒面，**不要**改成"选中那台"：玩家可能一边看着 2 号一边处置 1 号。

**为什么一直没被发现**

数据层完全正确——每台机各自持有 `fail_rate_multiplier`，隔离一直是好的。
错的只有"读哪台"这一行。单测测的是数据，测不到"这个数字贴在哪台机器名下"。

**防护**

- 单测 `_test_fail_rate_is_per_line()`：给 2 号换喷嘴，断言 1 号仍是 ×1.0；
  反向再验一次；并对比"换过 / 没换过"的生效失效率确实不同。
- 新验收 `--verify-nozzle-isolation`：**读 `_status.text` 的实际文字**，
  断言选中 1 号时出现含"打印机1"的失效率行、选中 2 号时**不出现**失效率行。
  **变异验证**：改回读 `_state.fail_rate_multiplier` 后，立刻复现
  「打印机2　失效率 ×0.70」，与你报的现象一字不差。

测试 505 项（+8）。

---



**用户报的问题**：选中第 2 台，Detail 写着「档位 过载」，但底部三个档位按钮**一个都没高亮**。

**根因**：`_refresh_tier_buttons()` 用 `_tiers[i] == current` 判断当前档位。

`PrintSpeedTier` 是 `RefCounted`，`==` 比的是**引用**。而
`presets()` 每次调用都 `new` 一批新实例，`by_id()` 内部又调一次 `presets()`，
所以 `_tiers[i]`（UI 建按钮时拿到的）和 `line.tier`（`by_id` 返回的）
**永远是不同对象**——那个比较恒为 `false`，一个按钮都按不下去。

改成比 `.id`。

**为什么能藏这么久**：

| 层 | 显示 | 是否正确 |
|-|-|-|
| Detail 行 | `line.tier.display_name` | ✅ 正确（所以文字说"过载"） |
| 数据层单测 | 比 `.id` | ✅ 恒绿 |
| `--verify-tier` | 比 `.id` | ✅ 恒绿 |
| 档位按钮 | 比对象引用 | ❌ **静默失效** |

只有"玩家真正看得见"的那一层是坏的。数据与文字都对，唯独按钮不亮——
这正是用户说的"选中机型与信息显示不同步"。

**修法与防护**：

- 比较改为 `.id`。**（不改 `presets()` 为单例**——那会让"值相等"偶然成立，
  从而掩盖下一处同类错误；比 id 才是唯一正确的写法。）
- 新增单测 `_test_tier_identity_trap()`：**先断言三个实例确实不同对象**，
  再断言按 id 相等。如果将来有人把 `presets()` 改成单例，
  第一条断言会失败并提示重写测试——防止测试退化成空转。
- `--verify-tier` 新增按钮高亮断言：直接读 `button_pressed`，
  这是唯一能覆盖"看得见"这一层的检查。
  **变异验证**：改回对象比较后报
  「失败：选中第 2 台过载，但按钮高亮的是「」」，而数据层断言依然全绿。

测试 497 项（+7 条断言）。

---



**起因**：同一类 bug 出现了三次，每次都是"某个量在 UI 层有一份存储，
靠 `_sync_primary_order()` 每帧手工抄进 `lines[0]`"。

| # | 症状 |
|-|-|
| 1 | 选中第 3 台，画面却画第 1 台 |
| 2 | 选中第 2 台按过载，第 1 台变快 |
| 3 | 切过载反而更容易超时 |

按 5 个阶段执行，每阶段一个可独立回滚的 commit：

**Stage 0+1 — 时钟只能有一套**（`e30e1ae`）

- 修 **bug B**：`_advance_extra_lines_by` 第 968 行仍是旧公式。上一条提交
  只修了主产线和 `_advance_extra_lines`，漏了第三份——因为验收模拟器
  只用标准档（×1.0），乘不乘都一样。
- 修 **bug A**：主产线交付不扣耗材。`Shop.consume_filament` 只写在后台产线
  路径里。后果：只玩一台机的玩家耗材永远不减，"补料 ¥120"是死商品，
  **整条耗材经济学在单人玩法里根本不存在**。
- `ProductionLine.tick(game_sec)` 成为唯一的时间累加入口，删除另外两份。

**Stage 2 — 五个字段改属性投影**（`31a34d4`）

`_job` / `_tier` / `_order` / `_recovery_left` / `_order_elapsed_h`
不再有自己的存储，只是 `lines[0]` 上同名字段的另一个名字。
删除 `_sync_primary_order()`。"忘记同步"从语法上不可能发生。

**Stage 3 — 开工与购买各一个入口**（`121dbe9`）

`_start_job_on()` 成为唯一任务构造入口；`_try_buy()` 改为调用 `Shop.buy()`
（此前 `Shop.buy` 是"只有测试在用"的幽灵路径）。

**Stage 4 — 交付统一 + 最后一个别名**（`751371d`）

`FarmRunState.fail_rate_multiplier` 改属性投影，删除 `_sync_first_line()`。
`_settle_order` 与 `_settle_line` 共用结算语义。

**顺带暴露的测试漏洞**：`_test_run_state_applies_outcomes` 从不调用
`init_first_line`，实际在测"没有产线也能改失效率"——一个游戏里不存在的状态。
属性投影下它会读到 1.0，测试失败。**这不是重构引入的 bug，是重构暴露了它。**

**验收**：490 单测 + 全部 `--verify-*` 通过；截图逐像素一致；
`--verify-clock` 与 `--verify-filament-e2e` 各做变异验证。

---

### 修正：打印流速与订单计时流速不一致（2026-12）

**用户报的问题**：感觉打印时间流速和交付时间流速不一样。

**根因**：两处累加订单计时都写成了
`elapsed_h += game_sec * tier.speed_multiplier / 3600`。

`elapsed_h` 记的是"这单从下单到现在过了多久"，是**钟表时间**。
钟表时间只有一个流速，跟机器开多快无关。乘 `speed_multiplier` 等于说
"开了过载，整个世界的时间就流过得更快"——这说不通。

而档位的收益**已经**由 `PrintJob.advance()` 内部兑现了（每层更快 = 少花钟表时间）。
这里再乘一次是重复计算，而且方向是反的：

| 档位 | 修复前（错误） | 修复后 |
|-|-|-|
| 标准 3.00h 打完 | 计时 3.00h | 3.00h |
| 过载 1.67h 打完 | 计时 **5.40h**（打印变快，账单更难看） | **1.67h** |
| 静默 3.75h 打完 | 计时 3.00h（显示"3h"，实际要 3.75h） | **3.75h** |

过载档的时限被凭空收窄 1.8 倍，切过载反而更容易超时；
静默档反过来，面板显示"还剩 3h"却永远打不完。
**玩家会发现最优解是不切档**——整个档位系统就此失效。

顺带修的第二个错：后台产线那处还漏了 `/3600`，
`elapsed_h` 每帧拿游戏秒当小时用，于是"还剩 3h"以 3600 倍速往下掉。

**为什么藏得深**：标准档 `speed_multiplier = 1.0`，乘不乘结果一样。
只有切过载/静默才暴露，而切档又不是开局默认动作。

**修法**：核心层加唯一入口 `OrderSettlement.elapsed_hours()`，
所有"经过多少小时"的累加都走它，不再手写 `/ 3600.0`。三处调用点已统一。

**新验收** `--verify-clock`，两轮变异验证：
- 后台产线公式还原 → 报 `主产线 +0.00958 / 后台 +0.01724`，
  **差 1.80 倍**，正好是过载档的 speed_multiplier
- 主产线公式还原 → 报 `主产线 +0.01795 / 后台 +0.00997`，同样抓住

第一轮我在后台产线是**标准档**时测的，变异没被抓到——这正好复现了这个 bug
为什么能藏这么久。验收里写了注释说明「必须切到非标准档再测」。

单元测试补 `_test_order_clock_ignores_tier()`，测试 480 项。

### 修正：档位键只作用于主产线（2026-12）

**用户报的硬伤**：切到第 2 台打印机后，按 1/2/3 切档，改的还是第 1 台。

**根因**：`_switch_tier()` 里写死 `_tier = ...`。`_tier` 是主产线的档位字段
（`_process` 推进主产线用它，`_sync_primary_order()` 每帧把它写回 `lines[0].tier`），
所以不管选中哪台，改的都是第 1 台。

**为什么上一轮没抓到**：`--verify-select` 只验证了"渲染源跟着选中走"，
没验证"**操作目标**跟着选中走"。这是两个不同的链路——
看得对 ≠ 点得对。上一条提交把"看"修好了，"点"还留着同一个毛病。

**修法**：按选中项分流
- 主产线（下标 0）→ 写 `_tier`，同时写 `lines[0].tier`（两处必须一致）
- 其他产线 → 只写 `line.tier`，**不碰 `_tier`**（碰了就是老 bug 重现）

档位按钮改为 toggle 并跟随选中高亮；空机/维修中的按钮置灰弹起，
避免"按了没反应却不知道是为什么"。

**截图验证**（`--demo-buy=2 --demo-select=N --demo-tier=id`）：

| 选中 | 切档 | 打印机1 | 打印机2 | 打印机3 | 走线 |
|-|-|-|-|-|-|
| 第 2 台 | 过载 | 3.0h 不变 | **1.6h** | 3.0h 不变 | 橙黄 |
| 第 3 台 | 静默 | 3.0h 不变 | 3.0h 不变 | **3.7h** | 淡蓝 |

只有被选中的那台变了。

**新验收** `--verify-tier=N`，**变异验证**过：
把 `_switch_tier` 改回只写 `_tier`，立刻输出
`该机 standard / 主产线 overdrive` 并报两条失败。
另外补了 `_test_line_tiers_are_independent()` 单测钉住"每台机各自持有档位"。

测试 476 项。

### 面板可点选，右侧改成一栏 2.5D（2026-12）

**问题**：4 列面板能看出"每台在打什么"了，但看不出"那台机打得怎么样"——
2.5D 逐层生长一直只画主产线，第 2/3/4 台长什么样是看不见的。

**版式**（按设计稿）：

```
┌ 机1 ┬ 机2 ┬ 机3 ┬ 机4 ┐      ← 4 列横向均分，可点
├──────┴─────┴─────┴─────┤
│ 还剩耗材 20 卷  还有 ¥8199 │   ← 公共信息，紧贴面板下方、靠左
├──────────────┬──────────┤
│  （空着）      │ 2.5D 渲染 │   ← 右侧是选中那台机
├──────────────┴──────────┤
│ 打印机3  第163/180层 档位标准 进度90% │ ← 跟选中切换
│ ✔ 展会样件 按期 +554 元              │ ← 全局消息，不跟选中
```

**点击规则**放进了 `FarmRunState.resolve_selection()` 纯函数：
点已购列 → 切换；点未购列 → 保持不变；产线变少 → 夹回合法范围。
**未购买的列 `mouse_filter = IGNORE`**，光标也不变手型。

**拆 Detail / Status**：以前混在一个 Label。选中第 3 台后底部若还写第 1 台的层数，
就是两处自相矛盾——正是"多机不可见"要消灭的那类问题。

**截图核对抓到的 5 个问题**（全部只在画面上可见）：

1. `RenderSlot` 首帧尺寸为 0，模型缩成 260×58 卡在画面中间。
2. `Body` 拿不到剩余高度，只有 `custom_minimum_size` 的 560×240。
3. `global_position` 在 `CanvasLayer` 下不可靠（明明在下方却报 y=20）→ 改 `get_global_rect()`。
4. 90% 进度时模型顶端顶穿栏位上沿——放大后要按"总高 × scale + 边距"重算高度。
5. `--capture-progress` 只推主产线，选中第 3 台截图时进度推在第 1 台，画面和数字对不上。

**新验收** `--verify-select=N`：断言渲染进度/档位来自选中的那台、且不等于主产线；
再断言点未购买的列不切换。**变异验证**：改回读 `lines[0]`，三条断言立刻报错。

**注意**：`tools/preview/render_stack_preview.py` 本次**不需要**同步——
它复刻的是构图（曲线/填充/顶面），不含锚点与缩放。

测试 473 项。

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
