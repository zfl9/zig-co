# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

> **落地顺序：** 条目按推荐顺序排列：文档修正与低风险小清理 → direct 收敛（前置契约、仅保留 caller result 委托、
> cancel guard、共享优化、Release 验证）→ 块参数（设计、fallthrough、基础、stack params、
> loop-switch head）→ 独立优化与延后候选 → 参考基线条目 → 两个最低优先级上游 bug。

### zcall 结果终态写入契约与结果槽前置检查

**优先级：高（direct 收敛与块参数相关实现的前置正确性检查）。**

`zcall` 的结果槽与结果位置依赖“结果指针只在 callee 终态写入”的契约：callee 的 lowering
只按自身 UserRet 是否有运行期位决定执行结果 store；若复合返回的 `ret_ptr` 字段写入可能在
挂起前发生，任何 entry-zone `.stack` 结果槽或可能被 reissue 的 caller result 位置（包括
`.caller_result` 委托链中的外层 stack slot）都会丢失早期字节，而 frame 槽可保留。实现
caller-result 委托与 direct 收敛前先把这条契约钉成检查/测试（或明确禁止该形状），并保留
无 reader 站点也必须有合法对齐 `.stack` 结果指针的 ABI 约束。

### call-result 仅保留 caller result 委托，删除其余 direct 形状（已裁定）

**优先级：高（用户已裁定：保留 `.ret`/`.ret_safe` 的 caller result pointer 委托；删除 `.value_container`/`.store`/`.switch_dispatch` direct；未改代码）。**

**背景：** 当前 `zcall` 结果有三种放置：`direct`、`stack`、`frame`。`const x = zcall f()`
这类普通值使用本来就不走 direct：同一 segment 内的读使用 entry-zone alloca（`stack`），跨下一次挂起
或循环回边的读使用 `locals` 槽（`frame`）。direct 只接受四种单一投递形状：`ret`／`ret_safe`、
写进 value container 的 `br`、`.store`／`.store_safe`、`switch_dispatch`，并在
`PlanTables.collectCallResults` 中通过类型、目标指针形状与执行位置准入后，把目标地址直接交给 callee，
让 callee 的 `ret` 写消费者目的地。

源 AIR 的 `.store`／`ret`／`br` 已经由 Sema 发出，lowering 在 slot 模式下只需要为这些读者插入从
结果槽读回的 `load`，不需要再合成消费者 store。以 `place = zcall f()` 为例，direct 做的是跳过这条
源 store 并把 callee 的结果指针接到目的地；slot fallback 做的是 callee 写临时槽、caller `load` 后照常
执行源 store。`return zcall f()` 与 `break :blk zcall f()` 同理。

按 2026-12-15 的语料读数，`call-result` 520 项中 direct 89（17.1%）、stack 328（63.1%）、
frame 103（19.8%）；direct 是少数站点上的纯拷贝消除优化，去掉它不会移除 stack/frame 两档放置，
也不会改变普通值使用的当前形状。读数来源见
`docs/discussions/2026-12-15-coroutine-performance-reassessment.md`。

**重新裁定（仅保留 caller result 委托）：** `direct` 不再作为独立放置挡位；只保留 `.ret`/`.ret_safe`
的一种来源：caller 自己的隐藏 result 指针（`.caller_result`）。准入：有运行期位；唯一 laid-down
reader 是 `.ret`/`.ret_safe`，且是站点后同一 body 的下一条 laid-down runtime 指令（跳过不发
运行期记录）；caller 与 callee 的结果类型经同一 `resolveInferredErrorSetUnion` 解析后精确相同；
caller 有合法隐藏 result 位置。此时 `Emitter.callResultLocation` 直接返回 caller 的 `result_ptr`，
callee 在终态写入 caller 的 result location，caller 的 `emitRet` 按“操作数是 call site”跳过 store；
不建 `.stack`/`.frame` 结果槽，不发 caller load/store。结果位置是隐藏内存（root 是
`task.state.done` payload，嵌套是 caller-side slot 或上游隐藏 result），源码与 cleanup 不能寻址；
仅保留这条委托时取消路径的可观察语义不变；不得保留任何 source-visible 的 `.store` direct。
`.value_container`、`.store`、`.switch_dispatch` 三条 direct 全部删除。`FrameSlotSource` 不新增
成员；result location source 集合为 `.stack`、`.frame`、`.caller_result`。

**AIR 类型判据：** AIR 过了 Sema 后没有泛型实例化；若 return 需要 coercion/cast，Sema 会发
`bitcast`/错误集 wrapper 等指令，该指令本身成为 `z_call` 结果的 reader，`.ret` 的 operand
不再是 `z_call` ref，如此准入自然拒绝。因此“唯一 reader 是 `.ret`/`.ret_safe`”保证 Sema 当时
做的是 identity coercion（`Type.eql`），AIR 无运行时 cast 指令；但 inferred error set 的 interned
类型身份可在 body 完成后变化：caller 的 `result_ty` 经 `resolveInferredErrorSetUnion` 解析，
`z_call` 的 `callee_result_ty` 保留 pre-resolution 形式。准入比较必须先对两侧做同一解析再精确
比较（相同才委托，否则回退 `.stack`/`.frame`），避免旧 inferred-error-set direct 漏判，也不要求
AIR 保留推断错误集语义。

**`ret_load` 边界：** `ret_load` 的 operand 是 `ret_ptr` 指针而不是值 ref，表示结果已写入该指针指向的存储；AstGen 在 return 的 result location 为 `.ptr`（如 `return .{...}`）时发 `ret_load`，Sema 在非 comptime/非内联路径保留该指令。lowering 的 `BodyPrologue.rewriteStorage` 把 `ret_ptr` 重定向到 caller 隐藏 result 位置，`Emitter.emitRet` 对 `ret_load` 不发 store；codegen 在有隐藏 result 指针（zfn ABI）时直接返回，否则按普通 ABI 读指针返回。它本身已是 pointer-based result location 流程，不能以 `z_call` 结果值 ref 作为 operand，也不属于 caller-result 委托准入；`return zcall f()` 仍是 `.ret`/`.ret_safe`。原 `CallTailShape.store_then_ret_load` 是 `.store` direct 把值写入 ret_ptr 根目的地后再 `ret_load` 的形状，随 `.store` direct 删除一并退化，不需要单独的 direct 优化。

**当前实现的复杂度成本：**

- `Delivery.zig` 的 place 派生代数：`DeliveryRoot`（常量／隐藏 `.arg`、提升局部、形参槽、
  `runtime_nav_ptr`）、`DeliveryStep`（`field_ptr`、`bitcast`、`slice_elem_ptr`）、
  `compileDeliveryPlace`／`replayDeliveryPlace`，以及在续点之后重新取得地址所需的全部规则。
- `storeAcceptsCalleeResult` 的目标指针形状检查：地址空间、volatile、单元素指针、
  `vector_index`、`packed_offset`、`ptrAlignment >= callee_result_ty.abiAlignment`，以及未来可能新增的
  其他 lowering 形状。
- `collectCallResults` 的执行位置准入：reader 必须是站点之后同一 body 的下一条 laid-down runtime
  指令；loop-switch direct 另有 head store 在站点之前、dispatch 在站点之后的顺序准入。
- `call_result_target`、`store_filled`、`loop_switch_delivery`、`DestinationOrigin`（`.operand`／
  `.rederived`）、`Emitter.callResultLocation` 的多个目标分支，以及它们和 `collectCallTails`
  cancel guard 省略判据之间的耦合。
- 对应的放置门、placement pin、维护文档与讨论档同步面。

**已裁定方案：**

1. **未委托站点保留 `stack`／`frame` 两档。** 未取得 caller-result 委托的有运行期位 `zcall`
   结果走 caller-side slot：所有读都在产生它的 segment 内时用 entry-zone alloca（`stack`），
   有读跨挂起（含回边）时用 `frame` 槽（`frame`）。保留 `zInstResultStaysInSegment` 的
   stack/frame 判决、zero-width result 的 value 路径、源 AIR 的 store/ret/br，以及 reader 的 load
   插入；`collectCallResults` 只登记需要槽的站点，除 caller-result 委托外不再选择 direct target。
   采用两档而不是“始终 stack + done 路 load + 通用 spill”，是为了避免跨挂起结果多一层立即
   load + spill def 点 store：跨挂起结果继续由 callee 直接写 frame 槽。
   **选档判据唯一：** 有运行期位且未委托的结果由 `SlotLayout.Placement.callResult` 调用
   `zInstResultStaysInSegment`，对 `EmissionOrder.users` 中每个 laid-down reader（跳过 self 与
   debug records）问 `SuspensionGraph.liveAcrossSuspend`；任一 reader 与结果产生段之间存在
   挂起点（含回边，`unknown` 保守算 crossing）即 `.frame`，否则 `.stack`；与读者数量、投递形状、
   结果大小无关，零宽结果走 value 路径。**无 laid-down reader 的结果仍必须建 `.stack` 槽并把
   合法对齐的结果指针传给 callee，不能因 caller 没有读者省略**：callee 的 lowering 只按自身
   UserRet 是否有运行期位决定是否执行结果 store（复合返回的 `ret_ptr` 写同理），同一 callee
   可以有多个形状不同的 caller；对运行期位结果传 null/无效指针会违反调用约定。无读者时只是不
   安装任何结果 load；后续共享 stack union 仍须为这类站点提供合法共享存储，不能连槽一起省。**load 安装不改引擎：** 仍由 `serveCallResultReads`
   调 `SlotLoads.groupReaders` + `installGroupedLoads`，按 `groupByBody`、循环 preheader、branch、
   delivery point 等通用证明决定锚点，不强制在 cancel guard 后的 done 路开头立即 load；删除
   loop-switch 专用的 `loop_switch_delivery`/`groupByBody(delivered_by)` 分支后，stack/frame
   统一走同一引擎（共享 stack union 时仅需把每站点 slot 指针 bitcast 到自身结果类型再交给引擎）。
2. **删除其余 direct 形状；仅保留 caller result 委托。** 删除 `.value_container`、`.store`、
   `.switch_dispatch` 的 direct 准入与发射：`storeAcceptsCalleeResult`、`targetAcceptsCalleeResult`
   的 store/value_container 分支、`loopSwitchAcceptsCalleeResult`、`loop_switch_delivery`、
   `store_filled`、`Delivery.zig` 的 store-destination 准入与回放、`Emitter.callResultLocation`
   的对应分支。caller result 委托用一个简单标记/表（如 `call_result_delegated` 或
   `.caller_result` 来源）替代整个 `CallResultTarget`/Delivery 机制；`.ret`/`.ret_safe` 的
   唯一 immediate reader 规则保留，`callTailShape` 识别它为 `direct_return`。loop-switch 自己的
   entry-zone 操作数槽保留，因为它承载 `continue :sw` 跨回边的操作数，与 call-result direct 是
   两个机制；后续 loop-switch head 参数化再单独消除它。
**不采用的候选：始终 stack 槽 + done 路立即 load + 通用 register-value spill。**

曾评估不再分 `stack` / `frame` 两档：每个有运行期位的 `zcall` 站点总是建 entry-zone stack
`.alloc` 作为结果槽，并在 done 路（cancel guard 之后、正常继续处）立即发一条 `load`，把该
`load` 作普通 AIR value 重指所有结果读者；跨挂起的读者交给通用 `SpillAnalysis`，即该 value 在
def 点/挂起前 store 进帧 `locals` 槽，读者再 load。该方案的正常路径语义与当前 `.frame` 档等价，
但已裁定不采用：

- 每次 drive 都是 lowered zfn 的一次新调用，caller 的 entry-zone alloca 在该 drive 的栈帧里，
  caller 把它的指针作为隐藏 `result` 参数传给 callee；callee 在收敛的最终 drive 才写该槽
  （“result 仅在终态投递一次”的既有契约），前 N−1 个 yielded drive 不访问旧 drive 的栈槽。
- 正常完成路径：`load` 只在 done 路（guard 之后）执行，产物是普通值；后续 `const x` 绑定、
  源 `store`/`ret`/`br` 或 `if`/`switch` 等读者全部透明地重指到该值。
- 取消路径：`load` 不执行，cleanup body 不会读到未写的槽；写源目的地的源 AIR 代码仍在 guard
  之后，被取消切断——这与未委托站点统一 slot 的方案相同，是前述待裁定的取消语义改变。frame-direct 与
  stack+spill 两档之间在取消路径上没有差别（都把编译器临时槽与源目的地分开）。
- `const x = zcall f(); const y = zcall f(); const z = x + y;` 中，两个站点各得自己的栈槽和
  立即 load；`x` 的 load 值跨越第二个 zcall，进入通用 spill（def 点 store 到帧槽、读者 load），
  `y` 的 load 值在同一段内使用而不 spill。与普通 AIR 值跨挂起的规则一致。

但它把跨挂起结果的内存代价从 1 次 callee store + 读者 load 变成：caller 栈槽 alloca、callee
store 到栈槽、done 路**一次额外 load**、spill **一次额外 def 点 store**到帧槽，再加读者 load。
当前语料中约 19.8% 的 call-result 落在 frame 档（103/520，2026-12-15 读数），这些站点在 Debug
（不做 mem2reg/SROA）和 out-of-line callee 下会直接多出这组 store/load 与栈字节；只有 callee
被 LLVM 内联且 alloca 不逃逸时才可能被优化掉，不能作为通用假设。并且这条路线需要在 lowered
平面 CFG 中把 done 路 `load` 作为一个新值定义纳入发射序/支配/用户索引/spill/load-sharing，不能让
它停留在原 `z_call` 结果位置，实现面并不比保留 `stack`/`frame` 两档小。

**已裁定：** 未委托站点采用 `stack`/`frame` 两档，不采用始终 stack + 通用 spill；caller-result
委托只改变结果位置来源，不是独立放置挡位。结果指针终态写入契约的前置检查单列，见
`zcall 结果终态写入契约与结果槽前置检查`。

**用户性能约定：大 `UserRet` 建议显式 out 指针参数（已写入 `z-spec` §5.2）。**

**值模型对照（普通 `.call` / `.z_call` / LLVM sret）：**

- 普通 `.call` 结果是一个普通 `Air.Inst.Ref`（和算术结果同类）；ABI 是否走 sret 由后端
  `firstParamSRet`/`isByRef` 决定，对前端透明。`const x = f()` 绑定 call 结果 ref（不取址时不建槽）；
  走 sret 时 LLVM 才在 caller 建临时 alloca，AIR 结果 ref 在 `isByRef` 类型下以该槽指针表示，否则
  load 成值；`p.* = f()` 的 AIR 始终是 call 结果 ref + 源 `.store p.*, %r`，非 sret 小标量就是
  寄存器返回值 + 目的地 store。
- LLVM 在后端可证明安全时（内联、无别名、非 volatile、对齐/大小满足、无部分写/展开/线程观察等）
  可把 sret 临时槽改成最终目的地，让 callee 直接写 `p.*` 并吸收源 store；Debug 或别名/volatile/
  packed/低对齐通常保留临时槽+memcpy。这属于优化边界，不是语言/前端保证。
- `.z_call` 结果在语义上同样是 UserRet 值 ref；未取得 caller-result 委托时 lowering 显式给一个
  编译器结果槽（按 `zInstResultStaysInSegment` 分 `.stack`/`.frame`），callee 终态写槽、caller
  读者 load，源 AIR store/ret/br 保留；取得委托时（同类型 `return zcall f()`）把 caller 隐藏
  result 指针直接交给 callee，无槽、无 caller load/store、源 ret 仍跳过 store。差异在于：未委托的
  运行期位结果（含小标量）都有槽 store+load（普通标量 `.call` 可纯寄存器）；zfn 隐藏 `result`
  参数没有 LLVM `sret`/`noalias`、返回 `DriveStatus` 且 yielded drive 不写；结果指针逃逸到 callee；
  cancel guard 在源 store 之前，禁止把 source-visible 目的地直接交给 callee 提前写。因此未委托
  站点的 result slot store + caller load（以及写到源 place 时的 load+store）是 lowering 明确成本，
  通常不能由 LLVM 消除；免掉 `.z_call` 槽的是 caller-result 委托（`.ret`/`.ret_safe` 纯返回）与
  纯尾站点内联。
- 无 `p.*` 目的地时（如 `const x = zcall f()`）标量/聚合仍有结果槽往返；无读者站点仍保留 `.stack`
  槽与合法结果指针，仅不安装 load。

**写法建议：** 小标量 `UserRet` 继续正常按值返回；通常 `UserRet` 都很小。超过约 32–64 字节（按目标
ABI/寄存器返回能力为参考，不是语言硬门槛）的聚合/error union 结果，`z-spec` 已建议用户改写为显式
out 指针参数（类似 C：`fn f(out: *T, ...) void` 或只返回小 error 码/`E!void`），由 callee 直接写
调用者提供的目标存储。这样 lowering pass 保持透明：它是普通指针参数 + 无大 payload 的 UserRet
（`void` 时连 call-result slot 都没有；返回 error 时只留小标量 error 结果），不需要新 lowering 模式；
若 out 指向 caller 局部，地址逃逸/跨挂起会按现有 `AllocStorage` 提升到 frame，生命周期规则不变。
取舍：out 参数写是 callee 普通 store，取消时不受 caller cancel guard 的“切断源 store”保护
（可能部分写/已写，依赖 callee 协作式检查 `canceling`），也不提供结果槽那种统一的“取消不写源
目的地”保证；调用者承担初始化、别名、对齐与 `@spawn` 目标生命周期责任；小标量不要改（多一个
指针参数/帧槽和间接访问，通常更差）。

**LLVM 优化边界（收益分析）：**

- callee 被 LLVM inline 后，result pointer 成为函数内的普通 alloca 且地址不再逃逸时，SROA／
  mem2reg 有机会把 `store`／`load` 提升成 SSA 值并和消费者 store 合并；但 zfn 是带挂起切分的状态
  机，Debug 不优化、`-ffuzz` 覆盖点限制内联、大函数也可能不 inline，所以不能假定 LLVM 一定消掉拷贝。
- callee 不 inline 时跨 call 边界不能做 store→load forwarding：callee 对 result pointer 的 store 与
  caller 的 load 都必须保留，随后再有源 store 写目的地。标量结果只是 L1 上多一条 store+load；
  大聚合结果会多一整次拷贝（callee→slot，slot→目的地），这是 direct 真正的收益区间。
- 在指纹 `5beeec97...` 上用 `-OReleaseFast -femit-llvm-ir` 查看
  `tests/zcall-store-delivery-packed-field.zig`，`writer` 中仍能看到 `%.sroa.0 = alloca i8`、
  `store i4 ..., ptr %.sroa.0` 与后续 `load i8, ptr %.sroa.0`；这是单例观察，不是全量测量，
  说明至少该形状不能依赖优化器自动消除。
- 直接去掉 direct 不会把 stack 结果送到 frame；同一 segment 内的结果仍然留栈，留栈本身比进帧更省。

**收益：**

- 正确性面缩小：不再把任意源指针经 `*anyopaque` 当作自然 `*T` 写入，packed/vector/低对齐/地址空间
  等指针形状问题不再进入 call-result 投递；不再需要在续点后重新派生 `runtime_nav_ptr`、参数槽或
  局部 slot pointer；也不再需要执行位置与 loop-switch head store 的顺序准入，删掉一整类
  “callee 在 ret 写、reader 却在别处或别时执行”的 miscompile 可能。
- 取消语义统一：slot 模式下 callee 只写临时槽，写源目的地的是 caller 的普通尾代码；guard 是否切
  断该 store 与普通 caller 尾代码一致，不再依赖某个站点是否被 direct 准入。
- 代码与文档同步面显著减少：`Delivery.zig`、目标表、形状守卫、placement pin 与讨论档的耦合都收缩，
  对上游 Sema/AIR 变更的 port 冲突面也更小。
- 结果位置 ABI 不变：zfn 仍以 `?*anyopaque` 接收结果指针；CPU 不能因此省略调用约定里的结果指针，
  但 slot 路径本身就是当前 80% 以上结果使用的路径。

**风险与必须明确拍板的点：**

- cancel guard 省略判据重做单列，见 `去其余 direct 后 cancel guard 省略判据重做`。
- 性能回退风险与 ReleaseFast/ReleaseSmall 验证单列，见 `zcall slot 化后的 ReleaseFast／ReleaseSmall 聚合返回性能验证`。
- **取消路径的可观察行为改变（用户已裁定统一口径）。** 删除 `.store`/`.value_container`/
  `.switch_dispatch` direct 后，source-visible 目的地只由 caller 的普通尾代码写；callee 只写
  caller-side 临时槽，调用点之后的源 `store`/`ret`/`br` 都在 cancel guard 的正常继续路上，
  取消时被切断。因此取消时的 cleanup body 永远观察到源码调用前最后一次写入，不会被任何
  callee 结果污染，也不会出现“某些投递形状写入、另一些不写”的源存储形状依赖。典型例子：
  `var x = -1; defer g += x; x = zcall f();` 无论 callee 完成/取消、结果原来是 stack/frame 还是
  任何站点形状，cancel cleanup 都读 `x == -1`；原 `.store` direct 会把 callee 结果写进 x，使
  cleanup 看到新值；需要同步更新 `z-spec.md` §5.5／§6.4、`tests/zcall-store-delivery-global-target.zig`、
  `tests/zcall-store-delivery-param-target.zig`、`tests/zcall-store-delivery-threadlocal-target.zig`
  与 `tests/cancel-cleanup-reads-result-location.zig` 等现有 store-direct 期望，删除“形状决定 cleanup
  可见值”的旧断言。**保留的 caller-result 委托只写 caller 的隐藏结果位置**（root 是
  `task.state.done` payload，嵌套是 hidden result slot），源码与 cleanup 不可寻址，不在此列；
  不得在委托链上重新引入 source-visible `.store` 目的地。
- **placement/log schema 变化。** 去掉 store/container/loop direct 后 `call-result-placement` 的
  `direct` 只计 caller-result 委托（或改名为 `.caller_result` 来源，需同批改 schema/audit/门）；
  `store_filled` 相关 gate 与 `check-placement-reach.py` 的 pin 都要改；`check-log-schema`、
  `PlacementAudit`、`docs/maintenance.md`、`docs/discussions/**`、`docs/glossary.md` 与
  `open-issues` 水线需同批同步，不能只改 lowering。
- **与后续 loop-switch 候选优化的关系。** `loop-switch re-dispatch` 候选里的 `store_filled` 分支承诺
  依赖当前 dispatch direct 形状；删除 `.switch_dispatch` direct 后，`switch_dispatch` 会恢复 store，
  后续候选需要按新形状重新评估（或只做 direct re-dispatch 的编译器自有槽版本）。

**随本项关闭/吸收的 direct 专用条目：** “Delivery 的 place 步骤缺少 `ptr_elem_ptr` 等纯指针投影”
与“Delivery 隐藏 `.arg` 根不区分 `params` 角色”只服务 store-destination/direct 准入，随其余 direct
删除关闭删除；旧“推断错误集 zcall 结果无法进入 direct target”不再单列，但其解析一致性要求已纳入
caller-result 委托准入：caller 与 callee 的结果类型都先经 `resolveInferredErrorSetUnion` 再精确
比较，不相等回退 `.stack`/`.frame`。

**候选验收（实施时）：**

- 源码：有运行期位的 `zcall` 结果来源为 `.stack`/`.frame` 或 `.caller_result` 委托；仅 `.ret`/`.ret_safe`
  唯一 immediate reader 且两侧解析后 UserRet 精确相同走委托，`Emitter.callResultLocation` 返回
  caller 隐藏 result 指针，无 stack/frame 槽、无 caller load/store；其余站点（包括 `.store`、
  `.br` -> value container、`.switch_dispatch`）删除 direct 目标，`Delivery.zig` store-destination/
  目标表/守卫删除；源 AIR 的 store/ret/br 保留，非委托读者按 load 分组；无 reader 站点仍必有
  合法对齐 `.stack` 槽；emitter 没有遗留 store/container/loop direct 分支。
- 委托验收：同类型 `return zcall noinline f()`（标量、聚合、error union、`ret_safe`）保持零额外槽、
  零 caller load/store；类型不同、需要 cast/bitcast、存在额外 reader、非 immediate return/存在
  挂起、caller 无 result 位置都落 `.stack`/`.frame`；取消路径 cleanup 不观察结果位置；解析后的
  推断错误集同类型进委托、不同或未解析回退 slot；复合 `ret_ptr` 早期写受终态契约约束并在
  Debug/ReleaseFast/ReleaseSmall 覆盖。
- 语料：现有 `.store` direct 正例（`zcall-store-delivery-*`、`zcall-result-placement`、
  `zfn-ret-safe-fill`、`zcall-store-delivery-conditional-store`／`ordered-store`／`packed-field`／
  `under-aligned-pointer`／`vector-elem`）转成 stack/frame 计数并更新 placement pin；`return zcall`
  委托正例（含 `zcall-tail-cancel-pure`／`zcall-result-placement` 的 direct-return 部分）保持
  `direct=1`，并更新 store/container/loop direct 的旧断言；取消相关断言按裁定的新语义更新。
- 全量校验：`run-tests`、`run-reject`、`run-unit`、`gates` 全绿；`placement-reach` 与
  `call-result-load` 等门同步；ReleaseFast／ReleaseSmall 定向用例与聚合返回性能读数记录到
  `docs/`；更新本条目移除该 open item 并写下最终判词。

### 去其余 direct 后 cancel guard 省略判据重做

**优先级：高（与 direct 收敛同步或紧随；不得假设 guard 数不变）。**

**cancel guard 省略判据要重做。** `PlanTables.callTailShape` 与 `collectCallTails` 目前通过
`call_result_target`（`.result`／`.store`）与 `store_filled` 判断纯尾站点；删除 `.store`、
`.value_container`、`.switch_dispatch` direct 后，这些 store/dispatch 分支消失，但保留的
caller-result 委托仍认 `.ret`/`.ret_safe` 唯一 immediate reader，`callTailShape` 应只识别委托标记
为 `.direct_return`（`zcall-tail-cancel-pure` 的委托纯尾 guard 省略保留）。原 `.store` direct
尾站点变成 slot load + 源 ret/store/br，需按取消语义重评/保守保留 guard；同步 `zcall-tail-cancel`、
`zcall-inline` 等门与语料，不应假设 guard 数不变。

### zcall call-result .stack 跨站点共享 entry-zone alloca（后续优化）

**优先级：中（caller-result 委托与其余 direct 收敛后的基线稳定再独立实施）。**

**`.stack` 档的 entry-zone 共享 union 优化（用户要求纳入考虑）。** 同一函数的全部 `.stack`
档 call-result 可以共享一个 entry-zone alloca（逻辑 union），按所有这类结果类型的最大
`abiSize` 与最大 `abiAlignment` 取大小/对齐，每个 zcall 站点在把结果指针交给 callee 或读回时
按自身结果类型取地址/bitcast。零宽结果不参与；`.frame` 档仍占各自 frame locals 槽。
- **重叠前提：** `.stack` 档由 `zInstResultStaysInSegment` 保证每个读者都在产生结果的同一
  segment 内，没有挂起边；若某结果在另一 zcall 写入共享槽之后仍被读，它就会跨挂起而落入
  `.frame`。嵌套 zcall 参数中内层结果在外层 callee 终态写之前已作为外层实参读入/拷贝进子帧，
  互斥分支与循环每次执行也都在下一次写入前完成读回；实现仍应以 `SuspensionGraph`/发射序证明
  活跃区间不重叠（或对无法证明的站点回退独立槽/ frame），并用门与测试钉住。
- **对齐与类型：** 共享 alloca 对齐取最大站点结果的 `abiAlignment`，大小取最大 `abiSize`；
  每站点指针 cast/bitcast 必须使该站点 load/store 的对齐承诺不超过底层 alloca，且不能小于该
  结果类型所需对齐；不能简单用 align 1 的字节数组充数。不同站点是非重叠编译器临时槽，类型
  punning 不暴露给源码，也不与 `StackParams`/loop-switch/value-container 槽混合共享。
- **收益边界：** 共享只减少 entry-zone alloca 数量、栈帧字节与对齐 padding；每个站点的
  callee store 与读者 load 仍然存在，**不减少动态 store/load**。避免通用 spill 额外 store/load
  的是选择 `stack`/`frame` 两档本身。放置报告 `call_result_stack` 的站点数与共享槽字节/alloca
  计数需要区分，相关 placement 门、pin、审计与文档同批更新。

### zcall slot 化后的 ReleaseFast／ReleaseSmall 聚合返回性能验证

**优先级：中（direct 收敛落地时或紧随的验收项）。**

**性能回退风险与保留收益。** 删除 `.store`/`.value_container`/`.switch_dispatch` direct 后，非委托
站点的 out-of-line callee 大聚合返回、store/container 投递与 loop-switch dispatch 会多出 store/load
或一份拷贝；Debug 也会有可观察的额外指令与栈字节。但保留的 caller-result 委托使同类型
`return zcall f()` 仍零槽零拷贝，纯尾大聚合返回保持 direct 收益。需要在 `-OReleaseFast`／
`-OReleaseSmall` 上补两类定向读数：委托大聚合返回保持零额外槽/load/store；非委托大聚合 store、
value-container、loop-switch 返回的成本，对比 IR 指令、结果字节拷贝数和
`run-coroutine-cost.sh bench-resume` 等读数；标量结果预期影响小，但不能只凭直觉。

### 扁平 zfn CFG 块参数：设计定稿与边界确认（待讨论）

**优先级：高（块参数实现前必须拍板的设计前置）。**

实现前需拍板/确认：

- `z_label(T)` 本身定义结果值 ref，还是保留纯 label + 独立 `z_block_arg(T)`；两种都必须让结果
  为普通值 ref，不建容器槽；
- LLVM 后端 `WipPhi` 延迟 finish、incoming 预留与块入口 marker 顺序；
- `z_label(T)`/`z_br` 值的分类（`TagSets`/`isRegisterValue`/`SpillAnalysis`/`PlacementAudit`）、
  by-ref 聚合 phi、零宽/void label；
- fallthrough 显式终结符契约与 `hasZLabelFollower` 边界（独立项）；
- 范围边界：不做通用多参数分支、`repeat` 带参、源 `.loop`/`.repeat` loop header 参数、
  loop-carried SSA、`alloc` 升格块参数；`value_container` 整体退役；stack params merge 与
  loop-switch head 为两个独立消费者。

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
- **不做：** 不为 flat zfn 恢复 `Air.Liveness` / `Air.Liveness.Verify`。这是 flat CFG AIR 的设计取舍，不是后续待办（现行判词见 `z-spec.md` §5.6）：zfn 保持 deliveness，全量发射交给 LLVM DCE/GVN；`Air/Liveness` 继续只建模上游结构化 CFG，全部 z tag 保持故意的 fail-loud。即使块参数引入 `z_label(T)`/`z_br(label, value)` 与 label 值/phi，也不推导按 label 的数据流分析；新增 AIR tag 或发射点时按 deliveness 清单逐个复核未使用时的安全性。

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
  fallthrough 进 merge label（`params_slot_alloc` 改为带值 `z_br` 后自然消失）；
- `emitTryArm` 的 `emitLabel(try_join)` 紧跟 `emitLabel(cont)`：两个相邻 label，`try_join` 空块
  fallthrough 进 `cont`；
- `emitExitTail` 的 `done_label`：主 body 跑出末尾时 fallthrough 进 done（`emitBody(0)` 无 join，
  不追加 `z_br`；注释明确保留此形状）。

其余 `emitLabel` 点（guard label 前 `z_cond_br`、yield continuation 前 `z_br yield_label`、
`flushYieldEdges` 各 edge 前 `ret`/`z_br`、容器 join 前子体末尾 `z_br(join)` 等）已有显式
terminator。

处理方式：

- Emitter 保证**每个 `z_label` 之前必须是显式 terminator**，且不允许相邻 `z_label`；对 void
  label 的 fallthrough 点显式补对应 `z_br(label)`（等价于 `airZLabel` 现在隐式补的边）；对带参
  `z_label(T)` 只能由显式 `z_br(label, value)` 到达，缺参/缺边直接内部断言失败；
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

### 扁平 zfn CFG 基础块参数：`z_label(T)` + `z_br(label, value)`（实现主项）

**优先级：高（架构补全与槽缩减；设计定稿后实施；与 direct 删除相关但不强绑同批，建议在其后落地）。**

**背景：** 上游 Zig 的 block 结果沿 `.br` 边传递：`.br` 的 `block_inst` 是目标 `.block`
指令，`operand` 是该边送来的结果；`.block` 有结果类型。`.cond_br`/`.switch_br`/`.loop` 本身
都是 `noreturn` 控制分裂，表达式结果仍由各 arm 的 `.br` 送到外层 block 容器，block 结果由
LLVM codegen 的 `airBlock`/`airBr` 收集 breaks 后合成 `phi`；普通 AIR 不为 block 结果发
`alloc`/`load`/`store`。只有 RL/取址/显式变量才发槽。

当前 flat z CFG 已有 `z_label(id)`、`z_br(id)`、`z_cond_br`、`z_switch_br`，以及分支 hints/
cold/coverage/`ret`/`unreach`/`trap`；缺的正是“边上的值合并”。本仓当前用 `value_container`
过渡：同 segment 用 entry-zone alloca（`value_container_stack`），`br` 投递时 store、读者旁
插 load；跨挂起用 `value_container_frame`。**引入块参数后 `value_container` 这个概念整体退役**：
block 结果本身就是 `z_label(T)` 定义的普通值 ref，不存在容器槽，也没有“同 segment 才走值、
跨挂起另走容器”的分档；若该值跨挂起，走现有 `SpillAnalysis`（def 处 store 到帧，use 按
`SlotLoads` 分组按需发 load）。source `.br` 带结果 delivery 映射为带值 `z_br`，无值 `z_br`
仍只是无条件跳转。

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
  （此时控制 `.block` 可能是 void 结果），这些都不需要 block argument。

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
`.br .blk, %res`。flat 输出把 `.block(T)` 写成定义结果值 ref 的 `z_label(T)`、`.br` 写成
`z_br(blk, %res)`；lowering 真正做的只有把 `%a`/`%k` 的读者重指到各自 zcall 结果槽的 `load`
ref，`add` 与 `z_br` 等后续指令序列不变。`%r` 就是该 `z_label(T)` 结果值；若其使用跨挂起，
由 spill 分析按普通值处理。

**候选方案（推荐方向，优于字面 `z_phi`）：** 采用 block-argument 形态，把值放在分支边上，
而不是在块首列 incoming 列表：

1. **label 声明单个结果/入参类型，结果必须是普通值 ref。** `z_label(T)` 声明当前 basic block
   的结果类型 `T`（语义上等价于“该 block 接受一个来自前驱边的同类型值”）；`z_label(void)`
   （或 `z_label()`）表示无值 label；零宽结果规范化为无参，不建 phi。`z_label(T)` 的结果不经过
   任何容器槽，作为普通值 ref 进入 typeOf/def-use/支配、SpillAnalysis 与 SlotLoads；实现细节
   二选一，语义不变：
   - 让 `z_label(T)` 本身定义结果值（读者引用 label 的 Ref）；
   - 或保留 `z_label(id)` 纯标记，紧跟一条 `z_block_arg(T)` 定义同一个值 ref（每个参数一条，
     便于将来多参数，但多一个 tag/生命周期与 placement 处理）。
2. **`z_br(target_label, value)` 在边上带值。** 目标 label `T` 非 void 时 `z_br` 必须带恰好
   一个 operand，其类型必须与目标 label 声明的 `T` 精确相等；目标 label 为 void/零宽时不带
   arg（或等价 `.void_value`）。语义 = 在源块求值 `value`，作为该入边传给目标 `z_label` 的结果；
   与 LLVM `phi` 的边值等价，且天然是源块上下文求值，不需要在 AIR 里表达 parallel copy。
3. **先复刻 block + br 的结果投递，不急着泛化所有分支。**
   - `.block` 结果：每个 break 的 `.br(block, value)` 拍成 `z_br(join_label, value)`，join 的
     `z_label(T)` 声明结果；读者引用 join 的结果。
   - `.cond_br` / `.switch_br`：本身仍是 `noreturn`，臂入口 label 保持 void；臂内 `.br` 到外层
     join label 仍用 `z_br(..., value)` 携带值。当前源 lowering 不需要给 `z_cond_br` 的目标
     加参数；它只是控制分裂到 arm 入口。
   - `.loop`（`while`/`for`）：wrapper `.block` 的 break 值同样走 `z_br(..., value)`；`.repeat`
     回边无操作数，loop header 保持 void；循环携带变量仍由源码 `.alloc`/`load`/`store` 表示，
     本方案不将其转成循环块参数。
   - `.dbg_inline_block`（带 debug scope 的 inline block）：结果投递与 `.block` 同形，走
     `z_label(T)` + break 的 `z_br(join, value)`；debug 记录/scope 的现有处理不改。
   - **不做（范围边界）**：`z_cond_br`/`z_switch_br`/`z_label` 的通用多参数分支形态、`repeat`
     带参、source `.loop`/`.repeat` 的 loop header 参数、loop-carried 变量 SSA 化、以及把 `alloc`
     局部提升成块参数，均不属于本方案职责；本方案只把 Sema 已经发出的结构化 `.block(T)` +
     `.br(block_inst, value)` 结果投递在 flat CFG 上原样表达，`.loop`/`.repeat` 与现有 `alloc`
     放置逻辑保持不变。入口 dispatch 的 `z_switch_br` 目标 label 仍应是 void（续点值走 frame 槽）。
   - 显式 fallthrough 终结符契约单列，见 `消除 Emitter 隐式 fallthrough，显式终结符契约`。

4. **隐式 fallthrough 的边界。** 当前扁平 body 里没有 terminator 的直落是同一 block 的延续，不
   构成带值边；若某条 `z_label(T)` 之前发生 fallthrough 进入一个非 void label，必须视为非法
   （或由 lowering 显式插入带值 `z_br`），不能让 LLVM backend 在无 incoming 的情况下建 phi。
   无任何前驱边的非 void `z_label(T)` 同样应拒绝。

**独立消费者：** stack params merge（见 `stack params merge_label 改为块参数（块参数首个消费者）`）与
loop-switch head（见 `loop-switch head 参数化（块参数第二消费者）`）分列；本节覆盖基础块参数与
`value_container` 退役。

**验证与 codegen 分工：**

- **AIR 层先校验，不把合法性全押给 LLVM verifier**：label id 唯一、目标存在且同函数；
  `z_br` arg 个数与 target `T` 匹配、类型精确相等；所有实际 CFG 入边都带正确 arg（含 entry
  dispatch/fallthrough 限制）；分支 operand 的 def-use/支配按**源块 branch 点**检查（arg 是
  `z_br` 处的使用，不是目标 label 处的使用）；void label 不带 arg；重复边（主要为将来
  `z_switch_br` 多 case 指向同一带参 label）需要 edge split 或逐边 incoming 规则。放在
  `AirChecks`/`EmittedBody` 或专门的平面 CFG 终检，codegen 只做防御性断言。
- **值定义归属**：`z_label(T)` 的结果是普通值 ref，定义点是 label，`z_br` 的 value 是 branch
  点的使用。跨挂起由 `SpillAnalysis` 在 label 定义处 spill 到帧槽、读者按 `SlotLoads` 分组按需
  load，不建立 `value_container` 专用槽或单独分档；校验同时确保 label 结果与边值遵守值与支配
  约定（无前驱/无值入边见 fallthrough 约束）。
- **LLVM codegen 不能只在 `z_label` 到达时“已经收集完所有前驱”**：前向 `z_br` 在 label 前，
  但 loop backedge 的 `z_br` 可能在 label 后才出现；单遍顺序扫描在 label 处还看不到回边。
  可行做法是 lowering 前预扫平面 body 得到每个 label 的入边计数（同时做 AIR 校验），在
  `z_label` 处创建 LLVM basic block 并设置 `incoming` 数、创建 phi 占位（`WipPhi` 需要预留
  incoming 槽位）；每个 `z_br` 降级时 resolve arg 并记录 `(当前 LLVM block, value)` 到该 label
  的 pending 表；函数 body 发完后（`wip.finish` 前）统一调用 `WipPhi.finish(vals, blocks, wip)`
  填入预留槽。这样 AIR 保持线性 def-before-use（回边的值在 branch 处定义，不在 label 处前向
  引用），LLVM 层则正确表达回边 phi。若将来采用 `z_block_arg`，等价地延后所有 block_arg 的
  phi finish。
- **块首标记顺序**：LLVM 要求 phi 在块首；当前 `airZLabel` 打开块后会立刻发 cold/coverage/
  `llvm.assume` marker，必须推迟到块首 phi 发完，或把 marker 作为 label 的延迟步骤 emit。
  否则会产生非法 LLVM IR（phi 前出现 assume/call）。
- **by-ref 聚合**：沿用 `airBlock`/`lowerBlock` 的规则：若 AIR 结果类型 `isByRef`，phi 类型用
  `.ptr`（或对应的 lowerType 规则），各 incoming value 必须是同类型指针；不要直接对 by-ref
  聚合做值 phi。

**收益：**

- **`value_container` 概念整体退役**：`.block(T)` merge 结果由 `z_label(T)` 值 ref 直接表达，
  不再有 `value_container_stack` / `value_container_frame`、`br` 上的容器 store 或读者旁的
  容器 load；Debug 下直接是 LLVM phi，不依赖 `mem2reg`/SROA；
- `Emitter` 在拍平 `.br` 时手上正好有 operand，直接在 `z_br` 上带值，不需要在 join 处收集
  incoming 或给每条边编稳定 predecessor id；branch args 在源块求值，天然符合并行边语义；
- AIR def-use 保持线性：branch arg 是 branch 处的使用，block 结果 def 在 label 处、读者在其后，
  甚至回边也不需要 AIR 前向引用；这对 `Operands`/`users`/支配自检比“块首 phi 列表回引”更顺；
- 跨挂起 merge 值走现有通用 spill 路径：`z_label(T)` 结果若跨挂起，由 `SpillAnalysis` 在 def
  点存帧、`SlotLoads` 在 use 点分组 load；frame/spill、`alloc`/`load`/`store` 机制保持不变，
  只删除专门的 value-container 放置与分析。本方案只表达 Sema AIR 原有的边值合并，不新增 SSA
  提升或优化职责；
- 与 `call-result direct delivery` 的关系：zcall 结果仍跨函数，只能经 caller-side 结果槽
  （`stack`/`frame`）传递；lowering 把结果读者重指到结果槽的 load ref，这个 ref 再作为普通值
  参与 `add` 或 `z_br` 边值。块参数不依赖 direct 先删，但去 direct 同样应删除整个
  `call_result_target`（其中 `value_container` 目标没有落点）。

**风险与代价：**

- **AIR payload/schema 改动**：`z_br` 从固定 label id 变成可选 value operand（或后续多参数表）；
  `z_cond_br`/`z_switch_br`/`repeat` 若泛化还要变长 args 表；`InstSchema`、`InstView`、
  `Operands`（arg 必须作为用途枚举）、`AirWriter`、`TagSets`、`check-air-data-lockstep`、
  `walk-lockstep` 等全部同步。
- **label 成为值定义的影响**：`z_label(T)`（或其 `z_block_arg(T)`）定义的是普通值 ref，
  `Air.typeOfIndex`、`isRegisterValue` 分类、`InstTable`/`users`、`PlacementAudit`、
  `SpillAnalysis`、`AirChecks` 都要处理“label/phi 定义”，跨挂起必须由 `SpillAnalysis`/`SlotLoads`
  正确 spill；`z_br` 的边值是 branch 点使用。若用独立 `z_block_arg(T)`，需要额外 tag 并决定它
  在放置/寄存器值统计里的身份（通常应作为“无显式指令的 def”特殊处理，而不是虚增
  `register-value-placement`）。
- **backend 工作**：预扫 predecessor count/验证、`WipPhi` 延迟 finish（需确认 `std.zig.llvm.Builder`
  的预留槽位在后续追加 extra 后仍可安全回填，必要时改为先收集后创建 phi 或补 Builder API）；
  marker 延迟顺序；重复前驱边/edge split；by-ref 类型；`arg` 的值必须已经 resolve
  且支配 branch 所在 LLVM block。
- **跨域边界仍需槽**：call-result 的 ABI 结果指针临时槽（callee 通过 `?*anyopaque` 写）、
  跨挂起 frame/spill 槽、`ret_ptr`/隐藏结果参数、stack params 共享槽不会因块参数消失；跨挂起
  merge 值走通用 spill 帧槽与其他跨挂起值同机制，本方案删除的是整个 `value_container` 槽族
  （不存在 `value_container_stack`/`value_container_frame` 专用路径）；loop-switch 的 lowering
  自建操作数槽可由上述第二消费者一并消除（source `operand_alloc` 例外保留）。
- **门与语料**：`value-container-placement` / `value-container-load` 随 `value_container` 概念
  一并退役；`call-result-load` 的装载分组、`placement-reach` 的 `value_container` counts 删除或
  改成 block-arg/spill 形状；`SlotLayout.Placement.valueContainer`、
  `BodyPrologue.serveValueContainerReads`、`Emitter.emitBr` 的 store 分支、
  `ResultReader.value_container`、`CallResultTarget.value_container`、活跃文档
  （`maintenance.md`/`glossary.md`/讨论档）需同批同步；`tests/zfn-value-container-*` 改为
  block-arg/phi 用例，并覆盖跨挂起 spill（label def store 帧、use 按需 load）、
  `tests/block-multi-zcall-result.zig`、嵌套 block/loop break、zero-width、by-ref 聚合、
  Debug/Release 多模式；可能新增 AIR 校验单测（label 类型不匹配、无前驱非 void label、回边
  参数等，虽然源码层难以构造非法 AIR）。

**候选验收（实施时）：**

- AIR 形状：`z_label(T)` 单结果声明并定义值 ref + `z_br(label, value)` 边值；`value_container`
  概念及其 `value_container_stack`/`value_container_frame`、专用放置/load/表全部不存在；
  `z_label(T)` 结果跨挂起时按普通值进入 `SpillAnalysis`（def 处 store 到帧，use 由
  `SlotLoads` 分组按需 load）；`z_cond_br`/`z_switch_br`/entry dispatch 目标保持 void；
  零宽/void 不建 phi；by-ref 聚合按指针 phi。
- 校验：平面 CFG 终检拒绝目标不存在、arg 个数/类型不匹配、非 void label 无 incoming 或
  fallthrough/无参 dispatch 进入带参 label、arg 不支配 branch；codegen 防御性检查均命中内部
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
block arguments 落地后，这个槽就是纯粹的假 phi：

- setup 路径改为 `z_br(merge_label, tuple_opt)`；
- resume 路径改为 `z_br(merge_label, null_opt_const_anyopaque_ref)`；
- `merge_label` 变成带参 `z_label(?*const anyopaque)`，其值直接作为 call 的 `params_arg`；
- 删除 `params_slot_alloc` 及其 alloca（`SlotLayout.ZcallStackParams`／`placeZcallStackParams`）、
  两条 store 与 merge 处的 load；
- 共享 `StackParams.storage_alloc` 仍保留（tuple 字节存储需要放在 entry zone 供 setup 写、跨 drive 重发）；
  空 tuple 路径仍然直接传 typed null、不建 merge label，行为不变。

这条现有代码路径是该机制的首个现成验收点：非空 stack params 的 zcall 在 LLVM IR 里不再有 params
pointer slot 的 alloca/store/load，merge 的 `?*const anyopaque` 来源是 `z_label` 参数；同步
`z-spec.md` §4／stack-param 讨论档与 `check-param-stack.py` 等相关门与语料。

### loop-switch head 参数化（块参数第二消费者）

**优先级：中（基础块参数落地后独立提交；依赖 direct 删除后的 switch_dispatch 形状）。**

**同机制的第二个消费者（独立后续步骤）：loop-switch head 参数。** `loop_switch_br` 的
  dispatch key 本质上是一个每次重入都显式给出新值的循环头参数：首次进入由父 block 的
  `z_br(head_label, initial_operand)` 给出，`switch_dispatch` 改成 `z_br(head_label,
  next_operand)`，head `z_label(T)`（`T` = 现有 `z_switch_br` 的操作数/条件类型）的值直接作为
  `z_switch_br` 的 operand，消除 head store/load、dispatch store 与 lowering 自建的
  `SlotLayout.loop_switch_stack` entry-zone alloca（`placeLoopSwitchOperands`）。零宽/折叠 switch
  不建参数、不建槽；若 source AIR 因 by-ref capture 存在 `operand_alloc`，那是 capture 地址
  语义的源码槽，不属于本项删除对象。与 `loop_switch_delivery`（call 结果 direct 写 loop-switch
  槽）的冲突按“统一 caller-side slot / 去 direct”的结论处理：统一 slot 后 `switch_dispatch`
  只是普通 call-result reader，`serveCallResultReads` 会把它的 `.br.operand` 重指到结果槽的
  `load`（或已有值），`emitSwitchDispatch` 直接把该普通 value ref 作为 `z_br(head, value)` 的
  入参，不需要为“zcall 结果作为 next operand”另造形状；`loop_switch_delivery`/`store_filled`
  dispatch 半/`ResultReader.loop_switch` 等特殊分支随之删除，结果放置仍由
  `zInstResultStaysInSegment` 决定 stack/frame。需同步 `loop-switch-placement` 事件、
  `loop-switch-stack-placement` 等语料、placement 门与 z-spec 水线；因它依赖同一
  `z_label(T)`/`z_br(value)` 能力，可作为基础落地后的独立提交。

- loop-switch 第二消费者（独立步骤）：head `z_label(T)` 接受初入/`switch_dispatch` 的 `z_br`
  值，初入边显式带值；`loop_switch_stack` 与 head/dispatch store/load 删除，零宽/折叠路径不变，
  source `operand_alloc` 保留；相关 placement 事件/门/语料同步。

### AllocStorage：以首次初始化写作为本地存储生命周期锚点（候选优化）

**现状：** `var x: T = zcall f();` 的源 AIR 顺序是 `%x = .alloc`、`.z_call`、`.store %x, %result`。
`AllocStorage.Flow` 以 `.alloc` 的定义点作为存储建立点，对 `.store`/后续使用问
`liveAcrossSuspend`；`.z_call` 位于 `.alloc` 与 `.store` 之间，于是判 `.crosses_suspend` 并提升进
`frame.locals`。但 `%x` 在 store 之前未初始化、没有任何可观察的读写或地址逃逸；只要初始化 store
及其后的全部使用都在同一 done segment（无后续挂起、无逃逸），entry-zone stack alloca 每次 drive
重新建立即可，不需要跨 drive 保留，提升到 frame 浪费帧槽。

**候选方案：** 不物理移动 `.alloc` 指令（会牵动 body member 顺序、EmissionOrder/UsersIndex 与
AIR 索引的相位），而在 `AllocStorage` 里选择逻辑锚点：对每个 `.alloc`，若它在首个 laid-down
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
lowering 内的 `AllocStorage` 逻辑锚点只影响 zfn 放置、不改 AIR 顺序与 RL，优先推荐。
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

**优先级：低（纯 lowering 的漏省；阻塞于 direct 删除的 cancel guard 判据重做与块参数落地，届时按新形状重评）。**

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

1. 内层站点的结果读者是到 inline merge 的 `br`。按 `collectCallResults` 的单读者规则，它落
   `CallResultTarget.value_container`；`callTailShape` 对 `.value_container` 直接返回 null，所以
   `collectCallTails` 在第一道门就跳过。这里是内联 merge 的值容器，不是普通 block/loop 的容器；
   把 `.value_container` 一律放开会把所有容器尾都变成候选，不能这么做。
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
   `callTailShape` 只在 `value_container` 的容器等于该站点的 owner、且父 continuation 通过下面的
   递归检查时返回它；普通 `.value_container` 仍然 null。这样 `targetAcceptsCalleeResult` 的类型
   检查、`store_filled` 等既有语义不变，只是把“内联 merge 的值容器”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点有 cleanup child 时 `collectCallTails` 仍然直接跳过；内层站点自己的
   `callTailShape` 仍必须成立（例如 `store_then_ret_load` 的 store 仍要 `store_filled`）。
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

**优先级：低（候选；依赖 direct 删除与 loop-switch head 参数化后的新形状，届时重评/重设计）。** 收益只在 loop switch 的 `continue` 重派发路径；先保留现有 `store_filled`／零位捷径。

**现状：** zfn 的 loop switch 头部用 `z_switch_br` 做初始分发；`continue` 对应的源
`switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到 head，
head 从槽位 load 后重新派发。两条优化已经实现，必须保留：
- `store_filled`：callee 已把结果写进槽位，store 跳过，只发 `z_br` head；
- 零位操作数：无槽位，无 store，也无 head load/比较；只发 `z_br` head，head 只有 fold 的
  `z_br`（或零 case 的 else `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非 `store_filled`：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- `store_filled`：不 store，从槽位 load 出 dispatch 值，做 `z_switch_br`；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除 `store_filled`/零位操作数的现有
优化。

**验收：** `store_filled`（无 store、有 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### 参考基线：frame.locals 最终四类 slot source（多数已实现）

**优先级：参考条目（无新增正确性缺口；多数机制已存在，少数依赖前面的待实施项）。**

最终 `frame.locals` 的 slot source 只有四类：

1. **`alloc`**：`AllocStorage` 判定跨挂起访问/地址观察或地址逃逸时进帧。已实现：源 `.alloc` 不发射，所有 uses 改写为 `frame.locals[i]` 字段指针；留在原生栈上的 `.alloc` 仍发射原指令（`BodyPrologue.rewriteStorage`、`Emitter` 的 `.alloc` 分支）。
2. **`register_value`**：有运行期位的值定义，至少一个 emitted reader 与 def crossing 时进帧。已实现（`SpillAnalysis`/`BodyPrologue.emitSpills`）：def 点 store 到槽；仅 crossing reader 进入 `groupReaders`，每个 crossing group 一条 slot load；非 crossing reader 保持原 def ref，不改写、不发 load；无 reader 或只有 debug record 不开槽、不改写。覆盖普通值定义：`load`、`struct_field_val`、`array_elem_val`/`slice_elem_val`/`ptr_elem_val` 等字段/元素访问、算术/转换与普通 `.call` 结果；`isRegisterValue` 是排除 body container 与 `non_register` 的保守补集判定，`alloc`/`arg`/`ret_ptr`/z 原语由各自 source 处理；不产生值的副作用 tag（`store`/原子写/`prefetch` 等）虽落入该集合，但无 reader ⇒ 无 crossing、无槽、无 def store、无 slot load、无 AIR 改写，属于无害的保守分类。
3. **`call_result`**：当前有 `direct`/`stack`/`frame`；按 direct 收敛条目，来源收敛为 `.stack`/`.frame`/`.caller_result`：`.caller_result` 仅用于 `.ret`/`.ret_safe` 唯一 immediate reader 且两侧解析后 UserRet 精确相同的委托（写 caller 隐藏结果位置，无槽无 load/store，不是独立挡位）；其余站点的结果由 callee 写结果槽，caller 所有 reader 从槽读回并按 `SlotLoads` 分组：无 crossing 用 entry-zone `.stack` 槽，任一 crossing 用 `.frame` 槽；无 reader 的站点仍必须分配 `.stack` 槽并传合法对齐的结果指针（ABI 契约），只是不装 load。当前每站点独立槽；跨站点 `.stack` 共享 union 见 `zcall call-result .stack 跨站点共享 entry-zone alloca（后续优化）`。
4. **`resume_value`**：保持独立 source，不并入 `register_value`；三档行为见 `参考基线：resume value 保持独立放置（无 reader / 全非 crossing / 任一 crossing 三档）`。`.direct` 与 `.frame` 的 materialize/分组/save-reader 复用已在 `serveYieldReads`/`serveDirectYieldReads`/`serveGroupedYieldReads` 与 `Emitter.emitYieldResumeSave`/`redirectSaveReaders` 中实现；无 reader 不发 state access、payload／slot 指针与 load（`serveYieldReads` 先收 emitted reader，全部无 reader 时不调用 `payloadStatePointer`），由 `tests/zfn-resume-value-no-reader.zig`／`tests/zfn-resume-value-void.zig` 与 `resume-value-load` 门钉住。

**边界与现状：**

- `frame.params` 与 `frame.child` 是其他组，不算 `locals` 的 source；隐藏参数/形参走 `FrameLayout` 参数组与 `ParamFact`。
- `loop_switch_stack` 是 entry-zone stack，不在帧里；其在块参数 head 参数化落地后删除，见 `loop-switch head 参数化（块参数第二消费者）`。
- 当前 `FrameSlotSource` 仍含 `value_container`，待块参数落地后随整个概念删除；当前 `call_result` 仍含四条 direct 形状，按 direct 收敛条目仅保留 `.caller_result` 委托，其余 `.value_container`/`.store`/`.switch_dispatch` 删除；`.caller_result` 不占 `FrameSlotSource`。
- `resume_value` 的 `.none` 是行为分档名，不是当前 placement 枚举成员；无 reader 在今天 `resume-value-placement` 里计入 `direct`（无 load/store）。若未来要独立 `.none` 档名，需同批改日志 schema/audit/门，否则保持按行为规则记录。
- `FrameSlotSource` 的每个成员都由 `FrameLayout.local_sources` 记录并进入 `PlacementAudit` 的 `locals-placement` 分区断言；新增 source 必须同步放置事件、`maintenance.md` 与 placement 门。

**已实现、无需改动：** `alloc` 的栈/帧放置与 uses 改写；`register_value` 的 crossing 过滤与 group load 共享；`resume_value` 的 direct 分组 load 与 frame 的 `%v` 复用/跨段 slot load；`call_result` 的槽内 load 分组（caller-result 委托与其余 direct 删除是后续事项）。

**优化候选（不改变四类 source）：**

- `call_result` 的 `.stack` 跨站点共享一个 entry-zone alloca：已记入 `zcall call-result .stack 跨站点共享 entry-zone alloca（后续优化）`，需不重叠证明。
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

### root zfn 的 `state.done` payload 与 `.resuming` 载荷共享存储：callee result location 条件性进 frame + 终态复制（已定方向，待实施）

**优先级：高（正确性边界；方向已定，未改代码）。**

**当前状态：** `Task.state` 是 `union(enum) { spawning, resuming: ResumeArg, yielded, done: Result, canceled }`；
root zfn 的隐藏 `result` 指针由 `TaskSpawn`/`TaskDrive` 指向 `task.state.done` payload，`.done` 与
`.resuming` 的 union payload 共享同一段存储（`z-spec.md` §4 也明确写明 root 的 result 就是
`state.done` 的载荷，与 task 读写的 `.resuming` 载荷是同一段字节）。

**tag 切换本身不擦写：** `TaskSpawn` 初始化只 `set_union_tag(.spawning)`；`TaskAbi.emitTerminalSequence`
的 `.yielded`／`.done`／`.canceled` 也都只是 `set_union_tag`；`set_union_tag` 写 tag 字节，
不整体写 tagged union 对象。因此只改 `.yielded`／`.resuming`／`.done`／`.canceled` 的 tag，
之前写入 payload 的字节不会因该 tag 变化而消失，root 的 `result` 地址也跨 drive 稳定。

**但 `@resume`/`@cancel` 不只改 tag：** `TaskDrive.emitDriveResumeStore` 每次 drive 先
`set_union_tag(.resuming)`，在 `abiSize(ResumeArg) != 0` 时还会 `struct_field_ptr(state, .resuming)`
并 `store` 本次 resume 实参到 `.resuming` payload。由于 `.resuming` 与 `.done` 共享同一段 union
payload 字节，非零宽 `ResumeArg` 的这次写入会覆盖之前 drive 已经写进 `state.done` payload 的部分
字节；只有 `ResumeArg` 为零宽（`void`／空 struct 等，`need_arg_payload == false`）时，driver 不写
payload，done payload 的字节才完整保留。

**影响：** root zfn 的 `return .{...}`（或任何经由 `ret_ptr` 重定向后直接写 `result_ptr` 的值返回）
若在挂起前已写部分字段、挂起后再写剩余字段，早先写入的字节位于 `state.done` payload；下一次
`@resume`/`@cancel` 写非零宽 `.resuming` 实参时可能把这些部分字节覆盖。它不像 `frame.locals`
槽那样与 state union 互不相交。当前源码的 `PlanTables.resultLocationWritesTerminal` /
`BodyPipeline.publishResultWrites`（发布为 `Zcu.zfn_result_writes_terminal` 并由 `CallSite` 读成
`callee_result_writes_terminal`）只用于 **zcall** 的结果槽选择与 caller-result 委托准入
（非 terminal 强制 `.frame`、拒绝委托）；root 自己的结果写尚未因此被限制或改道。

**边界：** 若 root 对 `result_ptr` 的所有写都在最后一次挂起之后（`resultLocationWritesTerminal`
为 true），或者 `ResumeArg` 零宽不写 payload，则不会发生上述覆盖；终态写入后不会再有一次
resume 去覆写它。若 Result 与 ResumeArg 只有部分字节重叠，仍不能依赖 offsets 来保留结果，
应按类型/布局通用处理。

**选定方案（待实施，替代 root 专用临时处理）：callee result location 条件性进 frame + 终态复制**

- 对每个 zfn 的 `ret_ptr`（return 的 pointer RL 占位）做 crossing/escape 分析：
  - 无 crossing、无逃逸、所有通过 `ret_ptr` 派生指针的访问都落在 terminal 段时，保持现有
    最优形状：`ret_ptr` uses 直接重定向到 caller 隐藏 `result` 位置，字段写入直写，`.ret_load`
    只发 `z_br done_label`，不建槽、不复制；
  - 只要存在跨挂起访问或指针逃逸（写/读/地址逃逸，且挂起点可达），就在 **callee 自己的
    `frame.locals`** 为这个结果位置开一个 `UserRet` 槽（新 `FrameSlotSource`，例如
    `result_location`；不是 `call_result`/`register_value`），让该函数的所有 `ret_ptr` 派生
    指针都指向这个 frame 槽；跨 drive 的部分字段写因此持久保留；
  - 终态返回（`.ret_load`）时在 Emitter 补一次 terminal 交付：
    ```
    %v = load *UserRet, %frame_result_slot_ptr
    store %result_ptr, %v
    z_br done_label
    ```
    （zero-width 不建槽不复制；源 `.ret`/`.ret_safe` 仍直接 terminal store 到 `result_ptr`，
    混合返回路径互不干扰；`.ret_load` 自身的 return 终态语义不变）。
- 于是 hidden `result` 指针对**所有 zfn**都只在终态写一次：root 写入 `task.state.done` payload 的
  时机在最后一次挂起之后（不会被下一次 `@resume`/`@cancel` 写 `.resuming` 实参覆盖）；zcall
  child 写入 caller 的 `.stack`/`.frame`/caller-result 位置也在终态；不再需要
  `PlanTables.resultLocationWritesTerminal` / `BodyPipeline.publishResultWrites` /
  `Zcu.zfn_result_writes_terminal` / `CallSite.callee_result_writes_terminal` 以及
  `collectCallResults`/`SlotLayout.callResult` 的 terminal 特判；caller-result 委托只需回到
  “唯一 immediate `.ret`/`.ret_safe` + 解析后类型相同”，`spawn`/`resume`/`cancel`/`zcall` 共用
  同一套结果交付规则。
- 分析与检测须在 `SlotLayout.init`/frame 发布前完成（当前 `resultLocationWritesTerminal` 在
  emission 后；需前移并在 spawn expansion 的 `FrameSignature` rebuild 中保持同一结果槽决定），
  且检测的是 `ret_ptr` 派生指针的**访问/逃逸与挂起可达性**，不能只看 write。

**指针派生分析复用 `AllocStorage`：** 复用现有 `AllocStorage.Flow`/`UseRole`/派生闭包，
而不是再造一套 taint：把指针来源泛化为两个根——`.alloc` 与 `.ret_ptr` 占位（同一个函数内可能
有多个 `.ret_ptr`，它们都指向同一个函数结果位置，需合并为一个共享根/同一结果槽）；两者只在
“根来源”和放置结果上不同：

- `.alloc` 根：不跨挂起/不逃逸 → `.stack`（原 alloca），跨挂起/逃逸/地址观察 → `.frame`
  `alloc` 槽；
- `.ret_ptr` 根：不跨挂起/不逃逸 → 沿用 caller hidden `result` 位置（无槽、无 copy），
  跨挂起/逃逸 → callee `frame.locals` 的结果位置槽（无 `.stack` 档），终态由 `.ret_load`
  复制到 hidden `result`；`ret_load` 只是终态返回标记，其 operand 的 placeholder 使用不应被算成
  访问或 crossing 触发。

**验收（实施时）：** 增加 root `return .{ .a = 1, .b = @yield() }`（`ResumeArg` 非零宽）和 compositor
`return .{ .a = 1, .b = zcall ... }` 的部分写用例，断言挂起前的字段在最终 done 结果中保持；
覆盖 `ResumeArg` 零宽、Result 与 ResumeArg 大小不同、terminal-only `return .{}` 保持零槽零 copy、
跨挂起结果槽与 ret_load 终态 copy、混合 `.ret`/`.ret_load` 返回、取消路径在复制前发生、逃逸/
read-only access 强制 frame、zero-width 不建槽；`run-tests`/`run-reject`/`run-unit`/`gates` 全绿；
同步 `FrameSlotSource`/`PlacementAudit`/placement pin/frame-bytes、`z-spec`、`maintenance` 与
`check-param-load`/`check-placement-reach` 等相关门。

**未采用/备选方向（若上述方案否决再议）：** 仅要求 root 结果写 terminal；给 root 单独设结果暂存；
或改变 `Task.state` ABI/布局隔离 `.resuming` 与 `.done` 载荷（牵动 `TaskAbi`/`TaskSpawn`/`TaskDrive`
与 `z-spec` §2/§4/§6.5）。

## 2. 当前水线（唯一基准）

指纹 `758fc797f515435733dceae19362b93d749fa8d5710c6207293b707ccb87c7b1`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比）。
本水线（2026-12-17 无 reader resume value 清理：`BodyPrologue.serveYieldReads` 先收集 emitted reader，0 reader 的 yield 不再下发 `payloadStatePointer`／payload 指针／frame 槽指针与 load，valued 仍记 `direct`、void 仍走 `zero_width_yields`，`tests/zfn-resume-value-no-reader.zig`／`tests/zfn-resume-value-void.zig` 与 `resume-value-load` 门钉住。其上保留 call-result direct 准入：要求目标 reader 是 zcall 站点之后同一 body 的下一条 laid-down runtime 指令（跳过 `.arg`、`.ret_ptr` 与 debug records），否则回退 caller-side slot；loop-switch 的 direct 投递要求 switch head 在站点之前、dispatch 在站点之后，避免循环外调用被 head store 覆盖；store 目的地准入同时拒绝非 single-item 指针、`vector_index`、`packed_offset` 以及低于结果类型 ABI alignment 的指针，`tests/` 覆盖点为 `zcall-store-delivery-conditional-store`／`-ordered-store`／`-packed-field`／`-under-aligned-pointer`／`-vector-elem`、`zcall-result-conditional-return` 与 `switch-continue-call-result-operand-outside-loop`，placement-reach 钉住对应 direct/stack 计数。其上保留 2026-12-16 隐藏参数角色收敛、空 tuple 元数据与 `params` 属性：`AstGen.ZHiddenParam` 枚举作为隐藏参数顺序/数量的唯一来源，`z_hidden_param_count` 由它派生，AstGen 生成循环、`TaskAbi.Head.resolve` 校验、`BodyPipeline.splitBodyParamInsts` 与 codegen `addZfnHiddenParamAttrs` 全部按角色 `switch`/驱动。`StackParams` tuple 对每个 zfn 都发布，无 `stack` 参数时为规范空元组 `.empty_tuple_type`（size 0、align 1），`ZFnParamFact.hasStackParams()` 判断是否非空；`stackParamsType()` 返回必有的 `Type`，`ZHiddenAbiTypes.stack_params_ty` 与后端角色 `switch` 无可空分支，lowering 的 `orelse abortCompilation` 全部去掉，存储/alloc/merge label 的物理分支保留。`params` 在 tuple 非空时重述 tuple `align` 与 `dereferenceable_or_null(tuple_size)`，零字段 tuple 保持 `align 1` 且不声明 extent，`check-zfn-abi-attrs` 同时钉零字段与非空两例。其上保留 2026-12-16 参数 load 环判定：`SuspensionGraph.inCycle` 改为纯结构 CFG 环查询并移除 `@yield` 切边，`is_yield` 只保留给 `driveRootsAtOrBefore` 的硬 drive 边界；`SlotLoads.readerInCycle` 以结构环开 preheader 候选，参数源在 `preheaderFor` 被拒时走 entry fallback；`zfn-param-yield-tail`、`zfn-param-switch-dispatch-after-yield` 与新增 `zfn-param-yield-condition` 钉 `entry` 锚点。其上保留 2026-12-15 zfn 分支/`try` 覆盖点：`-ffuzz` 下源码 `cond_br` 两臂与 `try` 错误臂的覆盖点随 `ZCondBr` 到目标 `z_label`，在块入口发与普通函数相同的 counter/pc；`z_switch_br` 同上游 `switch_br` 不携带覆盖点；非 `-ffuzz` 构建不创建 fuzz table，不发 counter 或 blockaddress，`-ffuzz` 下 pc 表对非入口块取 `blockaddress`，带覆盖点的 zfn 与普通函数同受 LLVM 永不内联约束。stack 参数传递：zfn 机器签名恒为四参 `(task, frame, result, params)`；每个多值用户参数由 `ParamFact.init` 分为 `stack`／`frame` 并在 `Zcu.zfn_param_facts` 与帧类型同批发布。`frame` 参数继续占 `frame.params` 槽；`stack` 参数打包进 callee 的 `StackParams` tuple 经 `params` 传入，不进任务帧。`zcall` 站点共享一份 entry-zone tuple 存储（最大 `abiSize` 与最大 `abiAlignment` 独立取最大）和一个 `?*const anyopaque` 指针槽，setup 存 tuple 指针、resume 存 null，汇合后只发一条 call；空 tuple 直接传 typed null 且不分配；`@spawn` 每站点自持普通栈 `.alloc`（`SlotLayout.spawn_stack_allocs`）。`stack` 字段 load 走 `SlotLoads.groupReaders` 的无 entry 回退路径，每组在锚点前置片段中派生 `optional_payload`→`bitcast`→`struct_field_ptr`→`load`；`frame` 参数保留 entry 回退与 `param-load` 的 `entry` 锚点。`Delivery` 只把 `frame` 参数当 `.param` 根。调试信息：`frame` 参数保留序言 `dbg_param_ptr`（`arg_no` 按源码参数序），`stack` 参数在每个非 absorbed 组的字段 load 锚点各发 `arg = 0` 的 `dbg_var_val` 值记录，resume 后不可用。机制、取舍与验收钉子见 `docs/discussions/2026-12-15-stack-param-passing.md`、`docs/discussions/2026-12-15-stack-param-passing-implementation.md`、`docs/z-spec.md` 与 `docs/maintenance.md`；覆盖点边界见 `docs/z-spec.md` §4 与门 `zfn-coverage`／`dispatch-shape`）：

- 编译器：`./work/build.sh` **BUILD OK**，stage3 **ReleaseSafe**、`0.15.2+co.758fc797...`（安全检查全开、panic 文本、完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成 `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与分配器把 ReleaseSafe 划到开发档）。
- Debug 全量：`./work/run-tests.sh` **843/843 PASS**；`./work/run-reject.sh` **150/150 REJECT**；`./work/run-unit.sh` **160/160 PASS**。
- 结构门：`./work/gates.sh` **pass=65 red=0 skip=0**。
- Release 定向：未在本指纹重跑；上一指纹（539fe897）的 `./work/run-coroutine-cost.sh bench-resume` 读数为 ReleaseFast z **1,358 ps/resume**（native 1,708）、ReleaseSafe z **1,282 ps/resume**、Debug z 7,297 ps，`zfn-param-yield-*` 三例在 ReleaseFast／ReleaseSafe 各 3/3 PASS；全量 Release 测试未重跑。
- 在账 bug：`./work/run-bug.sh` **crash=4/4**（三份 `bug-bitcast-array-*-layout-crash` 与 `void-switch-ordinary`，仍是 `tests-bug/` 的在账项）；direct delivery 与 packed-field 的 exhibit 已转正到 `tests/`。
- 本指纹未重取的面：输出一致性对照、ReleaseFast/ReleaseSmall 全量、全量帧字节与参数普查、`shape-matrix.py metrics`、`run-shape.sh`、全量 `gates/sweep.sh`（本轮只复跑 `resume-value-load` 五例全绿）、`run-probe.sh`、`run-cross-targets.sh`，以及放置仪器的全量汇总（`slot-load-census.py`）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
