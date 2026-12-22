# zfn 扁平控制流发射器：AIR 表示、原地扩展与 LLVM 后端映射

> 记录日期 2026-12-17。本文是架构设计记录，**不是规范性判据**。语义权威为 `docs/z-spec.md`，
> 维护与校验契约见 `docs/maintenance.md`，失败分类见 `docs/failure-handling.md`，尚未实施的设计
> 见 `docs/open-issues.md`。本文说明 `src/z_lowering/` 将 zfn 最终函数体降级为扁平控制流图
> （flat CFG）的动机、AIR 指令/extra 表的扩展模型，以及扁平标签与分支在 LLVM 后端的映射。

## 1. 设计动机：结构化 body 树无法自然承载任意挂起续点

上游 AIR 以结构化嵌套 body 树表示控制流：

- `.block`、`.loop`、`.dbg_inline_block` 持有子 body；
- `.cond_br` 持有 then/else 子 body；
- `.switch_br` 持有各 case 与 else 子 body；
- `.@"try"` / `.try_ptr` 持有错误处理子 body。

普通函数 codegen 依赖该结构所隐含的不变量：break/continue 的容器归属、arm body 的单入口、
loop 的 repeat 目标、try error arm 的嵌套作用域。

zfn 的 `@yield` 与 `zcall` 可在任意嵌套位置挂起，后续 drive 必须通过入口分派直接进入挂起点
之后的续点。结构化 body 不存在“进入嵌套子体内部任意指令”的通用入口边：普通 `br` 的目标是
容器指令而非嵌套体内的标签；恢复点还可能落在 block join、loop 回边、try 分支或 cancel cleanup
拼接位置附近。若保持结构化嵌套表示，就必须在挂起点周围拆分并重建 body、改写容器 payload 与
所有分支目标，并重新建立嵌套作用域、支配关系及后端假设，正确性证明与实现复杂度都很高。

因此 lowering 保留 `BodyTree`、`LabelTables` 与 `EmissionOrder` 作为**只读的结构化分析视图**，仅用于
派生：

- 每个 body 的入口、join、loop header 标签；
- 每个 suspend point 的 continuation 标签；
- 源 `br`、`break`、`switch`、`repeat` 的逻辑目标标签；
- 支配关系与挂起可达图。

Emitter 将最终控制流统一输出为**单层 flat CFG**。任何挂起/恢复点都只是同一扁平标签命名空间
中的 `z_label(T)` 块参数标签，入口分派通过稠密 `z_switch_br(frame.pc)` 直接跳转；无需在嵌套容器内部
构造新的入口边。代价是失去结构化嵌套提供的隐式不变量，必须依赖显式的平展控制流验证、标签
唯一性检查与 flat `SuspensionGraph`。

## 2. AIR 表示与索引模型

每个 runtime 函数在 `Zcu/PerThread.analyzeFnBody` 中使用独立的 `Sema` 实例分析，拥有一组函数级
AIR 数组；分析及 lowering 完成后以 `Air` 值的形式移交所有权给代码生成：

- `instructions: MultiArrayList(Air.Inst)`：稠密指令数组；`Air.Inst.Index` 是其下标
  （`enum(u32)`）。
- `extra: ArrayListUnmanaged(u32)`：变长 payload 的字数组。保留槽由 `Air.ExtraIndex` 定义；
  其中 `main_block` 槽存放 main body 的 `Air.Block` 头在 `extra` 中的 word 偏移。该头后紧跟
  `body_len` 个原始 u32 形式的 `Air.Inst.Index`，构成 main body 成员列表；
  `Air.getMainBody()` 读取此列表。
- `Air.Inst.Ref` 是操作数中的值引用，`u32` 最高位为标签位：
  - bit31 = 1：引用 AIR 指令（低 31 位为 `Inst.Index`）；`.none` 是保留哨兵例外；
  - bit31 = 0：引用 `InternPool.Index`（常量值、类型、`undef` 等）。
- `extra` 中的字不通过 `Inst.Ref`/`Inst.Index` 隐式寻址。指令 schema 决定 payload 布局：
  指令 `data` 中的 `u32 payload` 等字段表示 `extra` 的 word 偏移；`Air.extraData` 与
  `InstView` 从该偏移解码 `Inst.Ref`、`Inst.Index`、`InternPool.Index`、flags、长度等字段。

关键不变量：**`Air.Inst.Index` 表示指令身份，不表示执行顺序**。对 flat zfn body，后端只按
`Air.getMainBody()` 的成员 index 数组遍历，并按 `InstSchema` 解码指令 tag/data 及对应
`extra` payload；不会按 `0..instructions.len` 扫描孤立指令。

## 3. 原地扩展模型与最终发布

`src/z_lowering/Session.zig` 的 `Session.init` 在 `lowerZFnBody` 入口捕获 `AirSnapshot`（复制
`air_instructions` 的 tag/data 列与整个 `air_extra`）。任一阶段失败时通过 `restore` 恢复原前缀
并收缩数组长度，同时撤销已发布的 frame/parameter 事实；`Session.deinit` 在会话结束时释放快照。
整个变换遵循以下规则：

1. **既有指令的 index 不变。** 不移动、不压缩、不重编号既有指令；`AirWriter` 将新指令追加到
   `air_instructions` 尾部，将新 payload 或 body 成员列表追加到 `air_extra` 尾部，获得新的 index。
2. **就地改写操作数与指令内容。** `Operands` walker 的 `.replace` 模式及
   `BodyPrologue.redirectUses` 将源指令及 `extra` 中的 `Air.Inst.Ref` 改为引用新定义；
   `InstWriter` / `AirWriter` 可就地更新 tag、data 与 payload，例如将 `@task()` 的 `.z_task`
   在同一 index 上改写为 `.bitcast`。
3. **逻辑插入不移动源 index。** 需在既有指令前/后放置新指令时，先追加新指令获得较大 index，
   再通过侧表在发射时确定位置：
   - `LoadsBefore{anchor -> [inst index...]}`：Emitter 到达锚点成员前发射这些新指令；
   - `StoreByDef{def -> store}`：Emitter 在定义后发射 spill store；
   - `LoweredTry.Table`：try 的 flag/payload 替身不加入 body 成员表，由 Emitter 在 try 位置按
     替身映射发射。
4. **body 列表重写仅更新 extra 偏移。** `InstLoc.writeBodyAt` / `spliceAtLoc` 将新成员列表追加到
   `air_extra`，并更新所属容器 payload 的偏移与长度；旧列表成为孤立数据，指令 index 保持不变。
5. **最终产物是 `emitted_body: ArrayList(Air.Inst.Index)`。** Emitter 按 `LabelTables` 的逻辑顺序
   将下列成员写入该列表：
   - 原样复用的源指令 index（普通算术、load/store、debug 记录等，其 operand 可能已被改写）；
   - 就地改写后的源 index（如 `.z_task` → `.bitcast`）；
   - Emitter 与序言阶段追加的指令 index（栈槽 `.alloc`、frame field pointer、load、store、
     bitcast、调用展开指令等）；
   - 新追加的 `z_label` / `z_br` / `z_cond_br` / `z_switch_br`。
   源容器指令（`.block`、`.loop`、`.cond_br`、`.switch_br`、`.@"try"`、`.z_call`、`.z_yield`
   等）通常不进入该列表；被跳过的源指令与被替换的旧 body 列表保留在 `instructions`/`extra`
   中，成为不被后端访问的孤立条目。
6. **发布仅替换 main body 指针。** `verify` 通过 `EmittedBody.check`、`assertZFnFlatControl`、
   `assertGraphEdges` 等检查后，`AirWriter.setMainBody(emitted_body.items)` 向 `extra` 追加新的
   `Air.Block` 头与成员列表，并更新 `extra[ExtraIndex.main_block]`。旧 main body 不再被 codegen
   访问，孤立指令与 `extra` 片段不产生后端 IR。

`BodyTree`/`LabelTables` 在第一次 AIR 增长（`LoweredTry.lower`）前完成且只读；增长后的阶段按 index
读取当前表，不复用旧 slice。`@resume`/`@cancel`/`@spawn` 展开通过重写 body 列表与指令完成，并
触发 `Plan.rebuild` 重建 plan、发射序与挂起图。

## 4. 源结构化控制流到 flat CFG 的映射

| 源结构 | flat 表示 |
|---|---|
| `.block` / `.loop` / `.dbg_inline_block` | 子体成员平铺 + join/loop header `z_label` + `z_br` |
| `.cond_br` | 新追加 `z_cond_br`；两臂平铺，各自以 `z_br` 汇合至 join label |
| `.switch_br` / `.loop_switch_br` | 新追加 `z_switch_br`；各 case 与 else 目标为平铺后的 `z_label` |
| `.repeat` | `z_br` 回 loop header |
| `.@"try"` / `.try_ptr` | `LoweredTry` 的 flag/payload + `z_cond_br`；error arm 平铺 |
| `z_yield` | 写 pc store + `z_br yield_label`，随后开 continuation `z_label` |
| `zcall` | setup、call、状态比较、`z_cond_br`、cancel guard、cleanup、join label，全部平铺 |
| `br` / `ret` / `ret_safe` / `ret_load` | 目标 join `z_br`，或结果 store + `z_br done_label` 等显式序列 |

## 5. 扁平标签与分支的 LLVM 后端映射

`z_label`、`z_br`、`z_cond_br`、`z_switch_br` 是 lowering 留给 flat zfn body 的 AIR 标签，由
`src/codegen/llvm.zig` 显式降级。其控制流骨架是标准 LLVM IR 基本块与终结指令的直接映射：

| AIR tag | LLVM 映射 |
|---|---|
| `z_label(T)` | 按 id 惰性获取/创建 LLVM basic block（`getZLabelBlock(id)`），将 IRBuilder 插入点切换到该基本块；规范要求前一条指令已终止，不生成额外控制流。`T` 有运行期位或为函数类型时在块首建块参数 `phi`（`WipPhi`，由 `finishZLabelPhis` 延迟完成）；void/零宽 label 不建 `phi` |
| `z_br(label, branch_arg)` | 无条件分支 `br label %ZLabel`；目标 `z_label(T)` 有运行期位时把解析后的 `branch_arg` 与当前块记为延迟 `phi` 的 incoming pair，void/零宽目标只做块边记账 |
| `z_cond_br(cond, then_id, else_id)` | 条件分支 `br i1 %cond, label %then, label %else`；`likely`/`unlikely`/`unpredictable` 映射为 LLVM 分支权重/hint |
| `z_switch_br` | 复用上游 `switch_br` 的 `buildSwitchDispatch`/`lowerSwitchDispatch` 路径：对条件、范围与权重采用相同处理；各 case/else 直接指向对应 `z_label` 基本块，无内联 case body 与 case trampoline 基本块 |

**`z_switch_br` 不生成 IR 级显式 `jmp_table`。** 普通函数的源码 `loop_switch_br` 在
`airSwitchBr(..., is_dispatch_loop = true)` 下可以通过 `buildSwitchDispatch` 构造一个常量
`blockaddress` 数组加 `indirectbr` 的手工 dense jump table，用于改善 labeled switch 的
computed-goto 机器码形态。`airZSwitchBr` 则固定调用
`buildSwitchDispatch(..., is_dispatch_loop = false)`：在 flat zfn 中不生成 IR 级
`blockaddress`/`indirectbr`，而是发出标准的 LLVM `switch`/range 条件链，并把稠密 switch 是否
下沉为机器跳转表留给 LLVM 后端代码生成（机器级 jump table 不引入 IR 级 `blockaddress`，也不影响
LLVM 内联决策）。这是有意的设计约束，不是遗漏的优化：函数 IR 中的 `blockaddress`/`indirectbr`
会触发 LLVM 的不内联限制（与 `-ffuzz` 覆盖点 pc 表的 `blockaddress` 同理），而 lowering 后
zfn 的 pre-opt IR 在非 `-ffuzz` 构建中保持零 `blockaddress`/`indirectbr`，由
`work/gates/check-dispatch-shape.py` 钉住。后续若优化 loop-switch 重派发，也不得在基准路径
重新引入 IR 级 `blockaddress`/`indirectbr`；是否受益须按内联损失与机器码形态另行测量。

因此最终 LLVM IR 是原生 basic block 与 `br`/`brCond`/`switch` 等标准终结指令，LLVM 优化器看到
的不是专门的 z 控制流语义。该映射并非完全无附加标记：后端会在标签基本块入口实现两项由 lowering
传递的元数据与一项 ABI 约定：

- **cold 提示**：`z_cond_br`/`z_switch_br` 的 cold prong 在目标 label 上记录标记；`airZLabel`
  在该 basic block 入口发出 cold-assume intrinsic。普通 `likely`/`unlikely` 使用 LLVM 分支 hint。
- **覆盖点（仅 `-ffuzz`）**：源 `cond_br` 两臂与 `try` 错误臂的覆盖点经 `z_cond_br` 绑定到目标
  label；`airZLabel` 在块入口发出 counter 与 pc（pc 表使用该基本块地址 `blockaddress`）。
  非 `-ffuzz` 构建不生成覆盖点，也不产生相关 `blockaddress`；`z_switch_br` 与上游 `switch_br`
  一致，不携带覆盖点。
- **显式终结符约定**：Emitter 为每个原先直落的入口补显式 `z_br`，每个 flat block 以 terminator 结束、
  非末尾 terminator 后紧跟同一 body 的 `z_label`，label 前必是 terminator；`airZLabel` 只切换已终止
  块的 cursor，未终止直接报 z lowering 契约破裂，不再隐式补发 `br`。`genBody` 的 no-return 臂只在
  `isFlatMainBody(body)`（定义内含 `is_zfn` 守卫）时继续扫描下一 block；`Air.Legalize` 后续追加的普通嵌套 body
  不适用该约定，仍按上游“终结指令结束 body”规则处理。

**标记目标 label 的 per-occurrence 约束：** cold-assume 与 coverage point 都挂在目标
`z_label` 的块入口，作用于该 basic block 的所有入边，因此目标 label 必须只对应一个源控制流
occurrence，不能被普通 fallthrough、其他分支或共享 join 复用：

- cold 标记由 Emitter 的 `assertColdLabelTarget(body_id)` 约束，底层是
  `BodyTree.BodyKind.isColdLabelTarget`：仅 `.then_body`、`.else_body`、`.try_body`、
  `.cleanup_body`、`.case_body`、`.switch_else_body` 允许作为 cold 目标；`.main`、`.block_body`、
  `.loop_body`、`.inline_body` 被拒绝。Case prong 的多个 item/range 可共享同一 case body label，
  因为它们属于同一 occurrence，cold 语义一致。拒绝理由分两类：`.loop_body` 实际有 parent 入口与
  `repeat` 回边两个静态前驱；`.main`/`.block_body`/`.inline_body` 即使静态入口可能唯一，也属于
  entry dispatch / parent 正常顺序流入口，而不是分支 arm occurrence，cold 标记应只绑定到分支
  自己的冷边目标，故白名单保持 fail-closed，不把它们列为 cold 目标。
- coverage 标记没有独立的 body-kind 断言；它由 Emitter 的构造位置约束：仅源 `cond_br` 的两臂
  （`.then_body`/`.else_body`）复制 `then_cov`/`else_cov`，以及 lowered `try` 的 error arm
  （`.try_body`）带 `.poi`；合成的 `z_cond_br`（cancel guard、zcall 状态比较等）不带 coverage。
  后端 `coverage_z_labels` 在函数结束时检查所有记录的 marker 都被 `airZLabel` 消费；fuzz coverage
  门钉住对应形状（当前没有与 `assertColdLabelTarget` 对称的 coverage body-kind 断言）。
- 源 body 中 `.then_body`/`.else_body`/`.try_body`/`.cleanup_body`/`.case_body`/
  `.switch_else_body` 都是 per-occurrence 标签，没有无关入边；`.block_body`/`.inline_body` 只由
  parent fallthrough 进入；`.main` 只由 entry dispatch 进入。例外是源 `.loop_body`：它同时有
  parent fallthrough 与 `repeat` 回边两个静态前驱，因此不是 single-entry，不能作为标记目标。
- lowering 自己插入的 continuation/merge、join、done/yield 出口、loop-switch head 等标签可以
  有多个前驱（例如 zcall 的 resume continuation 同时由 entry dispatch 与首驱 setup 路径进入，
  stack-params merge 汇合 setup 与 resume 两侧；loop-switch head 汇合初入与 dispatch 回边），
  它们从不承载 cold/coverage 标记。后端 `WipFunction` 在最终化时检查每个块的 `incoming` 计数与
  实际发射的分支数一致，但这只校验前驱计数自洽，不证明 cold/coverage 目标唯一；唯一性目前由
  Emitter 的构造与上述 cold body-kind 断言维持。

## 6. 验证边界与工程权衡

flat body 不再具有结构化嵌套提供的隐式约束，因此以下验证构成发布契约的一部分：

- `EmittedBody.check`：成员不重复、`z_label` id 唯一、操作数有定义，且定义的执行顺序/支配关系
  先于使用，结构引用与 CFG 边完整；
- `EmittedBody.assertZFnFlatControl`：最终 body 只含扁平控制流标签/分支，不含源结构化容器或
  未降级 z 指令；
- `EmittedBody.assertGraphEdges`：`SuspensionGraph` 派生的 CFG 边与 Emitter 实际发射的
  控制转移一一对应；
- `EmittedBody.assertAllocPlacements` / `assertHiddenRegionsStayTyped`：放置表与最终 body、
  隐藏参数区间不变量一致；
- `AirChecks.checkLoweredAir`：最终 body 不含未降级 frontend z tag，无悬空 index 或乱序使用；
- `Emitter.assertSplicesLaid`：`LoadsBefore` 与 `StoreByDef` 登记的每条 splice 均在最终 flat
  body 发射，未命中的锚点不会被静默丢弃。

结构化的 `Air.Liveness` 仅建模上游嵌套 body CFG，因此带 z tag 的 flat zfn 不启用该分析；这是
表示模型上的有意边界，而非遗漏。增加新的控制流 tag 时，必须同步更新 Emitter 的平铺映射、
`EmissionOrder` 的成员链与边派生、`SuspensionGraph`、`Operands`/schema 以及对应的 flat 验证门。
