# SPDX-License-Identifier: GPL-3.0-or-later
## 失败处置结果的载体。由 PrintFailureAction.resolve() 产出。
##
## 用独立类而非 Dictionary，是为了让"某个选项到底改了什么"在类型层面
## 就可见——四选一的价值全在这些字段的差异上。
class_name PrintFailureOutcome
extends RefCounted

## 执行后是否继续打同一件（false = 直接开新单）
var continues: bool = false
## 进度保留比例（0 = 从头，1 = 完全保留）
var keep_progress: float = 0.0
## 立即扣款（负数 = 支出）
var money_delta: int = 0
## 对"本机基础失败率"的永久乘数（1 = 不变）
var fail_rate_multiplier: float = 1.0
## 恢复空窗（游戏秒），期间不能推进
var recovery_game_seconds: float = 0.0
## 展示给玩家的一行后果说明
var summary: String = ""
## 是否是一次赌博（需要 RNG 才能 resolve）
var is_gamble: bool = false
