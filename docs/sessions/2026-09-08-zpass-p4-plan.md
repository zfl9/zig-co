# z-pass P4 规划：phase-1 收官（2026-09-08 盘点；09-09 晨更新状态）

基线：HEAD=`6818577a`，探针矩阵 **99/21/0/0（Debug/ReleaseFast 双对齐，total=120）**。
**P4-1/P4-2/P4-5 已全收官**；剩余真缺口 8 项＝P4-3 值流 4＋P4-4 难形 4；恒红 13 不变。
phase-1 目标：任何合法普通 fn 改 `z_fn`＋加 `@yield()`/`z_call` 即可编译 & 运行。
本文档＝31 reject 逐项定性＋收官路线。P1–P3 过程见 `2026-09-05-zpass-step1.md §7`、
`2026-09-06-zpass-comp-1b-plan.md §5–§6`；P4-2 细节见 step1 §7.40–§7.46＋
`2026-09-09-handoff-morning.md`。

## 1. 总进度（能力 × 状态）

| 能力 | 状态 | 证据 |
|---|---|---|
| leaf 直线多挂起＋值物化 | ✅ | plant-yieldval 系全绿 |
| leaf 嵌套块/if/switch/try/loop（含 loop 内 ret、loop_switch） | ✅ | plant-switch/try/loop 系全绿 |
| leaf 嵌套 alloc／零位宽 | ✅ | plant-nested-alloc、zerowidth 全绿 |
| comp 直线多站 flat（零 cond） | ✅ | §7.34 F 接管 |
| comp 非 void 值流＋spill 链（4a/4b/4c/4d，S 段取） | ✅ | §7.21–§7.27＋§7.36 |
| comp 嵌套／臂内 z_call（纯臂）／early-ret／cancel | ✅ | §7.33、1b-5a、§7.35、P3-1 |
| comp 循环内 z_call | ✅ P4-1 | nospill-min/call-min/whiletrue-min 全绿（2026-09-08） |
| comp 容器族（nested-block/while-cond/switch/try/catch＋早退溶解） | ✅ P4-2 | 四刀全绿 2026-09-09（§7.40–§7.46） |
| 段内普通 call／紧前段实参／@task 早退 | ✅ P4-5 | 三连绿 2026-09-08（§7.38–§7.39） |
| comp 指针/slice/errunion/errdefer 值流 | 🔶 P4-3（4 项） | 下一刀：errdefer-fired 立柱 |
| comp for／捕获／事件循环 | 🔶 P4-4（4 项） | loop-yield→while-capture→for-yield→event-loop |
| 语义红恒红（正确拒绝） | ✅恒红 | 13 项，§2 |
| phase-2（IR 会计＋spill 收紧） | ⏳ | P4 全绿后开 |

## 2. 31 reject 全表（拒绝原因＝2026-09-07 矩阵实测；**09-09 更新：真缺口已收敛至 8 项**）

### A. 语义红恒红（13 项，正确拒绝，非缺口）

| 探针 | 拒绝原因 | 备注 |
|---|---|---|
| rej-zcall-arg-missing／rej-zcall-arg-extra | `@spawn` 参数个数错 | 测的就是拒绝 |
| rej-zcall-in-comptime | `z_call cannot be used in comptime blocks` | 语义禁区 |
| rej-zfn-empty | `z_fn must contain z_call or @yield` | 空函数无意义 |
| rej-zfn-no-body | `z_fn declaration requires a body` | 无体 |
| rej-zfn-address／rej-zfn-as-fnptr | `cannot take address of z_fn`／`cannot convert` | z_fn 不可一等函数 |
| rej-zfn-inline | `z_fn cannot be inline` | 内联与帧模型冲突 |
| rej-mix-yield-zcall | `z_fn cannot mix z_call and @yield` | **已知限制**：一函数只许一种挂起原语（目标口径"或"关系） |
| rej-direct-call-zfn | `call it with 'z_call'` | 普通调用 z_fn 必拒 |
| bnd-defer-suspend／bnd-errdefer-suspend | `@yield inside defer or errdefer` | Sema 明确拒（defer 跨挂起语义未定） |
| bnd-panic-parity | `z_call marker` TODO（整函数） | 探针自注"只收 REJECT 可接受"（panic 须子进程 harness，另议） |

### B. 真缺口（15 项，合法形状，P4 待做）＋ C（1 项红）——**09-09 状态：P4-1/P4-2/P4-5 全绿，剩 8 项**

| 组 | 探针 | 当前拒点 | 形 |
|---|---|---|---|
| ~~P4-1 loop 内 z_call~~ ✅ | comp-loop-call-min / comp-loop-nospill-min / comp-whiletrue-min | — | 2026-09-08 三连绿（§7.37） |
| ~~P4-2 容器~~ ✅ | bnd-switch-yield / bnd-try-yield / bnd-nested-block / bnd-while-cond | — | 2026-09-09 四刀全绿（§7.40–§7.46） |
| ~~P4-5 残留~~ ✅ | comp-plaincall-in-seg / comp-arg-from-prev-seg / bnd-task-canceling | — | 2026-09-08 三连绿（§7.38–§7.39） |
| P4-3 值流 | ~~bnd-addr-local~~ ✅ | — | 2026-09-09 直线 promotion（§7.48） |
| | ~~bnd-slice-derive~~ ✅ | — | 2026-09-09 派生链＋guard＋leaf 指针（§7.48） |
| | ~~bnd-errunion-ret~~ ✅ | — | 2026-09-09 搭便车转绿（wrap 门，§7.47） |
| | ~~bnd-errdefer-fired~~ ✅ | — | 2026-09-09 首刀转绿（三重门，§7.47） |
| ~~P4-4 高级控制~~ ✅ | ~~bnd-for-yield~~ ✅ | — | 2026-09-10 for 脱糖环绕代码定位＋pre-code crossing（§7.51） |
| | ~~bnd-loop-yield~~ ✅ | — | 2026-09-10 多槽尾收敛（§7.49） |
| | ~~bnd-while-capture~~ ✅ | — | 2026-09-10 嵌套臂块接纳＋head crossing（§7.50） |
| | ~~bnd-event-loop~~ ✅ | — | 2026-09-10 裸 while(true) leaf 门＋嵌套用点位置（§7.52） |

注：bnd-event-loop 是 leaf 形（z_yield marker）——卡点不在 leaf loop（早已通），而在
`while(true)` 脱糖出的**裸顶层 loop**：leaf 门的两处结构判据均按“带外层 block 的循环”写。
P4-4 四刀全绿后矩阵 **110/13/0/0 双模式**（起点 103/17）。

## 3. P4 实现路线（优先级＝普通 fn 高频度）

通用套路（P1–P3 已验证）：探针注释即 spec → survey 门（纯读零变异＋响亮拒）→
装配（值走 frame、禁 cond 重放、LLVM 真支配）→ 双模式回归（89＋N/余/0/0）→ 记档提交。
每组先 min 形立柱，再扩展。状态：**P4 全部收官**（P4-1/5/2 于 09-08/09、P4-3 于 09-09、
P4-4 于 09-10）；逐刀 spec/期望值见 `2026-09-09-handoff-morning.md`。

- ~~**P4-1 loop 内 z_call**~~ ✅：nospill-min 立柱 → call-min → whiletrue-min（§7.37）。
- ~~**P4-5 普通 call＋残留**~~ ✅：comp-plaincall-in-seg → comp-arg-from-prev-seg（4d
  前移根治）→ bnd-task-canceling（早退溶解）（§7.38–§7.39）。
- ~~**P4-2 容器**~~ ✅：nested-block（孤儿过滤）→ while-cond（cond 位消费双站）→
  switch-yield（骨架原位＋臂 splice）→ try-yield（catch 原样＋帧化）（§7.40–§7.46）。
- ~~**P4-3 值流**~~ ✅：errdefer-fired（三重门）→ errunion-ret（wrap 门）→
  addr-local／slice-derive（直线 promotion＋派生链）（§7.47–§7.48）。
- ~~**P4-4 难形**~~ ✅：loop-yield（多槽尾收敛）→ while-capture（嵌套臂块接纳）→
  for-yield（for 脱糖环绕代码定位）→ event-loop（裸 while(true) leaf 门）（§7.49–§7.52）。

## 4. phase-1 关账标准＋phase-2 入口

- 关账：B＋C 全绿（目标 `total − 13`），或剩余项经论证转 A（语义拒）并落档。
- **✅ 2026-09-10 关账成立**：B+C 共 18 项全部转绿（`89/31`→`111/13`，0 新增 reject，
  `comm` 实证）；恒红 13 全部归档为语义守卫/设计豁免。**104/13 口径差额查清＝过期
  分母**（117−13）：探针集 117→120→123→124 逐次增长，真实不变量 `pass = total − 13`
  每档精确达成。完整回查＋逐条归档见 `docs/sessions/2026-09-10-phase1-closeout.md`。
- `mix`（混用）保持拒绝（语义议题，默认口径不变，未解禁）。
- **phase-2 入口已满足**：IR 指令会计验收＋spill/promote 收紧。
