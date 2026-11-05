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

### 1.4 loop-switch 操作数一律进 frame（open，优化质量）

**状态**：open（2026-11-05 复核；不影响正确性）。与 §1.2、§1.3 同属“没有证明就进帧”的保守放置。

**症状**：`SlotLayout.init` 对每个非零宽 `loop_switch_br` 操作数直接 `frame.appendLocalSlot`，所以
`loop-switch-placement` 永远是 `frame=total`，没有 stack 路径。历史全量读数（2026-10-27，631 例）是
15 个操作数 / 15 个 frame（见 `docs/discussions/2026-10-26-alloc-promotion-on-demand.md` §6.5）；本轮
`switch-continue` 12 例子集也仍是每个事件 `frame=total`。操作数多为 1–4 B，单看字节不大，但会白占
`frame.locals`，并让 `frame-bytes` 的 locals 读数偏高。

**机理**：loop-switch 槽只在两处访问：

- head：把初始操作数 store 进槽，紧接着 load 出来比较；
- 每个 `switch_dispatch`：store 下一个操作数，然后跳回 head，head 立即 load。

每次 store 到对应 load 之间没有挂起点。resume 的 entry dispatch 直接跳到 yield 后的 continuation，
不会回到 head；continuation 里的 `switch_dispatch` 先 store、再跳 head，head load 仍在同一个 run。
entry-zone alloca 每次 drive 都在 entry dispatch 之前重跑，所以 continuation 用的是本 drive 的新
alloca，不是上一次 drive 的旧栈地址。

因此当前证据指向：**所有**非零宽 loop-switch 槽都可以用 entry-zone stack alloca。它不是“有些操作数
跨挂起、有些没有”的分档问题；至少应先尝试全栈，再谈按形状分档。这里不能套用普通值的“读者是否跨
挂起”判据：槽的读者只有 head load，而 store→head-load 是构造上相邻的。

**修法**：

1. 在 `SlotLayout.init` 把 loop-switch 槽从 `appendLocalSlot` 改为 `writer.appendAlloc` ＋
   `emitted_body.append`（与 call-result/value-container 的 stack 放置同路），`loop_switch_ptr`
   指向这个 alloca。
2. `loop-switch-placement` 字段跟着改：可以变成 `total= stack= stack_bytes=`，也可以并入现有 stack
   计数；`frame-bytes.py` 与 `log-schema` 同步。
3. 确保所有 head/dispatch 读写使用本 drive 的 alloca；不要把这个指针跨 drive 保存。

**验收**：

1. `tests/switch-continue-case-suspend.zig`、`tests/switch-continue-*.zig`、`tests/loop-switch*.zig`、
   `tests/zst-loop-switch-*.zig` 全绿；yield 后 re-dispatch 仍进入正确 case。
2. 同轮 `frame-bytes`：`locals` 字节按操作数类型下降；`loop-switch-placement` 不再报 frame（或改报
   stack）。
3. `frame-bytes.py` 对账、`log-schema`、`placement-reach` 通过；事件 schema 若改成 stack，同步
   `check-log-schema.py` 与 `docs/failure-handling.md`。
4. 至少 loop-switch ＋ switch-continue 子集的读数记入本条，确认没有值断言回归。

**回归钉**：现有 `tests/loop-switch*.zig` / `tests/switch-continue-*.zig`；新增
`tests/loop-switch-stack-placement.zig`（或等价探针），钉住 `loop-switch-placement` 的 stack 计数与
运行值。

**非目标**：把 `loop_switch_br` 的比较链改成 master `switch_br`。这是独立的派发形状问题，见 §1.5
的 A；本项只改槽的存储位置。

### 1.5 loop-switch 的 dispatch 仍是比较链（open，优化质量；A 探针）

**状态**：open（2026-11-05 复核；A 探针已开始；本项按用户裁定重新作为优化方向）。普通 `switch_br` 已保留 master
`switch_br`；本项只针对 `loop_switch_br`。与 §1.4 的槽放置是两个独立问题：本项改 dispatch 形状，不改
槽的存储位置。

**症状**：`emitSwitch` 对 `loop_switch_br` 逐 case 发 `icmp` + `z_cond_br`，`switch_dispatch` 变成
`store` + `z_br` 回 head。未优化 IR 是一条 N 项比较链；N 个 case 的 dispatch 最坏 N 次比较，而不是
一次跳表/间接跳转。

**上游形状**：普通函数里的 `loop_switch_br` 由 LLVM backend 的 `airSwitchBr(inst, true)` 预先建立 case
block，并记进 `switch_dispatch_info`；初始 dispatch 与每个 `switch_dispatch` 复用同一组 case block。
稠密、无符号的 int/enum/error set、范围 ≤1024、非 wasm、非 `ReleaseSafe` 时，它手动构造 jump table，
用 `blockaddress` + `indirectbr` 做 O(1) dispatch；否则退回 LLVM `switch` 或 range 条件链。`continue`
复用同一张表，这就是 labeled switch 面向 VM 的 direct-threading 形状。

**当前行为是有意保留**：commit `4688da83` 只把普通 `switch_br` 改成 master switch，明确让
`loop_switch_br` 保留比较链 + 槽；`docs/closed-issues.md` 的 branch hint / loop switch else hint 两条
记录也以比较链为前提。它不是漏改，但“有意”不等于“最优”。

**不能直接照搬上游的原因**：

1. 上游跳表依赖 `blockaddress`/`indirectbr`，LLVM 把它们视为 never-inline；zfn 的入口 dispatch 故意
   用稠密 `switch`，就是为了保留内联性。直接照搬会把 lowered zfn 变成不可内联。
2. zfn 扁平化后不再保留 `loop_switch_br`/`switch_dispatch` 和上游的 case block 表；要复用
   `switch_dispatch_info`，得让这两种指令穿过 flatten，改动远大于 `emitSwitch`。
3. `continue` 会重入 dispatch 只要求 head 每次重新读 operand；并不证明 head 不能发一个共享
   `switch_br`。当前比较链是保守实现，head switch 是一个可单独验证的优化。

**A 的可行形状（3.3）**：head 每次从槽里重新 load operand，发一个共享 `switch_br`；case 体仍指向
原 label，`switch_dispatch` 只负责把下一个 operand 写回槽再跳回 head：

```text
head:
  store initial operand -> slot
  load slot
  switch operand -> case labels
...
switch_dispatch:
  store next operand -> slot
  br head
```

这不依赖 `blockaddress`/`indirectbr`，因此保留内联；`switch_dispatch` 的 store 与下一次 head load
之间也没有挂起点。它是 §1.4 槽放置之外的另一个独立改动：A 改 dispatch 形状，§1.4 只改槽的位置。

**槽位（独立 §1.4）**：loop-switch 槽没有 direct 挡位——dispatch 需要可反复写入的存储，不是单一消费者
的最终位置。当前证据指向所有非零宽槽都能用 entry-zone stack alloca；若实现保守，可以按“store 到对应
head load 是否同 run”分 stack/frame 两档，frame 只作证明失败时的兜底。两档都不改变 A 的 dispatch 形状。

**性能边界**：小 switch（2–5 case）通常不是问题；大而稠密的 VM dispatch 是目标形状。LLVM 有可能
把比较链恢复成 switch/jump table，但上游代码注释明确说它给 loop switch 的汇编很糟，所以不能把恢复
当作保证。当前语料 loop-switch 数量很少，现有测试也不构成性能读数；专用探针的首轮读数见下。

**方案与代价**：

| 方案 | 工作量 | 代价/风险 | 收益 |
|---|---|---|---|
| A. head 用共享 `switch_br` | 小到中等：局部改 `emitSwitch` 的 loop 分支，复用 `SwitchCasePlan`；不改 ABI/帧 | LLVM 在循环内的 switch lowering 可能仍差；要更新 branch-hints 门与测试期望 | 把 N 次比较变成一次 switch；稠密 case 可能折成跳表；保留内联 |
| B. 精确复刻上游 jump table + `indirectbr` | 大：保留/重建 `loop_switch_br`/`switch_dispatch` 或合成 `blockaddress` 表；改验证器、legalizer、codegen | zfn 失去内联；wasm/ReleaseSafe 等限制；复杂度和风险高 | 真正的 direct threading，接近上游 VM 的 dispatch 行为 |
| C. 保持比较链 | 0 | O(N) dispatch，依赖 LLVM 恢复 | 简单、可内联、正确性稳定 |

**A 的探针**：`tests-probe/coroutine-cost/bench-loop-switch-dispatch.zig`。同一个 zfn 任务框架里放两个
形状：`z` 走当前 `loop_switch_br` 比较链，`head` 走 `while` + 普通 `switch`（当前普通 switch 已是
master `switch_br`），两者做同样的 64 次状态推进和 resume。运行：

```sh
./work/suites/run-coroutine-cost.sh bench-loop-switch-dispatch
```

首轮读数（2026-11-05，`ReleaseFast`，200,000 tasks，13,000,000 dispatch，5 轮交替）：

| 形状 | ps / dispatch（5 轮范围） | 均值 |
|---|---|---|
| `z`（当前 loop-switch 比较链） | 2,283–2,333 | **2,317** |
| `head`（head 普通 switch） | 2,166–2,174 | **2,170** |

`head` 约快 **6–7%**，但不是把 O(N) 变成 O(1)：pre-opt IR 里 `z` 是 **64 条 `icmp` + 64 条条件跳转**，
`head` 是 switch；到 `-OReleaseFast` 后两者都被 LLVM 折成 **1 个 switch**（函数内 `icmp=0`），汇编里
都是跳表间接跳转。差异更像 frame 槽/状态布局造成的，不是比较链的线性成本。也就是说，**这个稠密形状
下 LLVM 已经恢复了 dispatch**；A 的收益主要是保证形状、减少 pre-opt 代码和消除“恢复不了”的风险，
不是必然的 64× 提升。

下一步探针要先覆盖 sparse item、range case 和不那么规则的 case 分布，确认哪些形状 LLVM 不能恢复；
如果收益只出现在 LLVM 本来就能恢复的稠密形状，A 的优先级应降为代码形状/编译期收益，而不是运行时热路径
收益。这只是 A 的形状对照，不是把 A 实现进 lowering。

**验收（A 落地时）**：

1. 探针的 `head` 与 `z` 做同样的值断言/工作量；`ps_per_dispatch` 在噪声外不劣于当前链。
2. pre-opt IR 里 `loop_switch_br` head 是单个 `switch`（或等价 dispatch），不再是 N 项 `icmp` 链；
   case hints/else hint 的门同步更新。
3. `tests/switch-continue-*.zig`、`tests/loop-switch*.zig`、`tests/zst-loop-switch-*.zig` 全绿。
4. 帧/ABI 不变；§1.4 的槽放置不在本项内。

**非目标**：B 的 `blockaddress`/`indirectbr` 跳表（除非先证明值得牺牲内联）；§1.4 的 frame → stack
放置；普通 `switch_br` 的 master switch（已落地）。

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

指纹 `1853d5ab0cb56357e556bec27fc151739eb236d722af48958f99f3d6235951bc`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-05，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` 全量 **633/633 PASS**（带 `ZIG_CO_IR=pre`＋`--debug-log z_lowering` 的同一次运行，
§1 的语料读数与 `perf-baseline.md` §2.14 出自这里）；`./work/run-reject.sh` **81/81 REJECT**；
`./work/gates.sh` **34/35 pass / 1 red**——唯一红是 `work-tree`，原因是 `work/tmp` 顶层有并发会话的松散文件
（`commit-index`、`open-issues-*.md`），不是本轮产物，也不是树的结构问题。

语料 **633 例**。优化模式（**上一指纹 `4f5d4754` 的读数，本指纹未复跑，不隐含通过**）：
`ZIG_CO_ZFLAGS=-OReleaseSafe ./work/run-tests.sh` 全量 **633/633 PASS**；`-OReleaseFast` 全量 **632/633**，
唯一红是 `resume-after-done-panics`——该用例按设计只钉 Debug/ReleaseSafe 的门卫 panic（ReleaseFast 下门卫
降成 `.unreach`，见 `z-spec.md` §4），不是回归；`-OReleaseSmall` 未跑。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。

## 6. 文档读数待重测

`docs/fork-divergence.md` 的代码面数字（文件数 / ± 行 / 占比）是 **2026-10-30、pin `e4cbd752`** 的读数；
本轮实测同一命令已是 **41 文件 / +4,169 / −193**（其中只有 144 行来自 hidden-param 属性这一批，其余是那次读数
之后已合入的改动）。该文已经声明时点与 pin，所以不算失真，但下次里程碑收口时应按文中给的同一命令
（`git --git-dir=.git-upstream --work-tree=. diff --numstat 0.15.2 -- $UP …`，先核对 pin）**整段重测替换**，
而不是只把总数改一个数。
