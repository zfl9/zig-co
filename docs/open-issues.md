# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

> **落地顺序：** 块参数（fallthrough、基础、stack params、loop-switch head）→ 独立优化与延后
> 候选 → 参考基线条目 → 两个最低优先级上游 bug。
> 已落地的 call-result 收敛（仅 caller-result 委托、共享 `.stack` alloca、cancel guard 判据）、
> callee `ret_ptr` 条件性 `ret_slot` 槽与终态复制（共享 `PointerFlow` 指针派生闭包）、
> 跨挂起 TLS 冻结值语义与 `remat_defs` 删除见 `docs/discussions/2026-12-18-zcall-result-placement.md`
> 与 git log；结果位置语义以 `docs/z-spec.md` §6 为准。

### 扁平 zfn CFG 块参数：设计已定稿（待实施）

**优先级：高（设计已由用户于 2026-12-18 确认，完整方案、取舍与实施顺序见
`docs/discussions/2026-12-18-block-params.md`；实现待落）。**

确定的边界与决策：

- 采用分支实参形态：统一心智模型是每条 CFG 边按目标 label 的类型 `T` 传递一个分支实参，
  `z_br` 显式携带它，`z_cond_br`/`z_switch_br` 隐式视为 `.void_value`（目标必须精确 `T=void`）；
  `z_label(T)` 自身定义块参数值 ref（读者引用 `z_label` 指令 index；`payload.id` 仍是分支目标 id），
  `T` 原样保留（含 `void`/零宽类型），不新增独立的块参数指令；`z_br(label, arg)` 的
  `pl_op.operand` 总是携带与目标 `T` 精确相等的分支实参（`void` 为 `.void_value`，零宽为
  唯一值常量）；LLVM 只为有运行期位/`fn` 表示的 `T` 建 phi；
- LLVM 后端预扫 flat main body 的 `z_label(T)` 与 `z_br`，按显式入边计数预留 `WipPhi` 并延迟
  finish，块首 phi 先于 cold/coverage marker；`z_label(T)`/`z_br` 的相对指令 index 与发射顺序
  不影响 CFG 语义（前向边与回边都合法），但分支实参自身受分支点 def-before-use 约束；
- 块参数独立记账：`block-param-placement`／`block-param-load` 与
  `FrameSlotSource.block_param` 替换 `value-container-*`，不并入 `register-value-placement`；
  跨挂起复用 `SpillAnalysis`/`SlotLoads`；
- 显式 fallthrough 契约作为前置独立提交；
- 范围边界：不做通用多参数分支、`repeat` 带参、源 `.loop`/`.repeat` loop header 参数、
  loop-carried SSA、`alloc` 升格块参数；`value_container` 整体退役；stack params merge 与
  loop-switch head 为两个独立消费者（见下文）。

**关联评估：zfn 的 AIR liveness / verify 当前为何关闭**

- 上游 0.15.2 codegen 没有通用 `Air.validate`/AIR verifier 调用；`runCodegenInner` 只在有
  liveness 且 runtime safety 时跑 `Air.Liveness.Verify`（检查 liveness 自身），fork 的 AIR 结构
  自检已经在 lowering 内由 `PlanSession.checkPlan`、`AirChecks.checkLowered`、`EmittedBody.check`
  等执行；因此“AIR verify”若指 liveness verifier，它与 liveness 同开关；若指结构自检，zfn 已经
  在 lowering 内跑。
- `codegen.wantsLiveness` 的 `.stage2_llvm => !air.hasZTag()`：lowered zfn 一定带 inserted
  `z_*` tag，所以 `liveness = null`，LLVM 后端走 deliveness（`fgIsUnused` 永假、
  `canElideLoad` 永假，全量发射，交给 LLVM DCE/GVN 清理）。这是性能取舍，不是正确性依赖；代价是
  Debug 下未用的纯指令和可消除的 by-ref load 会多发射。
- 关闭原因**不是 fallthrough 本身**，而是 `Air.Liveness` 与 `Air/Liveness.Verify` 只建模上游
  结构化 CFG：`br.block_inst`、`block_scopes`、`block`/`loop` 嵌套 body、`cond_br`/`switch_br`/
  `try` 的内联 arm body 与 `repeat`/`loop_switch_br` 的递归；所有 z tag 在两个 switch 里统一
  `unreachable`（故意的 fail-loud）。flat zfn 是单层 `z_label`/`z_br`/`z_cond_br`/`z_switch_br`
  的 label CFG，没有 block scope，所以现有算法不能直接跑。
- **不做：** 不为 flat zfn 恢复 `Air.Liveness` / `Air.Liveness.Verify`。这是 flat CFG AIR 的设计取舍，不是后续待办（现行判词见 `z-spec.md` §5.6）：zfn 保持 deliveness，全量发射交给 LLVM DCE/GVN；`Air/Liveness` 继续只建模上游结构化 CFG，全部 z tag 保持故意的 fail-loud。即使块参数引入 `z_label(T)`/`z_br(label, value)` 与块参数值/phi，也不推导按 label 的数据流分析；新增 AIR tag 或发射点时按 deliveness 清单逐个复核未使用时的安全性。

### 消除 Emitter 隐式 fallthrough，显式终结符契约

**优先级：中（基础块参数前置准备，可独立验证）。**

**附属事项：消除 Emitter 隐式 fallthrough，强化 flat CFG 契约与后端断言**

当前 `Emitter.emitLabel` 只追加 `z_label`，不要求前一条指令是 terminator；codegen 的 `airZLabel`
用 `if (!currentBlockTerminated()) { incoming += 1; br(bb); }` 隐式补一条边。现有会在无
terminator 时直接落进下一条 `z_label` 的位置：

- `emitBody(body_id != 0)` 的子体入口 label：`.block`／`.loop`／`.dbg_inline_block` 由 parent 直线
  落入子体（cond_br arms、switch cases、try/cleanup body 入口本身由前置 terminator 保护）；
- `emitSwitch` 的 loop-switch `head_label`：初始 head store（或零宽无 store 路径）后直接落进
  head label，首次进入循环是 fallthrough；
- `emitChildCall` 的 `continuation_label`（无 stack params）：setup 序列末尾无 terminator，
  fallthrough 进 continuation；
- `emitChildCall` 的 `merge_label`（有 stack params）：resume 路径的 `null_store` 无 terminator，
  fallthrough 进 merge label（`params_slot_alloc` 改为带分支实参的 `z_br` 后自然消失）；
- `emitTryArm` 的 `emitLabel(try_join)` 紧跟 `emitLabel(cont)`：两个相邻 label，`try_join` 空块
  fallthrough 进 `cont`；
- `emitExitTail` 的 `done_label`：主 body 跑出末尾时 fallthrough 进 done（`emitBody(0)` 无 join，
  不追加 `z_br`；注释明确保留此形状）。

其余 `emitLabel` 点（guard label 前 `z_cond_br`、yield continuation 前 `z_br yield_label`、
`flushYieldEdges` 各 edge 前 `ret`/`z_br`、容器 join 前子体末尾 `z_br(join)` 等）已有显式
terminator。

处理方式：

- Emitter 保证**每个 `z_label` 之前必须是显式 terminator**，且不允许相邻 `z_label`；对 void
  label 的 fallthrough 点显式补 `z_br(label, .void_value)`（等价于 `airZLabel` 现在隐式补的边）；
  零宽结果 label 的 fallthrough 点显式补带唯一值常量的 `z_br(label, arg)`；对 `z_label(T)`
  只能由显式 `z_br(label, arg)` 到达，缺 operand/类型不匹配/缺边直接内部断言失败；
- `airZLabel` 的隐式补边改为断言：进入 `z_label` 时当前 LLVM block 必须已 terminated，不再
  修改 `incoming`、不再自动发 `br`；
- `EmittedBody.collectBodyTargets` 的 `fallthrough_block` 分支退役/改为拒绝：发射后的每个 block
  必须以 terminator 结束；`SuspensionGraph`/`EmissionOrder` 中描述 source body 末尾 fall-off
  到 join/loop head 的结构边仍保留（Emitter 改为显式 `z_br` 实现）；
- 这使 label 入边与函数调用实参检查同构：所有前驱边都来自显式 `z_br`（或后续扩展的带参
  `z_cond_br`/`z_switch_br`），值/类型一个不能省略；后端的 incoming 计数完全来自显式边，不再有
  无 branch 的隐式前驱。

**`hasZLabelFollower` 的退役边界：** 该函数当前做两件事：

1. 在 flat main body 中，terminator 发射后若后一条是同 body `z_label` 则 `continue`，继续扫描
   线性 AIR；否则上游 `genBody` 会 `return` 截断后续 block；
2. 若 terminator 后不是 `z_label` 则 panic 报 lowering 契约破裂。

消除 fallthrough 后，第 2 项可提升为 Emitter／`EmittedBody` 的一次性形状不变量（每个 block 以
terminator 结尾、非末尾 terminator 后紧跟 `z_label`、label 前必为 terminator），每个
terminator arm 里的 `hasZLabelFollower` 调用与 follower panic 可退役；但第 1 项仍需要：flat
main body 的线性列表中 terminator 后仍然跟着下一 block 的 `z_label`，`genBody` 必须按
`isFlatMainBody(body)` 继续走，不能用 `is_zfn` 代替（`Air.Legalize` 之后可能追加普通嵌套
source body，它们仍走上游“terminator 结束 body”规则）。需要同步 `check-terminator-arms.py` 与
`src/codegen/llvm.zig` 注释。

### 扁平 zfn CFG 基础块参数：`z_label(T)` + `z_br(label, branch arg)`（实现主项）

**优先级：高（架构补全与槽缩减；设计已定稿，完整方案、取舍与实施顺序见
`docs/discussions/2026-12-18-block-params.md`；与 call-result 放置无关，可独立落地）。**

**背景：** 上游 Zig 的源 `.block` 值沿 `.br` 边传递：`.br` 的 `block_inst` 是目标 `.block`
指令，`operand` 是该边送来的分支实参；`.block` 有结果类型。`.cond_br`/`.switch_br`/`.loop` 本身
都是 `noreturn` 控制分裂，表达式结果仍由各 arm 的 `.br` 送到外层 block 容器，源 `.block` 的值由
LLVM codegen 的 `airBlock`/`airBr` 收集 breaks 后合成 `phi`；普通 AIR 不为源 `.block` 的结果发
`alloc`/`load`/`store`。只有 RL/取址/显式变量才发槽。

当前 flat z CFG 已有 `z_label(id)`、`z_br(id)`、`z_cond_br`、`z_switch_br`，以及分支 hints/
cold/coverage/`ret`/`unreach`/`trap`；缺的正是“边上的值合并”。本仓当前用 `value_container`
过渡：同 segment 用 entry-zone alloca（`value_container_stack`），`br` 投递时 store、读者旁
插 load；跨挂起用 `value_container_frame`。**引入块参数后 `value_container` 这个概念整体退役**：
块参数值就是 `z_label(T)` 定义的普通值 ref，不存在容器槽，也没有“同 segment 才走值、
跨挂起另走容器”的分档；若该值跨挂起，走现有 `SpillAnalysis`（def 处 store 到帧，use 按
`SlotLoads` 分组按需发 load）。source `.br` 的值交付映射为带分支实参的 `z_br`；目标是 void
  label 的 `z_br` 仍带 `.void_value`，语义只是无条件跳转；T 原样保留（含 void/零宽）。

**源码语义对应：** Zig 语法层 `if` / `switch` / `while` / `for` 都可以作为有结果的表达式，
但在 AIR 层，运行时结果都归约成“merge `.block(T)` + 各路径 `.br(block_inst, value)`”：

- `if`：外层结果 `.block` 包一个 `.cond_br`，两个 arm 通过 `.br(block_inst, value)` 送到
  外层 block；
- `switch`：外层结果 `.block` 包一个 `.switch_br`，每个 case/else arm 通过 `.br` 把值送到
  外层 block；`.switch_br` 自身是 `noreturn`，没有值；
- `while`/`for`：`.loop` 本身 `noreturn`，循环体尾是 `.repeat` 回边（无 operand）；
  `break :label value` / `else` 的值仍由外层 wrapper `.block` 的 `.br(block_inst, value)` 投递；
  因此 **loop 表达式结果也按同一套 merge block + br value 支持**，`.repeat` 不需要带 operand；
- `cond_br`/`switch_br`/`loop`/`repeat` 都只是控制分裂/回边原语，不参与值传递，本方案不改它们；
- 边界：Sema 对 comptime-known、零宽/单值结果或 trailing break 会裁剪掉 `.block`（直接返回值或
  内联指令）；RL（result location）要求直接写入指针/place 时会选择各路径直接 `.store` 到目标
  （此时控制 `.block` 可能是 void 结果），这些都不需要块参数。

**核心简化：** 对 lowering 来说这只是 **结构 AIR 到 flat CFG 的拼写映射**：
`.block(T)` → `z_label(T)`，`.br(block_inst, value)` → `z_br(target_label, value)`；不改变 Zig 语义，
不改 Sema 的结构化 AIR，也不让前端知道 `z_*`。`z_br(label, value)` 与 `z_label(T)` 是同一个
phi 汇合点的边与定义，必然同步执行，中间不可能是挂起点；block(label) 内部可以有任意挂起点
（`@yield`/`zcall` 都行）。因此 lowering 不需要为 merge 值造槽或写特殊逻辑：只把 `zcall` 结果
读者重指到其 caller-side 结果槽的 `load` ref，其余指令序列原样翻译；`z_label(T)` 结果作为普通
值 ref 进入现有 `SpillAnalysis`/`SlotLoads` 路径（跨挂起时 def 处 store 到帧，use 点按需
load）。callee 的结果投递与 caller 的消费仍在同一 drive，只是跨函数无法 phi 合并，只能继续
经内存结果槽。`cond_br`/`switch_br`/`loop`/`repeat` 保持原样。

例如：
```zig
const r = blk: {
    const a = zcall f();
    break :blk a + zcall k();
};
```
在 AIR 层面是 `block(T)` 内 `%a = .z_call f()`、`%k = .z_call k()`、`%res = .add %a, %k`、
`.br .blk, %res`。flat 输出把 `.block(T)` 写成定义块参数值 ref 的 `z_label(T)`、`.br` 写成
`z_br(blk, %res)`；lowering 真正做的只有把 `%a`/`%k` 的读者重指到各自 zcall 结果槽的 `load`
ref，`add` 与 `z_br` 等后续指令序列不变。`%r` 就是该 `z_label(T)` 定义的块参数值；若其使用跨挂起，
由 spill 分析按普通值处理。

**设计定稿（详见 `docs/discussions/2026-12-18-block-params.md`）：** `z_label(T)`/`z_br(target, value)`
是源 `.block(T)`/`.br(target, value)` 在 flat CFG 上的 1:1 拼写；以下为落地要点：

1. **`z_label(T)` 自身定义块参数值 ref。** `ty_pl.ty` 原样存源 `.block(T)` 的类型 `T`
   （包括 `void`/零宽类型，不规范化）；`payload` 仍为 `Air.ZLabel{ id }`，`id` 只是分支目标；
   块参数值 ref 就是该 `z_label` 指令的 index，不经过容器槽，不新增独立的块参数指令。
   LLVM 只在 `T.isFnOrHasRuntimeBitsIgnoreComptime(zcu)` 为真时建 `phi`；`noreturn` 容器沿用
   无结果 join 处理，不物化块参数。
2. **`z_br` 用 `pl_op.operand` 携带分支实参。** 目标由 `pl_op.payload` 的 `Air.ZBr{ id }` 指定；
   `operand` 总是存在且类型与目标 `T` 精确相等：void 写 `.void_value`，零宽写唯一值常量，
   有运行期位/fn 写同类型常量或指令 ref；schema 为 `data_form = .pl_op`、`payload_form = .pl_op_z_br`。
   `z_cond_br`/`z_switch_br` 是控制分裂，不带分支实参且基础范围内只指向精确 `T=void` label
  （零宽/`noreturn`/有运行期位均拒绝，不能按 `!hasRuntimeBits` 放行）。
3. **只复刻 block + br 的合并投递，不泛化其他分支。** `.block`/`.dbg_inline_block`/wrapper `.loop`
   的 break 值拍成 `z_br(join_label, value)` 与 `z_label(T)`；`z_cond_br`/`z_switch_br` 目标与
   loop header/`.repeat` 保持 void；循环携带变量仍用源码 `.alloc`/`.load`/`.store`；出口随
   既有显式 fallthrough 契约处理。**不做：** 通用多参数分支、`repeat` 带参、source `.loop`/`.repeat`
   loop header 参数、loop-carried SSA、`alloc` 升格块参数；入口 dispatch 的 `z_switch_br` 目标仍为 void。
4. **join 定义预物化。** 在 lowering 变异阶段对源结果不是 `noreturn` 的容器追加 `z_label(T)`
   （`T` 原样保留，含 void/零宽；id 取 `plan.join_label_of[container]`，spawn 重建后同步刷新），
   重指容器值读者（含 call-site `user_args`/`callee_ref` 与 debug 记录），并在
   `EmissionOrder`/`SuspensionGraph` 中把 join label 记为 child body 之后的 parent body 节点；
   `PointerFlow` 的 `.br` derive 目标指向该 label。零宽/void 容器同样 1:1 映射为 `z_label(T)`，
   没有单独零宽列表/单值替换。
5. **放置与账目。** `z_label(T)` 定义的块参数值作为普通值进入 `SpillAnalysis`/`SlotLoads`
   （def 在 label、跨挂起存帧并按需 load），但使用独立的 `block-param-placement`/
   `block-param-load` 与 `FrameSlotSource.block_param`；不并入 `register-value-placement`。
6. **显式 fallthrough 边界。** 无 terminator 的直落不得进入任何 label（也不得省略分支实参）；
   无前驱的物化 `z_label` 拒绝。Sema 探针（2026-12-18）确认：`void` 结果块被 Sema 消掉、
   零宽结果块保留 `.block(Empty)` 且 `.br` 带唯一值常量（物化为 `z_label(Empty)` + 带常量实参的
   `z_br`，不规范化）、`unreachable`/comptime-false break 的值块折叠为 void/常量/无 block，
   不存在结果类型有运行期位的 `.block` 零入边的合法形状；校验器保留无入边拒绝作为防御。完整校验在
   AIR/发射体校验层完成（见 `docs/discussions/2026-12-18-block-params.md` §6）。

**独立消费者：** stack params merge（见 `stack params merge_label 改为块参数（块参数首个消费者）`）与
loop-switch head（见 `loop-switch head 参数化（块参数第二消费者）`）分列；本节覆盖基础块参数与
`value_container` 退役。

**验证与 codegen 分工：**

- **AIR 层先校验，不把合法性全押给 LLVM verifier**：label id 唯一、目标存在且同函数；
  `z_br` 的 operand 存在且类型与目标 `T` 精确相等（void 即 `.void_value`，零宽即唯一值常量）；
  所有实际 CFG 入边都带正确分支实参（含 entry dispatch/fallthrough 限制）；分支实参的
  def-use/支配按**源块 branch 点**检查（分支实参是 `z_br` 处的使用，不是目标 label 处的使用）；
  `z_cond_br`/`z_switch_br` 目标必须为精确 `T=void` label 且无分支实参（零宽/noreturn/运行期位
  目标拒绝）；重复边（主要为将来
  `z_switch_br` 多 case 指向同一 label）需要 edge split 或逐边 incoming 规则。放在
  `AirChecks`/`EmittedBody` 或专门的平面 CFG 终检，codegen 只做防御性断言。
- **块参数定义归属**：`z_label(T)` 定义块参数值，定义点是 label，分支实参是 branch 点使用。
  跨挂起由 `SpillAnalysis` 在 label 定义处 spill 到帧槽、读者按 `SlotLoads` 分组按需 load，
  不建立 `value_container` 专用槽；独立的 `block-param-placement`/`block-param-load` 与
  `FrameSlotSource.block_param` 记录块参数账目。校验同时确保块参数值与分支实参遵守 def-use/支配
  约定（无前驱/无分支实参入边见 fallthrough 约束）。
- **LLVM codegen 不能只在 `z_label` 到达时“已经收集完所有前驱”**：前向 `z_br` 在 label 前，
  但 loop backedge 的 `z_br` 可能在 label 后才出现；单遍顺序扫描在 label 处还看不到回边。
  定稿做法是预扫平面 body 得到每个 label 的入边计数与块参数类型，在 `z_label` 处创建 LLVM
  basic block 并设置 `incoming` 数、创建 `WipPhi` 占位；每个 `z_br` 降级时 resolve 分支实参并
  记录 `(当前 LLVM block, value)` 到该 label 的 pending 表；函数 body 发完后（`wip.finish` 前）
  统一调用 `WipPhi.finish(vals, blocks, wip)` 填入预留槽。现有 `WipPhi.finish` 已支持延迟回填，
  无需修改 `Builder.zig`。AIR 保持分支实参在 branch 处定义，不在 label 处前向引用。
- **块首标记顺序**：LLVM 要求 phi 在块首；当前 `airZLabel` 打开块后会立刻发 cold/coverage/
  `llvm.assume` marker，必须推迟到块首 phi 发完，或把 marker 作为 label 的延迟步骤 emit。
  否则会产生非法 LLVM IR（phi 前出现 assume/call）。
- **by-ref 聚合**：沿用 `airBlock`/`lowerBlock` 的规则：若 AIR 块参数类型 `isByRef`，phi 类型用
  `.ptr`（或对应的 lowerType 规则），各 incoming value 必须是同类型指针；不要直接对 by-ref
  聚合做值 phi。

**收益：**

- **`value_container` 概念整体退役**：`.block(T)` 的 merge 值由 `z_label(T)` 定义的块参数值直接表达，
  不再有 `value_container_stack` / `value_container_frame`、`br` 上的容器 store 或读者旁的
  容器 load；Debug 下直接是 LLVM phi，不依赖 `mem2reg`/SROA；
- `Emitter` 在拍平 `.br` 时手上正好有 operand，直接在 `z_br` 上带分支实参，不需要在 join 处收集
  incoming 或给每条边编稳定 predecessor id；分支实参在源块求值，天然符合并行边语义；
- AIR def-use 保持线性：分支实参是 branch 处的使用，块参数定义在 label 处、读者在其后，
  甚至回边也不需要 AIR 前向引用；这对 `Operands`/`users`/支配自检比“块首 phi 列表回引”更顺；
- 跨挂起 merge 值走现有通用 spill 路径：`z_label(T)` 定义的块参数值若跨挂起，由 `SpillAnalysis`
  在 def 点存帧、`SlotLoads` 在 use 点分组 load；frame/spill、`alloc`/`load`/`store` 机制保持不变，
  只删除专门的 value-container 放置与分析。本方案只表达 Sema AIR 原有的合并语义，不新增 SSA
  提升或优化职责；
- 与 call-result 放置的关系：zcall 结果仍跨函数，只能经 caller-side 结果槽（共享 `.stack`/`.frame`）
  传递，或唯一 immediate `.ret`/`.ret_safe` 的 caller-result 委托；lowering 把结果读者重指到结果槽
  的 load ref，这个 ref 再作为普通值参与 `add` 或 `z_br` 分支实参。块参数不改变 call-result 放置。

**风险与代价：**

- **AIR payload/schema 改动**：`z_br` 从固定 label id 变成 `pl_op` 的可选分支实参；
  `z_cond_br`/`z_switch_br`/`repeat` 若泛化还要变长实参表；`InstSchema`、`InstView`、
  `Operands`、`AirWriter`、`TagSets`、`check-air-data-lockstep`、
  `walk-lockstep` 等全部同步。
- **块参数成为值定义的影响**：`z_label(T)` 定义的是普通值 ref，
  `Air.typeOfIndex`、`isRegisterValue` 分类、`InstTable`/`users`、`PlacementAudit`、
  `SpillAnalysis`、`AirChecks` 都要处理“块参数/phi 定义”，跨挂起必须由 `SpillAnalysis`/`SlotLoads`
  正确 spill；分支实参是分支点使用。块参数使用独立 `block-param-*` 账目，
  不并入 `register-value-placement`。
- **backend 工作**：预扫 predecessor count/验证、`WipPhi` 延迟 finish、
  marker 延迟顺序；by-ref 类型；分支实参的值必须已经 resolve
  且支配 branch 所在 LLVM block。
- **跨域边界仍需槽**：call-result 的 ABI 结果指针临时槽（callee 通过 `?*anyopaque` 写）、
  跨挂起 frame/spill 槽、`ret_ptr`/隐藏结果参数、stack params 共享槽不会因块参数消失；跨挂起
  块参数值走通用 spill 帧槽与其他跨挂起值同机制，本方案删除的是整个 `value_container` 槽族
  （不存在 `value_container_stack`/`value_container_frame` 专用路径）；loop-switch 的 lowering
  自建操作数槽可由上述第二消费者一并消除（source `operand_alloc` 例外保留）。
- **门与语料**：`value-container-placement` / `value-container-load` 随 `value_container` 概念
  一并退役；`call-result-load` 的装载分组、`placement-reach` 的 `value_container` counts 删除或
  改成 block-param/spill 形状；`SlotLayout.Placement.valueContainer`、
  `BodyPrologue.serveValueContainerReads`、`Emitter.emitBr` 的 store 分支、
  `PlanTables.value_containers` 收集、活跃文档
  （`maintenance.md`/`glossary.md`/讨论档）需同批同步；`tests/zfn-value-container-*` 改为
  block-param/phi 用例，并覆盖跨挂起 spill（label def store 帧、use 按需 load）、
  `tests/block-multi-zcall-result.zig`、嵌套 block/loop break、zero-width、by-ref 聚合、
  Debug/Release 多模式；可能新增 AIR 校验单测（label 类型不匹配、无前驱非 void label、回边
  参数等，虽然源码层难以构造非法 AIR）。

**验收（实施时）：**

- AIR 形状：`z_label(T)` 声明块参数类型并定义块参数值 ref + `z_br(label, branch arg)`；`value_container`
  概念及其 `value_container_stack`/`value_container_frame`、专用放置/load/表全部不存在；
  `z_label(T)` 定义的块参数值跨挂起时按普通值进入 `SpillAnalysis`（def 处 store 到帧，use 由
  `SlotLoads` 分组按需 load）；`z_cond_br`/`z_switch_br`/entry dispatch 目标保持 void；
  零宽/void label 保留 T 但不建 phi（LLVM 仅 `has_value` 建 phi）；by-ref 聚合按指针 phi。
- 校验：平面 CFG 终检拒绝目标不存在、分支实参缺失/类型不匹配、物化 `z_label` 无 incoming 或
  fallthrough/`z_cond_br`/`z_switch_br` 进入非 void label、分支实参不支配 branch；codegen 防御性检查均命中内部
  错误而不是 LLVM verifier 崩溃。
- LLVM IR：前向边与 loop backedge 的 phi incoming 都完整；块首 phi 在 cold/coverage marker 前；
  merge 值与跨挂起值的 IR 检查（无 value_container 容器 alloca/store/load；跨挂起时出现帧槽
  spill store 与按需 load；含回边形状）；`tests/zfn-value-container-*` 改名/改写后值断言保持；
  ReleaseFast/ReleaseSmall 定向同样成立。
- 全量 `run-tests`/`run-reject`/`run-unit`/`gates` 绿；`placement-reach`/`call-result-load` 与
  新增 spill/phi 门同步，`value-container-*` 门退役；所有新增/变化的 pin 与 `docs/` 活文档同批
  更新，最后在本文件移除该条目。

### stack params merge_label 改为块参数（块参数首个消费者）

**优先级：中（基础块参数落地后独立提交）。**

**落地后可直接消除的现有“手写 phi”：** `Emitter.emitChildCall` 的非空 stack params 分支当前用
entry-zone `params_slot_alloc` 模拟 merge：setup 把 `tuple_opt` 写入该指针槽后 `z_br merge_label`，
resume 路径向同一槽写 `null` 后落入 `merge_label`，merge 处以 `load` 得到 `params_arg` 再发 call。
块参数（block param）落地后，这个槽就是纯粹的假 phi：

- setup 路径改为 `z_br(merge_label, tuple_opt)`；
- resume 路径改为 `z_br(merge_label, null_opt_const_anyopaque_ref)`；
- `merge_label` 变成带 `?*const anyopaque` 块参数的 `z_label(T)`，其块参数值直接作为 call 的 `params_arg`；
- 删除 `params_slot_alloc` 及其 alloca（`SlotLayout.ZcallStackParams`／`placeZcallStackParams`）、
  两条 store 与 merge 处的 load；
- 共享 `StackParams.storage_alloc` 仍保留（tuple 字节存储需要放在 entry zone 供 setup 写、跨 drive 重发）；
  空 tuple 路径仍然直接传 typed null、不建 merge label，行为不变。

这条现有代码路径是该机制的首个现成验收点：非空 stack params 的 zcall 在 LLVM IR 里不再有 params
pointer slot 的 alloca/store/load，merge 的 `?*const anyopaque` 来源是 `z_label` 参数；同步
`z-spec.md` §4／stack-param 讨论档与 `check-param-stack.py` 等相关门与语料。

### loop-switch head 参数化（块参数第二消费者）

**优先级：中（基础块参数落地后独立提交；基于当前 switch_dispatch 形状）。**

**同机制的第二个消费者（独立后续步骤）：loop-switch head 参数。** `loop_switch_br` 的
  dispatch key 本质上是一个每次重入都显式给出新值的循环头参数：首次进入由父 block 的
  `z_br(head_label, initial_operand)` 给出，`switch_dispatch` 改成 `z_br(head_label,
  next_operand)`，head `z_label(T)`（`T` = 现有 `z_switch_br` 的操作数/条件类型）的块参数值直接作为
  `z_switch_br` 的 operand，消除 head store/load、dispatch store 与 lowering 自建的
  `SlotLayout.loop_switch_stack` entry-zone alloca（`placeLoopSwitchOperands`）。零宽/折叠 switch
  不建参数、不建槽；若 source AIR 因 by-ref capture 存在 `operand_alloc`，那是 capture 地址
  语义的源码槽，不属于本项删除对象。当前 call-result 只有 caller-result 委托与共享
  `.stack`/`.frame` 槽；非委托结果先经自己的结果槽，`switch_dispatch` 是普通 reader，
  `serveCallResultReads` 会把它的 `.br.operand` 重指到结果槽的 `load`（或已有值），
  `emitSwitchDispatch` 直接把该普通 value ref 写入 loop-switch 槽并 `z_br` head。块参数落地后
  `emitSwitchDispatch` 可直接把该值作为 `z_br(head, value)` 的入参，不需要为“zcall 结果作为 next
  operand”另造形状；结果放置仍由 `zInstResultStaysInSegment` 决定 `.stack`/`.frame`。需同步
  `loop-switch-placement` 事件、`loop-switch-stack-placement` 等语料、placement 门与 z-spec 水线；
  因它依赖同一 `z_label(T)`/`z_br(value)` 能力，可作为基础落地后的独立提交。

- loop-switch 第二消费者（独立步骤）：head `z_label(T)` 接受初入/`switch_dispatch` 的 `z_br`
  分支实参，初入边显式带分支实参；`loop_switch_stack` 与 head/dispatch store/load 删除，零宽/折叠路径不变，
  source `operand_alloc` 保留；相关 placement 事件/门/语料同步。

### .alloc 存储生命周期锚点：以首次初始化写作为锚点（候选优化）

**现状：** `var x: T = zcall f();` 的源 AIR 顺序是 `%x = .alloc`、`.z_call`、`.store %x, %result`。
`PointerFlow.Flow` 以 `.alloc` 的定义点作为存储建立点，对 `.store`/后续使用问
`liveAcrossSuspend`；`.z_call` 位于 `.alloc` 与 `.store` 之间，于是判 `.crosses_suspend` 并提升进
`frame.locals`。但 `%x` 在 store 之前未初始化、没有任何可观察的读写或地址逃逸；只要初始化 store
及其后的全部使用都在同一 done segment（无后续挂起、无逃逸），entry-zone stack alloca 每次 drive
重新建立即可，不需要跨 drive 保留，提升到 frame 浪费帧槽。

**候选方案：** 不物理移动 `.alloc` 指令（会牵动 body member 顺序、EmissionOrder/UsersIndex 与
AIR 索引的相位），而在 `PointerFlow` 里选择逻辑锚点：对每个 `.alloc`，若它在首个 laid-down
初始化写之前没有任何 access/observe/escape/派生使用（debug records 等 silent 记录可忽略），且该
首个使用是直接写该 alloc 的初始化 `.store`/`.store_safe`（如 `var x = zcall f()` 的
`.bin_op.lhs == alloc` 的 store），则把该 store 作为 `liveAcrossSuspend` 的比较锚点，再正常走原有
派生/使用角色分类：所有后续使用同段且不逃逸 → `.stack`，任一使用跨后续挂起或逃逸（地址取出、
普通调用实参、return、asm/atomic、后续 zcall 等）→ `.frame`。

**注意：** “`.alloc` 紧邻在 `.z_call` 前且中间无 AIR”既非充分也非必要：参数求值 AIR、debug 记录
可位于两者之间；但若 store 之前存在写/读/派生/逃逸，或首个 store 不支配其他使用（分支/多初始化
路径），则不能只换锚点，应保守留 `.frame`。还必须验证取消路径 cleanup 不会读到这个尚未初始化的
变量（词法上通常不可能；若存在跨 cleanup 的读，按原有使用分类会因 cancel edge/挂起跨段进 frame）。
该优化实现前需补正反例：`var x = zcall f(); return x;` 期待 `alloc-placement` stack；
`var x = zcall f(); _ = zcall g(); return x;`、`return &x`、`&x` 逃逸进调用等必须仍为 frame；
并同步 placement gate/pin、frame-bytes 读数与 `docs/maintenance.md`。

**与 AstGen 重排方案的取舍（未采用无条件重排）：** 另一个想法是在 AstGen 先求值 RHS、再发
`.alloc x`、再 `.store x, value`，让lowering 自动看到 alloc 不跨挂起。但无条件重排会破坏 pointer
RL：`var x: T = .{...}` / 匿名 init / 控制流 provider 当前依赖先有 alloc 才能把 `&x` 作为 `.ptr`
RL 传入并逐字段直写（部分写、volatile/packed、零临时语义都在文档中钉住）；先求值 RHS 就没有目标
槽，只能造临时值再 store，改变语义/性能。若要做，必须先让 `AstRlAnnotate` 对 varDecl 返回并记录
“init 是否消费 pointer RL”，消费时保留现有 alloc-first 路径，不消费时才 value-first + alloc +
store（typed/inferred alloc、comptime var、`dbg_var_ptr` 顺序与 Sema 推断 alloc 解析都要同步）。
这个通用判据成立是因为：init 不消费 pointer RL 时 `alloc` 的唯一初始用途是外层初始化 store，
alloc 本身无运行期副作用，先求值 init 值、再 alloc/store 与现有顺序语义等价；不必只特判
`.call`/`.z_call`（它们只是最常见的非消费子集，特判会漏掉 `@as`/包装/控制流 value provider）。
但 value-first 路径必须用值语义的 result info（typed 显式类型 coercion；inferred 走
`alloc_inferred`+`store_to_inferred_ptr` 并验证 Sema 推断解析）而不是简单 `.none`，否则字面量/匿名
类型推断与 coercion 行为可能变化。这仍然是跨全 Zig 前端的上游行为改动，port/回归面大。相对而言
lowering 内的 `PointerFlow` 逻辑锚点只影响 zfn 放置、不改 AIR 顺序与 RL，优先推荐。
若比较“事后重排已生成的 ZIR/AIR 指令”则更棘手：ZIR/AIR 的 `Inst.Ref`/索引编码进指令与
`extra`、body slice、call/zcall 参数表、debug records 及各相位表，交换/插入指令要重映射所有引用并
重建支配/发射序，且 `z_lowering` 的快照—追加边界不允许改写旧索引；在 AstGen 源头决定“先发谁”
只是改变新指令的追加顺序，不需要任何 remap；或连顺序都不动、在 lowering 里换逻辑锚点。

### source-ast 桥把函数签名里的 `if` 归给函数，客户端校验拒绝整份记录

**优先级：稍低（源码索引桥的边界盲区，不影响编译器产物；但会让按 `src/` 批量索引的工具在
读文件阶段失败）。**

**当前状态：** `work/source-ast/run.sh src/dev.zig` 与 `work/source-ast/run.sh src/link.zig`
都能产出事实，但 `zig_source_ast_client.load_file` 在读取时抛出
`SourceAstError: ...: a conditional names a function whose body does not hold it`。
`src/dev.zig:358`、`:364`、`:373` 的 `check`/`checkAny`/`checkAll` 返回值是
`if (env.supports(...)) ... else noreturn`，`src/link.zig:566` 的 `File.cast` 返回值是
`if (dev.env.supports(...)) ?*tag.Type() else ?noreturn`；这些 `if` 都位于函数签名的返回类型里，
在声明范围内、在函数体 `{...}` 之前。

**触发边界：** `if` 表达式出现在函数签名／类型位置（至少包括返回类型）而不在函数体内。
源码索引桥生成 conditional 事实时，`containingFunction` 按函数的整个 `span`（含参数表、返回类型）
判断包含关系，于是把签名里的 `if` 归到该函数；客户端校验要求 conditional 的 span 落在该函数
`body_span` 内，因而拒绝整份文件。没有该边界的语法正常文件（如 `src/z_lowering/ParamFact.zig`）
可以加载。

**机理：** `work/source-ast/zig_source_ast_index.zig` 的 conditional 构造用
`containingFunction(index.functions.items, span, ...)`（约 `:539-545`），该 helper 比较
`candidate.span`（`:1120-1133`）；`zig_source_ast_client.py` 的 conditional 校验（`:249-255`）
要求 `owner.body_span` 包含它。对 `pub fn check(...) if (...) A else B { ... }`，`if` span
（`src/dev.zig` 的 `check` 为 11139..11184）落在 `FunctionFact.span`（含签名）内但早于
`body_span`（11185..11337）。同样的 `containingFunction(span)` 也服务 switch／loop／return
事实，需在同一修法里确认签名位置的 switch 是否同形，避免下一个类型位边界再次让整份记录不可读。

**候选修法与验收：** 让 conditional 的 owner 判定使用函数 `body_span`（与
`insideFunctionBody`／客户端校验的契约一致），签名／类型位置的 `if` 发布为
`function: null`，不改变它在文件中的 span；或若消费者确实需要“声明级”归属，则在桥与客户端
同时区分声明归属和 body 归属，而不是让一个 `function` 字段同时承担两种语义。补一个
source-ast 单测：`fn f() if (cond) A else B { ... }`（以及签名位置的 `switch` 若同受影响）能被
`load_file` 加载，并断言该 conditional 的 `function` 归属符合选定语义。验收：
`work/source-ast/run.sh` 自测与 `check-source-ast-bridge.sh` 全绿，`load_file` 对
`src/dev.zig`/`src/link.zig` 成功，按 `src/` 全量批量扫描不再因该边界 fail-closed；
`work/gates.sh` 默认全量绿。

### 内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard

**判据与取消语义见 `z-spec.md` §5.2／§5.5 及 `2026-12-08-zcall-site-inline.md` §5.2；本条只是
lowering 的保守漏省，不改变源码判据。**

**优先级：低（纯 lowering 的漏省；块参数落地后按新形状重评）。**

**当前状态：** 外层站点内联一个 callee 后，callee body 里若还留下一个未内联的尾 `zcall`，这个内层
站点的 cancel guard 仍然是保守保留的。临时 probe（指纹 `55c6184e`）用
`outer -> zcall mid -> zcall noinline leaf`：`mid` 是纯尾体、`leaf` 是 `noinline zfn`，所以
`mid` 被 `outer` 内联、`leaf` 的内层站点留在 inline body 里。`--verbose-air` 下：

- Debug 与 `-OReleaseFast`（未 strip）：`outer` 的内层站点后面有 `load(bool)`（`task.canceling`）
  + `z_cond_br`；guard 保留。
- `-OReleaseFast -fstrip`：inline block 被摊平，`outer` 的内层站点直接汇入外层 `ret`；guard 消失。

语义上这条 guard 的取消切断是空的：内层站点的 done 路只到 inline merge，随后是外层的纯返回；没有
caller-authored 指令、结果读或 cleanup。所以这是漏省，不是正确性缺口。**当前没有 pin**，因为改前 IR 是反例。

**机理：两道门叠在一起。**

1. 内层站点的结果读者是到 inline merge 的 `br`。当前 `collectCallResults` 只把唯一 immediate
   `.ret`/`.ret_safe` 委托给 caller-result 位置，其余站点（包括这个 `br` 读者）进入 caller-side
   槽；`callTailShape` 对未委托站点返回 null，所以 `collectCallTails` 在第一道门就跳过。这里是
   内联 merge 的值容器，不是普通 block/loop 容器；把 `br` 容器尾一律放开会把所有容器尾都变成
   候选，不能这么做。
2. 即使把第一道门放开，`callContinuationIsPureReturn` 仍在**站点所属的 body**里扫 continuation：
   它只接受 `ret`/`ret_safe`/`ret_load` 以及不落代码的记录，遇到指向 inline merge 的 `br` 仍然
   返回 false。inline block 被摊平时没有这条 `br`，所以第二道门不触发；物化时它一直在。

**候选实现（推荐：受限的 inline-merge continuation，而不是无条件看穿 `br`）：**

1. **BodyTree 暴露 inline merge 关系。** 给 `BodyTree` 加只读访问器，返回一个 body 的 owner
   （inline body 的 owner 是 `dbg_inline_block`/`block` 的 AIR 指令）和父 body；或在现有
   `bodyKind` 旁边加 `inlineOwner(body_id)`。只允许沿着 inline body 的 owner 向上走，不能把任意
   block/loop 的 `br` 当 inline merge。这里有一个实现前必须确认的点：`resolveAnalyzedBlock` 在
   `need_debug_scope == false` 且多返回值时可能把 inline block 物化成普通 `.block`，而
   `BodyTree` 按 owner tag 会把它记成 `.block_body`，与源码 block 无法区分；要么给内联块保留一个
   独立标记（AIR payload 或 BodyTree 的 inline 归属表），要么先只支持 `.dbg_inline_block`
   （`.inline_body`），不要把普通 `.block_body` 放进来。
2. **给 `CallTailShape` 增加一种受限形状**，例如 `inline_merge_then_pure_exit`，携带 inline owner。
   `callTailShape` 只在结果经 inline merge 且父 continuation 通过下面的递归检查时返回它；普通
   容器尾仍然 null。这样既有委托/槽语义不变，只是把“内联 merge 的纯尾”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点有 cleanup child 时 `collectCallTails` 仍然直接跳过；内层站点自己的
   `callTailShape` 仍必须成立（当前只有委托或零宽直接返回命中）。
5. **不要选“把 inline block 提前摊平”**：那会丢 `.dbg_inline_block` 的 debug scope，等于为了
   lowering 的省列改 Sema 的调试信息；也不要把内层站点的结果改写成外层结果指针，那会动 inline
   merge 的投递、coercion 与 safety 归属，收益不值得。

**验收：**

- 新 pin：上面的 `outer -> zcall mid -> zcall noinline leaf` 形状，在物化 inline block 的 Debug
  IR 里，内层站点**没有** `task.canceling` load；另加一个控制形状，让 inline merge 之后的父
  continuation 有 caller-authored 指令（例如内联内容之后再计算/读结果），控制形状必须保留 guard。可以扩展现有
  `check-zcall-tail-cancel.py` 的 `EXPECT`，或另开一个只读 IR 的门；门必须能区分“内层站点没有
  guard”和“别的 cancel 读”。
- 运行期取消用例：取消落在内层站点，任务终态 `.canceled`，内层站点之后的 caller-authored 指令不执行；与未
  内联对照的 `frame-bytes` 读数一致（本条只删 `load(bool)` + `z_cond_br`，不改帧字节）。
- 全量 `run-tests`/`run-reject`/`run-unit`/`gates`，以及 `zcall-inline`、`zcall-tail-cancel`、
  `zcall-frame-transfer`、`zcall-pc-store`；ReleaseFast/Small 的定向用例。
- 反例必须保留：普通 `.value_container`（loop/block 容器）、父 continuation 有 caller-authored 指令、内层站点
  有 cleanup、`br` 不是终止成员，都不能省 guard。

**取舍：** 收益是每个嵌套尾站点少一次 `canceling` load 与一条条件分支，不减少帧、参数或调用层数；
实现要在 `PlanTables` 里加一条跨 body 的受限递归与一个 `CallTailShape` 变体，复杂度高于一条
`br` 分支。重开判据：真实语料出现“内联 compositor 的尾站点”且 IR/尺寸读数值得，或以后把
`CallTailShape` 扩成跨 body 的尾证书；否则保持保守，guard 不影响正确性。

### loop switch re-dispatch 的直接分发（候选）

**优先级：低（候选；依赖 loop-switch head 参数化后的新形状，届时重评/重设计）。** 收益只在 loop switch 的 `continue` 重派发路径；当前非零宽路径保留 store + head load，零位路径保留无槽捷径。

**现状：** zfn 的 loop switch 头部用 `z_switch_br` 做初始分发；`continue` 对应的源
`switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到 head，
head 从槽位 load 后重新派发。call-result 的 loop-switch direct 已删除，dispatch 的 operand 是普通
reader：结果先从自己的 call-result 槽 load（或来自普通值），再由 dispatch 的 store 写入
loop-switch 操作数槽；零位操作数没有槽位、无 store、也无 head load/比较，只发 `z_br` head（或
folded case 的 `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非零位：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除零位操作数的现有优化。

**验收：** 非零位（有 slot/store 与 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### 参考基线：frame.locals 最终四类 slot source（多数已实现）

**优先级：参考条目（无新增正确性缺口；多数机制已存在）。**

参考基线把 `frame.locals` 的 slot source 归为四类（当前实现另有 `value_container` 与 `ret_slot` 两类，见 `FrameSlotSource`）：

1. **`alloc`**：`PointerFlow` 判定跨挂起访问/地址观察或地址逃逸时进帧。已实现：源 `.alloc` 不发射，所有 uses 改写为 `frame.locals[i]` 字段指针；留在原生栈上的 `.alloc` 仍发射原指令（`BodyPrologue.rewriteStorage`、`Emitter` 的 `.alloc` 分支）。
2. **`register_value`**：有运行期位的值定义，至少一个 emitted reader 与 def crossing 时进帧。已实现（`SpillAnalysis`/`BodyPrologue.emitSpills`）：def 点 store 到槽；仅 crossing reader 进入 `groupReaders`，每个 crossing group 一条 slot load；非 crossing reader 保持原 def ref，不改写、不发 load；无 reader 或只有 debug record 不开槽、不改写。覆盖普通值定义：`load`、`struct_field_val`、`array_elem_val`/`slice_elem_val`/`ptr_elem_val` 等字段/元素访问、算术/转换与普通 `.call` 结果；`isRegisterValue` 是排除 body container 与 `non_register` 的保守补集判定，`alloc`/`arg`/`ret_ptr`/z 原语由各自 source 处理；不产生值的副作用 tag（`store`/原子写/`prefetch` 等）虽落入该集合，但无 reader ⇒ 无 crossing、无槽、无 def store、无 slot load、无 AIR 改写，属于无害的保守分类。
3. **`call_result`**：来源为 `.caller_result` 委托、共享 `.stack` 槽、`.frame` 槽。委托仅用于唯一 immediate `.ret`/`.ret_safe`、两侧经 `resolveInferredErrorSetUnion` 解析后 UserRet 精确相同且 caller 有运行期结果位置；callee 自己的 `ret_ptr` 结果位置由 `PointerFlow` 判定为 direct 或 frame 槽 + 终态复制，保证隐藏结果位置只由终态写入。委托写 caller 隐藏结果位置，无槽无 load/store，不是独立挡位。其余站点由 callee 写结果槽，caller 所有 reader 从槽读回并按 `SlotLoads` 分组：无 crossing 的入口区 `.stack` 槽共享一个 entry-zone alloca（大小/对齐取各站点最大值，每站点按自身类型取 bitcast 指针）；任一 crossing 用 `.frame` 槽。无 reader 站点仍建 `.stack` 槽并传合法对齐结果指针（ABI 契约），只是不装 load。取消 guard 仅对委托纯 ret 与零宽纯 ret 省略。
4. **`resume_value`**：保持独立 source，不并入 `register_value`；三档行为见 `参考基线：resume value 保持独立放置（无 reader / 全非 crossing / 任一 crossing 三档）`。`.direct` 与 `.frame` 的 materialize/分组/save-reader 复用已在 `serveYieldReads`/`serveDirectYieldReads`/`serveGroupedYieldReads` 与 `Emitter.emitYieldResumeSave`/`redirectSaveReaders` 中实现；无 reader 不发 state access、payload／slot 指针与 load（`serveYieldReads` 先收 emitted reader，全部无 reader 时不调用 `payloadStatePointer`），由 `tests/zfn-resume-value-no-reader.zig`／`tests/zfn-resume-value-void.zig` 与 `resume-value-load` 门钉住。

**边界与现状：**

- `frame.params` 与 `frame.child` 是其他组，不算 `locals` 的 source；隐藏参数/形参走 `FrameLayout` 参数组与 `ParamFact`。
- `loop_switch_stack` 是 entry-zone stack，不在帧里；其在块参数 head 参数化落地后删除，见 `loop-switch head 参数化（块参数第二消费者）`。
- 当前 `FrameSlotSource` 仍含 `value_container`，待块参数落地后随整个概念删除；call-result 的四个 direct 形状已全部删除，只剩 `.caller_result` 委托不占 `FrameSlotSource`，`.stack` 与 `.frame` 是仅有的非委托结果槽来源。
- `resume_value` 的 `.none` 是行为分档名，不是当前 placement 枚举成员；无 reader 在今天 `resume-value-placement` 里计入 `direct`（无 load/store）。若未来要独立 `.none` 档名，需同批改日志 schema/audit/门，否则保持按行为规则记录。
- `FrameSlotSource` 的每个成员都由 `FrameLayout.local_sources` 记录并进入 `PlacementAudit` 的 `locals-placement` 分区断言；新增 source 必须同步放置事件、`maintenance.md` 与 placement 门。

**已实现、无需改动：** `alloc` 的栈/帧放置与 uses 改写；`register_value` 的 crossing 过滤与 group load 共享；`resume_value` 的 direct 分组 load 与 frame 的 `%v` 复用/跨段 slot load；`call_result` 的 caller-result 委托、共享 `.stack`/`.frame` 槽与槽内 load 分组。

**优化候选（不改变四类 source）：**

- 多个 framed yield 共用一个 `task -> state` 指针派生：当前 `Emitter.emitYieldResumeSave` 每个 framed yield 各发一次 `TaskAbi.emitStateAccess`；`payloadStatePointer` 只在 body 级为有 reader 的 direct yield 发一次。共享一份 state 指针可减少 Debug 下重复的 `bitcast`/状态字段指针（Release 下 LLVM 通常可 CSE；属低优先级候选，不改变帧字节与语义）。

**命名保持：** 保留 `register_value` / `isRegisterValue` / `register-value-placement` / `register-value-load` 等现有名字，不改 `air_value` / `ssa_value` / `virtual_register`：四类 source 都产生 AIR value，`air_value` 会抹掉“普通 SSA/虚拟寄存器式值 vs ABI/地址/suspend 来源”的区分；`isRegisterValue` 是保守 tag 补集而非“能产值”谓词；AIR 整体也不是正式 SSA。若担心“寄存器”被误读为物理寄存器，只补 `glossary.md` 的说明，不做跨日志/门/测试的大改名。

### 参考基线：resume value 保持独立放置（无 reader / 全非 crossing / 任一 crossing 三档）

**优先级：参考基线（设计固化；无 reader 行为已实现并由门钉住）。**

**结论：** `resume_value` 保持为独立的放置路径与 `FrameSlotSource.resume_value`（仅 frame 档
占槽），不并入通用 `register_value` spill；两者只共享 `SlotLoads` 的分组/合并/preheader/
branch/delivery 引擎与 `FrameLayout` 的槽分配机械。理由是 `@yield` 结果不是 caller 侧 SSA def：
其存储来自 task `.resuming` payload，无 crossing 时应把 load 推迟到 reader 分组处，无 reader 时
完全不 materialize；通用 register-value 的“continuation 处先 materialize load 成 def，再按
crossing spill”会强制无 crossing/无 reader 也发提前 load，失去这两档的惰性收益。

**三档模型（按 emitted reader）：**

**AIR 形状：** `_ = @yield()` 仍产生 `.z_yield` 指令及其 `ResumeArg` 结果 ref，只是没有 emitted reader；`ResumeArg = void` 的 `@yield()` 仍产生 `.z_yield`，结果零宽进入 `zero_width_yields`，无任何 payload 材料。

1. **无 reader**：continuation 不发 `load %task.payload`；无 store/load/ref 改写；也不发只为
   materialize 服务的 state/payload 指针材料。`serveYieldReads` 先收集 emitted reader，0 reader 的
   yield 直接跳过：不建 payload 指针、不建 frame slot；全部 yield 都无 reader 时连 `payloadStatePointer`
   的 task/state access 也不发。`ResumeArg = void` 仍走 `zero_width_yields`，同样无 payload 材料。
   钉子：`tests/zfn-resume-value-no-reader.zig` 与 `tests/zfn-resume-value-void.zig`；
   `resume-value-load` 门读 pre-opt IR 断言无 task-field／payload 指针，`.direct` 对前者仍由
   `resume-value-placement` 记 `total=1 direct=1 frame=0 direct_bytes=4 frame_bytes=0`（后者不进该事件）。
2. **有 reader 且全部非 crossing**：`.direct`；不在 continuation 发 load。每个
   `SlotLoads.groupReaders` 组从 `.resuming` payload 发自己的 load（现有 `serveDirectYieldReads`
   → `groupReaders`/`installGroupedLoads`），循环/分支/preheader 共享规则不变。
3. **任一 reader crossing**：分配 `frame.locals` 槽（`FrameSlotSource.resume_value`）；
   continuation 立即 `%v = load %task.payload; store %frame.locals[i], %v`（同 register-value
   def-store：不能推迟到下一 segment，每次 drive 重新进入函数，SSA/寄存器 ref 不跨 drive 存活）。
   然后走通用 `SlotLoads` 引擎：从 continuation 起同 segment 的 reader 组直接改写为 `%v`
   （不再发 payload load）；只有 crossing 组的各 group 从 `frame.locals[i]` 发 load。当前由
   `serveGroupedYieldReads` 分 `yield_save_readers`（经 `redirectSaveReaders` 指向 `%v`）与
   `slot_readers`（分组 slot load），`emitYieldResumeSave` 发 `%v` 与 store。

同 segment 判定必须与 placement 的 crossing 判据同源（`zInstResultStaysInSegment` 的 `.z_value`
查询与 `resumeSaveReachesReader` 的 continuation 起点语义对齐），避免分派与槽决策漂移；
`resume-value-load` 日志与 `resume-value-placement` 的 `direct`/`frame` 计数继续分别记录读者 load
数与放置，frame 槽计入 `locals-placement`。

**不做：** 不把 yield 并入 `SpillAnalysis` 的 `register_value`；不把 `.z_yield` 塞进
`isRegisterValue`；不在无 reader/全非 crossing 时提前 load；不改 `zcall_result`（其跨函数结果槽
与 `resume_value` 是不同来源，仅共享 `SlotLoads` 分组）。

**验收：**

- 新增/补充无 reader 的有运行期位 `_ = @yield()` 用例：`resume-value-placement` 记 `direct`、无
  `resume-value-load` 行、IR 无 payload load/state-payload 指针材料（或至少无 load/store）、无帧
  槽、帧字节不变；`ResumeArg = void` 的 `@yield()` 仍走 `zero_width_yields`，无任何 payload
  材料。
- 全非 crossing 多组（分支/循环/preheader）用例保持每组 load 从 payload、continuation 无提前
  load；`resume-value-load` 的 `direct` pin 不变。
- crossing 用例保持 continuation `%v` + frame store；同段 reader 直接引用 `%v`，仅 crossing 组
  发 frame slot load；`resume-value-placement` `frame` 计数、`FrameSlotSource.resume_value`、
  `locals-placement`、`frame-bytes`、`placement-reach`/`resume-value-load` 门与 pin 同步；现有
  `tests/zfn-resume-value-load-*`、`tests/resume-value-placement.zig` 保持覆盖。
- 文档同步：`docs/maintenance.md`（`serveYieldReads` 三档、无 reader 规则）、`docs/glossary.md`
  （resume value 行）、`docs/discussions/2026-11-04-placement-family.md` 与结果位置讨论档；全量
  `run-tests`/`run-reject`/`run-unit`/`gates` 绿，移除本条目时写明实现位置与读数。

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：最低（上游既有 bug，不是本 fork 引入；修法明确，排在所有 open 条目之后）。**

**当前状态：** 在指纹 `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上，
`tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig`、`...-optional-layout-crash.zig`、
`...-error-set-layout-crash.zig` 三份 exhibit 稳定复现编译器中止：auto-layout struct、非
ptr-like optional、`anyerror` 作数组元素时，`[1]T → [1]u16` 的 `@bitCast` 都是 `rc=134`
（SIGABRT）；第一份在 `-OReleaseFast` 下同样中止。`./zig ast-check` 返回 0，必须走到 Sema
才现形。同一 auto-struct 数组改成运行期未知值反而编译通过，comptime 与 runtime 两条路径
判决不一致。本条只登记，未改 `src/`。

**机理：** `zirBitcast` 的拒绝分支覆盖顶层的 `.error_set`、`.optional`、auto layout 的
`.struct`／`.union`（`src/Sema.zig:12403`、`:12467`、`:12450`、`:12513`），但 `.array`／`.vector`
在两个 switch 里都是无条件放行分支（`:12455-12459`、`:12518-12522`），没有检查元素布局。`resolveLayout` 对数组只递归解析元素
布局、不拒绝（`src/Type.zig:3644`），而 `Type.hasWellDefinedLayout` 对数组恰恰按元素判定
（`:698`），对 auto struct、非 ptr-like optional、error set 都是 false。comptime 值进入
`sema.bitCastVal`（`src/Sema.zig:33222`），撞上 `src/Sema/bitcast.zig:85` 的
`assert(val_ty.hasWellDefinedLayout(zcu))`，把非法输入变成 SIGABRT。

**边界：** 上游 0.15.2 基线有同一断言（`git --git-dir=.git-upstream` 的
`src/Sema/bitcast.zig:85`），不是本 fork 引入；但本仓 `tests-reject/` 的契约是“优雅拒绝，
不得崩溃”。本条只管布局漏拒，与 error set／enum 的 note 缺口、float↔int 的数值转换语义是
三件事，后两者另行决策。

**候选修法与验收：** 在 `zirBitcast` 对 `.array`／`.vector` 的 dest 与 operand 各查一次元素
类型的 `hasWellDefinedLayout`，沿用现有 “does not have a guaranteed in-memory layout” 诊断
优雅拒绝；不要把 `bitCastInner` 的断言改成兜底返回错误，那会让前端继续放行非法类型。修后
三份 exhibit 转成 `tests-reject/rej-bitcast-array-<variant>-no-layout.zig`，用 `// error:`
钉住诊断，`run-reject.sh` 全绿、`annot` 门 mismatch=0，`run-bug.sh` 空池（rc=2），
`gates.sh` 默认全量绿；comptime 与 runtime 两条路径都不得再接受该形状。

### 普通函数的零位 switch 操作数在后端 jump table 规划处崩溃

**优先级：最低（上游既有 bug，不是本 pass 引入；先按上游形状修，不为它改测试期望，排在所有 open 条目之后）。**

**当前状态：** `tests-bug/void-switch-ordinary.zig` 从 `tests-probe/` 移入；在 stage3 构建指纹
`4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上 `CRASH rc=134`，栈首是
`src/codegen/llvm.zig:6818 airSwitchBr` 的 tag 白名单 `else => unreachable`（移动前
`run-probe.sh void-switch-ordinary` 的 1/1 读数见 `work/log/run-probe-1207-145810`）。
`tests/zst-loop-switch-*` 钉的是 z pass 内已折叠的同形状，两者仍可对照。

**机理：** 带 `continue :sw` 的 switch 使操作数留在运行期；0.15.2 Sema 只拦 comptime-only 类型，
零位运行期类型（`void`、`u0`、单变体 enum）照样发 `loop_switch_br`。后端 `airSwitchBr` 的 jump
table 规划假定操作数有运行位且 case 列表非空：tag 白名单落到 `unreachable`，`lowerValue` 走到
`Builder.intType(0)`，`switchCaseItemRange` 解包 null。上游自 0.16.0 起在 Sema 按
`onePossibleValue` 折叠成 `loop`/`block`（`continue` 发 `repeat`），并让 `switchCaseItemRange` 返回
`?[2]Value`（`docs/port-checklist.md` §9）。

**边界：** z pass 的零位 loop switch 折叠（`singleValueRef`）本来就覆盖 zfn 体内这类操作数；
本条是后端／上游形状，不是 pass 引入，不靠改测试期望消掉。`tests/zst-loop-switch-*` 继续作为
pass 内正例。

**候选修法与验收：** 把上游两处形状拉进来，或在本仓后端做等价折叠；不要把 `unreachable` 改成
吞掉错误的兜底。修后该文件的 `machine()` 应返回 1（自带 `@panic` 断言），转正到
`tests/void-switch-ordinary.zig` 并从 `tests-bug/` 删除；`run-bug.sh` 不再包含该 exhibit，
`gates.sh` 默认全量绿，且按 `port-checklist.md` §9 复核 pass 的折叠是否已冗余。

## 2. 当前水线（唯一基准）

指纹 `057d2f67e7be574e12290edaff3a47915472be23ec810adb06ed9a2c603f9661`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比）。
本水线（2026-12-18 ret-location 命名、指针派生、TLS 语义与 direct resume 快照收口：`RetLocation`/`ret_location` 为 tagged union（`.none` / `.direct: Type` / `.frame: Type`；frame 布局槽 `SlotLayout.ret_slot`，prologue 字段指针 `SlotLayout.ret_slot_ptr`，来源 `FrameSlotSource.ret_slot`，日志事件 `ret-location-placement`），`result_ptr`/`ResultPointer`/`callResultLocation` 继续表示 ABI 隐藏结果与 zcall 结果；`ret_location == .direct` 的 zfn 在 yield 续点先做一次 direct resume 快照 load（`SlotLoads.installContinuationSnapshot`，`anchor_kind=continuation`），避免 root `state.done`/`.resuming` 共享载荷被结果字段写提前覆盖，仍保持 `ret-location-placement direct=1 frame=0`；失败构造器收进 `Failure` 命名空间并按 decl literal 调用（`sink.fail(.decodeAir(...))`）；`FailureSink.fail` 取代旧写入口，per-body 对象字段统一为 `failure_sink`、局部量与参数统一为 `sink`；`AirChecks` 持有 `logViolation` 与 `air-check` 事件，`LoweredAirViolation` token 统一 `lowered-*` 族前缀（`z_inst_remaining` -> `lowered-z-inst-remaining`）；decl literal 与深层类型路径别名的风格规则见 `docs/conventions.md` §7.6–§7.7；其余同上。抽出 `PointerFlow` 共享指针派生闭包（`State`/`UseRole`/`Flow`/`FlowInput`），同时服务 `.alloc` 根与合并的 `.ret_ptr` 结果位置根；`.alloc` 判决与全部 alloc 日志集中到 `SlotLayout.promoteLocals`，统一 `alloc-promotion: func=... inst=... reason=...` 首行与 `alloc-promotion: func=... inst=... also_reason=...` 后续行；结构体封装的输入统一为单数 `input: XxxInput`（`FlowInput`/`SlotLayoutInput`/`BodyEmissionInput`/`MatchInput`/`DriveInput`，规则见 `docs/conventions.md` §7）；`PlanTables.decideRetLocation`/`retLocationDecision` 在 `SlotLayout.init` 和 prologue 改写前决策，无跨挂起访问/逃逸且全部访问在 terminal 段时 `ret_ptr` uses 直指 caller 隐藏结果位置，否则 `SlotLayout` 开 `FrameSlotSource.ret_slot` 槽、`BodyPrologue.rewriteStorage` 重定向全部 `ret_ptr` 派生指针、`Emitter.emitRet` 在 `.ret_load` 复制到隐藏 `result`；删除 `resultLocationWritesTerminal`/`publishResultWrites`/`zfn_result_writes_terminal`/`callee_result_writes_terminal` 与 collectCallResults/callResult 的 terminal 特判，`FrameSignature` 在 spawn rebuild 重算并核对结果位置决定；`PlacementAudit` 新增 `ret-location-placement` 事件；删除 `SpillAnalysis.isRematerializablePlace`/`SpillRecord.remat_defs`/`BodyPrologue.emitRematPlace` 与 remat 循环，`SlotLoads.redirectRead` 收回私有，跨挂起 TLS 指针按普通 spill value 冻结并在恢复 drive 读回；`tests-bug` 的三颗 root `state.done`/`.resuming` 重叠 exhibit 转正为 `tests/ret-location-root-done-payload-{yield,zcall,small}.zig`，新增 tagged-union 早写、字段指针跨挂起、terminal-only direct、混合 ret、取消前复制、实时 TLS 与投影冻结钉子；门清理 `check-call-result-load` 按签名定位结果指针、`check-param-stack` 按 `func=` 直接汇总 worker 的 placement 行、`check-placement-reach` 增加结果位置事件引脚并以 pre-opt IR 校验共享 alloca 对齐；`RetLocation.frame` 只携带返回类型，布局槽与 prologue 字段指针分别归 `SlotLayout.ret_slot`／`ret_slot_ptr`，`PlanTables` 决策保持不可变；`installContinuationSnapshot` 缺少续点、锚点不在挂起之后、锚点不支配 reader 或跨段时直接 abort（fail-closed，不再回退旧分组）；逐 zfn 的 placement／load／frame／alloc 日志首字段统一为 `func=`，结果位置测试前缀统一为 `tests/ret-location-*`，门 `alloc-placement-reach` 按其观测属性命名；其上保留 2026-12-16 隐藏参数角色收敛、空 tuple 元数据与 `params` 属性、2026-12-16 参数 load 环判定、2026-12-15 分支/try 覆盖点与 stack 参数传递、2026-12-15 zcall 结果放置收敛与 `call-result-placement` 尾附 `stack_alloca_count/bytes/align`；机制与取舍见 `docs/discussions/2026-12-18-zcall-result-placement.md`、`docs/z-spec.md` 与 `docs/maintenance.md`）：

- 编译器：`./work/build.sh` **BUILD OK**，stage3 **ReleaseSafe**、`0.15.2+co.057d2f67...`（安全检查全开、panic 文本、完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成 `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与分配器把 ReleaseSafe 划到开发档）。
- Debug 全量：`./work/run-tests.sh` **862/862 PASS**（新增 `ret-location-direct-resume-snapshot`、`ret-location-delegated-resume-snapshot`）；`./work/run-reject.sh` **150/150 REJECT**；`./work/run-unit.sh` **158/158 PASS**。
- 结构门：`./work/gates.sh` **pass=65 red=0 skip=0**。
- Release 定向：`ZIG_CO_ZFLAGS=-OReleaseFast` 与 `-OReleaseSmall` 的 `ret-location` 关键词各 **10/10 PASS**（三例 safety-only 被 `mode-scope` 排除）；完整 Release 矩阵、`run-coroutine-cost.sh bench-resume`、`run-bug.sh`、输出一致性对照、全量帧字节与参数普查、`shape-matrix.py metrics`、`run-shape.sh`、`run-probe.sh`、`run-cross-targets.sh`、`slot-load-census.py` 本轮未重跑；上一指纹（06a26d69）的 Release 53/53 与 bench-resume 读数仅作历史参考。
- 在账 bug：`tests-bug/` 保留三份 `bug-bitcast-array-*-layout-crash` 与 `void-switch-ordinary`（`run-bug.sh` 本轮未重跑，既有 crash=4/4 记录）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
