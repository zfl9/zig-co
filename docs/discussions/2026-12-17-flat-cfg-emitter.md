# zfn 的 flat CFG 发射器：AIR 表模型、原地扩展与代码生成映射

> 记录日期 2026-12-17。本文是设计记录/阅读自述，**不作判据**；语义权威是 `docs/z-spec.md`，
> 维护与门契约见 `docs/maintenance.md`，失败分档见 `docs/failure-handling.md`，当前未决设计见
> `docs/open-issues.md`。本文说明当前 `src/z_lowering/` 为什么把 zfn 最终体发射成 flat CFG、
> AIR 指令表如何被原地扩展、以及 flat 标签/分支在 LLVM 后端如何降级。

## 1. 为什么最终体是 flat CFG

上游 AIR 用结构化 body 树表达控制流：`.block`/`.loop`/`.dbg_inline_block` 持有子 body，
`.cond_br` 有 then/else 子体，`.switch_br` 有各 case/else 子体，`.@"try"` 有 error 子体。
普通函数 codegen 依赖这套嵌套语义（break/continue 的容器归属、arm body 的单入口、
loop repeat 目标、try 的 error arm）。

zfn 的 `@yield` 和 `zcall` 可以在任意嵌套位置挂起，下一次 drive 必须通过入口 dispatch
直接跳到挂起点之后的续点。结构化 body 没有“进入嵌套体中间某条指令”的通用入口边：普通
`br` 的目标是容器 block 指令，不是嵌套 body 内的标签；恢复还可能落在 block join、loop
repeat、try 分支或 cancel cleanup 拼接点附近。若保留结构化嵌套树，就必须在挂起点周围
拆分/重建 body、改写容器 payload 和所有分支目标，并重新维持嵌套/支配/词法作用域与后端
假设，形状和边界都很难证明。

本 pass 因此保留 `BodyTree`/`FlatPlan`/`EmissionOrder` 作为**只读的结构化计划**，只从中
派生：

- 每个 body 的入口 label、join label、loop head；
- 每个 suspend point 的 continuation label；
- 源 `br`/`break`/`switch`/`repeat` 逻辑上落到哪个 label；
- 支配关系与挂起可达图。

最终 Emitter 把这些控制流统一发射为**单层 flat body**：

| 源结构 | flat 形态 |
|---|---|
| `.block` / `.loop` / `.dbg_inline_block` | 子体成员平铺 + join/loop head `z_label` + `z_br` |
| `.cond_br` | 新 append 的 `z_cond_br`，两臂平铺，各自 `z_br` 到 join label |
| `.switch_br` / `.loop_switch_br` | 新 append 的 `z_switch_br`，case/else 目标都是平铺后的 `z_label` |
| `.repeat` | `z_br` 回 loop head |
| `.@"try"` / `.try_ptr` | `LoweredTry` 的 flag/payload + `z_cond_br`，error arm 平铺 |
| `z_yield` | 写 pc store + `z_br yield_label`，随后开 continuation `z_label` |
| `zcall` | setup/call/cmp/`z_cond_br`/cancel guard/cleanup/join label 序列，全部平铺 |
| `br` / `ret` / `ret_safe` / `ret_load` | 目标 join `z_br`、结果 store + `z_br done_label` 等显式序列 |

于是任何挂起点/恢复点都只是同一平面命名空间中的一个 `z_label(id)`，入口 dispatch 用
稠密 `z_switch_br(frame.pc)` 直接跳转；不存在“在嵌套容器内部新开入口”的问题。代价是失去
结构化嵌套的天然约束，必须靠 flat 支配/边检查、标签唯一性、flat SuspensionGraph 等显式
验证；`Air.Liveness` 只建模上游结构化 CFG，因此 zfn 的 flat body 不启用它（见
`docs/open-issues.md` 的 liveness 说明）。

## 2. AIR 表的形状与索引编码

每个 runtime 函数分析时拥有自己的 `Sema` AIR 表，并最终以 `Air` 值交给后端：

- `instructions: MultiArrayList(Air.Inst)`：稠密指令数组；`Air.Inst.Index` 是其下标
  （`enum(u32)`）。
- `extra: ArrayListUnmanaged(u32)`：同一函数的变长 payload 数据流；前面的保留槽由
  `Air.ExtraIndex` 定义，当前 `main_block` 槽存 main body 的 `Air.Block` 头在 `extra`
  里的 word 偏移。头后紧跟 `body_len` 个 raw `u32` 的 `Air.Inst.Index` 成员列表；
  `Air.getMainBody()` 读取该列表。
- `Air.Inst.Ref` 是操作数中的值引用，`u32` 最高位为 tag：
  - bit31 = 1：指向 AIR 指令（低 31 位是 `Inst.Index`）；`.none` 是保留哨兵例外；
  - bit31 = 0：指向 `InternPool.Index`（常量值、类型、`undef` 等）。
- `extra` 不通过 `Inst.Index`/`Inst.Ref` 标记访问。指令的 schema 决定 payload 形状：指令
  `data` 中的 `u32 payload` 等字段是 `extra` 的 word 偏移；`Air.extraData`/`InstView` 从该
  偏移解码出 `Inst.Ref`、`Inst.Index`、`InternPool.Index`、flags、长度等原始 u32 词。

关键事实：**`Air.Inst.Index` 是指令身份，不是执行顺序**。对 flat zfn body，codegen 只按
`Air.getMainBody()` 的成员 index 顺序遍历，并按 `InstSchema` 解码指令 `tag`/`data` 及对应
`extra` payload，不会从 `0..instructions.len` 顺序扫描未引用指令。

## 3. 原地扩展的 AIR 改写模型

`src/z_lowering/BodyPipeline.zig` 的 `lowerZFnBody` 在入口捕获 `AirSnapshot`（复制
`air_instructions` 的 tag/data 与整个 `air_extra`）。失败时 `restore` 写回原前缀并
shrink 长度，并移除已发布的 frame/param 事实；成功时释放快照。整个 pass 的改写规则：

1. **已有指令的 index 永不移动/压缩/重编号。** 新指令由 `AirWriter` append 到
   `air_instructions` 尾部，新 payload/body 列表 append 到 `air_extra` 尾部，得到新 index。
2. **就地改 operand/tag/data。** `Operands` walker 的 `.replace`、`BodyPrologue.redirectUses`
   等把源指令及其 extra operand 表中的 `Air.Inst.Ref` 改指向新定义；`InstWriter`/`AirWriter`
   可就地改 tag/data/payload，例如 `@task()` 的 `.z_task` 在同 index 改成 `.bitcast`。
3. **逻辑插入不移动源 index。** 需要“在旧指令前/后放新指令”时，append 新指令拿到大 index，
   再通过侧表在发射时摆放：
   - `LoadsBefore{anchor -> [inst indices]}`：Emitter 到锚点成员时先发射这些新指令；
   - `StoreByDef{def -> store}`：Emitter 在定义后发射 spill store；
   - `LoweredTry.Table`：try 的 flag/payload 替身不加入 body 成员表，Emitter 在 try 位置按
     替身映射发射。
4. **body 列表重写只改 extra 指针。** `InstLoc.writeBodyAt`/`spliceAtLoc` 等把新成员列表 append
   到 `air_extra`，改 owner payload 的 offset/length；旧列表成为 orphan，指令 index 仍不变。
5. **最终产物是一份 `emitted_body: ArrayList(Air.Inst.Index)`。** Emitter 按 FlatPlan 逻辑顺序
   把以下成员写入该列表：
   - 原样复用的源指令 index（普通算术/load/store/dbg 等，operand 可能已被改写）；
   - 原地改写后的源 index（如 `.z_task` → `.bitcast`）；
   - Emitter/Probody/Prologue 新 append 的指令 index（slot alloca、frame field ptr、load、
     store、bitcast、call 展开指令等）；
   - 新 append 的 `z_label`/`z_br`/`z_cond_br`/`z_switch_br`。
   原容器指令（`.block`/`.loop`/`.cond_br`/`.switch_br`/`.@"try"`/`.z_call`/`.z_yield` 等）
   通常不进入该列表；被跳过的源指令和被覆盖的旧 body 列表留在 `instructions`/`extra` 中成为
   orphan。
6. **发布只替 main body 指针。** `verify` 通过 `EmittedBody.check`/`assertZFnFlatControl`/
   `assertGraphEdges` 等后，`AirWriter.setMainBody(emitted_body.items)` 在 `extra` 追加新的
   `Air.Block` 头与成员列表，改写 `extra[ExtraIndex.main_block]`。旧 main body 不再被
   codegen 访问；orphan 指令/extra 不产生后端 IR。

结构化计划阶段（`BodyTree`/`FlatPlan`）在第一次 AIR 增长前完成并只读；`LoweredTry` 是第一个
AIR 增长点。增长之后的阶段按 index 读取当前表，不持有旧 slice。`@resume`/`@cancel`/`@spawn`
的展开通过 body 列表重写/指令改写完成，并触发 `PlanSession.rebuild` 重新派生 plan、发射序与图。

## 4. flat 标签/分支的 LLVM codegen 映射

`z_label`/`z_br`/`z_cond_br`/`z_switch_br` 是 lowering 留给 flat zfn body 的 AIR tag；LLVM 后端
在 `src/codegen/llvm.zig` 显式实现它们。控制流骨架映射是直接的：

| AIR tag | LLVM 映射 |
|---|---|
| `z_label(id)` | 按 id 懒创建/取得 LLVM basic block `getZLabelBlock(id)`，把 builder cursor 切到该 block；正常控制流要求前一条已 terminator，不生成额外控制流 |
| `z_br(id)` | 无条件 `br label %ZLabel` |
| `z_cond_br(cond, then_id, else_id)` | `br i1 %cond, label %then, label %else`（`likely`/`unlikely`/`unpredictable` 经 LLVM 分支权重/hint） |
| `z_switch_br(switch)` | 与上游 `switch_br` 复用同一 `buildSwitchDispatch`/`lowerSwitchDispatch`：LLVM `switch` 及范围/权重/跳转表选择同样处理，各 case/else 直接指向 `z_label` 对应的基本块，无内联 case body、无 case trampoline |

因此最终 LLVM IR 是原生基本块 + `br`/`brCond`/`switch` 等普通控制流，LLVM 后续优化看到的不是
专门的 z 控制流语义。它不是“零额外标记”的纯标签：后端在标签入口还携带两项由 lowering 指定的
元数据：

- **cold 提示**：`z_cond_br`/`z_switch_br` 的 cold prong 在后端记录目标 label，
  `airZLabel` 在该 block 入口发 cold assume 内建；普通 `likely`/`unlikely` 走 LLVM 分支 hint。
- **覆盖点（仅 `-ffuzz`）**：源 `cond_br`/`try` 错误臂的覆盖点随 `z_cond_br` 带到目标 label，
  `airZLabel` 在块入口发 counter 与 pc（pc 表用该基本块地址 `blockaddress`）；非 `-ffuzz`
  构建不创建覆盖点、不产生相关 `blockaddress`；`z_switch_br` 同上游 `switch_br` 不携带覆盖点。

此外，LLVM 后端对 terminator 的 follower 处理有自己的契约：`hasZLabelFollower` 只在
`isFlatMainBody` 判定为 lowering 发布的 flat main body 时生效，要求 terminator 后紧跟同 body 的
`z_label`（`Air.Legalize` 后来追加的普通嵌套 body 不适用这一规则，按上游“terminator 截断
body”规则走）。`airZLabel` 当前对未终止的 fall-through 仍可补一条 `br`；`docs/open-issues.md`
的 fallthrough 消除项计划把该隐式补边改为断言并去掉对 implicit fallthrough 的依赖。

## 5. 该设计带来的检查边界

flat body 失去结构化嵌套提供的隐式约束，因此以下检查是发射契约的一部分：

- `EmittedBody.check`：flat body 无重复成员、`z_label` id 唯一、operand 有定义且 def 在
  执行序/支配上先于 use、结构引用/边完整；
- `EmittedBody.assertZFnFlatControl`：最终 body 只含 flat 控制流标签/分支，不含源结构化
  容器/z 指令；
- `EmittedBody.assertGraphEdges`：`SuspensionGraph` 派生的 CFG 边与 Emitter 实际发出的
  transfer 一一对应；
- `EmittedBody.assertAllocPlacements`/`assertHiddenRegionsStayTyped`：放置表与最终 body、
  隐藏参数区间不变量一致；
- `AirChecks.checkLowered`：最终 body 无未降级 frontend z tag、无悬空 index/out-of-order use；
- `Emitter.assertSplicesLaid`：`LoadsBefore`/`StoreByDef` 登记的每条 splice 都在最终 flat body
  中发射过，未命中的锚点不会被静默丢弃。

因为 flat emitter 不依赖源 body 的嵌套形状来执行控制流，新增控制流 tag 时必须同时改
Emitter 的平铺映射、`EmissionOrder` 的成员链/边记录、`SuspensionGraph`、`Operands`/schema
以及 flat 验证门；这些一致性由 `docs/maintenance.md` 列出的门守住。
