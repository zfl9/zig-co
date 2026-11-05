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

## 1. zfn 内的优化面缺口（open，优化质量）

**状态**：open（2026-10-29 派发形状审查；本项不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
| 循环内挂起让 loop 多入口 | resume 的 switch case 直接跳进循环体，loop header 不再支配 latch ⇒ `print<loops>` 报不到 natural loop，`LoopInfo` 依赖的 LICM/unroll/vectorize/loop-idiom 都不作用于该循环。**只影响“多轮才挂起一次”的循环**：每轮都挂起的循环在单次 drive 内本来没有回边 | 先量：真实语料里有多少 zfn 循环是“多轮才挂起”；收益成立才设计 loop-aware lowering | 语料读数见本节（`lost` = 37/1,088 zfn、35 例）；下一步按这 35 例评估 loop-aware lowering 的收益与代价 |
| 序言无条件 load 全部用户形参 | 序言在入口 dispatch 之前，每次 drive 重跑每个带槽形参的 load；只在后段用的形参每次 resume 白付一条。按读者位置放置又会让循环内的读者变成每轮一条（含挂起的循环不是 natural loop，提不出来）——两档都要量（§1.3） | 按读者位置分档：读者都在循环外 ⇒ 逐读者 load；有读者在循环内 ⇒ 保持序言 load | IR 门读两种形状（§1.3 的验收 1–2）＋ `perf-baseline` 一行 |

**首条读数（2026-11-05，形状 `tests/zcall-noinline-frame-local.zig`）**：`-OReleaseFast` 的优化后 IR 上跑
`opt -passes='print<loops>' -disable-output`，`parent`（含一个 `zcall` 的循环，`acc` 槽跨调用存活）**0 个
natural loop**；同一模块里 std 的普通循环都被正常报出（正控），所以不是读数方法的问题。机理与上表一致：
首次入循环经 `ZLabel3`，而子调用挂起后的 resume 直接进 `ZLabel1`（循环体内），header 不支配 latch。

**语料读数（2026-11-05，指纹 `1853d5ab`，633 例）**：`ZIG_CO_IR=pre ./work/run-tests.sh` 把每例的 pass 产物
留在运行目录，`work/tools/instruments/loop-census.py` 用 LLVM 自己的两个打印机给每个 lowered zfn 分类：
`print<cycles>` 回答“CFG 到底有没有 intra-run 环”，`print<loops>` 回答“LoopInfo 认不认它”。

| 桶 | zfn 数 | 含义 |
|---|---|---|
| `straight` | 1,010 | 无 intra-run 环：每轮都挂起的循环在单次 drive 内没有回边，本来没有可优化的循环 |
| `natural` | 41 | 有环且 LoopInfo 认 |
| `lost` | **37** | 有环但 LoopInfo 不报 —— 本条目说的形状 |

`lost` 落在 **35 个用例**（633 的 5.5%），分布正是“多轮才挂起”那一类：`while-*`、`comp-*-min`、`loop-switch-*`、
`cancel-in-loop`、`cancel-loop-call-site`、`control-*`、`stress-loop-zcall`、`zcall-in-loop`、
`dogfood-task-pool-deadline`、`nested-loop-yield`、`resume-value-placement.call_result_loop_crossing`、
`zcall-noinline-frame-local.parent` 等。

**读法**：37/1,088 是“zfn 会失去循环优化”的**语料面**，不是“损失多大”——收益仍要按这 35 例的真实负载量。
一个 zfn 只要有一个环报不到就算进 `lost`（单位是函数，不是环），所以 37 不是环数。个体的机制读数
（`ZLabel3` / `ZLabel1` 那条）由上一条给出。

**复现**：`ZIG_CO_IR=pre ./work/run-tests.sh`（IR 落在本次运行目录，约 8 GB，随运行目录按保留规则剪）
⇒ `python3 work/tools/instruments/loop-census.py`（默认取最新运行目录；12 核约 1 分钟，`-jN` 改并发）。

**复现**：`work/tools/gates/check-dispatch-shape.py`（派发形状）。

**非目标**：帧版式 padding 重排（`docs/perf-baseline.md` 已论证收益 ≤4%）；头部大小随 `Result`/`ResumeArg` 增长（设计取舍）。

**已关闭的一行**：原表第二行（hidden params 无 `noalias`／TBAA）判定“前提与修法都不成立”，判词与重开
判据在 `closed-issues.md` 的“隐藏参数的 `noalias`”；能做的那一半（三个区间的对齐与长度）已落地为参数属性，
钉在门 `zfn-abi-attrs`，契约在 `z-spec.md` §4.1。修法没了，但跨调用转发还剩两个真实来源，各自有账：
跨 `-M` 的内联可见性（下一节）、循环多入口（上表，LICM 要先有 natural loop 才有用武之地）。

### 1.2 局部放置：把“地址发布即进帧”换成逃逸/别名判据（open，重构）

**状态**：open（用户裁定 2026-11-04：def-use 分析重构为支持指针逃逸分析，`&x`、`x[start..end]` 这类
派生地址都要跟进，只有**真正跨过挂起点**的访问才进帧）。不影响正确性：当前判据只是保守。

**现状与代价**（测量口径 2026-11-04，`./work/run-tests.sh` 全量 631 例，`z_lowering` 日志）：
`alloc-placement: total=460 stack=53 frame=407`，其中因 `address_outlives_run` 进帧 **93 行 / 77 例** —— 这就是本项的目标面。
判据目前以“提到 local 的那条指令”为单位：`localUseIsPlainAccess` 只认 `load`、写自己的 `store`、`dbg_*`，
其余一律算发布。于是“取了地址、但派生使用都在同一段内”的局部也被提进帧：`x[i]`、`x[start..end]`、
`&x.field`（`ptr_elem_ptr` / `slice_elem_ptr` / `ptr_add` / `struct_field_ptr` …）、一层 `@ptrCast`/`@alignCast`、
`@intFromPtr` 往返，以及 `@spawn(..., .{&x})` 这种把地址交给 drive 的实参（实参元组是
`aggregate_init` → `struct_field_val` → 实参槽，没有任何一条提到 local 的指令能看出目的地，见 spec §3.1 第 ④ 条）。

**目标判据**：对每个 `alloc` 建一张**存储访问**表 —— 从 alloc 出发沿可追踪的派生（指针运算、字段、切片、
cast、整数往返、optional 包装、元组构造与取字段）收集“真正读写该存储”的指令（`load`、`store`、atomic；
把地址交给未知 callee 属另一类），再对**这些访问**跑段判据与环回携带判据：同段且不被环回携带 ⇒ 留栈；
有访问落在别的段或被环回携带 ⇒ 进帧。即进帧的唯一理由是“**存储的访问**真的跨了 `@yield`/`zcall`”，
而不是“地址被提过一次”。这也把 drive 实参的语义（spec §6.7 第 8 条：只在该次 drive 内有效）与放置对齐，
前提是链可追。

**必须保留的保守边界**（追不到 ⇒ 进帧，这是防静默错值的唯一保障）：普通调用实参（callee 可能存下指针，
无过程间分析）、写进全局或别的存储（无内存别名分析）、`return` 出去的地址、`asm`、atomic 家族、
走查读不懂的操作数（`unmodeled_operands`）、漏报的引用（`missed_ref`）。这几种形状就是今天
`address_outlives_run` 里除“可追踪派生”之外剩下的部分，动工前先量出来。

**验收**：
1. 同段派生使用留栈：`p = &x[i]` / `&x.field` / `x[a..b]` 只在定义段内用 ⇒ `alloc-placement` 报 `stack=1`（形状钉）。
2. 跨段派生使用仍正确：`p = &x[i]; @yield(); p.*` ⇒ 进帧且读到帧槽里的值（值断言）。
3. `tests/frame-addr-taken-cross-suspend.zig` 四形状仍绿：裸指针走段判据，其余三种走保守边界。
4. drive 实参：`@spawn(alloc, f, .{&x})` 且子任务只在本次 drive 内读 ⇒ 留栈；后续 run 再读是 UB，不写断言。
5. 帧字节：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` + `work/tools/instruments/frame-bytes.py`，
   在 `docs/perf-baseline.md` 追一行；`allocs`/`stack` 读数同时记在本条目。
6. `docs/z-spec.md` §3.1 第 ④ 条按新判据重写（`address_outlives_run` 的名字与语义同时收敛）。

**回归钉**：新增 `tests/local-derived-address-same-segment.zig`（留栈 + 值对）与
`tests/local-derived-address-cross-segment.zig`（进帧 + 值对）；放置读数用 `alloc-placement` 计数复核。

**非目标**：过程间分析（“普通调用返回了该指针”仍按逃逸处理）、内存别名分析（写进全局再读仍是保守进帧）、
把段判据推广到“所有逃逸形状”的正式证明（本仓的判据是工程保守，不是形式化健全性证明）。

### 1.3 序言无条件 load 全部用户形参（open，优化质量）

**状态**：open（测量口径 2026-11-05，指纹 `1853d5ab`；不影响正确性）。

**症状**：lowered zfn 的序言为每个带槽形参发一条 `load`，而序言在入口 dispatch 之前，所以**每次 drive
都重跑全部形参 load**，哪怕这次 resume 的续点根本不读它们。形状（`late_done`：`k` 只在循环三次挂起之后的
done 路读）：

```zig
zfn late_done(k: u32) u32 {
    var a: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        _ = @yield();
        a +%= i;
    }
    return a +% k;
}
```

优化前 IR（`--verbose-llvm-ir`；帧 `{ i8, [3 x i8], i32, i32, i32 }` = `pc` / 填充 / `k` / `a` / `i`）：

```llvm
%4 = getelementptr inbounds { i8, [3 x i8], i32, i32, i32 }, ptr %1, i32 0, i32 2  ; k 的槽
%5 = load i32, ptr %4, align 4       ; 序言：dispatch 之前
%8 = load i8, ptr %3, align 1        ; pc
switch i8 %8, label %Default [ ... ]
...
ZLabel9:                             ; done 路：%5 的唯一读者
  %17 = add i32 %16, %5
```

优化后（`-femit-llvm-ir`，`-OReleaseFast`）**位置不变**：`%4 = load i32, ptr %3` 仍在 `Entry`，`%4` 只在
`ZLabel9` 读。该任务 4 次 drive（spawn 首驱 ＋ 3 次 resume），这条 load 执行 4 次、被读 1 次。

**不是“LLVM 会收掉”**：同一探针里恢复与否取决于形状，实测三档——

| 形状 | `k` 的读者 | 优化后 IR 里的形参 load |
|---|---|---|
| `late_done`（上面这个） | 只在循环退出的 done 路 | 留在 `Entry`，每次 drive 一条 |
| `both_mut`（`var a = k;` ＋ 挂起 ＋ `a +%= k`） | 挂起两侧 | 留在 `Entry`，两侧复用，无冗余 |
| `sparse_read`（`a +%= k *% i` 每轮读，每四轮挂起一次） | 循环内 | 留在 `Entry`，被循环复用 ⇒ **一次 drive 一条** |

所以“把 load 挪到读者旁边”只对第一档是收益；第二档持平（两个 drive 各一条、各用一次）；对第三档
是**回退**：循环内的 per-use load 每轮执行一次，而含挂起的循环报不到 natural loop（本文件 §1 的同组
条目），LICM 提不出来。`sparse_read` 形状因此从“每次 drive 一条、共 3 条”变成“每轮一条、共 8 条”
（3 次 drive 的循环轮数分别 4/4/0）。

**机理**：`BodyPrologue.rewriteStorage` 对每个 `.arg` 发一对 `field_ptr` + `load`，再用 `redirectUses`
把全函数对该 `.arg` 的引用换成这条 load。一条 load 是必需的（AIR 操作数是值，`field_ptr` 不能顶替值位），
但它被放在序言，是因为要用一条定义支配所有读者；序言是唯一“在 dispatch 之前”的位置，执行频率因此被抬到
“每次 drive”。

**修法**：按**读者位置**分档，而不是一律挪走。

1. 形参的读者**都在循环外** ⇒ 每条读者发一条 load（`loadRedirect` ＋ `loads_by_user`，`emitBody` 的
   成员钩子在该读者之前把它落下；容器读、调用结果读、resume 值读都走这条路）。序言只留 `field_ptr`。
   收益 = 读者不在本次 resume 的段里就不付。
2. 有读者**在循环内** ⇒ 保持今天的序言 load（循环外的定义，循环里复用）。要更省就把它下沉到包住全部
   循环内读者的最外层循环头，但那要先解决“含挂起的循环不是 natural loop”，属 §1 的同组条目。
3. “每段一条 load”不可行：段的边界不是支配边界（回边把后段跳回前段），段首不支配段内全部指令。
   只有“读者旁边”和“循环外的定义”这两个落点是构造上安全的。

必须先改的守卫：`redirectUses` 现在顺带证明“体里不再留 `.arg` 引用”（`missed_ref` 通道）；改成按读者
重写后，这条证明由“users 索引覆盖每个会被发射的读者”＋`checkEmittedBody` 的可见性检查共同承担
（`.arg` 不在体内 ⇒ 其读被判为不可见）。覆盖是完整的：`order_walk` 把 cleanup body 也走一遍，所以
`defer` 体里的读者同样会被 `placeReads`/`loadRedirect` 承担；不在任何 body 里的指令不再被重写，
而 `setMainBody` 已经把函数体换成发射列表，那些指令本来就不会进函数。诊断族会从 `missed_ref`
变成 `dominance`，先改门/工具再改代码。`zcall` 实参副本走 `call_site_of[...].user_args`：
`loadRedirect` 已带 `relinkSiteArgs`，逐读者重写会保住它。单值形参没有 `.arg`（Sema 已换成常量），
不在本项内。

**验收**：

1. 门（pre-opt IR）：`late_done` 形状的形参 load 不在序言块、在其读者所在块；`sparse_read` 形状仍只有
   一条 load 且在循环外；正控 = `both_mut`（两侧读者各一条，或一条在支配两者的位置）。
2. 优化后 IR：`late_done` 的 `Entry` 不再有形参读；`sparse_read` 的循环体内无形参 load。
3. AIR/IR 体积：`docs/perf-baseline.md` 追一行 `zfn_insts`（形状矩阵口径）；帧字节不变（load 不进帧）。
4. 计时：`work/suites/run-coroutine-cost.sh` 的 `bench-resume` 形状不得变慢；噪声内不显著才算收益成立。
5. 全量矩阵 ＋ `gates.sh`。

**回归钉**：`tests/` 新增值断言用例（`late_done` 与 `sparse_read` 两个形状，断言结果）；IR 钉子 = 上面
的门。

**非目标**：loop-aware 放置/提升（与“循环内挂起让 loop 多入口”同根）；`noalias`/TBAA（已判不做）；
形参在帧里的布局与 ABI；`@spawn`/`zcall` 的形参传递（已固定为帧槽）。

**诚实边界**：读数是指令级的（冗余执行的 load），没有给出墙上时钟收益。单条 L1 load 相对一次 resume
（~1.1 ns）是同量级里最小的一档；收益先在 `bench-resume` 上量，再决定是否值得改 AIR 形状。

**复现**：§4 的优化面取证命令 ＋ 上面的形状（两个形状都要跑：一个量收益，一个量回退）。

### 1.4 loop-switch 的 `switch_dispatch` 作为投递目的地（open，优化质量）

**状态**：open（2026-11-05 探针记录；不影响正确性）。与操作数的 stack 放置独立：本项只去掉
`switch_dispatch` 把同一值再搬一次的多余存储，并检查 resume value 的 direct 档。

**症状一（zcall 结果）**：`continue :sw (zcall foo())` 的唯一读者是 `switch_dispatch`，但
`collectSites` 的 direct-delivery 过滤器只认 `br` / `ret` / `store`，不认 `switch_dispatch`。于是
zcall 结果拿一个 caller-side call-result 槽，`switch_dispatch` 再从该槽 load 后 store 进
loop-switch 槽：

```text
子任务写 call-result 槽 → 父任务 load → store 进 loop-switch 槽 → head load
```

`tests/switch-continue-call-result-operand.zig` 的 pre-opt IR 是 `%7`（call-result alloca）与
`%8`（loop-switch alloca），`%27 = load %7; store %28, %8`。多出的 load/store 只在“结果已在同一次
drive 到达”的形状里存在；若结果跨进一步挂起，call-result 仍需 frame，不能 direct。

**症状二（resume value）**：`continue :sw @yield()` 目前 **不是 direct**：实测
`resume-value-placement: total=1 direct=0 frame=1`，loop-switch 仍是 `stack=1`。`@yield()` 的
resume value 被 `switch_dispatch` 读取，但 `zInstReadsStayInRun` 对该 reader 返回 false，于是发射
resume value save 到 frame，`switch_dispatch` 从 frame load 后 store 进 loop-switch 槽。按语义它发生在
yield 之后的同一次 drive，direct 才是安全的；这里先定位是段比较还是 `switch_dispatch` replacement
block 的落点造成的保守判定。

**修法**：

1. `collectSites` 的 consumer 过滤加 `.switch_dispatch`（读 `.br.operand`，目标 `.br.block_inst`）；
   `CallResultTarget` 加 `.switch_dispatch` 变体；`directDeliveryOk` 要求子结果类型与 loop-switch
   操作数类型一致；`deliveryPtr` 返回该 switch 的 `loop_switch_stack` alloca；`emitSwitchDispatch`
   在 direct 时只发 `z_br head`（照 `dropped_store` 的做法记一个 dropped marker）。
2. resume value：让 `switch_dispatch` 这个 reader 落到 yield 之后的 segment（修 body/order walk 的
   落点，或在 `zInstReadsStayInRun` 里按 `switch_dispatch` 的赢家单独判断）；只有 reader 在 resumed
   run 时才 direct。
3. 两者都只在“本次 drive 写、本次 drive 读”时成立；跨进一步挂起时 call-result/resume value 仍走
   frame，loop-switch 槽仍是 stack。

**验收**：

1. `continue :sw (zcall foo())` 的 pre-opt IR 不再有 call-result 槽到 loop-switch 槽的 load/store 对；
   child 的 result pointer 直接是 loop-switch alloca。
2. `continue :sw @yield()` 的 `resume-value-placement` 变成 `direct=1`，IR 里 `switch_dispatch` 直接
   从 task payload 读；中间再挂起一次时仍回 `frame=1`。
3. `tests/switch-continue-call-result-operand.zig` 全绿；新增两个值断言钉子（zcall direct、resume
   direct）及其“跨进一步挂起仍 frame”的对照。
4. `loop-switch-placement` 仍 `total=stack`、`frame=0`；`call-result-placement` 的计数按 direct 变化；
   门 `placement-reach` / `log-schema` 同步。
5. 全量矩阵 ＋ `gates.sh`。

**非目标**：把 loop-switch 槽改成 frame；把 `switch_dispatch` 改成普通 store（它仍是 terminator，
必须保留跳回 head 的语义）；过程间/别名分析。

## 2. 跨 `-M` module 的 `zcall` 不内联（open，待裁定）

**状态**：open（2026-10-29 探针记录；当前构建的行为，不是 z lowering 的语义）。

| 项 | 内容 |
|---|---|
| 症状 | 同一 Zig module 内（同 root 下的 `@import`），`zcall` 的 lowered zfn 可被内联、链可折叠成一个函数；用 `-Mdep` 分模块时，优化后 IR 仍保留 `call fastcc i1 @dep.leaf`，尽管 `dep.leaf` 与 caller 都在最终 module 里且是 `internal fastcc`、无 `noinline`。 |
| 机制 | 不在 `zcall` lowering 里：pass 发的就是直接调用。差异出在 module 边界与内联时机；本次只确认了现象，机制未定案。 |
| 影响 | 依赖 `zcall` 链折叠的热路径，跨 package/module 边界时掉出该假设。不是错码。 |
| 修法 | 先定案“为什么这个构建里 LLVM 不跨 module 内联”，再决定是否给 `zcall` 边加内联提示；后者要跟代码膨胀一起权衡。exported zfn 的形状也未测。 |
| 验收 | 跨 `-M` 的两个模块在优化构建下二选一：call 消失，或保留 call 且给出机制结论。 |
| 回归钉 | 暂无（形状与命令写在下面的“形状与复现”；永久钉子需要一个能传 `-Mdep` 的运行器） |
| 非目标 | 同 module 内联（已成立：`tests/zcall-result-placement.zig` 的优化后 IR 里 `multi_yield` 被完全内联）。 |

**形状与复现**（两个模块，一个 `zcall` 边）：

```zig
// dep.zig
pub zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}

// root.zig
zfn comp(v: u32) u32 {
    const a = zcall dep.leaf(v);
    return a + 1;
}
```

```bash
./zig build-exe --dep dep -Mroot=root.zig -Mdep=dep.zig -OReleaseFast \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/cross.opt.ll -fno-emit-bin
# 对照：把 root.zig 的 @import 改成同一 module 的 @import("dep.zig")
```

读法：`cross.opt.ll` 里仍有 `define internal fastcc i1 @dep.leaf` 与 `call fastcc i1 @dep.leaf`；改成同一
module 后两者都消失。两个版本在优化前都是 `internal fastcc`、无 `noinline`，所以差异来自 module 边界/
内联时机，不是 `zcall` 的调用形状。

## 3. 头尺寸：`alloc_align` 收窄到 `u16`（open，spec 决定）

**状态**：open（待裁定；读数口径 2026-11-05，指纹 `1853d5ab`，语料 633 例 / 1,091 帧）。不影响正确性。

**现状**：`@Task()` 头的字段表在 `z-spec.md` §1/§2，`lib/std/ztask.zig` 的 `alloc_align` 是 `u32`。头尺寸台阶
（`tests-probe/coroutine-cost/` 的 `head-result-*`、`task-sizes`）：`void` 24 / `u32` 32 / `u64` 40 / 切片 48；
本语料 1,026/1,091 帧（94%）在 32 B 这一档，32 B 头里有 10 B 是 padding（union 内 3 B ＋ 尾部 7 B）。

**提案（只改一处）**：`alloc_align: u16`。Zig 的自动布局会重排字段，所以 `canceling` **不需要**前移：
模拟布局（`head-layout-proposal.zig`）的三种写法尺寸一致 —— `void` 16 / `u32` 24 / `u64` 32。
`A` 一定是 2 的幂，`u16` 能表示的最大值是 32768；`A > 32768` 需要在 `@spawn` 点编译期拒绝（`A` 在
lowering 时已知）。超过这个值的帧实测已是很不划算的布局（64 KiB 对齐的 `u32` 局部量 ⇒ 每任务 192 KiB，
`head-align-cap.zig`），正常帧的 `A` 是 1–64。

**收益（语料折算；口径见 `perf-baseline.md` §2.14）**：「头＋帧」请求字节 **46.76 → 38.76**；按分配器
size-class 取整后，二次幂（`smp_allocator`/`DebugAllocator`）**70.83 → 52.33（−18.5 B，−26%）**，
glibc `max(32, align16(n+8))` **60.04 → 54.64（−5.4 B，−9%）**。收益集中在 minimal 任务掉一个类，不是
每个任务都省 26%；单线程事件循环的目标口径下 glibc 是主线，所以 **spec 成本按 5.4 B 评估**，换 smp 才是 18.5 B。

**代价**：`TaskHead.resolve` 的期望类型、`z-spec.md` §1/§2 的字段表、`tests/task-head-layout.zig`
（`void` 24→16）都要跟；`spawn-align-request.zig`/`frame-align-zero-sized-cross.zig` 在 u16 下仍成立
（字段当 `usize` 用时自动扩展）。需要一条编译期拒绝路径（`A > 32768`，比运行期 `@intCast` 陷阱诚实）。

**已评估的替代**：`u8` log2（同样 16/24/32、无上限，但每次 resume/free 多一条 `shl`，字段语义从字节变
log2）；`u32` ＋ cancel 高位（不省 `void` 的 8 B，且每次读多一条 `and`）。两者都不推荐。

**裁定要回答的两件事**：① 做不做；② 做的话 cap 选 `u16` ＋ 编译期拒绝，还是 `u8` log2。

**验收**（裁定为“做”时）：`TaskHead.resolve` 与 `z-spec.md` §1/§2 的字段表同步；`tests/task-head-layout.zig`
（`void` 24→16）；补 `u32`/`u64`/`ctx` 台阶的钉子（现在只有 `void` 24 B，语料 94% 是 `u32`）；`A > 32768`
的编译期拒绝钉子；语料重跑 `perf-baseline.md` §2.14 的同一仪器；全量矩阵 ＋ `gates.sh`。

**复现**：`python3 work/tools/instruments/corpus-footprint.py`（默认取最新 `run-tests-*`，需要带
`--debug-log z_lowering` 的那次运行）；布局模拟 `./work/suites/run-coroutine-cost.sh head-layout head-align-cap`。

**诚实边界**：投影来自 `head-layout-proposal.zig` 的普通 struct 模拟（与 `@Task()` 同字段序），不是已实现的
布局；`corpus-footprint.py` 按 `Result` 推头（`head_for`，误差约 ±2 B）。真做时按同一仪器重测。

## 4. 复现命令


```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（现为空）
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

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `31652f30a1bf35ccbbc573fba07f243aa0a24756ac4fa3723282511a3c877bf5`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-05，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` 全量 **634/634 PASS**（同一次运行带 `ZIG_CO_ZFLAGS="--debug-log z_lowering"`，
`perf-baseline.md` §2.15 的读数出自这里）；`./work/run-reject.sh` **81/81 REJECT**；
`./work/gates.sh` **35/35 pass / 0 red / 0 skip**。

语料 **634 例**。优化模式（本指纹未复跑全量；只跑了 loop-switch／switch-continue／zst-loop-switch／
zfn-branch-hint 子集，`-OReleaseSafe` **23/23**、`-OReleaseFast` **23/23**；全量 Release* **不隐含通过**）：
`-OReleaseSmall` 未跑。

§1 的 `lost`/语料读数与 `perf-baseline.md` §2.14 仍按 `1853d5ab` 的口径标注；本轮没有复跑 loop census，
引用时按那两个指纹读，不当作本指纹读数。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。

## 6. 文档读数待重测

`docs/fork-divergence.md` 的代码面数字（文件数 / ± 行 / 占比）是 **2026-10-30、pin `e4cbd752`** 的读数；
本轮实测同一命令已是 **41 文件 / +4,169 / −193**（其中只有 144 行来自 hidden-param 属性这一批，其余是那次读数
之后已合入的改动）。该文已经声明时点与 pin，所以不算失真，但下次里程碑收口时应按文中给的同一命令
（`git --git-dir=.git-upstream --work-tree=. diff --numstat 0.15.2 -- $UP …`，先核对 pin）**整段重测替换**，
而不是只把总数改一个数。
