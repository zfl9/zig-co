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

### 1.4 `Task.entry` 的源码类型与 error-trace ABI 的边界（open，文档/API 诚实性）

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

指纹 `93edc616b0967a1114560587c019da3b65396fefa3fe4e7b76aab0e5e36e0940`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-08，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` **661/661 PASS**；`./work/run-reject.sh` **98/98 REJECT**；
`./work/gates.sh` **40/40 pass / 0 red / 0 skip**。全量 ReleaseSafe **661/661**；全量 ReleaseFast
**660/661**，唯一 `resume-after-done-panics` 是 Debug/ReleaseSafe-only 的 guard panic 用例（Fast 无
safety guard，按设计不适用）；`-OReleaseSmall` 未在本指纹复跑。

语料 **661 例**（新增 `zcall-pc-store`、`zcall-tail-cancel-pure`、
`zcall-tail-cancel-cleanup`、`zcall-tail-effect` 四例）；reject 语料 **98 例**。门新增
`zcall-pc-store` 与 `zcall-tail-cancel`，前者读 yielded 边的 pc store 位置，后者读纯 tail 的
guard 省略与保留 guard 的 `{1, 2000}` 权重。帧字节与放置读数见 `perf-baseline.md` §2.19；
本项的 AIR/IR 与权重读数见 §2.22。

形状读数随条目走：本指纹上的循环普查是 pre-IR **39 lost/1,125 zfn**（37 用例），`-OReleaseFast`
后 **10 lost／2 natural／27 无环**，判词与逐例读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改
单入口」；本文只记验证读数，不复述各条的形状读数。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
本文仍留的 1.1／1.4 里标注 `9c1dcbeb` 的是本轮审计构建的形状读数；该构建不是 §5 水线，未做全量水线
复测，水线仍以本节指纹为准，改动编译器后需重建重测。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
