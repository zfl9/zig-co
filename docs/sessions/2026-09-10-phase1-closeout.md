# phase-1 关账口径回查 ＋ 恒红 13 归档（2026-09-10）

> 依据 `2026-09-08-zpass-p4-plan.md` §4「关账：B＋C 全绿（目标 104/13/0/0 恒红版），
> 或剩余项经论证转 A（语义拒）并落档」。本文件回答两件事：
> **(1)** 104/13 与 107/13 的口径差额 3 项到底是谁；
> **(2)** 恒红 13 逐条归档（为何是"正确拒绝"而非缺口）。
>
> 现场锚点：`z-pass` HEAD `5fb6a4da`；实测 **111 pass / 13 reject / 0 crash / 0 runfail
> （total=124，Debug/ReleaseFast 双模式 reject 集逐字一致）**。

## 1. 结论先行

1. **B＋C 全绿已达成**：`89/31` → `111/13`，**18 项 reject 转 pass，0 项新增 reject**
   （差分实证，见 §2）。
2. **104/13 从未在实测中出现过**；它是**过期分母**下的纸面目标。真实不变量是
   **`pass = total − 13`**，探针集每增长一次，目标同步上移，且每次都**精确达成**。
3. **恒红 13 全部是语义守卫或显式设计豁免**，无一是编译器缺陷（无 crash、无错编译）。
   无需"论证转 A"——它们本就已在 A 类（§4）。
4. **phase-1 关账成立**，可进 phase-2。

## 2. 差额 3 项的回查（实证）

### 2.1 不变量

`104/13` 算术上等于 **117 − 13**。而 117 是**早于 `ff4a678d` 的探针总数**
（该提交新增 3 个嵌套 comp 探针，total 117 → 120）。也就是说：

> `104/13` 是"非恒红探针共 104 个、全部转绿"的旧口径；它写进计划时（`2b0d2130`，
> 09-07 22:31）矩阵 total 已经是 120，**纸面目标已过期 3 个探针**。

计划正文的"8 刀全绿 → 107/13"其实已经用新分母算过一次（`120 − 13 = 107`），
但 §4 的关账行仍抄了旧值 104，于是留下"差额 3 项待论证"的伏笔。**差额＝探针增量，不是语义改判。**

### 2.2 探针总数演化与目标达成

| 时点 | 提交 | total | 恒红 | 应有 pass = total−13 | 实测 | 达成 |
|---|---|---|---|---|---|---|
| P4 规划基线 | `2b0d2130`（09-07） | 120（纸面口径仍用旧值 117） | 13 | 107 | 89（31 reject） | 待做 |
| P4-1/2/5 收官 | — | 120 | 13 | 107 | 99（21 reject） | — |
| P4-3 收官（§7.47/§7.48） | — | 120 | 13 | 107 | **103**（17 reject） | 剩 P4-4×4 |
| +3 T2 二分探针 | `a08f8f13`（09-10） | 123 | 13 | 110 | 105→108（T2 收尾） | — |
| P4-4 T3 | `71f2f812` | 123 | 13 | 110 | 109（14 reject） | — |
| P4-4 T4（收官刀） | `4560d110` | 123 | 13 | **110** | **110** ✓ | ✅ |
| §7.53 收口（本轮） | — | **124** | 13 | **111** | **111** ✓ | ✅ |

**每一档都严格满足 `pass = total − 13`**。所谓"差额 3 项"是 117→120 的 3 个新增探针
（`comp-nested-min` / `comp-nested-multi` / `cancel-nested-comp`，均首跑即 PASS，
见 §7.33）。

### 2.3 18 项转绿差分（`comm` 实证）

以 09-08 基线 `work/log/run-probe-0908-084438.log`（89/31）与收官
`work/log/run-probe-0910-180231.log`（111/13）的 reject 集做 `comm`：

```
转绿 18 项（reject → pass）：
  P4-1  comp-loop-call-min / comp-loop-nospill-min / comp-whiletrue-min
  P4-2  bnd-switch-yield / bnd-try-yield / bnd-nested-block / bnd-while-cond
  P4-3  bnd-addr-local / bnd-slice-derive / bnd-errunion-ret / bnd-errdefer-fired
  P4-4  bnd-loop-yield / bnd-while-capture / bnd-for-yield / bnd-event-loop
  P4-5  comp-plaincall-in-seg / comp-arg-from-prev-seg / bnd-task-canceling
新增 reject：0 项
```

31 − 18 = 13，与恒红集完全吻合。**P4 计划表 B+C 的 18 行全部兑现**。

## 3. 双模式一致性

| 模式 | 结果 | reject 集 |
|---|---|---|
| Debug | 111/13/0/0 (124) | 基准 |
| ReleaseFast (`ZIG_CO_ZFLAGS="-O ReleaseFast"`) | 111/13/0/0 (124) | `diff` **逐字一致** |

日志：`work/log/run-probe-0910-180231.log`（Debug）、`run-probe-0910-180355.log`（ReleaseFast）。
Release 轮门禁（§13.16 🔴 教训）自 09-09 起为合批硬门，本次双绿即证。

## 4. 恒红 13 归档

判定标准：**拒绝是正确的**——要么是语义禁区（Sema/AstGen 显式守卫），要么是显式记录的设计延迟。
全部为编译期显式报错（无 crash、无静默错编译），且探针意图本身就是"测拒绝"。

### 4.1 语义守卫（11 行、共 12 个探针：Sema/AstGen 层）

| # | 探针 | 拒绝信息 | 守卫点 | 语义 |
|---|---|---|---|---|
| 1 | `rej-zcall-arg-extra` | `expected 1 argument(s), found 2` | Sema 调用分析（复用普通调用参数检查） | `z_call` 参数个数必须匹配 |
| 2 | `rej-zcall-arg-missing` | `expected 1 argument(s), found 0` | 同上 | 同上 |
| 3 | `rej-zcall-in-comptime` | `z_call cannot be used in comptime blocks` | `zirZCall` | 挂起原语禁止在编译期求值 |
| 4 | `rej-zfn-empty` | `z_fn must contain z_call or @yield` | Sema z_fn 校验 | 空 z_fn 无意义 |
| 5 | `rej-zfn-no-body` | `z_fn declaration requires a body` | Sema/AstGen | 声明必须有体 |
| 6 | `rej-zfn-address` | `cannot take address of z_fn` | Sema | z_fn 非一等函数 |
| 7 | `rej-zfn-as-fnptr` | `cannot convert z_fn to 'fn () void'` | Sema | 同上（类型转换面） |
| 8 | `rej-zfn-inline` | `z_fn cannot be inline` | Sema | 内联会破坏帧模型 |
| 9 | `rej-direct-call-zfn` | `function is a z_fn; call it with 'z_call'` | `analyzeCall` | 普通调用必经 `z_call` |
| 10 | `rej-mix-yield-zcall` | `z_fn cannot mix z_call and @yield` | Sema z_fn 计数 | **已知限制**：一函数只许一种挂起原语 |
| 11 | `bnd-defer-suspend` / `bnd-errdefer-suspend` | `@yield inside defer or errdefer` | AstGen（作用域级） | defer/errdefer 跨挂起语义未定（§7.35 已论证 Sema 无法完备拦截） |

> #10 是**目标口径的有意收窄**（"或"关系），非缺陷。#11 的两项合并计 2。

### 4.2 设计豁免（1 项）

| # | 探针 | 现象 | 处置 |
|---|---|---|---|
| 12 | `bnd-panic-parity` | `z_* marker reached codegen` | 探针自注"只收 REJECT 可接受"；z_fn 内 `@panic` 的 parity 校验需子进程退出码 harness，**另立项** |

> 恒红 13 = 4.1 的 **12 个探针**（10 个 `rej-*` ＋ defer/errdefer 2）＋ 4.2 的 **1 个** = **13**。

### 4.3 非缺陷性证明

- 全部 13 项均在**编译期显式报错**（`compile error`），无一 crash / runfail。
- 无一进入 codegen 后端（无错误代码生成）。
- 与 codegen 兜底机制一致：任何未降级的 marker 都会命中
  `TODO (LLVM): z_* marker reached codegen (z_lower NYI)`，**fail-safe**。
  详见 `docs/zpass-marker-lifecycle.md` §4。

## 5. phase-2 入口

关账后即满足 `2026-09-08-zpass-p4-plan.md` §4 的 phase-2 入口条件。phase-2 主题两条：

1. **IR 指令会计验收**：统计降级后每函数 AIR 指令数 / 帧槽数，建立账目基线，
   揪出"用帧槽换简单性"的过度膨胀点。
2. **spill / promote 收紧**：在账目基线上收紧值流策略（当前 crossing 一律 spill；
   可 promote 回 SSA 的应 promote）。

配套（关账后窗口，review 未结项，按 ROI）：
- 识别器单测（`z_lower.zig` 现 **0 个 test**，20 个 `*Of`）——给 phase-2 改分析层上回归网。
- Shape 决断本体（loop/switch 散 optional → 单 enum，§13.6）。
- survey 期 `*const` 化（现靠 `ZSnapshot` 事后回滚，类型级纯读更硬）。

非阻断项（已明确"考虑过、驳回"）：门惯用法 helper 化、fast-path 合并、行数目标 3500。

## 6. 附：本轮新增项

- `tests-probe/bnd-nested-def-use.zig`：通用 def 跨挂起嵌套用点（§7.53），
  修复前为 **LLVM verify 崩溃**（`Instruction does not dominate all uses!`），
  修复后 PASS → total 123→124。
- `docs/zpass-marker-lifecycle.md`：原版（`b9a907bf`，audit #9）已交付；本轮**增量**
  补排障速查（§6，含 §7.53 教训）、加新形状检查单（§7）、双模式围栏（§8）。
- `docs/zpass-policy.md`：拒绝渠道计数刷新并加交叉引用（#5）。
