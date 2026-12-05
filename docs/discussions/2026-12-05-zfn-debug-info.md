# zfn 运行时调试信息：参数、局部与隐藏指针的可见性

> 记录日期 2026-12-05；按当前树维护。本文是设计记录，**不作判据**。落地后的维护规则在
> `docs/maintenance.md` §2 与 `work/gates/check-zfn-debug-info.py`，行为由
> `tests/zfn-debug-vars.zig`、`tests/zfn-debug-shadow.zig`、`work/probe-zfn-debug.sh` 与 IR 门
> 钉住；过程与读数归 git 与 `docs/perf-baseline.md`。
>
> 相关：`docs/discussions/2026-10-28-zfn-user-params-and-abi.md`（用户参数在帧里）、
> `2026-11-23-z-lowering-architecture.md`（帧版式与相位）、`2026-11-28-frame-noalias.md`
> （为什么帧指针不能靠 LLVM 优化代劳）、`docs/open-issues.md`（历史调查与候选修法）、
> `src/codegen/llvm.zig` 的 `airArg`／`airDbgVarPtr`／`airDbgVarVal`。

## 1. 问题背景（落地前）：断点与行表可用，变量不可见

落地前，gdb/lldb 能按 `b <zfn>`、`b file:line` 与跨 `@yield` 的续点下断点；一次 drive 内的 `bt` 是正常的
正向调用链。缺的是**变量**：

- `info args` 报 `No arguments`，`info locals` 报 `No locals`，`p <param>`／`p <local>` 报
  `No symbol`；`p task` 在 zfn 内也失败。
- 行表完整，但 `disassemble /m` 的块按发射序排列；dispatch、zcall setup、cancel guard 没有自己的
  源码行，会继承最近的 `dbg_stmt`。这是控制流表述问题，不是本文要修的变量问题。

原因链分四层：

1. **前端有记录**。`Sema.addDbgVar` 为 `var` 发 `dbg_var_ptr`（操作数是存储指针）、为 `const`
   发 `dbg_var_val`（操作数是值）、为内联函数参数发 `dbg_arg_inline`；`dbg_stmt`／
   `dbg_empty_stmt` 另行保留。`addDbgVar` 在 `block.ownerModule().strip` 时直接返回；默认只有
   ReleaseSmall（或 `-fstrip`、无 debug info 的目标）是 strip，Debug／ReleaseSafe／ReleaseFast
   的 AIR 里都有这些记录。
2. **lowering 会改写操作数，但 emitter 把记录丢掉**。`BodyPrologue.rewriteStorage` 用
   `redirectUses` 把 `alloc`／用户参数的 use 改到帧槽指针或参数 load；`dbg_var_ptr`／
   `dbg_var_val` 的 `pl_op.operand` 也是 use，所以会被一并改写。`Emitter.emitBody` 的
   `.dbg_var_val, .dbg_var_ptr, .dbg_arg_inline => {}` 又把它们全部丢掉；`TagSets.emitsNothing`
   与 `PlanTables` 的若干扫描据此把记录当作“不发射、不读值”。丢掉的表面理由是容器被扁平化、
   记录会挂在被删或搬走的指令上；实际结果是所有变量记录都没了，超出了 hidden triple 的范围。
3. **普通函数的参数在 backend 的 `airArg` 里建变量**，不是 AIR 记录。`airArg` 对具名参数建
   `debugParameter`，Debug 用 `alloca` ＋ `store` ＋ `llvm.dbg.declare`，ReleaseSafe／ReleaseFast
   用 `llvm.dbg.value`；zfn 的用户参数**不在机器签名里**，`airArg` 直接返回 `undef`，于是没有
   任何参数变量；hidden `(task, frame, result)` 也是无名参数，backend 刻意跳过它们的调试变量。
4. **帧是堆上的匿名 tuple**，zfn 的 `frame` 参数是擦除的 `*anyopaque`；参数与局部在
   `frame.params`／`frame.locals` 里，帧本身没有具名 debug 类型，也没有 `DW_AT_location`。
   同一原因也覆盖 zfn 内被 inline 的普通函数：`dbg_inline_block` 仍发射，但
   `dbg_arg_inline` 被丢。

## 2. 目标与边界

**验收目标**：一个带参数、`var`、`const`、跨 `@yield` 的 zfn，在 `mod.strip == false` 的构建
（默认 Debug／ReleaseSafe／ReleaseFast）下，断在 yield 前后都能：

- `info args` 给出用户参数的源码名和值；
- `info locals`／`p` 给出 `var`、`const` 的源码名和值；
- `p z_task`／`p z_frame` 给出隐藏指针（`z_task` 必做；`z_frame` 按位置尽力）；
- `bt` 链保持 `leaf <- compositor <- root <- driver`；
- 同一文件的普通函数仍能 `p` 参数（对照，证明不是全局 debug 回归）。

**取舍顺序（用户裁定 2026-12-05）**：运行时语义 > 帧布局、slot、load 与代码布局 > 调试信息
完整度。zfn 的目标是让参数/局部达到与普通 fn 相近的可读性；若一条记录要求新的帧 slot、新的
load、新的存储（包括 Debug 下为值记录塞一个 alloca），或会改变机器码布局，就不做，丢弃/近似该
记录并写进文档与 `debug-drop`。strip 构建必须与加这套调试信息之前的 AIR、LLVM IR、机器码一致。

**边界**：

- **模式**：由 `mod.strip` 控制（`-fstrip`／`-fno-strip`；`Config.resolve` 默认只在 ReleaseSmall
  或目标不支持 debug info 时为 true，Debug／ReleaseSafe／ReleaseFast 默认 false）。非 strip 构建
  生成变量记录；strip 构建前端不产生记录，lowering 也不追加任何调试记录或调试专用指令，
  AIR／LLVM IR／机器码与加这套信息之前一致。优化构建里“变量被优化掉”按普通函数规则处理，
  不作为门对象。这套映射沿用上游的 `Compilation/Config.zig` 的 `root_strip` 默认（vendor 的
  源码，fork 没有改这一段）；本方案只新增 zfn 的调试记录，不新增 strip 开关。
- **挂起任务**：不承诺 `bt` 显示 parked task，也不建 task 注册表；挂起态至多能靠 `task` 指针和
  帧偏移手工读。
- **内联参数**：`dbg_arg_inline` 仍不发射。扁平发射器没有为 `dbg_inline_block` 打开新的 lexical
  scope，在函数 scope 里给内联参数编号会伪造 formal parameter；要支持它得先让发射器保留内联
  scope，属另一件事。文档与门要明确写出这条边界。
- **词法作用域**：lowering 扁平化 `block`／`loop`／arm；变量记录挂在 `DW_TAG_subprogram` 上，
  `info locals` 会在整个函数里列出它们，不保证 `block` 级生命周期。需要 lexical range 是后续
  工作，不在第一版。
- **ABI 与帧版式**：不改 zfn 签名、不改帧布局、不改 slot 数；不新增栈 alloca 或存储；只加调试
  元数据与已有的帧槽地址指针。

## 3. 记录族与“home”

把调试记录看成**元数据**：它不执行代码，但必须有一个在记录位置可用、且与源码变量对应的
**home**——存储地址或值。home 决定 backend 用 `dbg.declare`（地址）还是 `dbg.value`（值）。

| 记录 | 前端来源 | 第一版的 home | 发射 |
|---|---|---|---|
| `dbg_var_ptr` | 源码 `var` 的存储 | 栈 alloca，或提升后的帧槽指针 | 记录位置；`declare` 地址 |
| `dbg_var_val` | 源码 `const` 的值 | 常量；值 load 的存储；spill slot；同段且已发射的 def | `value` 或 `declare`；无 home 则丢弃 |
| `dbg_arg_inline` | 内联函数参数 | 无（扁平发射器没有内联 scope） | 仍丢弃 |
| `dbg_stmt`／`dbg_empty_stmt` | 行表 | 不适用 | 已发射 |
| `dbg_param_ptr`（新） | zfn 用户参数 | 参数帧槽指针 | 记录位置；formal parameter ＋ `declare` 地址 |
| `dbg_var_val`（合成） | hidden `z_task`／`z_frame`／`z_result` | hidden arg 或 entry 的 bitcast 值 | entry；`value` |

home 的选择是本文的核心约束：**调试记录不创造新的 load、帧 slot 或栈存储**。它只用已经存在的
稳定性：

- `var` 的栈 alloca 或帧槽本来就由真实 use 决定；记录只指向它。
- `const` 的 load 本来就有存储（alloca／帧槽）；直接声明该存储，不保留 load 结果。
- 跨挂起的 def 若已有 spill slot（真实 reader 迫使的），记录声明该 slot；没有 slot 就丢弃。
- 同段、已发射的 SSA def 才用 `value`；否则丢弃。
- 被丢弃的记录计入 `debug-drop` 事件（原因：`no-home`／`cross-suspend`／`cleanup-clone`／
  `no-param-pointer`／`no-name`），供门与调优读取；不是运行时行为。`dbg_arg_inline` 仍由
  emitter 直接丢，不产生 `debug-drop` 行。

**值记录不能用 upstream 的 Debug 物化**：backend 的 `airDbgVarVal` 在 Debug 模式会为值建
`alloca` ＋ `store` ＋ `dbg.declare`，那是一个新的栈存储 slot。zfn 的 `dbg_var_val` 必须绕过这条
分支（`is_zfn` 时一律 `llvm.dbg.value`；by-ref/指针仍 `dbg.declare` 已有存储），否则就违反了
上面的约束。普通函数保持 upstream 行为。

**为什么不做“让记录参与放置”**：那会把 `dbg_var_val` 变成真实 reader，可能迫使新的帧槽、spill
或 load，并让 `param-load`／`register-value-load`／`value-container-load` 等放置门的读数漂移。
本项目的口径是**动态执行次数优先**，放置门是放置规则的规格；调试信息不能反过来移动放置。代价是
极少数“只被调试记录使用、又没有存储”的变量看不到（见 §4.2 的丢弃规则），这是明确写下的边界，
不是遗漏。

## 4. 各记录族的具体规则

### 4.1 `var`：`dbg_var_ptr`

- 位置：home 是栈 alloca 的记录留在源码声明处；home 是帧槽（promoted `alloc` 或参数）的记录在
  prologue 末尾追加同一条 AIR 记录，并把原位置记入 `debug-dropped`。resume 从 continuation 进入，
  声明处的 location range 不覆盖第二次 drive；帧槽地址在每条 drive 都有效，所以记录必须落在
  prologue。栈 alloca 仍留在声明处，它的生命周期本来就不跨段。
- 操作数：`rewriteStorage` 已把 promoted `alloc` 的 use 改到帧槽指针（prologue 的
  `struct_field_ptr`）；留在栈上的 `alloc` 仍是 alloca，且 `alloc_stack` 会把它发射。
- 发射：记录按原位置追加；backend 的 `airDbgVarPtr` 建 `debugLocalVar` 并 `dbg.declare` 地址。
- 帧槽指针在 entry 的 frame access 之后，支配所有 body（resume 也经过 entry 的 dispatch）；
  栈 alloca 与记录同 body 同段。`assertAllocPlacements` 对栈局部只要求同段，记录满足。
- cleanup body 的克隆记录：第一版丢弃（同一源码变量会在正常路径与 cleanup 各声明一次，gdb 会
  出现重名；cleanup 窗口很小）。理由与重开条件见 §9。

### 4.2 `const`：`dbg_var_val`

按以下顺序选 home，取第一个可用者：

1. **编译期常量**：`dbg.value`，无代码；记录在 prologue 追加（常量在任何 drive 都相同）。值来自
   `resolveInst` 的 InternPool 常量或 `onePossibleValue`。
2. **值是一条 load**：把记录改成 `dbg_var_ptr`，操作数改成 load 的指针。指针是栈 alloca 或帧槽
   地址（promoted 已被 redirect），仍是稳定 home；debugger 读到的是存储的当前值。`const` 不变，
   所以语义与 `value` 等价。指针是 prologue 材料时记录随帧槽一起提升到 prologue。
3. **def 有 spill slot**：`SpillAnalysis.slot_of`（由 `SlotLayout` 填）有槽，且记录与 def 跨挂起；
   把记录改成 `dbg_var_ptr`，操作数用该 slot 的指针（prologue 已铺下；复用，不新建 GEP），记录
   提升到 prologue。
4. **def 是同段、已发射的值**：保留 `dbg_var_val`，但 backend 对 zfn 一律发 `llvm.dbg.value`
   （Debug 也不建 `alloca`）；by-ref/指针值仍 `dbg.declare` 已有存储。普通函数保持 upstream 的
   Debug alloca 行为。
5. **其他**：丢弃并计 `debug-drop`。典型是“只被调试记录使用、lowering 已把它折掉或搬走”的值；
   没有 home 时保留记录只会得到悬空引用。

“已发射的值”的判据是 tag＋位置，不是猜测：常量、`.arg`（hidden 三者）、未被 forward 的
`.load`、`isRegisterValue` 的指令、以及 `alloc_stack` 里的 `.alloc`。容器结果、`ret_ptr`、
被 forward 的 load、被 spill 改写的 def 都不是直接值；前者由 `serveSlotReads` 改成 load，后两者由
规则 2/3 处理。

### 4.3 用户参数：新 `dbg_param_ptr`

用户参数是**帧槽里的值**，不是机器签名里的参数。要让 `info args` 有名字，需要
`DW_TAG_formal_parameter`，而 `airArg` 路径走不通（用户参数没有 LLVM 参数）。方案是新增一个只在
lowering 使用的 AIR tag：

```
dbg_param_ptr  data = pl_op { payload = name string, operand = *T slot pointer }
```

- lowering 在 prologue 的 `rewriteParamReaders` 阶段记录每个运行参数槽的 `field_ptr`，为每个
  运行参数追加一条 `dbg_param_ptr`。有 reader 的参数复用 `rewriteParamReaders` 已建的指针；
  没有 reader 的参数**不新建** `struct_field_ptr`，跳过它的 formal record 并计
  `debug-drop`（`no-param-pointer`）——不为了一个未使用参数新增地址指令。没有 reader 通常就是
  源码的 `_ = param;`（或 Sema 已裁掉的死分支），运行时不可观察；喂给调试记录的值也引用了该参数
  的 load 时，load 本身仍是 reader，照常复用它的指针。跳过 formal record 不影响程序行为，
  debugger 仍可按 frame 位置手工读槽。不保留“为未使用参数加 debug-only GEP”的例外路径；若以后
  要显示它，另立事项并先证明 `.text` 不变。
  名字取 ZIR 的 `getParamName(getParamBody(func)[arg.zir_param_index])`，用 `Sema.appendAirString`
  进 AIR extra；槽序与 `user_param_insts` 一致，参数声明序即 formal parameter 序。
- backend 新增 `airDbgParamPtr`：`debugParameter(name, file, scope, lbrace_line, childType, arg_no)`
  加 `dbg.value(slot pointer, expression = DW_OP_deref)`，`arg_no` 从 1 按条目递增。LLVM 会丢弃
  非 alloca 地址上的 formal `dbg.declare`；`dbg.value`＋`DW_OP_deref` 表达同一件事，并且 gdb
  把参数读成槽里的值而不是槽地址。`arg_no` 只用于 DWARF 排序；真正的位置来自表达式。hidden 三参
  仍不建 formal parameter。
- `lowerDebugType` 的 zfn 分支把**源码用户参数**放进 `DISubroutineType`，不再把 hidden 三参当作
  源码参数；hidden 三参只作为具名 local。否则 formal 的 `arg` 编号会与机器实参错位，LLVM 会把
  `a`／`b` 丢掉。
- 为什么不是 `dbg_var_ptr`：那会得到 `DW_TAG_variable`，只出现在 `info locals`，不满足 `info args`。
- 为什么不是改 `airArg`：backend 不知道用户参数的帧槽号；把槽号塞进 `.arg` 的
  `zir_param_index` 会污染前端字段。新 tag 把“参数名＋槽指针”一次性交给 backend，语义清楚。
- 无运行时参数的 zfn（只有 comptime 参数）没有槽，也就没有记录；这与普通函数的规则一致。

### 4.4 hidden `z_task`／`z_frame`／`z_result`

- **固定名**：三条记录使用 `z_task`、`z_frame`、`z_result`，不再使用裸 `task`／`frame`／
  `result`。三个名字都是 Zig／C／C++ 的合法标识符，gdb/lldb 可以直接 `p z_task`，不需要引号；
  用户仍可自由定义 `task`／`frame`／`result`，`p task` 仍是用户变量，不会和隐藏指针抢名字。
- `z_task`：prologue 在 hidden `.arg` 之后追加一条 `dbg_var_val`，操作数是 hidden task arg；
  backend 把它的 debug 类型修正为真实的 `*Task`（hidden ABI 里它是 `*anyopaque`），zfn 的
  `dbg.value` 路径不占存储。它在 entry 的 arg 区，每次 drive 都重新进入；`p *z_task` 可用。
  `Task` 是具名稳定结构体，字段名也可见。**边界**：如果 zfn 源码从不使用 `@task()`，LLVM 不会
  给一个没有真实 use 的实参保留 location，于是 `p z_task` 可能报 `No symbol`；这是 gdb/LLVM 的
  未使用实参边界，不是记录没生成。写了 `@task()` 的 zfn 有真实 use，`p z_task` 正常。
- `z_frame`：追加 `dbg_var_val`，操作数是 `frame_access.frame_ptr_inst`（hidden frame arg 的
  bitcast，类型 `*FrameTuple`）。帧的 debug 类型是帧 tuple，字段按 slot 位置命名：`0` 是 pc，
  `1..param_count` 是参数，其后是 locals 与 child；第一版只承诺 `p z_frame` 与按位置取字段，
  具名 `pc`／`params`／`locals`／`child` 的 synthetic DI struct 已裁定不做（§9）。
- `z_result`：有运行时返回位时，追加 `dbg_var_val`，操作数是 `result_ptr.ref`；对调试器调用或写
  结果不承诺，只是让隐藏指针可见。
- 三条都走 `dbg.value`（`is_zfn` 抑制 Debug alloca），不占存储。`z_frame` 用 `p (*z_frame)` 或
  `p z_frame[0]` 按位置读字段（gdb 对匿名 struct 的 `frame->1` 语法不成立）。
- 三者都是 `DW_TAG_variable`（`arg = 0`），不是 formal parameter；hidden ABI 三参仍然没有
  debug home。门要把“hidden 三参无 formal parameter”与“用户参数/局部有记录”分开断言。
- **冲突与组后缀**：名字检查以本 pass **实际发射的 source debug 记录**（`dbg_param_ptr`、
  `dbg_var_ptr`、`dbg_var_val`；不含被丢弃的记录与 `dbg_arg_inline`）为集合。从空后缀开始，对
  **本函数实际发射的 hidden 子集**（`z_task`／`z_frame` 必有，`z_result` 仅在存在运行时返回位时
  参与）逐一检查；只要任一名被占用，就给**整个子集**同时加 `_`，再检查，直到组内所有名字都空闲。
  例如用户有 `var z_task`，则 hidden 变成 `z_task_`／`z_frame_`／`z_result_`，而不是只把
  `z_task` 改成 `z_task_`；用户自己的 `z_task` 保留原名。这样 `info locals` 里的三个 hidden
  名字始终共享同一后缀，文档与脚本只需记住一个组后缀。没有 `result` 的 zfn 不因用户的
  `z_result` 触发后缀，因为该 hidden 记录不存在；如果以后有返回位，组后缀会重新计算。
- **类型识别不靠名字**：`z_task` 的 debug 类型由 hidden task 的 ABI 参数位置识别，不能按
  `name == "z_task"` 判断。否则固定名或组后缀名都会退回 `*anyopaque`，`p *z_task`（以及
  `p *z_task_`）读不到 `Task` 字段。

## 5. 流水线与代码落点

| 位置 | 改动 |
|---|---|
| `src/Air.zig` | 新增 `dbg_param_ptr` tag 与注释 |
| `src/z_lowering/InstSchema.zig` | `.{ .tag = .dbg_param_ptr, .data_form = .pl_op }` |
| `src/z_lowering/TagSets.zig` | `count` ＋1；把“发射记录”与“参与放置的读”分开，新增 `isDebugRecord`；`non_register` 收录新 tag；镜像表更新 |
| `src/z_lowering/Emitter.zig` | `.dbg_var_ptr`／`.dbg_var_val`／`.dbg_param_ptr` 追加到 body；`.dbg_arg_inline` 仍丢；被 `debug-dropped` 集合挡住的记录跳过；`kept_void` 镜像更新 |
| `src/z_lowering/BodyPrologue.zig` | 新相位 `emitDebugInfo`：参数名/槽指针、`const` home 选择与改写、`z_task`/`z_frame`/`z_result` 记录、组后缀与 `debug-drop` 计数 |
| `src/z_lowering/BodyPipeline.zig` | 在 `serveZeroWidthReads` 之后、`Emitter` 之前调用 `emitDebugInfo`；参数 `.arg` 仍在 prologue 最前 |
| `src/z_lowering/PlanTables.zig` | `param_field_ptr`（只复用 `rewriteParamReaders` 的指针，无 reader 不新建）、`spill_slot_ptr`（复用 `emitSpills` 的指针）、`debug_dropped` 集合 |
| `src/codegen/llvm.zig` | `airDbgParamPtr`（`dbg.value`＋`DW_OP_deref`）；`airDbgVarVal` 对 `is_zfn` 抑制 Debug alloca（一律 `dbg.value`）；zfn 的 `DISubroutineType` 用源码用户参数；hidden task local 的 debug 类型按 ABI 参数位置改成真实 `*Task`；`genBody` 的 tag 分派；`strip` 时不出记录；隐藏参数仍跳过 |
| `work/gates/check-tag-placement.py` | 新的 debug 臂／镜像；`dbg_param_ptr` 不在 no-op 集合里 |
| `work/gates/check-zfn-hidden-debug.py` | 重写为 `check-zfn-debug-info.py`：用户参数/局部有记录，hidden 三参无 formal parameter，内联参数无记录，普通函数对照 |
| `docs/maintenance.md` | 新增一节“改调试记录”，写明 home 规则、模式、门与测试 |
| `work/README.md`、`docs/port-checklist.md` | 门名/描述同步 |
| `tests/zfn-debug-vars.zig` | 新的调试语料：参数、`var`、`const` 跨 `@yield`，带运行时断言 |

相位顺序的理由：`rewriteStorage` 先把参数/alloc 的 use 改到稳定地址；`emitSpills` 决定 spill slot；
容器/call/yield 的读回可能在 body 里铺 load，调试记录不参与，但 home 选择要知道它们“已经存在”；
`emitDebugInfo` 最后跑，所有 storage 已定型。它只改写记录和追加 prologue 记录，不再改放置。

## 6. 正确性不变量

- **home 已发射且支配**：每一条被发射的记录，其操作数（值或地址）在记录位置已定义，且支配记录。
- **值 home 同段**：`dbg.value` 的值与记录之间没有挂起点；跨挂起时用 slot 声明或丢弃。
- **栈地址不跨段**：`dbg_var_ptr` 命名栈 alloca 时，记录与 alloca 同段；跨段时该 local 本应被
  提升为帧槽，操作数会是指针，不会是栈 alloca。
- **不做悬空引用**：记录不命名 `.arg`（用户参数）、`ret_ptr`、被 forward 的 load、容器结果、被
  丢弃的 def；home 规则与 `debug-dropped` 集合是这条不变量的实现。
- **无放置副作用**：不改 `SlotLayout`／`SpillAnalysis`／`SlotLoads` 的读者集合；不改帧 slot 数、
  load 条数、`param-load` 等事件的计数；不新增栈 alloca、帧 slot 或存储。AIR 里新增的只有调试
  记录（不执行、不读运行时值）与已有的帧槽地址指针；没有新增的运行时指令。帧槽 home 的记录
  提升到 prologue 时复用同一条 AIR 记录（原位置只进 `debug-dropped`），不复制、不新增指令。
- **strip 不变**：`mod.strip` 构建不生成任何新记录/新指针；AIR、LLVM IR、机器码与加这套信息之前
  一致。非 strip 构建只多 `.debug_*` 与 debug intrinsic，`.text`／帧字节不变（gdb 探针对照）。
- **模式**：非 strip 构建（默认 Debug／ReleaseSafe／ReleaseFast）生成记录；ReleaseSmall 默认与
  `-fstrip` 的构建不生成；两种模式都不改变运行时行为。
- **hidden ABI**：hidden 三参仍然没有 formal parameter debug 变量；`z_task`／`z_frame`／`z_result`
  是具名 local，是刻意的暴露，不是 ABI 参数。

## 7. 验证

### 7.1 预优化 IR 门

把 `check-zfn-hidden-debug.py` 重写为 `check-zfn-debug-info.py`（按需工具，不默认进 `gates.sh`，
与现状一致）。钉：

- `tests/zfn-debug-vars.zig`、`tests/basic-params-yield.zig` 与 `tests/zfn-debug-shadow.zig`
  （Debug、ReleaseSafe、ReleaseFast 三档）：
  - 用户参数名出现在 `!DILocalVariable(..., arg: N)`，且每个参数恰一条；
  - `var`／`const` 名出现在 `arg: 0` 的 `!DILocalVariable`；
  - 用户参数的 formal record 用 `llvm.dbg.value`＋`DW_OP_deref`；帧槽上的 `var`／有存储的
    `const` 用 `llvm.dbg.declare`（栈 alloca home 同样）；纯值 `const`、`z_task`／`z_frame`／
    `z_result` 用 `llvm.dbg.value`；Debug 也不例外地不建 zfn 值 alloca；
  - hidden `z_task`／`z_frame`（有返回位时加 `z_result`）出现在具名 local，且没有空名
    `!DILocalVariable`；用户定义 `z_task` 的语料里，hidden 组整体变成 `z_task_`／`z_frame_`／
    `z_result_`，用户 `z_task` 保留；
  - hidden ABI 三参没有 formal parameter（按 `arg` 与名字的集合断言，不按“完全没有 debug 记录”）；
  - `dbg_arg_inline` 的语料里，内联函数参数名不出现（负例）；
  - 同一模块的普通函数保留它的参数记录（对照）；
  - `-fstrip` 的同一 case：body 里没有任何 `llvm.dbg.*`／`#dbg_*`，也没有 `dbg_param_ptr`。
- 门的 docstring 要写明“为什么 hidden 三参不做、用户参数怎么做、内联参数为什么仍丢”，以及
  三种非 strip 模式的 `declare`/`value` 差异；`-fstrip` 不读（strip 后没有记录）。
- 模式集合只由 `mod.strip` 决定：Debug／ReleaseSafe／ReleaseFast 是正例，ReleaseSmall 与
  `-fstrip` 是负例；不为 optimize mode 另开分支。

### 7.2 gdb 探针

`work/probe-zfn-debug.sh`（按需运行，不是默认门；`command -v gdb` 缺失时明确 skip）：

1. 用 stage3 编译器编 `tests/zfn-debug-vars.zig` 到 `work/tmp/scratch/probe-zfn-debug/`；
2. 在 zfn 的 yield 前、yield 后各设一个行断点；
3. `info args`、`info locals`、`p <param>`、`p <var>`、`p <const>`，逐项核对源码名与值；
4. `continue` 到第二个断点，再核对一次；
5. `bt` 核对调用链；普通函数的对照断点仍能 `p` 参数。

gdb 的输出格式与版本相关，探针只钉**名字与值**，不钉完整输出；失败时把命令与输出留在
`work/tmp/scratch/probe-zfn-debug/`。IR 门是自动化的权威判据，gdb 探针是端到端验收。收口时另做两组
对照（不在探针里自动重建改前编译器）：

1. 同一 case 用 `-fstrip -fno-error-tracing` 与 `-fno-strip -fno-error-tracing` 比较 `.text`
   与 `.eh_frame`：在 error tracing 这个上游差异被消除后，debug 不得改变代码布局；
2. 用改动前/改动后的编译器各编一次 `-fstrip`（以及 `-OReleaseSmall`），比较 pre-opt LLVM IR、
   `.text`、`.eh_frame`，必须逐字节相同。AIR 由构造保证（strip 下前端不发记录、lowering 不追加
   新 tag/指针），以非 debug 指令序列和 pre-opt IR 作为可观测证据。任何差异都要先归因到具体
   记录/指针，不能改基线读数。

本次已核对：`tests/zfn-debug-vars.zig` 在 `-fstrip` 与 `-OReleaseSmall` 下，改前/改后的 pre-opt
IR 与整个二进制逐字节相同；Debug／ReleaseSafe／ReleaseFast 的 `.text` 与 `.eh_frame` 也逐字节
相同。读数记入 `perf-baseline.md`，不把 debug 元数据当成新水线。

### 7.3 全套件

每个落地步骤后跑：`./work/build.sh`；`run-tests`、`run-reject`、`run-unit`、`gates.sh`、
`sweep.sh`；`zig fmt --check`；`work-tree`。放置门（`param-load`、`register-value-load`、
`call-result-load`、`resume-value-load`、`value-container-load`、`alloc-load`）读数应不变；若变，
先停下查是哪条记录被当成了 reader，而不是改门的期望。全部收口后刷新 `open-issues.md` §2 的水线。

## 8. 落地顺序（按内容命名）

1. **`var` 的指针记录**：`Emitter` 追加 `dbg_var_ptr`（`dbg_var_val` 暂不动），`TagSets` 的
   “记录不参与放置”与“记录要发射”分开；IR 门先加这条正例。跑全套件，确认放置读数不变。
2. **用户参数**：新 `dbg_param_ptr`、`emitDebugInfo` 的参数部分、backend 的 `airDbgParamPtr`；
   IR 门加 `info args` 的正例与 hidden 负例。
3. **`const` 的值记录**：home 选择、`dbg.value`／slot 声明、`is_zfn` 的 Debug alloca 抑制、
   `debug-drop` 计数；IR 门加正例（load／spill／常量）与丢弃负例。
4. **hidden 指针**：`z_task`／`z_frame`／`z_result` 记录；IR 门加具名 local、组后缀与 `z_task` 类型的断言。
5. **边界收口**：cleanup 克隆记录、内联参数的负例、`release-lowering`／`-fstrip` 的检查、
   `.text`／帧字节的 strip 对照；具名 frame 类型若要做，单列一步。
6. **文档与门**：`maintenance.md` 新节、`work/README.md`、`port-checklist.md`、门重命名、
   水线刷新；把 `open-issues.md` 的该条从“open”移到已关闭实现的判词（进维护档，不进
   `closed-issues.md`）。

每一步都单独可回退：记录是元数据，没有运行时语义；任何一步出现放置读数漂移或 IR 检查失败，
就停在该步，不把后面的步骤混进来。

## 9. 已裁定与默认取舍

用户 2026-12-05 的总体目标与取舍顺序：zfn 调试信息尽量接近普通 fn；冲突时保运行时语义、
帧布局/slot/load 与代码布局，牺牲调试完整度。

| 问题 | 结论 | 依据/备注 |
|---|---|---|
| 调试记录是否参与放置 | **不做**。只用已有 home，缺 home 就丢（placement-blind）。 | 放置门是规格，Debug 代码不应移动它；缺 home 的变量是写明的边界。若要让“只被调试使用的变量”也可见，另立“debug-only materialization”事项，不混进本方案。 |
| 用户参数用哪种 DWARF 条目 | **新 `dbg_param_ptr`＋`debugParameter`**。 | `info args`；不污染 `.arg`，不依赖 backend 猜槽号。 |
| 旧门的处置 | **重写并改名 `check-zfn-debug-info.py`**（用户已确认）。 | 旧门的“整段 body 无任何 debug 记录”断言与新行为直接冲突；改名要同步 `work/README.md`、`port-checklist.md`、`open-issues.md`。 |
| `z_frame` 的暴露程度 | **具名 local `z_frame`，字段按位置**（`->0` pc、`->1` 首个参数…）；不做 synthetic 具名类型。 | 匿名 tuple 没有字段名；按用户“尽力”即可。 |
| 无 reader 的参数 | **跳过 formal record，不新建 GEP**。 | 无 reader 通常是 `_ = param;` 或已裁掉的死分支，运行时不可观察；不新增地址指令。 |
| 内联参数 | 继续丢，写边界与负例。 | 扁平发射器没有 `dbg_inline_block` 的 scope；保留内联 scope 是另一套作用域机制。 |
| cleanup 克隆的记录 | 丢弃并计 `cleanup-clone`。 | cleanup 的 slot/克隆映射还需单独证明；照发会带来 gdb 重名。 |
| 模式 | **非 strip 构建**（默认 Debug／ReleaseSafe／ReleaseFast）；ReleaseSmall 默认与 `-fstrip` 不生成。 | 门覆盖全部非 strip 模式与两个 strip 负例；单一开关是 `mod.strip`。zfn 值记录一律 `dbg.value`，不建 alloca。 |
| gdb 探针的位置 | `work/probe-zfn-debug.sh` 按需跑。 | gdb 版本与输出格式不稳定，默认门会脆；IR 门是权威，探针做端到端验收和 strip 对照。 |
| 是否暴露 `z_result` | 暴露为具名 local（可后置）。 | 与 `z_task`／`z_frame` 同一条 prologue 记录，成本低。 |
| hidden local 命名 | **固定 `z_task`／`z_frame`／`z_result`**；任一实际发射名冲突则整个 hidden 子集同时加 `_` 后缀。 | 合法标识符，调试器直接 `p`；不与常见源码名冲突；组后缀避免半后缀组合。`z_result` 不存在时参与集合只有前两项。 |
| 帧槽 home 的记录位置 | **提升到 prologue**，复用同一条 AIR 记录。 | resume 从 continuation 进入，声明处 range 不覆盖第二次 drive；栈 alloca 仍留在声明处。 |
| 用户参数的 DWARF 类型 | **源码用户参数**，hidden 三参只做 local。 | 否则 formal 的 `arg` 与机器实参错位，LLVM 丢掉用户参数。 |
| `z_task` 未使用 | 记录仍生成；LLVM 可能不给未使用实参 location，`p z_task` 可能失败。 | 写 `@task()` 后正常；这是未使用实参边界，不新增 slot／use 去伪造。 |
| 落地节奏 | 按 §8 分步，每步全量。 | 调试记录是元数据，分步能把“记录布局错误”和“放置漂移”分开定位；每步可单独回退。 |

## 10. 验收

- 新 zfn 语料在非 strip 构建（Debug／ReleaseSafe／ReleaseFast）下：`info args`／`info locals`／
  `p` 给出源码名与值；yield 前后各一次；`p *z_task` 可用（源码使用 `@task()` 时）；普通函数对照
  仍可 `p` 参数。
- 三种非 strip 模式的 IR 门通过；`-fstrip`／ReleaseSmall 不出现新增记录、参数指针或 debug
  intrinsic；strip 的 AIR/LLVM IR/机器码与改动前的配对读数一致。
- 不新增帧 slot、栈 alloca、存储或 load；帧字节与放置门读数不变。
- 放置门与全量套件读数不变；`zig fmt --check`、`work-tree` 干净。
- 旧 `check-zfn-hidden-debug.py` 的原始目的（hidden 三参没有 debug home）仍由新门的负例断言；
  用户参数/局部/`z_task`/`z_frame` 的正例由新门断言。
- 文档写明：内联参数不做、parked task 的 `bt` 不做、无 lexical scope、无 home 的变量会丢。
