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

## 3. 头尺寸：`alloc_align` 收窄到 `u16`（open，已裁定 `u16` bytes，待实施）

**状态**：open（已裁定 2026-11-06：`u16` bytes ＋ `A > 32768` 编译期拒绝；待实施。测量口径
2026-11-06，本机 WSL2；基线指纹 `37a1cf83`，u8 round `b38fa22b`，u8 mask `01cfa199`，u16 对照
`533eab4e`）。不影响正确性。

**现状**：`@Task()` 头的字段表在 `z-spec.md` §1/§2，`lib/std/ztask.zig` 的 `alloc_align` 是 `u32`。头尺寸台阶
（`tests-probe/coroutine-cost/` 的 `head-result-*`、`task-sizes`）：`void` 24 / `u32` 32 / `u64` 40 / 切片 48；
本语料 1,026/1,091 帧（94%）在 32 B 这一档，32 B 头里有 10 B 是 padding（union 内 3 B ＋ 尾部 7 B）。

**裁定（2026-11-06）**：采用 **`alloc_align: u16`（字节）**，`A > 32768` 在 `@spawn` 点编译期拒绝。
不采用 `u8` log2，也不采用“存 `A-1` 的 mask”。`u8` 被 `bench-resume` 硬门挡下：

| 版本（5M 次 resume，同机配对） | ReleaseFast z_ps | ReleaseSafe z_ps |
|---|---:|---:|
| 基线：`u32` 字节 ＋ 旧公式 | **1278** | **1288** |
| `u16` 字节对照：头 32 B（与 u8 同），旧公式 | **1282** | **1282** |
| `u8` log2，round 恒等式 | 1394（+9%） | 1540（+19%） |
| `u8` log2，mask 形式 | 1513（+18%） | 1953 |

读法：`u16` 对照把头从 40 降到 32、`frame_start` 提前 8 B，RF/RS 仍与基线持平 ⇒ 头尺寸与帧偏移
不是回退来源；`u8` 的两条 variable shift 才是。`u8` 对 1 字节 `Result` 的额外 8 B（head 16 vs 24）
在语料上只有 1 帧，换不来热路径的 9%。`u16` 对照已经过门，本项按它实施。

**实现（只改一处 ＋ 拒绝通道）**：`alloc_align: u16`。Zig 的自动布局会重排字段，所以 `canceling`
**不需要**前移：模拟布局（`head-layout-proposal.zig`）的三种写法尺寸一致 —— `void` 16 / `u32` 24 /
`u64` 32 / 切片 40；`bool`/`u8`/`u16` 配置是 24（u16 字段对 1 字节 Result 没有 `u8` 的 16 B 档）。
`A` 一定是 2 的幂，`u16` 能表示的最大值是 32768；`A > 32768` 必须在 `@spawn` 点编译期拒绝（`A` 在
lowering 时已知），不能留给运行期 `@intCast` 陷阱。超过这个值的帧实测已是很不划算的布局（64 KiB 对齐的
`u32` 局部量 ⇒ 每任务 192 KiB，`head-align-cap.zig`），正常帧的 `A` 是 1–64。

**收益（语料折算；口径见 `perf-baseline.md` §2.14）**：「头＋帧」请求字节 **46.76 → 38.76**；按分配器
size-class 取整后，二次幂（`smp_allocator`/`DebugAllocator`）**70.83 → 52.33（−18.5 B，−26%）**，
glibc `max(32, align16(n+8))` **60.04 → 54.64（−5.4 B，−9%）**。收益集中在 minimal 任务掉一个类，不是
每个任务都省 26%；单线程事件循环的目标口径下 glibc 是主线，所以 **spec 成本按 5.4 B 评估**，换 smp 才是 18.5 B。

**代价**：`TaskHead.resolve` 的期望类型、`z-spec.md` §1/§2 的字段表、`tests/task-head-layout.zig`
（`void` 24→16）都要跟；`spawn-align-request.zig`/`frame-align-zero-sized-cross.zig` 在 u16 下仍成立
（字段当 `usize` 用时自动扩展，`Task.free` 不变）。拒绝通道不是一行 `if`：要新增 `Failure.Shape` 变体
（或扩展 `FrameTooLarge` 的分类）、报文、`tests-reject/rej-spawn-align-too-large.zig`，同步
`failure-handling.md` 与 `z-guide`；`head-align-cap.zig`（A=65536）从正例转成 reject 证据。先例是
`FrameTooLarge`（`alloc_size > u32`）：同一类“head 的字段装不下就干净拒绝”，不是新语义边界。

**已评估的替代**：

* `u8` log2：布局 `void`/`bool`/`u8` 16、`u32` 24、`u64` 32、切片 40，无上限；但 `bench-resume` 的
  RF 回退 9%（mask 更差），被硬门否决。`Task.free` 的 `1 << alloc_align` 方案本身是安全的，只是
  热路径不划算。
* `u16` mask（存 `A-1`）：drive 只要 `((S-1)|mask)+1`（比基线少一条 ALU），cap 65536，64 KiB 探针
  可以保留；但仍要新的拒绝形状（`A > 65536`），且字段语义从“对齐”变成“mask”，名字/文档/`free +1`
  都要跟。它不解决“新增拒绝”的顾虑，只是把阈值抬高，故不选。
* `u32` ＋ cancel 高位：不省 `void` 的 8 B，且每次读多一条 `and`；不选。

**验收**：

1. `alloc_align: u16`；`TaskHead.resolve` 期望 `u16`；drive 仍按字节 `(S-1)|(A-1)+1`；`Task.free`
   不变；`z-spec.md` §1/§2 字段表与 `lib/std/ztask.zig` 的字段 doc 改成字节语义，不再提 log2/`1 <<`。
2. `tests/task-head-layout.zig`（`void` 24→16）；补 `u32` 24 / `u64` 32 / `ctx` 台阶的钉子；
   `bool`/`u8` 配置钉 24（不要照 u8 的 16 写）。
3. `A > 32768` 的编译期拒绝：新 `Failure.Shape`（或 `FrameTooLarge` 分类）＋报文＋
   `tests-reject/rej-spawn-align-too-large.zig`；`head-align-cap.zig` 转成该拒绝的证据或删除；
   `failure-handling.md`、`z-guide`、spec 的拒绝说明同步。
4. `tests/spawn-align-request.zig`/`frame-align-zero-sized-cross.zig` 保持字节读法（不引入 `1 <<`）；
   `corpus-footprint.py` 的 `head_for` 改成 u16 头尺寸（`void` 16、`bool`/`u8`/`u16`/`u32` 24、
   `u64`/指针 32、切片 40），`perf-baseline.md` 追加一行实际语料读数。
5. `bench-resume` 复测（u16 对照已经 1282/1282，与基线持平；实现后再跑一次并记录）；全量矩阵 ＋
   `gates.sh` ＋ `run-unit.sh`；语料数/指纹写回 §5。

**复现**：`python3 work/tools/instruments/corpus-footprint.py`（默认取最新 `run-tests-*`，需要带
`--debug-log z_lowering` 的那次运行）；布局模拟 `./work/suites/run-coroutine-cost.sh head-layout head-align-cap`；
硬门 `./work/suites/run-coroutine-cost.sh bench-resume`。

**诚实边界**：投影来自 `head-layout-proposal.zig` 的普通 struct 模拟（与 `@Task()` 同字段序），不是已实现的
布局；`corpus-footprint.py` 按 `Result` 推头（`head_for`，误差约 ±2 B）。`bench-resume` 是配对的 5M 次读数，
单次绝对值的机器漂移仍在 ±10–20%；上表的 u16 对照与基线持平、u8 两次稳定回退，方向明确。真做时按同一仪器重测。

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

指纹 `8adfa9dcb2125c61d37333eedde44d24862fa021bab4e3753d02f78ca1eb1ac1`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-06，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` **643/643 PASS**；`./work/run-reject.sh` **94/94 REJECT**；
`./work/gates.sh` **35/35 pass / 0 red / 0 skip**。**全量 Release\* 未在本指纹复跑**；
上一轮 `a75b0303` 的 `-OReleaseSafe`/`-OReleaseFast` 子集是 **36/36**，全量 Release\* 不隐含通过，
`-OReleaseSmall` 未跑。

语料 **643 例**（新增 `tests/result-optional-noreturn.zig`）；reject 语料 **94 例**（新增五个
`rej-*noreturn*`）。优化模式在上一轮 `a75b0303` 未复跑全量；按值的存储与
生命周期这一类补了 loop-switch／switch-continue／resume-value／zcall-result／zcall-try／value-container／
zcall-param 一组加新增用例：`-OReleaseSafe` **36/36**、`-OReleaseFast` **36/36**；全量 Release*
**不隐含通过**；`-OReleaseSmall` 未跑。

§1 的 `lost`/语料读数与 `perf-baseline.md` §2.14 仍按 `1853d5ab` 的口径标注；本轮没有复跑 loop census，
引用时按那两个指纹读，不当作本指纹读数。

> 2026-11-06 头尺寸裁定的测量不在本节水线上：基线 `37a1cf83`、u8 round `b38fa22b`、u8 mask
> `01cfa199`、u16 对照 `533eab4e`（见 §3）。当前树已还原为干净构建 `a78d6ac4`，**未重跑全量**；
> u16 实现落地时刷新本节。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
