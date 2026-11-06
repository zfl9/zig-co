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

**状态**：open（2026-11-06 实现落地；Debug 全量与门已过，全量 Release* 待复跑；不影响正确性）。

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

**这条 load 已经是 SSA 定义**：`%5` 就是支配 `%17` 的 SSA 值，`redirectUses` 已把体内所有使用指向它。
本项不是“把 load 变成 SSA”，而是把这个定义的**位置**从序言下沉到读者。原生 Zig `fn` 的形参也是 `.arg`
值；zfn 的 user `.arg` 在 lowered ABI 里不是运行期参数（`Task.entry` 恒为 `(task, frame, result)`，
`airArg` 对 user arg 返回 `undef`），它的运行期载体只能是帧槽。

**跨 drive 的 SSA 值不存在**：一次 drive 是一次普通调用，SSA 值止于 `ret`；driver 只有
`task`/`frame`/`result`，不知道 user 参数的个数与类型，无法在下次 drive 用寄存器重传。能跨 drive 的只有
内存。因此一个在多个 drive 都要读的形参，每次 drive 至少要有一条 load；“一次 drive 一条”是下界，优化
空间只在“不读的 drive 不付”。

**形参写一次不变量**：param slot 的唯一写者是调用者的 `emitSpawnFrame`/`emitChildCall`，在首次 drive
之前写一次；callee 内没有任何源码可表达的写。源码里的 `&param` 由 `Sema.analyzeRef` 建
**局部 `alloc`** 并 store 副本，用户拿不到帧槽地址。因此 callee 对 param slot 只读。这条不变量已经是
今天序言 load 的正确性前提（若能写，序言那条 SSA 值会 stale），不是本优化新增的前提；把这条写进
`BodyPrologue`/`emitParamLoad` 的注释，并用 IR 门断言 callee 的 params 组没有 store。

**不是“LLVM 会收掉”**：同一探针里恢复与否取决于形状，实测三档——

| 形状 | `k` 的读者 | 优化后 IR 里的形参 load |
|---|---|---|
| `late_done`（上面这个） | 只在循环退出的 done 路 | 留在 `Entry`，每次 drive 一条 |
| `both_mut`（`var a = k;` ＋ 挂起 ＋ `a +%= k`） | 挂起两侧 | 留在 `Entry`，两侧复用，无冗余 |
| `sparse_read`（`a +%= k *% i` 每轮读，每四轮挂起一次） | 循环内 | 留在 `Entry`，被循环复用 ⇒ **一次 drive 一条** |

所以“把 load 挪到读者旁边”只对第一档是收益；第二档持平（两个 drive 各一条、各用一次）；对第三档
是**回退**：循环内的 per-use load 每轮执行一次，而含挂起的循环报不到 natural loop（本文件 §1 的同组
条目），LICM 提不出来。`sparse_read` 形状因此从“每次 drive 一条、共 3 条”变成“每轮一条、共 8 条”
（3 次 drive 的循环轮数分别 4/4/0）。LLVM 的 `sink` pass 也替不了：对 `late_done` 的
`--verbose-llvm-ir` 产物跑 `opt-20 -passes='function(simplifycfg,instcombine,sink)'`，load 仍留在
`Entry`；只有更简单的单路径形状会沉。pass 必须自己决定放置。

**机理**：`BodyPrologue.rewriteStorage` 对每个 `.arg` 发一对 `field_ptr` + `load`，再用 `redirectUses`
把全函数对该 `.arg` 的引用换成这条 load。一条 load 是必需的（AIR 操作数是值，`field_ptr` 不能顶替值位），
但它被放在序言，是因为要用一条定义支配所有读者；序言是唯一“在 dispatch 之前”的位置，执行频率因此被抬到
“每次 drive”。

**修法**：按**读者位置**分档，而不是一律挪走。

1. 形参的读者**都在循环外** ⇒ 每条读者发一条 load（`loadRedirect` ＋ `loads_by_user`，`emitBody` 的
   成员钩子在该读者之前把它落下；容器读、调用结果读、resume 值读都走这条路）。序言只留 `field_ptr`。
   收益 = 读者不在本次 resume 的段里就不付。
2. 有读者**在循环内** ⇒ 保持今天的序言 load（循环外的定义，循环里复用）。不能把 load 放到循环头：
   头在回边里，load 会按迭代执行；含挂起的循环有多个 drive 入口时，唯一在环外且支配全部 reader 的位置
   就是序言。要更省只有单入口环（读者只从一个 continuation 到达）的 continuation/preheader，见下。
3. “每段一条 load”不可行：段的边界不是支配边界（回边把后段跳回前段），段首不支配段内全部指令。
   只有“读者旁边”和“循环外的定义”这两个落点是构造上安全的。

**“循环内”按回边判，不只看 `.loop`**：`loop_switch_br` 的 case body 通过 `switch_dispatch` 跳回
head；它不在 `.loop` 里时 `BodyTree.enclosing_loop` 为 null，若按“非 `.loop` 就沉”，load 会变成每次
dispatch 一条。cleanup body 的 `loop_depth` 记 0、`owner` 为空，但它发射在 owning zcall site 处；site
在循环内时 cleanup 体每轮执行，必须先按 `cleanup_ranges`/`cleanup_owners` 找到 site 再判。判定从
reader 的 body 沿 owner 链上爬：`enclosing_loop != null` 或祖先 owner 为 `.loop_switch_br` ⇒ 环内；
cleanup 先解析 owner。lowered-try 的 stand-in 没有 `body_of`，反查 `plan.try_lowered` 找 try 的
body，或保守当环内。

**可选增量**：若某个环的全部 reader 只能从一个 continuation 到达（label 0 到不了，例如
`@yield(); while (...) { use k; }`），把 load 放在该 continuation/preheader 是合法的，一次 drive
一条，省掉首个 drive 的那条。它不是第 3 条的“段首放置”：依据是支配该环全部 reader 的唯一 drive-entry
root，不是段边界。先量语料面，收益成立再做。

**落点**：`rewriteStorage` 按 `params.user_param_insts` 的顺序取槽号
（`z_frame_field_param_base + index`），不要再用 `main` 里的 `.arg` 计数。无环 reader ⇒ 只发
`field_ptr`，每个 reader `loadRedirect`；有环 reader ⇒ 保持 `emitParamLoad` + `redirectUses`。
一个 reader 都没有的形参不发任何 material，但帧槽保留（caller 仍按 `paramNeedsSlot` 写）。
`dbg_var_val`/`dbg_var_ptr` 与不在任何 body 的 superseded 指令不算 reader。user `.arg` 仍留在
`emitted_body`：LLVM 后端 `airArg` 按 AIR `.arg` 的出现顺序推进参数序数，并把 leading user 位置返回
`undef`；删掉它们会把 hidden triple 挤到 user 位置（已用 `late_done`/`sparse_read` 复现 frame 读到
task 指针）。保留的 `.arg` 没有消费者，所有读由上面的 reader 集重定向；`buildUsersIndex` 的覆盖和
`redirectRead` 的失败通道负责漏改。

必须先改的守卫：`redirectUses` 现在顺带证明“体里不再留 `.arg` 引用”（`missed_ref` 通道）；改成按读者
重写后，这条证明由“users 索引覆盖每个会被发射的读者”＋`redirectRead` 的失败通道承担。覆盖是完整的：
`order_walk` 把 cleanup body 也走一遍，所以 `defer` 体里的读者同样会被 `placeReads`/`loadRedirect`
承担；不在任何 body 里的指令不再被重写，而 `setMainBody` 已经把函数体换成发射列表，那些指令本来就
不会进函数。user `.arg` 保留为 ABI 序数占位，不再靠“不可见定义”抓漏改。`zcall` 实参副本走
`call_site_of[...].user_args`：`loadRedirect` 已带 `relinkSiteArgs`，逐读者重写会保住它。单值形参没有
`.arg`（Sema 已换成常量），不在本项内。

**验收**：

1. 门（pre-opt IR）：`late_done` 形状的形参 load 不在序言块、在其读者所在块；`sparse_read` 形状仍只有
   一条 load 且在循环外；正控 = `both_mut`（两侧读者各一条，或一条在支配两者的位置）。
2. 优化后 IR：`late_done` 的 `Entry` 不再有形参读；`sparse_read` 的循环体内无形参 load。
3. AIR/IR 体积：`docs/perf-baseline.md` 追一行 `zfn_insts`（形状矩阵口径）；帧字节不变（load 不进帧）。
4. 计时：`work/suites/run-coroutine-cost.sh` 的 `bench-resume` 形状不得变慢；噪声内不显著才算收益成立。
5. 全量矩阵 ＋ `gates.sh`。

**落地顺序**：先改门/工具（`missed_ref` → `dominance` 的消费面、三形状 IR 门），再改
`rewriteStorage` 的第 1/2 条与上面两条环判定；三形状验收＋`bench-resume`＋`zfn_insts` 读数；
最后按语料决定是否做可选增量。

**回归钉**：`tests/` 新增值断言用例（`late_done` 与 `sparse_read` 两个形状，断言结果）；IR 钉子 = 上面
的放置门 ＋ 一个钉住写一次不变量的门（callee 对 params 组没有 store）。

**非目标**：loop-aware 放置/提升（与“循环内挂起让 loop 多入口”同根）；`noalias`/TBAA（已判不做）；
形参在帧里的布局与 ABI；`@spawn`/`zcall` 的形参传递（已固定为帧槽）。`!invariant.load` 不成立
（调用者在 setup 写过帧槽；该 metadata 要求执行期间从未被写，用了会 miscompile）；`readonly` 帧参数
不成立（callee 写 `pc`/locals/spills；拆独立 `*const params` 参数是 ABI 改动，收益不成立）。
drive ABI 增加 user 参数或首驱专用签名只省首驱，且要双形状；`byval`/`preallocated` 只是给同一块帧加
拷贝或改 ABI，不做。把 `.arg` 原地改成 `.load` 位置不变，且 emitter 要跳过已发射的 load（否则落在
body 0、被 resume 绕过），属清理项，不属本项。删除未读形参的帧槽要同时改 caller 的写与 published
layout，不做。按 body 首合并 load 不做：body 内的 reader 可能分处不同分支臂，首 reader 不支配另一臂；
段首不是支配边界。

**诚实边界**：读数是指令级的（冗余执行的 load），没有给出墙上时钟收益。单条 L1 load 相对一次 resume
（~1.1 ns）是同量级里最小的一档；收益先在 `bench-resume` 上量，再决定是否值得改 AIR 形状。per-reader
的静态 load 数等于 reader 数（LLVM GVN 只合并同块重复），AIR/IR 体积用 `zfn_insts` 量。

**复现**：§4 的优化面取证命令 ＋ 上面的形状（两个形状都要跑：一个量收益，一个量回退）。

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

> 原 §3（任务头 `alloc_align` 收窄到 u16）已关闭：判词与钉子见 `closed-issues.md`，读数见
> `perf-baseline.md` §2.18。编号保留空位，现有 §4/§5 的引用不漂移。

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

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `0f69431bd1352a00861d58e45c9c1cacb4e9655118bb679fbd81549285d49bdf`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-06，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` **651/651 PASS**；`./work/run-reject.sh` **98/98 REJECT**；
`./work/gates.sh` **36/36 pass / 0 red / 0 skip**。**全量 Release\* 未在本指纹复跑**；
上一轮 `a75b0303` 的 `-OReleaseSafe`/`-OReleaseFast` 子集是 **36/36**，全量 Release\* 不隐含通过，
`-OReleaseSmall` 未跑。

语料 **651 例**；reject 语料 **98 例**（上一轮新增 `rej-zfn-return-empty-error-set.zig`、
`rej-ztask-{result,resume-arg}-empty-error-set.zig`：结果位置的无值类型改按语义属性判，`error{}` 与
`noreturn` 同族拒绝，判词见 `closed-issues.md`）。本轮形参 load 放置新增
`tests/zfn-param-{late-done,sparse-read,loop-switch,both-mut}.zig` 与 IR 门 `zfn-param-load`；
Release* 只补跑 `zfn-param` 子集（RF 28/28、RS 17/17），全量 Release* 不隐含通过。
优化模式在上一轮 `a75b0303` 未复跑全量；按值的存储与
生命周期这一类补了 loop-switch／switch-continue／resume-value／zcall-result／zcall-try／value-container／
zcall-param 一组加新增用例：`-OReleaseSafe` **36/36**、`-OReleaseFast` **36/36**；全量 Release*
**不隐含通过**；`-OReleaseSmall` 未跑。

§1 的 `lost`/语料读数与 `perf-baseline.md` §2.14 仍按 `1853d5ab` 的口径标注；本轮没有复跑 loop census，
引用时按那两个指纹读，不当作本指纹读数。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。

## 6. 无值字段的读取让 codegen 崩（open，上游缺口；本仓只记账，不修）

**状态**：open（2026-11-06 记录）。这是**编译器崩溃**，根因在上游「AIR body 必须以 terminator 收尾」
的契约，与 z 语义无关。本仓的**结果位置**已按语义谓词拒掉无值类型（`closed-issues.md` 的「结果位置的
无值类型」），所以 `Result = error{}` 走不到这里；仍能被接受的只剩**聚合内部**含无值字段的形状。

**症状**（纯 Zig，不需要任何 z 原语）：

```zig
const State = union(enum) { spawning, done: error{} };
var s: State = .spawning;
s = .{ .done = undefined };
switch (s) {
    .done => |v| _ = v,
    else => {},
}   // 编译期 panic：reached unreachable code
```

z 侧的同一形状：`ZTaskContext.Result = struct { e: error{} }` 通过声明检查（判据只看声明的类型本身，
不看字段），`switch (t.state) { .done => |v| _ = v.e, ... }` 在 `src/codegen/llvm.zig` 的 `genBody`
尾部 `unreachable` 上 panic。

**机理**（两半缺一不崩）：

1. Sema：该读的类型被判为「永不返回」（`Type.isNoReturn`，对零成员错误集为真），
   `SwitchProngAnalysis.analyzeProngRuntime` 因此**在发射该 prong 的 terminator 之前返回**，prong 的
   body 里只剩那条 `struct_field_val`。
2. codegen：那条读没有读者（`_ = v` 不构成使用），`genBody` 按 liveness 跳过它（它不在
   `Air.mustLower` 的标签表里）⇒ 该 body 一条 terminator 都没有 ⇒ 落到 `genBody` 尾部的
   `unreachable`——那是「每个 AIR body 都以 terminator 收尾」的内部不变式。

**修法（上游）**：让「类型为 `noreturn` 的读」自己承担终止符，而不是指望下一条指令补上。首选 codegen：
被跳过或降成 `.none` 的指令其类型 `isNoReturn` 时发 `unreach` 并结束该 body；等价地在 Sema 的 prong
早退处补一条 `unreach`。任一落地都顺带修掉纯 Zig 的同一形状。

**验收（真要修时）**：纯 Zig 的上面那段与 z 侧 `Result = struct { e: error{} }` 二选一——编译成功
（运行期读到即 `unreachable`）或干净拒绝，不得 panic；`tests/` 补值断言或 `tests-reject/` 补注解。

**非目标**：本仓不为它改 codegen 的终止契约或 Sema 的 prong 早退——这是上游的通用缺口，修它属于上游
那一侧的账。本仓的判据面（zfn 返回值、`Result`、`ResumeArg`）已经收口，不再为了这个缺口扩大拒绝面去
递归检查聚合字段。

**复现**：把上面那段纯 Zig 存成文件，`./zig build-exe <file>`（cache 走 `work/cache/local`，
global 走共享的 `work/cache/global`）。
