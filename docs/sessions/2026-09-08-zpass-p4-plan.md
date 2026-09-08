# z-pass P4 规划：phase-1 收官（2026-09-08 盘点）

基线：HEAD=`d8b1cc78`，探针矩阵 **89/31/0/0（Debug/ReleaseFast 双对齐，total=120）**。
phase-1 目标：任何合法普通 fn 改 `z_fn`＋加 `@yield()`/`z_call` 即可编译 & 运行。
本文档＝31 reject 逐项定性＋收官路线。P1–P3 过程见 `2026-09-05-zpass-step1.md §7`、
`2026-09-06-zpass-comp-1b-plan.md §5–§6`。

## 1. 总进度（能力 × 状态）

| 能力 | 状态 | 证据 |
|---|---|---|
| leaf 直线多挂起＋值物化 | ✅ | plant-yieldval 系全绿 |
| leaf 嵌套块/if/switch/try/loop（含 loop 内 ret、loop_switch） | ✅ | plant-switch/try/loop 系全绿 |
| leaf 嵌套 alloc／零位宽 | ✅ | plant-nested-alloc、zerowidth 全绿 |
| comp 直线多站 flat（零 cond） | ✅ | §7.34 F 接管 |
| comp 非 void 值流＋spill 链（4a/4b/4c/4d，S 段取） | ✅ | §7.21–§7.27＋§7.36 |
| comp 嵌套／臂内 z_call（纯臂）／early-ret／cancel | ✅ | §7.33、1b-5a、§7.35、P3-1 |
| comp 循环内 z_call | 🔶 P4-1（1/3 转绿） | nospill-min ✅ 2026-09-08；call-min／whiletrue-min 待续 |
| comp switch/try/block/while-cond 容器 | ❌ | P4-2（4 项） |
| comp 指针/slice/errunion/errdefer 值流 | ❌ | P4-3（4 项） |
| comp for／捕获／事件循环 | ❌ | P4-4（4 项） |
| 段内普通 call／旧机残留 | ❌ | P4-5（3 项） |
| 语义红恒红（正确拒绝） | ✅恒红 | 13 项，§2 |
| phase-2（IR 会计＋spill 收紧） | ⏳ | P4 全绿后开 |

## 2. 31 reject 全表（拒绝原因＝2026-09-07 矩阵实测）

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

### B. 真缺口（15 项，合法形状，P4 待做）＋ C（1 项红）

| 组 | 探针 | 当前拒点 | 形 |
|---|---|---|---|
| P4-1 loop 内 z_call | comp-loop-call-min | z_call marker TODO | while 内单 z_call＋var 跨挂起 |
| | comp-loop-nospill-min | z_call marker TODO | while 内单 z_call，无 spill |
| | comp-whiletrue-min | z_call marker TODO | while(true)＋迭代上限早退 |
| P4-2 容器 | bnd-switch-yield | z_call marker TODO | switch 各臂 z_call＋跨段 use |
| | bnd-try-yield | z_call marker TODO | try/catch＋plain fallible＋z_call |
| | bnd-nested-block | z_call marker TODO | label 块＋break 带值＋z_call |
| | bnd-while-cond | z_call marker TODO | z_call 结果作 while 条件（条件位消费） |
| P4-3 值流 | bnd-addr-local | z_call marker TODO | &var 指针实参 promotion |
| | bnd-slice-derive | z_call marker TODO | 局部数组派生 slice promotion |
| | bnd-errunion-ret | z_call marker TODO | errunion 返回（try＋错误路径） |
| | bnd-errdefer-fired | z_call marker TODO | errdefer＋if-cond＋z_call（体内无 suspend） |
| P4-4 高级控制 | bnd-for-yield | z_call marker TODO | for 迭代内 z_call＋累加器 |
| | bnd-loop-yield | z_call marker TODO | while 内 z_call＋var（注释称 loop＋var-alloc） |
| | bnd-while-capture | z_call marker TODO | while (opt)\|v\| 捕获＋变异＋z_call |
| | bnd-event-loop | z_yield marker TODO | while(true)＋switch＋var 三重（leaf 形！） |
| P4-5 残留 | comp-plaincall-in-seg | z_call marker TODO | 段内普通 call（extra 深拷＋remap） |
| C 红 | comp-arg-from-prev-seg | `invalid liveness: LivenessInvalid` | pre 段值作站实参（stash 对照基线同错） |
| P4-5 残留 | bnd-task-canceling | z_task marker TODO | @task 跨块（注释：R 头物化后 PASS） |

注：bnd-event-loop 是 leaf 形（z_yield marker）——leaf loop 已通，此例卡在三重组合门。

## 3. P4 实现路线（优先级＝普通 fn 高频度）

通用套路（P1–P3 已验证）：探针注释即 spec → survey 门（纯读零变异＋响亮拒）→
装配（值走 frame、禁 cond 重放、LLVM 真支配）→ 双模式回归（89＋N/余/0/0）→ 记档提交。
每组先 min 形立柱，再扩展。

- **P4-1 loop 内 z_call（最优先，高频）**：comp-loop-nospill-min 立柱（无 spill 最简）→
  call-min（var 跨挂起，promotion 衔接）→ whiletrue-min（早退＋R0-select 复用 §7.35）。
  路线：survey 识别 loop 体站点（leaf `plant-loop` 同构：R 原位标定＋回跳重算），
  站点 R＝loop 体内原地重驱，loop-carried var 走帧（var 帧化已验）。
- **P4-5 普通 call＋残留（次优先，高频）**：comp-plaincall-in-seg（段内普通 call：extra 深拷＋
  同段 remap；跨挂起存活则帧化）→ comp-arg-from-prev-seg 红（pre 段值，4d 链已通，查 liveness 断点）→
  bnd-task-canceling（@task R 头物化，leaf 侧已熟）。
- **P4-2 容器（中频）**：while-cond（条件位消费＝1b-5b 立项：marker 结果作 cond，
  flat 求值复用 R0-select）→ nested-block（break 带值收敛，DONE/EXIT 双尾复用）→
  switch-yield（`zSwitchArm` helper 复用 leaf 经验）→ try-yield（catch 臂＋plain 调用）。
- **P4-3 值流（中频）**：errdefer-fired（无 suspend 最简，先通返回路径）→ errunion-ret →
  addr-local／slice-derive（promotion 跨挂起，leaf `plant-nested-alloc` 同构）。
- **P4-4 难形（低频）**：loop-yield → while-capture → for-yield（for 的 AIR 形先取证）→
  event-loop（三重组合，收官之战；leaf 门放行＋三机制衔接）。

## 4. phase-1 关账标准＋phase-2 入口

- 关账：B＋C 全绿（目标 104/13/0/0 恒红版），或剩余项经论证转 A（语义拒）并落档。
- `mix`（混用）是否解禁：另议（语义议题，非技术卡点；默认保持拒绝）。
- phase-2 入口：P4 关账 → 全矩阵＋ReleaseFast → IR 指令会计验收＋spill/promote 收紧。
