# cancel 排水通道：`z_call` 站点的 defer 一次性执行（通道已通，差最后一段发射）

2026-09-17 晚。目标用例 `tests-bug/cancel-defer-unwind.zig`（池里最后一个）。
**已落地 ✓**：`z_call` 站点的 done 路先查 `t.canceling`，取消时把**该站点当时存活的普通 defer**
拉到 cancel 臂上恰好执行一次，随后仍走停用标签到终态 `.canceled` ✓。用例已毕业到
`tests/cancel-defer-unwind.zig` ✓，`tests-bug/` 池子 **0** ✓。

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

**优雅修法（已实现 ✓）**：让**排水成为一等 body**，而不是手拼 append：

* `ZDrainRange` 由“堆上成员表”改成 **`air_extra` 切片 `{off, len}`** ✓ —— 与其它 AIR body 同表示；
  顺带把“并发分析增长 Zcu 映射导致借用悬垂”的隐患一起消除 ✓（按值拷贝 ✓）。
* `CfgSurvey` 新增 slot 变体 `.drain_body` ✓（`aux_data` = 排水下标，body id = `drain_body_base + i` ✓）；
  `run()` 末尾为每个排水 `addBody(owner = null, …)` ✓ ⇒ `walkBody` 自动把排水自己的容器也登记 ✓；
  `surveyBodyMembers` 为该 slot 返回 `bodyRefOf(sema, air_extra[off..][0..len])` ✓；
  `flatCfgPlanAudit` 把 `.drain_body` 列入“无 owner 的根体” ✓。
* `FlatOrderWalk`：显式 `walk(drain_body_id)` ✓（不可从 body 0 到达 ⇒ 必须显式走 ✓）——
  段号、容器递归全自动正确 ✓，上一节手写的 `seg_of` 登记已删除 ✓。
* 发射器：`emitCancelGuard` 改成 `emitBody(drain_body_id, self.done_id)` ✓ —— 标签、成员、回停用标签的
  分支全走普通路径 ✓；`drainFor` 换成无锁的 `drainBodyFor`（survey 里已有 site → body 映射 ✓）。

结果：五个关键词用例**全绿** ✓（含此前唯一弃权的 `defer-zcall-result` ✓），
`cancel-defer-unwind` **转 pass** ✓。

## 当前状态（已落地 ✓）

* 落地提交：见本轮提交（4 个源文件 + 用例毕业 + 三个文档 ✓）；指纹 **`bfd965e1…`** ✓。
* 水线：`tests/` **459/459**（新增 `cancel-defer-unwind` ✓）、形状矩阵 156/156、`run-reject.sh` rc=0 ✓。
* `tests-bug/` 池 **0** ✓（`cancel-defer-unwind` 已毕业）✓。
* 丢弃工作补丁 `work/tmp/drain-activation.patch` ✓（已被更优雅的 body 方案取代 ✓）。
* **核实后修正的边界（2026-09-17 晚第二轮 ✓）**：上一版记的"未纳入"两条里，**`yield` 之后的尾巴不是缺口** ✓ ——
  leaf 协作式、comp 强制回卷，**规格如此** ✓（spec §5.5.4 ✓）；**loop / if / switch 内站点**、loop 体作用域 defer、
  多级链（含错误联合链）也**已被探针 pin 实测覆盖** ✓ ⇒ 它们不是缺口 ✗。函数末 drain（阶段 3）**暂无复现形状** ✓。
  新增 7 个 pin ✓：`tests/cancel-{loop-station,switch-station,arm-station,scoped-defer,chain-cascade,chain-errunion}` ✓
  加 `cancel-no-tail-effects` ✓（后者断言：回卷确实发生 ✓、**callee 返回后任何代码不得执行** ✓、**不得读取未写入的 result** ✓）。
  水线：tests **466/466** ✓、矩阵 156/156 ✓、reject 37/37 + `gaps=0` + `audit 0 findings` ✓。
