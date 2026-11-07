# z-dialect 待办（open issues）

> 本文件只放**当前 open** 的事项：症状、机理、修法、验收、回归钉。
> 已关闭的判词与“不做”的裁定在 `closed-issues.md`；语义权威是 `z-spec.md`；纪律与命名在
> `conventions.md`；失败与诊断在 `failure-handling.md`。
>
> **过程与旧读数不在这里**：要查某次改动或某条旧水线，用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md`（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查。
>
> **总纲（最小惊讶，用户复述）**：普通 `fn` 直接改成 `zfn`、加 `@yield` 或 `zcall` 就应该能编译、
> 能跑对。凡本文件或别处出现“只准入 X”的记述，一律读作 **NYI（暂未实现）**，而不是设计边界；
> 经用户决策的语义性拒绝只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）。
> **类型合法性拒绝不列该清单**：结果位置与任务字段要求“能持有值”（`comptime-only`、无值类型如
> `noreturn`／`error{}`），任务头保留字段禁写，都是声明处的良构条件，不是被禁的构造；判据见
> `z-spec.md` §1、§5.2。

## 1. 当前 open 条目

### 1.1 `loop_carried` 判据路径不敏感（local 提升与值级 spill，open，优化）

**分类**：实现优化，不是语义边界，也不是正确性缺陷。当前判据偏保守：真实回边必须进帧/槽；
本条只处理“看见 suspend 在 use 之后，但 suspend 之后其实回不到下一次 use”的多余提升。

**症状**：`useIsLoopCarried` / `suspendPointRunsAfterUse` 目前问三件事：

1. use 和某个 suspend point 是否同属一个 natural loop（可以是不同嵌套层）；
2. suspend 在发射序上是否位于 use 之后；
3. use 所在 body 里、use 之前是否没有直接 `store` 到该 local 的屏障。

它不判断“从该 suspend 出发，是否真的存在一条回到下一次 use 的路径”。于是：

- `use(obj); @yield(); break;`：挂起后退出循环，没有下一次 use，仍判 `loop_carried`；
- suspend 在 `if` 分支或嵌套循环里，静态位置在 use 之后，但实际路径到不了下一次 use；
- 子 body 里的 store、派生 store 不算屏障，可能进一步多提；
- 同一 natural loop 里的任意 suspend 都可能被当成“下一次 use 之前的挂起”，没有路径可行性。

`obj += 1; @yield();` 这种真有回边的形状仍然必须进帧；本条只处理过近似，不能拿它当放宽
所有循环的理由。

**同一判据也服务值级 spill**：`analyzeSpills` 对 `.value` 调用 `useIsLoopCarried`，所以本条
不只覆盖 `alloc` 局部。现成形状是 `tests/control-yield-in-loop-switch.zig` 的 `switch (i % 2)`：
switch 操作数在每轮 dispatch 前重新求值，挂起发生在 case 内；当前仍给它 4 B frame 槽。
编译器指纹 `9c1dcbeb` 上 `--debug-log z_lowering` 的读数是
`spills-placement: total=19 frame=1 frame_bytes=4` 与
`live-across-suspend: kind=spill use_inst=45 anchor=22`，优化前 IR 是该槽的一对 store/load。
它是不是“多余跨挂起”要由 record-only 的可达性对照回答，不能仅凭静态形状先改判据。

**机理**：`OrderWalk.seg_of` 是静态指令的段号；`suspendPointRunsAfterUse` 只看发射位置和
`commonLoopBody`；`isValueRedefinedBefore` 只扫 use 所在 body 的直接 `store`。这是“段号 + 回边补丁”
的线性近似，没有 CFG 可达性、活跃性或 reaching-definition 数据流。它能抓住真实回边，但分不清
suspend 之后是否有路径回到 use。

**对照**：业界通用做法通常是“计算跨 suspend 仍 live 的存储/值”，循环回边只是 CFG 的一条边，
由活跃性自然覆盖（LLVM coroutine frame、Clang `CoroutineFrameBuilder`、Rust generator transform
都走这个方向）。本实现是适合当前 AIR/`OrderWalk` 的低成本保守近似，不是通用标准算法。

**目标**：把“suspend 之后有 use”改成“suspend 之后存在**可达**的下一次 use，且中间没有重新建立
storage/address”。分两步：

1. 短期：给 `suspendPointRunsAfterUse` 加 CFG 可达性，只放宽路径不可达的 suspend；保留现有
   escape 闭包与 reason 词表；
2. 中期：按 `OrderWalk` 的 body tree 建 CFG，标记 suspend 点，计算 local 存储/地址值的
   live-in/live-out；跨 suspend 仍 live 的才进 frame，循环回边自然覆盖，不再需要单独子句。

活跃性不能替代 `LocalAddressFlow`：地址已经逃逸到未知 holder 时，即使可见 use 不在 suspend 后，
仍必须进帧；两条判据是叠加关系，不是替代关系。

**不做什么**：不放松真实回边；不把“所有循环都进帧”改成“所有循环都留栈”；不改 `tests/`
的值断言；不引入新的用户可见拒绝；OOM 仍按现有 `Zcu.SemaError` 传播。

**验收**：

1. 新增钉子（暂名 `tests/local-loop-exit-not-carried.zig`）：循环里 `use(obj); @yield(); break;`
   且挂起后不再访问 `obj` ⇒ `obj` 不再因这条回边进帧；精确 `alloc-placement` 计数在落地时写死到门里。
2. 真实回边 `obj += 1; @yield();` 仍 `frame`，并保留 `loop_carried` reason；
   `tests/loop-carried-local.zig`、`tests/local-derived-address-loop-carried.zig` 仍绿。
3. 分支/嵌套循环的不可达 suspend 形状有正反例；`break` / `return` / `continue` 至少各一；
   能否改为栈放置以实际计数为准，不以“看起来安全”为准。
4. `--debug-log z_lowering` 的 `loop_carried` 行数/例数下降，`frame_bytes` 不倒退；改动先在
   record-only 对照里逐条解释 old/new，再切换放置。
5. 全量 `run-tests`、`run-reject`、`run-unit`、`gates` 全绿；ReleaseFast / ReleaseSafe 复跑。
6. 值级 spill 侧同样有正反例：上面 `control-yield` 形状纳入 record-only 对照；真实跨挂起值
   仍 `frame`；`spills-placement` 的 `frame`/`frame_bytes` 不倒退。

**回归钉**：`tests/loop-carried-local.zig`、`tests/local-derived-address-loop-carried.zig`
（真实回边必须仍 frame）；新增 `tests/local-loop-exit-not-carried.zig`（暂名）；
门 `local-address-reach` 增加该钉的精确计数，或新增一个只读 `loop_carried` 可达性的门。

**读数**：`9ea7b1d7` 上 `loop_carried` **111 行 / 70 例**；这个数不是可回收量，先做 record-only
的 CFG 可达性对照，量出其中多少是“suspend 后回不到 use”的多余提升，再决定是否改判据。
`9c1dcbeb` 上 `control-yield` 这一例的 `spills-placement` 是 `frame=1 / 4 B`；它是形状读数，
不是全语料可回收量。

**参考**：`src/z_lowering.zig` 的 `useIsLoopCarried`、`suspendPointRunsAfterUse`、
`isValueRedefinedBefore`、`analyzeSpills`、`OrderWalk`；
`docs/discussions/2026-11-07-local-address-placement-escape-analysis.md`；`docs/perf-baseline.md` §2.19。

### 1.2 `zcall` done 路的 caller `pc` store 是死写（open，优化）

**分类**：实现优化，不是语义边界，也不是正确性缺陷。`pc` 的稠密序号语义、child 的 `pc` 重置、
`@yield` 的 store 都不动；只把 caller 在 `zcall` done 路上写的那一条 `pc` store 移到 yielded 边。

**症状**：`emitChildCall` 在 call 返回后先发 `store caller.pc = resume_ordinal`，再用同一个
`cmp` 分叉到 yielded/guard；因此 child `.done` 时也写一次 caller `pc`。优化前 IR 形状
（`tests/zcall-result-placement.zig` 的 `two_reads`）：

```llvm
ZLabel1:
  %18 = call fastcc i1 @...multi_yield(..., ptr %17, ptr %7)
  %19 = icmp eq i1 %18, false          ; true = child yielded
  store i8 1, ptr %8                    ; caller frame.pc = 1
  br i1 %19, label %ZLabel2, label %ZLabel3
ZLabel2:
  ret i1 false                          ; .yielded
ZLabel3:
  %21 = load i1, ptr %20                ; task.canceling
  br i1 %21, label %ZLabel4, label %ZLabel5
```

**机理**：`pc` 的唯一读者是下一次 drive 的入口 dispatch。child done 后，caller 要么继续走到
下一个挂起点（那里会写自己的 `pc`），要么经 guard 返回 `.done`，要么最终 `ret`；这三条路都不读
本次写的值。child yielded 时这条 store 才必须存在。因此 done 路的 store 是死写，
`-OReleaseFast` 也不会把它下沉：frame 是调用者提供的外部内存，LLVM 不能把它当作可局部消除的
`alloca`。

**目标**：把 store 收进 yielded 边：给每个 call site 取一个 yield 边标签，`z_cond_br` 的 yielded
分支先 `store pc`，再 `z_br` 到共享 yield tail（或直接 `ret .yielded`）。共享 tail 仍保留，
两种写法的取舍按代码体积与分支布局实测；不要为了省一条 store 复制整套 yield tail。

**不做什么**：不改 `resumePcRef` 的 ordinal；不改 child 的 `pc=0` store；不改 `@yield` 的 store；
不用 conditional store/select 伪造；不删掉 done 路的 store 却不补 yielded 边；不为这条 store
改 ABI 或帧版式。

**验收**：

1. 预优化 IR 门（可名 `zcall-pc-store`，或扩展现有 `zcall-frame-transfer`）：每个 zcall 站点的
   caller `pc` store 只出现在 yielded 边，done 边没有；child 的 `pc=0` store 与 `@yield` 的 store
   不受影响。
2. `tests/zcall-result-placement.zig` 的 direct/stack/frame 三个结果放置仍对；
   `tests/zcall-param-frame-transfer.zig`、`tests/stress-deep-chain.zig`、
   `tests/zcall-noinline-frame-local.zig` 全绿。
3. 新增一个“child 合法包含 `@yield`/`zcall`、但本路径不挂起、父循环反复 zcall”的形状（例如
   child 为 `if (n == 0) return 1; _ = @yield(); return n;`，父循环传 0），在 `-OReleaseFast`
   下比较优化后 IR/汇编的 store 数与墙钟；没有墙钟下降就只保留 AIR/IR 体积收益，不声称运行期收益。
4. `chain-depth-{1,2,4,8,16}` 与 `bench-resume` 配对量：yielded 边可能多一条边块，必须确认
   不倒退；`bench-resume` 的纯 yield 路径应 Δ0。
5. 全量 `run-tests`、`run-reject`、`run-unit`、`gates` 全绿；ReleaseFast / ReleaseSafe 复跑。

**回归钉**：`tests/zcall-result-placement.zig`、`tests/zcall-param-frame-transfer.zig`、
`tests/zcall-noinline-frame-local.zig`、`tests/stress-deep-chain.zig`；
门 `dispatch-shape` 继续保证没有 `blockaddress`/`indirectbr`；新增 `zcall-pc-store` 门。

**读数**：`9c1dcbeb` 的 `two_reads` 优化后 IR 在 done 边仍保留 `store i8 1, ptr %8`；
这是每完成一个 zcall 的一条 store 的静态证据，墙钟收益尚未测。按 `perf-baseline.md` 的口径，
静态条数不能直接换算成执行成本，必须用 `chain-depth-*`、`bench-resume` 和上面的短子任务探针配对。

**参考**：`src/z_lowering.zig` 的 `emitChildCall`（`pc_store` 与随后的 `appendZCondBr`）、
`emitYield`、`resumePcRef`；`docs/perf-baseline.md` §2.12/§2.20（AIR/IR 体积口径）；
`docs/closed-issues.md` 的「隐藏参数的 `noalias`」——本条不靠别名属性。

### 1.3 尾调用式 `zcall` 的 cancel guard 可省略（open，优化）

**分类**：实现优化，不是语义边界。取消仍是协作式；`@cancel` 的 cancel cleanup、drive tail 的
`.canceled` 翻译、每个有副作用的 tail 的检查都不动。只对“结果直投 + 纯 return + 无 cleanup”的
站点讨论省略 guard。

**症状**：`emitCancelGuard` 目前对每个 zcall done 路无条件发 `load task.canceling; br`；源码注释
也明确写了 “Unconditional on purpose”。`tests/zcall-result-placement.zig` 的 `direct_return`
优化后仍含 `cmpb $0, 22(%r15)`。如果 child 已 done 且 caller 只是把直投结果返回，cancel 与否的
可观察结果都是 caller 返回 `.done`（最终由 drive tail 翻成 `.canceled`）；这条 load+branch 是冗余的。

**机理**：guard 的必要性来自两件事：① 站点有 live plain defer（cancel cleanup body）必须在取消时
执行；② 站点之后、下一次挂起/返回之前有可观察副作用（store、普通 call/zcall、`@resume`/`@spawn`/
`@cancel`、`asm`、安全构建下可能 panic 的算术等）需要被切断。没有这两件事时，guard 只改变“谁来
返回 `.done`”，不改变可观察状态；drive tail 仍是终态 `.canceled` 的唯一翻译点。

**目标**：先做最窄的证明：`call_result_target == .result`（child 已写 caller 的 result 位置）+
continuation body 只有 `ret`/`ret_load` + `cleanupBodyFor(z_inst) == null` ⇒ 不发射 guard。之后再
评估“纯计算尾”是否可以纳入；安全算术、可能 panic 的指令、任何 store/call 一律保守保留。

**不做什么**：不删除有 defer/cleanup 的站点 guard；不把“结果反正会被丢弃”当作跳过副作用的理由；
不改 `@cancel` 的 set-flag/terminal gate；不改 `emitDriveSequence` 的终态翻译；不放松
`cancel-in-loop`、`net-graceful-shutdown` 的取消切断语义；不做通用纯度分析后一次性切换，
先窄后宽。

**验收**：

1. 预优化 IR 门（可名 `zcall-tail-cancel`）：`direct_return` 形状的 tail site 不再有
   `task.canceling` load；同一函数的非 tail site、带 defer 的 site、带 effectful tail 的 site
   仍有 guard（正控）。
2. 新增反例：`return zcall f() + 1` 在安全构建下可能 panic，guard 必须保留；`defer` 清理形状
   必须保留；`store`/普通 call 在尾部必须保留；`@resume`/`@spawn` 在尾部必须保留。
3. `tests/cancel-cleanup-spawn.zig`、`tests/cancel-cleanup-labeled-switch.zig`、
   `tests/cancel-in-loop.zig`、`tests/net-graceful-shutdown.zig`、`tests/leaf-drives-tasks.zig`
   全绿；取消后 defer 执行次数/顺序不变。
4. 量 `tests/zcall-result-placement.zig` 的 `direct_return` 与一个深 tail 链；`chain-depth-*`
   仍线性；`bench-resume` 应 Δ0（纯 yield 无 zcall）。无墙钟收益则不声称。
5. 全量 `run-tests`、`run-reject`、`run-unit`、`gates` 全绿；ReleaseFast / ReleaseSafe 复跑；
   Debug 的 guard panic 用例不受影响。

**回归钉**：上面五个 cancel 用例；`tests/zcall-result-placement.zig` 的 `direct_return`；
新增 `tests/zcall-tail-cancel-cleanup.zig`（暂名）与 `tests/zcall-tail-effect.zig`（暂名）；
门 `cancel-cleanup` 相关计数（若已有）或新增 `zcall-tail-cancel`。

**读数**：`9c1dcbeb` 的 `direct_return` 优化后汇编仍含 `cmpb $0, 22(%r15)`；这是一条 load+branch。
`chain-depth-*` 的每层成本约 0.2 ns，但 tail site 的 done 路只在最终完成时走；收益按形状计，
不按静态条数外推。

**参考**：`src/z_lowering.zig` 的 `emitCancelGuard`（含 “Unconditional on purpose” 注释）、
`emitChildCall`、`emitDriveSequence`、`emitTerminalSequence`；`z-spec.md` §5.5（取消协作式与
done 路切断）；`tests/cancel-*`、`tests/net-graceful-shutdown.zig`。

### 1.4 Debug 构建的 hidden 参数调试物化（open，Debug 性能）

**分类**：Debug-only 实现开销；不影响 Release 语义/机器 ABI，也不是正确性缺陷。hidden 三参的真实
值仍由 `.arg` 提供；只是不为无名参数生成 `alloca`/`dbg.declare`。

**症状**：`basic-params-yield.counter` 的优化前 IR 在 `Entry`（`switch(pc)` 之前）有 3 组
`alloca ptr` + `store` + `llvm.dbg.declare`，对应 hidden task/frame/result；DWARF 名字为空。
Debug 下这些指令每次 drive 都执行；Release O3 会清掉。`save_err_return_trace_index` 在 label 0，
只首次 drive 执行，不是主要项；主要是 `switch(pc)` 之前的 hidden 调试物化。

**机理**：`src/codegen/llvm.zig` 的 `airArg` 在 Debug 下为每个 arg 建 `dbg.declare`；hidden 参数是
pass/ABI 的管道，没有源码名字。`alloca` 只为 debug declare 服务，不是 ABI 需要的存储。

**目标**：对 hidden/无名参数跳过 `dbg.declare` 物化（或用 `dbg.value` 而不是 `alloca+declare`），
保留有名用户参数的调试信息；Release/ABI 不变。先量 Debug `bench-resume` 与 `bench-late-param`，
再决定是否值得改 codegen。

**不做什么**：不改 hidden 参数顺序/类型/ABI；不删用户参数调试信息；不为 Release 做任何改动；
不把“Debug 慢”全部归因于本项（未优化与安全检查是主因）；不引入新的用户可见行为。

**验收**：

1. Debug 预优化 IR 门（可名 `zfn-hidden-debug`）：lowered zfn 的 hidden 三参没有
   `alloca`/`dbg.declare`；有名用户参数仍有 `DILocalVariable`；`@Task()`/drive 不受影响。
2. `./work/run-unit.sh`、`./work/run-tests.sh` 全量 Debug 绿；`bench-resume` Debug 配对读数
   有可追下降才保留；ReleaseFast 读数 Δ0。
3. 若调试器仍需要 hidden 值，`dbg.value` 方案作为备选；不为了 debugger 体验保留无名 alloca。
4. 全量 reject/gates 全绿；ReleaseSafe 复跑。

**回归钉**：`tests-probe/coroutine-cost/bench-resume.zig`、`bench-late-param.zig`；
`tests/basic-params-yield.zig`、`tests/zcall-param-frame-transfer.zig`（参数读回仍对）；
门 `zfn-abi-attrs` 继续接受 Debug 的四指针形状；新增 `zfn-hidden-debug` 门。

**读数**：`9c1dcbeb` 的 `basic-params-yield.counter` 优化前 IR 有 3 组 hidden 参数
`alloca+store+dbg.declare`。`perf-baseline.md` §2.18 的 `bench-resume` 历史读数约 Debug 7.4 ns、
ReleaseFast 1.3 ns（不是本指纹复测；差值还包含未优化与安全检查，不能全部记到本项）。

**参考**：`src/codegen/llvm.zig` 的 `airArg`（Debug `dbg.declare` 分支）、
`src/z_lowering.zig` 的 `.arg` 发射与 hidden triple；
`docs/discussions/2026-10-28-zfn-user-params-and-abi.md` §6；`docs/perf-baseline.md` §2.18。

### 1.5 `Task.entry` 的源码类型与 error-trace ABI 的边界（open，文档/API 诚实性）

**分类**：文档/API 边界，不是运行期性能问题，也不是 pass 内部正确性缺陷。`entry` 是保留字段，
写禁读放行；本条只把“读”与“调用”的边界说清楚，或加一道调用门。

**症状**：`@Task()` 的 `entry` 字段声明为三参擦除函数：
`*const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus`。在 error tracing 开启（Debug 默认）时，
lowered zfn 的实际 LLVM 函数还有前导 trace 参数，所以机器形状是四参；`@spawn` 存的是一个 bitcast，
drive 也按四参调用。内部 lowering 是自洽的（`lowerTypeFn` 对 `cc == .auto` 两边都加 trace）；
源码级 `@TypeOf(t.entry)` 只看见三参，机器层则有四参。`t.entry(task, frame, result)` 在当前构建下
会由调用约定自动补 trace，因此**不是 ABI 错位**；真正未定的是它是否算支持的用户调用通道，以及
`@typeInfo` 反射只看见三个 hidden 参数时如何向用户解释 trace。

**机理**：`Type.zAbiHiddenStart` 只数三个 z hidden；trace 是 Zig 调用约定在 `any_error_tracing` 下
加的前导指针。`z_hidden_param_count` 不能加 trace（否则 ReleaseFast 无 trace 时错）；
`Task.entry` 也不能改成四参（同一份源码要覆盖有/无 trace 两种构建）。所以“类型三参、机器四参”
是构建配置的函数，必须在文档/门里说明。

**目标**：在 `z-spec.md` §2/§4、`docs/discussions/2026-10-28-zfn-user-params-and-abi.md` 和
`z-guide.md` 的 ABI 说明里明确：“三个 z hidden + 可选的前导 error-trace；`entry` 是 pass/drive
内部入口，不是用户调用通道”。若选择加调用门，则让 `t.entry(...)` 在 Sema 报 clean error
（错误信息只说这是编译器内部入口），并补 reject 钉；读 `t.entry` 仍允许。

**不做什么**：不把 trace 加进 `z_hidden_param_count`；不把 `Task.entry` 改成四参；不新增第二个
用户可调用 entry；不移除读访问；不改 `@spawn`/drive 的机器 ABI；不为这个边界改帧/任务头布局。

**验收**：

1. 文档三处一致：`z-spec.md`、ABI discussion、`z-guide.md`；写明“三或四擦除指针”的构建条件。
2. 若加调用门：`tests-reject/rej-task-entry-call.zig`（暂名）报 clean error；
   `tests/task-head-layout*.zig` 与 `work/tools/gates/check-zfn-abi-attrs.py` 仍绿；读 `entry` 的
   合法用例不受影响。
3. 若不加门：至少有一个测试/门说明“读可以、调用不是支持通道”，并把 `entry` 的 doc 注释写到
   `@Task()` 合成处。
4. 全量 `run-tests`、`run-reject`、`run-unit`、`gates` 全绿；ReleaseFast（无 trace）与 Debug（有 trace）
   都复跑，确认三/四参两种形状。

**回归钉**：`tests/task-head-layout{,-u32,-u64,-u8,-ctx}.zig`；
`work/tools/gates/check-zfn-abi-attrs.py`；`tests/spawn-*`、`tests/state-during-run.zig`；
新增 reject 钉（若加门）。

**读数**：`9c1dcbeb` 的 `basic-params-yield.counter` Debug 优化前 IR 是四参
（trace + task + frame + result）；`control-yield-in-loop-switch.worker` 的 ReleaseFast 优化后 IR
经 dead-arg-elim 只剩三参；两种形状都已在 `check-zfn-abi-attrs` 的允许集里。无运行期成本。

**参考**：`src/Type.zig` 的 `zAbiHiddenStart`；`src/codegen/llvm.zig` 的 `iterateParamTypes`、
`airArg`、`addZfnHiddenParamAttrs`、`lowerTypeFn`；`lib/std/zig/AstGen.zig` 的
`z_hidden_param_count`；`z-spec.md` §2/§4；`docs/discussions/2026-10-28-zfn-user-params-and-abi.md`。

**审计边界（不是 open 条目）**：本轮审计同时核对了帧版式重排、槽位复用、hidden `noalias`/TBAA、
含挂起循环单入口；它们的判词与重开判据已在 `closed-issues.md`，本文不重复，也不作为上面各条
的前置条件。低层读数见 `perf-baseline.md` §2.5/§2.18/§2.19。

§2–§3 是留空的旧编号（每一项的判词都在 `closed-issues.md`），§4／§5 的引用因此不漂移。

## 4. 复现命令


```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（语料在 tests-bug/）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

**优化面取证**（属性、循环结构、内联、跨调用转发；**不能用 `--verbose-llvm-ir`**，它是未优化 IR）：
```bash
# 优化后的模块（读数用这个）
./zig build-exe -fllvm -OReleaseFast -femit-llvm-ir=<out.ll> <case.zig>
# natural loop 读数（`print<loops>` 只打印，`-disable-output` 不落盘）
opt -passes='print<loops>' -disable-output <out.ll>
# 隔离的 LLVM 实验：手改“未优化 IR”的副本后重跑 O3，两边都过 opt，差异只能来自手改
./zig build-exe -fllvm -OReleaseFast --verbose-llvm-ir=<pre.ll> <case.zig>
cp <pre.ll> <variant.ll>                       # 手改 variant：例如给 hidden params 加 noalias
opt -passes='default<O3>' -S <pre.ll> -o <base-opt.ll>
opt -passes='default<O3>' -S <variant.ll> -o <variant-opt.ll>
```

`opt` 是系统 LLVM（本仓不附带，与 stage3 同一代：`opt-20`），只用于对**手改的** IR 做隔离实验；
它不是编译路径（“拿系统工具试一下 fork 源码”不成立，那必须走 `./work/build.sh`）。

**语料级 CFG 读数**（循环形状普查）：

```bash
ZIG_CO_IR=pre ./work/run-tests.sh            # 每例的 pass 产物落运行目录（约 8 GB，随目录剪）
python3 work/tools/instruments/loop-census.py  # print<cycles> + print<loops> 逐 zfn 分类，-jN 改并发
```

`ZIG_CO_IR=opt` 留的是**矩阵自己那个优化级**的流水线之后，而矩阵编 Debug ⇒ 它与 `pre` 同形。
要读“优化后还剩什么”必须点名优化级，并把 pre 的 lost 逐个跟过去：

```bash
ZIG_CO_ZFLAGS='-OReleaseFast' ZIG_CO_IR=opt ./work/run-tests.sh <关键词...>
python3 work/tools/instruments/loop-census.py --lost-from <pre 运行目录> <opt 运行目录>
```

pre 的 lost 只有一部分是真损失：每轮都挂起的循环在 pre-IR 里有环（子调用的返回边），内联后没有。
判词与读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改单入口」。

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `9ea7b1d792f43abc29b7c5016daafc7f08112220fcbd565ba6b8ea89c910b9ae`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-07，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` **657/657 PASS**；`./work/run-reject.sh` **98/98 REJECT**；
`./work/gates.sh` **37/37 pass / 0 red / 0 skip**。全量 ReleaseSafe **657/657**；全量 ReleaseFast
**656/657**，唯一 `resume-after-done-panics` 是 Debug/ReleaseSafe-only 的 guard panic 用例（Fast 无
safety guard，按设计不适用）；`-OReleaseSmall` 未在本指纹复跑。上一轮 `0f69431b` 的 36/36 仅作历史。

语料 **657 例**（新增局部地址放置六例：同段/跨段/环回派生、spawn 实参同段/跨段、普通调用返回地址）；
reject 语料 **98 例**。门新增 `local-address-reach`，读六个钉子的 `alloc-placement` 精确计数与
`loop_carried`/`different_segment`/`address_outlives_run` 理由行。帧字节与放置读数见
`perf-baseline.md` §2.19。

形状读数随条目走：本指纹上的循环普查是 pre-IR **39 lost/1,125 zfn**（37 用例），`-OReleaseFast`
后 **10 lost／2 natural／27 无环**，判词与逐例读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改
单入口」；本文只记验证读数，不复述各条的形状读数。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
本文 1.1–1.5 里标注 `9c1dcbeb` 的是本轮审计构建的形状读数；该构建不是 §5 水线，未做全量水线复测，
水线仍以本节指纹为准，改动编译器后需重建重测。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
