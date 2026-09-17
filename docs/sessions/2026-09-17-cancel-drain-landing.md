# cancel 排水通道：`z_call` 站点的 defer 一次性执行（通道已通，差最后一段发射）

2026-09-17 晚。目标用例 `tests-bug/cancel-defer-unwind.zig`（池里最后一个）。
**当前**：通道在 `773747d0` 里是"可记录、可拼接"的中性形态；本轮把它**打通到能真跑** ✓，
但最后一段（把排水体交给发射器的正常路径 ✓）未完成 ✗ ⇒ **未落地**，工作补丁留档在
`work/tmp/drain-activation.patch`（4 个文件、+80/−45 ✓）。

## 语义目标

`z_call` 的 done 路先查 `t.canceling`。取消时切掉本站之后的尾巴，但**该站点当时活着的普通 defer 必须
恰好执行一次**（`normal_only`：取消不是错误返回，errdefer 不跑）。终态 `.canceled` 由驱动侧改判，早已正确。

## 三段接线

1. **AstGen** —— `zEmitSiteDrain` 在 `zCallExpr` 尾部、`callExpr` 返回之后调用。此处
   `genDefers(&drain_gz, &fn_gz.base, scope, .normal_only)` 得到的正是"此刻活着的普通 defer 链"，
   与正常出口同一个函数。链空 ⇒ 零发射。非空 ⇒ 把子块指令表拼进 `extra`（与 defer 路径同约定 ✓），
   再用**调用方自己的 `gz`** 发一条 `.z_defer_drain` 标记，载荷 `{index, len}`。
2. **Sema** —— `zirZDeferDrain` 把该 range 分析进**侧子块**（`Block.makeSubBlock()` 用
   `.instructions = .{}` 独立列表 ⇒ 真的"绝不内联" ✓），把**子块登记的那张成员表**拷进
   `Zcu.z_drain_ranges[{func, site}]`。站点锚由 `zirZCall` 尾部的 `z_last_zcall` 提供。
3. **平面发射器** —— `emitCancelGuard`：有记录时把 `cond_br(canceling, done, cont)` 改成
   `cond_br(canceling, drain_label, cont)`，在 `drain_label` 处排水、再 `z_br done`；无记录时形状逐字节不变。
   `flatCfgEmitPlan` 成功路径上的**接线契约**：记录了却没人拼接 ⇒ `std.debug.panic`，不静默漏 defer。

## 五个坑（前四个已实测解决，第五个已定位并定了修法）

### 1. 子块的指令表与父块**共享缓冲**（`GenZir.makeSubBlock`：`.instructions = gz.instructions`）

`unstack()` 只把**子块自己那份**长度回卷到创建水位。所以：往子块 `add` 的指令**永远进不了父块 body**
（父块下次 append 覆盖那个槽，标记索引被丢出被分析的 body）——这就是"AstGen 明明发射了、Sema 从不进入"
的真因；反过来 `deinit` 子块的列表会**释放父块正在用的缓冲**（症状：`AstGen.add` → `sliceAsBytes` 整数溢出崩）。
⇒ 标记必须用**调用方自己的 `gz`**、且在子块 unstack **之后**发。

### 2. 被 analyzer 走的 body 必须以终止指令收尾

`analyzeBodyInner` 的循环只靠终止指令结束，body"自然走完"会 `body[i]` 越界（`Sema.zig:1148`）。
defer 的 body 恒以 `_ = try defer_gen.addBreak(.break_inline, @enumFromInt(0), .void_value);` 收尾
（`AstGen.zig:3213`），排水体照抄。

### 3. 该 `.break_inline` 让 walk 返回 `error.ComptimeBreak`

既定契约：`analyzeBodyInner` 的 `.@"defer"` 分支就是这么接的。`zirZDeferDrain` 必须同样接住，否则
`analyzeFnBody` 把它当意外的 comptime 控制流走到 `unreachable`（`Sema.zig:1050`）。

### 4. **记录哪一批 AIR：必须是"侧子块的成员表"，不能是"AIR 表前后水位"**

* 成员表**不连续**是正常的：defer 体内若含内联块，子块会为它建**容器指令**并把容器子体登记在**自己的
  列表**里 ⇒ 成员表出现空洞。空洞里的指令**已经能通过容器被走到**。
* 一度改成"取 AIR 表水位 `[air_top, len)`"，结果把容器子体**又当顶层成员**排了一遍 ⇒ 重复发射 + 形状错配
  ⇒ `assertLowered` → `assertChildren` 在 `.block` 分支读 `ty_pl` 时命中**无标签联合取错字段**崩
  （`bnd-defer-plain` / `cancel-defer-mixed` / `zcall-defer` 三例）。
⇒ `ZDrainRange` 改存 `std.ArrayListUnmanaged(Air.Inst.Index)`（成员表），发射器按表逐条走 ✓，
并顺带把 `drains_used` 的标识从"首索引"改成**站点标记**（接线契约的比较对象 ✓）。

### 5. **已定位**：排水成员必须走 `emitBody`，不能 `body.append(member)`

修完 4 之后仍有一例 `tests/defer-zcall-result.zig` 由 pass 变 reject ✗，两次实测把根因钉成了链式两层：

1. `defer g_result = r;` 的排水副本读的是 `z_call` **标记本身**（`ref=6 tag=z_call user=store_safe`
   ⇒ `dangling operand`）。原因：标记消费者的重定向按 `order_walk.seg_of`（"它前面有几个站点"）过滤，
   排水成员没登记 ⇒ 被跳过。**修法（已验证有效 ✓）**：在 `order_walk.walk(0)` 之后，为每个站点把其排水
   成员登记为 `seg_of[member] = seg_of[site] + 1`（语义上它们正是"该站点返回之后"的代码 ✓）⇒
   标记被改写成槽读取（`ref=31 tag=load` ✓）。
2. 但那次 load **被排到使用点之后**（`def_pos=93 > use_pos=67`，`def_block=NONE` ⇒
   `emit-verify-place` / `emit-verify-dominance` 弃权）。原因：我**直接 append 原始 AIR 指针** ✗，
   绕过了 `emitBody` 的逐条机制——**待发射的 load**（`use_loads` ✓）、容器展开、终端处理都不生效。
   ⇒ 这正是既有教训"**合成/复用指令必须走发射器的正常路径**"的又一次现形。

**优雅修法（下一步）**：让**排水成为一等 body**，而不是手拼 append：

* `CfgSurvey` 增一个 slot 变体（如 `.z_drain_body`），在 survey 构建后为每个排水
  `addBody(sema, owner = null, slot = .z_drain_body, aux, depth = 0, members, nest_depth = 0)`；
  `owner = null` 与 root body 同形，`childBodyId` 按 `(owner, slot)` 查不会撞。
* `FlatOrderWalk`：显式 `walk(drain_id)`（不可从 body 0 到达 ⇒ 必须显式走一遍 ✓）——段号、容器递归
  会自动正确，**上一节手写的 `seg_of` 登记即可删掉** ✓。
* 发射器：`emitCancelGuard` 里 `emitBody(drain_id, null)` + `z_br done_id`，删掉逐个 `body.append`。
* 需要确认：audit/verifier 对"不可从 root 到达的 body"是否接受（`contract violation 0 / 614 cases` 那条守卫 ✓）。

## 当前状态（诚实）

* 树已回到 `773747d0` 的已验证中性态（指纹 `46999494…` ✓）；用例仍在 `tests-bug/` ⇒ 池 **1**。
* 水线：`tests/` 458/458、形状矩阵 156/156、`run-reject.sh` rc=0。
* 补丁 `work/tmp/drain-activation.patch` 打上后：`cancel-defer-unwind` **通过** ✓、
  `bnd-defer-plain` / `cancel-defer-mixed` / `zcall-defer` / `mixed-yield-zcall-defer-cross` **通过** ✓、
  仅 `defer-zcall-result` **弃权** ✗（即上面第 5 坑）。
