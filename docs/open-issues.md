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
