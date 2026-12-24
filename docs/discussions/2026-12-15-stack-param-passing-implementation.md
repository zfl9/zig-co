# stack 参数传递落地记录：实现取舍与读数

> 按当前树维护。设计档见 `docs/discussions/2026-12-15-stack-param-passing.md`；行为契约以
> `docs/z-spec.md`（§3.1、§4.1、§5.1、§5.2、§6.9）为准，机制维护说明见 `docs/maintenance.md`，
> 事件口径见 `docs/failure-handling.md`，读数登记在 `docs/perf-baseline.md` 与
> `docs/open-issues.md` §2。本文只记录落地时做出的取舍、边界与验收读数，不重复 spec 条文。

## 1. 现行形状摘要

- lowered zfn 的机器签名恒为四参 `(task, frame, result, params)`；`params` 是
  `?*const anyopaque`，指向 caller 本次首驱的 `StackParams` tuple，或为 typed null。
- 每个多值用户参数在 `Zcu.zfn_param_facts` 发布一档 `ZFnParamFact.PassingMode`：
  `stack`（所有 reader 都在首驱第一个挂起点前；打包进 callee 的 `StackParams` tuple，经 `params`
  传入，不占 `frame.params` 槽）或 `frame`（存在跨挂起 reader；占 `frame.params` 一个槽）。
  单值参数为 `none`，没有 `.arg`，不占任何路径。
- `resume`／`cancel` 路径的第四实参恒为 typed null；`params` 指向的 tuple 只在首驱存活。
- `param-crossing` 事件记录分类判据，`param-load` 事件同时覆盖 `frame` 槽字段 load 与 `stack`
  tuple 字段 load（后者没有 `entry` 锚点）。

## 2. 实现取舍

### 2.1 四参 ABI 与 `params` 属性

- `lib/std/zig/AstGen.zig` 追加第四个隐藏参数 `?*const anyopaque`；`lib/std/co.zig` 的
  `Task.entry` 源码类型同步为四参；`TaskAbi.Head.resolve` 硬校验精确四参类型。
- `src/codegen/llvm.zig` 的 `addZfnHiddenParamAttrs` 由 `AstGen.ZHiddenParam` 角色表驱动：
  前三个隐藏区间（task/frame/result）重述 `align` 与 `dereferenceable`；第四参 `params` 在 callee 的
  `StackParams` tuple 非空时重述 tuple 的 `align` 与 `dereferenceable_or_null(tuple_size)`，不声明
  `nonnull`、绝对 `dereferenceable` 或 `noalias`（它为 null 时在 resume/cancel 与空站点合法）；
  零字段 tuple（无 stack 参数时为规范空元组 `.empty_tuple_type`）的 size 为 0、align 为 1，
  该指针恒为 null，保持 `align 1` 且不声明 extent。门 `check-zfn-abi-attrs`
  同时钉住零字段 tuple（`align 1`、无 extent）和非空 stack tuple（tuple align、`dereferenceable_or_null`）
  两种形状，并接受可选的 error tracing 前导 trace 指针。
- 没有为 `params` 生成 `z_params` 调试局部量：它在 resume 时为 null，没有跨挂起稳定的 home；
  hidden 具名组保持 `z_task`／`z_frame`／`z_result` 三名及其整组后缀规则。

### 2.2 分类决策与发布

- `ParamFact.init` 在 callee 的 `Session` 中用 `EmissionOrder.users` 取 emitted
  reader 集，再用 `SuspensionGraph.crossesSuspend` 判每个 reader 与 `.arg` 之间是否跨挂起。
  `unknown` 计入 crossing（fail-closed 进 `frame`）：静态不可判定时保住持久帧槽，不冒险生成
  一个 resume 后可能解引用 null 的 tuple 读。
- `ParamFact`（`passing_modes` 切片、`entries`、`stack_params_ty`）与 `zfn_frame_types` 在同一
  锁下同批发布到 `Zcu.zfn_param_facts`；每个实例都发布一个 tuple 类型，无 stack 参数时为
  规范空元组 `.empty_tuple_type`，`hasStackParams()` 是判断非空的谓词；`ParamFact.publishLocked`
  在表项插入成功后移交切片所有权。失败路径
  `dropPublication` 用 `fetchSwapRemove` 移除两张表的键并释放对应条目，`Zcu.deinit` 释放剩余条目。
- `CallSite` 在锁内复制 callee 的 `passing_modes` 切片与 `stack_params_ty`；表缺失时 `decode` 拒绝，
  不在发射期静默降级为 frame。逐实例发布使泛型不同实例的读集差异自然反映为不同的 `passing_modes`。

### 2.3 `zcall` 的共享存储与单 `.call` 形状

- `CallSites.build` 汇总 `stack_params_summary`：对每个非空 zcall tuple 站点取 `abiSize` 与
  `abiAlignment` 的最大值（最大 size 的 tuple 不一定带最大 align，两个最大值可以来自不同站点）；
  没有非空站点时 summary 为 `null`。`BodyPrologue.emitEntryStorage` 经 `stackParamsSummary()`
  消费该 summary，在一个 zfn 的 entry zone 只放**一份** `StackParams` 字节存储（地址存 `FlatBody.zcall_stack_params_alloc`），且只在 summary
  非空时创建；`params` 实参不再是内存槽，不另建 alloca。
- 指针类型显式携带 summary 的最大 align（无对齐要求时退到 1），避免把低对齐 tuple 的指针当成高对齐。
- 每个站点 setup 路径写 tuple 字段并以 `z_br(merge, tuple_opt)` 跳到 merge label；resume 续体
  路径以 `z_br(merge, null_opt_const_anyopaque_ref)` 汇入同一 merge `z_label(?*const anyopaque)`；
  merge 的块参数值直接作为唯一一条 `.call` 的第四实参，只发一次 `DriveStatus` 比较。这样每个站点
  只有一个内联点，也避免两条 call 各带一套状态检查。
- 零字段 tuple 站点（没有 `stack` 参数或 slot 为空，`hasStackParams()` 为 false）直接传 typed null 常量，不碰共享存储也不建 merge label；
  函数内全为空 tuple 时 entry-zone 存储也不建（`tests/zstack-param-only-empty.zig` 钉住）。
- 否决的替代方案：
  - 每站点一个 alloca：站点数增长时栈用量线性增长；共享槽在同步 drive 内各站点生命期不重叠，
    一份足够。
  - setup 与 resume 各发一条 call：重复 `DriveStatus` 检查，并给 LLVM 两个内联点，容易把
    callee 体复制成两份；门 `check-param-stack` 的优化面检查钉住内联体只出现一次。
  - 把 tuple 放进任务帧：回到持久帧副本，失去本设计的主要收益。
  - 用 entry-zone `?*const anyopaque` 指针槽模拟 phi：现已由 merge `z_label(T)` 块参数取代，
    预优化 IR 直接是块首 `phi ptr`，无额外 store/load。

### 2.4 `@spawn` 的 per-site 栈 tuple

- `TaskSpawn.emitSpawnParams` 为每个非空 spawn 站点新建一个普通栈 `.alloc`（类型为该站点的
  `StackParams`，自然对齐来自 tuple 类型），写完字段后把指针作为第四实参传给首驱。不同 spawn
  站点不共享，也不复用宿主 zfn 的 zcall 共享槽：spawn 展开可以出现在普通函数或任意 zfn 位置，
  不应依赖或改变宿主栈布局。
- `TaskSpawn.expand` 通过 `Expansion.stack_allocs` 把新 `.alloc` 交给宿主 `Session`；
  lowering 把它们并入 `Storage.spawn_stack_allocs`，flat emitter 在 body 走查中按源码位置铺下
  这些 `.alloc`；LLVM 后端 `buildAllocaInner` 把所有 AIR `.alloc` 统一发到函数入口块，所以展开式
  在循环内也只占静态栈槽、不随迭代增长。它们**不**进入 `Storage.alloc_stack`：后者是
  `PointerFlow` 与 `assertAllocPlacements` 的源码 alloc 集合，混入展开生成的栈 tuple 会污染帧
  放置来源审计。
- `FrameSignature` 对 `.alloc` 的放行限定为已登记在 `Storage.spawn_stack_allocs` 的 per-drive stack tuple；`TaskSpawn.isExpansionInst` 本身不再接受任何 `.alloc`；
  `FrameSignature` 把 `spawn_stack_allocs` 纳入 `outside_frame` 并检查其使用不跨挂起 segment。
- 否决的替代方案：复用宿主 zfn 的 zcall 共享槽（普通函数没有该槽，且会与宿主其它站点的生命期
  假设耦合）；把 spawn tuple 放进 root task 帧（重新引入持久帧字节，且 root 的 stack 参数按定义
  无需跨挂起）。

### 2.5 callee 侧：分组引擎复用、无 entry 回退与有序前置片段

- `stack` 参数的 reader 走 `SlotLoads.groupReaders`（`before_body` 路径），复用现有的按 body
  分组、循环容器 preheader 判定、前向合并与条件分支合并规则，但**不**启用 `insertSlotLoads`
  的 entry 回退。若 preheader 被拒绝，load 留在 reader 锚点；resume 路径不执行字段偏移或 load。
- 每个未 absorbed 组由 `installStackParamLoads` 安装有序四连：
  `optional_payload`（解开可选 `params` 指针）→ `bitcast` 到 `*const StackParams` →
  `struct_field_ptr` 取字段 → `load` 字段类型。这四连注册在该组锚点的 `LoadsBefore` 片段里，
  `Emitter` 按注册顺序铺下；字段指针不在序言或 entry dispatch 里提前派生（`Entry` 内派生直接
  当作内部不变量违规 abort）。
- `SpliceTables.LoadsBefore` 的注释与语义明确为“有序前置片段表”：帧参数的单条 load 与 stack 的
  `[payload, bitcast, field_ptr, load]`（及可能紧跟的 debug 值记录）共用同一通道。保留原名字是
  因为它是锚点前置片段的唯一注册／消费通道，改名会波及 `SpliceTables` 与 emitter 而不改变行为；
  注释不再声称“load 之间无依赖”。
- `param-load` 事件记录两档参数：stack 参数的 `anchor_kind` 禁止出现 `entry`；门
  `check-param-load` 通过 `param-crossing` 行把参数分档，将 frame 槽字段与 tuple 字段各自映射到
  逻辑字段序，并扫描 `params` 的 SSA 派生链，拒绝 `Entry` 块内的字段偏移或 load、拒绝越界 GEP。
- `ParamFact`/`CallSites`/`Storage` 只把 `frame` 参数作为槽管理对象；`stack` 参数只在首驱 tuple
  字段中读取。call-result 部署使用 `call_result_requests` / `call_result_delegated` / `call_result_stack_sites`，
  源 store 目的地不再由准入逻辑重放。`stack` 参数
  拒绝（没有持久 home，且防御性地避免 `.arg` 误落到 `.constant_or_abi_arg`）。地址逃逸 `&a`
  仍由 `PointerFlow` 独立决定是否提升 alloc，与 `ParamFact` 是两条判据。

### 2.6 调试信息：首驱值记录与源码序 `arg_no`

- `frame` 参数保持 `dbg_param_ptr` formal 记录：序言发射 `debugParameter` +
  `dbg.value(slot_ptr, DW_OP_deref)`，跨挂起有效。
- `stack` 参数**不发** formal 记录。实测 LLVM 只收集入口块里的 formal `dbg.value`；stack 参数
  没有持久帧槽，记录锚在首驱 reader 锚点时不在入口块，formal 记录会被 LLVM 丢弃。若改发序言
  指针位置，resume 时会解引用 null。最终在每个非 absorbed 组的字段 load 锚点各发一条 `arg = 0`
  的合成 `dbg_var_val` 值记录（local），与字段指针／load 同在前置片段；不新增 AIR tag、slot、load 或
  alloca。每个首驱读取路径都有覆盖它的位置记录（互斥分支也不需要共享一个不支配另一侧的锚点），
  resume 后 location range 不覆盖，gdb 报 unavailable／optimized-out。
- `dbg_param_ptr` 的 `arg_no` 改为 `airDbgParamPtr` 调 `zUserParamArgNo` 计算：沿 AIR 主 body 的
  `.arg` 顺序，用 `zir_param_index` 对 ZIR `getParamName` 找到 1-based 源码运行期形参号。不能只走
  ZIR `param_body`：ZIR 下标包含零位参数而 AIR `.arg` 不含，两者不一一对应，纯 ZIR 走查会 ICE。
  也不能继续按记录发射顺序递增：stack 记录可能在序言 frame 记录之后发射，编号会与源码声明序
  错位。
- `lowerDebugType` 的 zfn 分支仍把源码用户参数放进 `DISubroutineType`，跳过 comptime 形参时用
  `comptime_bits` 掩码判断（`i < 32 and ((comptime_bits >> i) & 1) != 0`）；超界下标直接调
  `paramIsComptime` 会触发 `u5` 断言并可能破坏分配器。

## 3. 语料与门

新增或重塑的语料：

- `tests/zstack-param-values.zig`：两个不同 size/align 的非空 zcall 站点、一个空 tuple 站点、
  root spawn tuple，以及跨挂起 `frame` 参数对照；运行断言各字段值正确。
- `tests/zstack-param-only-empty.zig`：所有 tuple 为空，IR 门钉住无共享存储、无 merge 块参数、传 null。
- `tests/zstack-param-opt.zig`：noinline 与 inline 叶子形状，优化面 IR 门钉住槽折叠、单 call、
  内联体只出现一次。
- `tests/zstack-param-spawn-zfn.zig`：zfn 宿主在循环内 `@spawn` 一个带 stack 参数的 callee，
  pre-opt IR 门钉住 per-site `StackParams` 栈 `.alloc`、逐字段写入与第四参传递。
- `tests/zfn-param-branch-merge-stack.zig`、`tests/zfn-param-stack-arm-reader.zig`：stack 参数
  在条件分支臂与合并点的放置形状。
- `tests/zfn-debug-vars.zig`：重塑为 `a`／`b` 为 stack、`c` 为 frame，增加跨挂起对照；探针
  `work/probe-zfn-debug.sh` 钉住 yield 前 stack 可读、resume 后不可读、frame 对照可读。

门与仪器：

- 新增 `work/gates/check-param-crossing.py`：钉 `none ⇔ stack`、`crossed ⇔ frame` 与两类都出现，
  并接入 `check-log-schema.py`、`docs/failure-handling.md`、`work/README.md`、`work/gates.sh`。
- 新增 `work/gates/check-param-stack.py`：pre-opt 钉共享 `[24 x i8] align 16` 存储、1 个指针
  slot、每站点 tuple 指针 store／null store／单 merged call、空 tuple 不分配，以及 zfn 宿主
  spawn 站点的 per-site tuple alloca 与逐字段写入；opt 钉
  `-OReleaseFast`／`-OReleaseSmall` 下指针 slot 折叠为 `phi ptr`＋null、单 call、inline 体只一份。
- 重构 `check-param-load.py`、`check-zcall-frame-transfer.py`、`check-zcall-pc-store.py`、
  `check-zfn-abi-attrs.py`、`check-zfn-debug-info.py`、`check-zfn-debug-info-strip.py` 与
  `work/instruments/{loop-census,slot-load-census}.py` 以识别四参签名、区分两档参数并检查 stack
  值的首驱位置。

## 4. 验收读数

以下读数取自 stage3 ReleaseSafe 构建（指纹见 `docs/open-issues.md` §2；测试计数与门读数如下）：

- 结构门：`./work/gates.sh` **64/64 绿**。
- Debug 全量：`./work/run-tests.sh` **831/831 PASS**（含新增 5 例）；
  `./work/run-reject.sh` **150/150 REJECT**；`./work/run-unit.sh` **158/158 PASS**。
- 优化档定向：`-OReleaseFast` 与 `-OReleaseSmall` 下 `zstack-param-*`、`zfn-param-branch-merge-stack`、
  `zfn-param-stack-arm-reader`、`zfn-debug-vars`、`zfn-debug-shadow` 各 **7/7 PASS**。
- 复核修订（新增 `tests/zstack-param-spawn-zfn.zig` 与表项替换单测后，当前树实测）：Debug 全量
  tests **832/832 PASS**、unit **159/159 PASS**、reject **150/150 REJECT**、gates **64/64 绿**；
  `-OReleaseFast` 下 `zstack-param-spawn-zfn` 单例 PASS。上面几行与 `open-issues.md` §2 的水线保留为
  stack 参数落地那次测量，帧字节／普查水线待下一次全量刷新。
- 普查（Debug 全量逐例 `--debug-log z_lowering`，799 例有帧 / 1,506 帧，均帧 14.9 B）：
  - `param-crossing`：`frame=637`、`stack=344`（共 981 个多值参数）。
  - `param-load`：`def_reader=783`、`body_first=121`、`entry=30`、`cycle_container=26`、
    `branch=4`（共 964 行）；stack 参数无 `entry` 锚点。
  - `frame-bytes`：四组合计 17,629 B＋padding 4,813 B＝**22,442 B**；`params` 组 **3,439 B**
    （2.3 B/帧，占四组的 19.5%），`locals` 7,888 B（44.7%），`child` 4,795 B（27.2%），
    padding 4,813 B，`pc` 1,507 B。语料相较上一水线新增 5 个钉子、帧数 1,506 对 1,492，
    因此不与旧水线直接相减；`params` 组下降的分子由 344 个 `stack` 参数事件对应。

## 5. 已知边界

- `stack` 参数只在首驱第一个挂起点前可读；调试器在 resume 后不提供其值（不伪造位置或存储）。
- 无 reader 的多值参数仍按 `stack` 档进入 tuple 并由 caller 打包；参数版式不依赖过程间使用分析。
- `stack` 参数不能作为 store 目的地或投递 place 根；`frame` 参数是唯一的 `.param` 根。
- `zcall` 共享存储只覆盖同一个 zfn 的站点；`@spawn` 每站点自持 `.alloc`，两者不复用。
- 站点内联是独立判据，本路径不改变内联选择；优化面门只检查当前两档优化模式下的槽折叠与单 call
  形状。若将来改 `params` 表示（例如带 tag 的 union 或逐参数 ABI 传递），需要同时重审四参
  属性门、单 call 门与 debug 值记录的边界。
