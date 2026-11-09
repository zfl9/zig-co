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

### cleanup body 的形参 load 按一次性入口放置（open，放置）

**分类**：放置判据修正。用户指出：cleanup body 每任务至多执行一次，owner zcall 的 loop 频率与
cleanup 内部循环都不能当作“每 drive 重复”。

**现状**：`readerRepeatsWithinDrive` 对 cleanup reader 先查 `hasCycleWithinDrive(reader)`，再查 owning
zcall site 的 `hasCycleWithinDrive`；owner 在环上或 cleanup 内部有循环时退回序言，owner 不在环上时
每 reader 一条。cleanup body 只由 cancel guard 进入一次（cleanup 以 done 收尾，任务终态
`.canceled`；`@cancel` 一次），所以这两种判据都问错了频率。代价是序言 load 在每个 drive 都付，
或者 cleanup 内部循环的每轮都付。

**机理**：`emitCancelGuard` 在 zcall done 路读 `task.canceling`，取消臂把该站点的 cleanup body
splice 进去，cleanup 末尾汇到 done label；任务随即终态 `.canceled`，不会回到别的 zcall 站点，
也不会再进同一个 cleanup。cleanup body 内部的循环只影响这一次 cleanup 内的重复，不影响跨
drive／跨任务次数。首成员前的 load 支配 body 内全部 reader（含嵌套 `loop`／`loop_switch`）；
loop 回边只回到内层 head，不会重新经过 body 首成员。正常完成时该 body 不执行，load 为零；
取消时只有被取消站点的那个 cleanup body 执行，所以每个 `.arg` 运行期至多一条 cleanup-entry
load。多个 zcall 站点的 cleanup body 各自持有一条静态 load，但运行期至多一个会执行。若参数
只被 cleanup body 使用，静态成本就是 prologue 一条 `field_ptr` ＋ cleanup 首成员一条 `load`。

**修法**：cleanup reader 单独分类（`cleanupBodyOf` 返回 cleanup body id：owner 链走到 `.cleanup_body`，它的 owner 就是 `z_call`，成员范围在其 payload 里），每个 cleanup body 在
**首成员**挂一条共享 load（`loads_by_user[first_inst]`；`emitBody` 的成员钩子在首成员前发射），
重定向该 body 的全部 reader；不查 owner 环频率，也不因 cleanup 内部循环退回序言。cleanup body
或首成员缺失才退回序言。`hasCycleWithinDrive` 只用于非 cleanup reader。

**验收**：cleanup 两侧测试的落点从“owner 环→序言／owner 外→每 reader”统一成“cleanup body 首成员
一条”；cleanup 内部循环的用例证明仍是一条；门 `zfn-param-load` 的 `cleanup-reader` pin 与
`param-cleanup-load` 事件；全量矩阵 ＋ Release*。

**回归钉**：`tests/zfn-param-cleanup-{outside,loop}.zig`；新增 cleanup 内部循环用例；
`param-cleanup-load`；`check-zfn-param-load.py`。

**参考**：`src/z_lowering.zig` 的 `emitCancelGuard`／`childBodyId`／`cleanupBodyOf`／
`readerRepeatsWithinDrive`／`cleanupOwner`；`docs/closed-issues.md` 的「序言无条件 load 全部用户形参」；
`docs/discussions/2026-11-09-param-load-placement-on-the-cfg.md` §4.2。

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
ZIG_CO_NO_BATCH=1 ZIG_CO_IR=pre ./work/run-tests.sh  # 每例的 pass 产物落运行目录（约 8 GB，随目录剪）
python3 work/tools/instruments/loop-census.py  # print<cycles> + print<loops> 逐 zfn 分类，-jN 改并发
```

不叠 `ZIG_CO_NO_BATCH=1` 时模块按 batch unit 分组，`case` 列是 unit id，不是用例名。

`ZIG_CO_IR=opt` 留的是**矩阵自己那个优化级**的流水线之后，而矩阵编 Debug ⇒ 它与 `pre` 同形。
要读“优化后还剩什么”必须点名优化级，并把 pre 的 lost 逐个跟过去：

```bash
ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS='-OReleaseFast' ZIG_CO_IR=opt ./work/run-tests.sh <关键词...>
python3 work/tools/instruments/loop-census.py --lost-from <pre 运行目录> <opt 运行目录>
```

pre 的 lost 只有一部分是真损失：每轮都挂起的循环在 pre-IR 里有环（子调用的返回边），内联后没有。
判词与读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改单入口」。

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `ed42b1b5409e1d32dbc92609748e6148af3493a28c0fc53a58f9cba86e25d4a8`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **674/674 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本轮改动触及 `z_call` payload 的读写面，按“只有 Release* 才现形”的例外补了对应模式（keyword 族，
非全量）：ReleaseFast 跑 `zcall` 族 **75/75**，ReleaseSafe 跑 `cleanup` 族 **10/10**。
Release* 全量与 ReleaseSmall 未复跑；未跑的模式不隐含通过。

语料 **674 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
