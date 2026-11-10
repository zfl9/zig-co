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

当前无 open 条目。2026-11-10 对 `src/z_lowering.zig` 的日志／schema／分类审计所发现的条目已全部
关闭：序言 all-uses sweep、promotion 分类、`log-schema` 的双向 membership、`UsersIndex` 的放置
消费者，以及历史叙事注释与 `%{d}` 格式规则；判词见 `closed-issues.md` 的同名条目。审计基线指纹
`e1b9750e` 与当时的读数属于历史，当前水线见 §5。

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

指纹 `70564e08bfda9ca3eb856ecfa7c7efbfc932f70809ffe5ad723abd92625a62a7`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **677/677 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本指纹上的门 `zfn-param-load` 有 15 个 pin（含 `zfn-param-cleanup-two-params`），每个 pin 的每条
形参 load 都必须有使用者（死 load 即红）；序言 all-uses sweep 排在全部放置之后。promotion 分类
收敛为两条可达理由（`crosses_suspend`／`address_outlives_run`）；alloc 或使用不在 order walk 是
内部不变量（`abortCompilation`），不是 reason；`log-schema`
同时正向与反向检查事件／字段，并把 `failure-handling.md` 的「诊断」段与 `EVENTS` 对账，
`logLoweredAirViolation` 的 call-site `fmt` 也受检；`sweep-gate-teeth.sh` 32/32（含 helper fmt 与
文档表两条新 mutation）。`no_segment`／`not_laid_down` 判据删除（不在走查 → `abortCompilation`），
`local-no-segment` 事件删除（详见
`closed-issues.md` 的「序言 all-uses sweep 排在全部放置之后」「promotion 分类收口」与
「log-schema 双向 membership 与文档表对账」，以及 `perf-baseline.md` §2.25）。
`zInstResultReadsStayInRun` 与 `valueContainerStaysOnStack` 的读侧改读 `UsersIndex`，容器投递侧读
`OrderWalk.br_targets`；`countReads` 仍是 order walk 之前的逐定义扫描（call-result 表，注释已写明）。
`placement-reach`／`local-address-reach`／`live-across-suspend-reach` 的每例计数逐项不变。
形参 reader 分类中的 body／cleanup owner／首成员／cycle container 缺项是内部不变量（abort），
序言回退只剩多根、容器在 root 之前与同 container 的 root 不一致。
历史叙事注释已改为现在时；`%{d}` 只保留给直接打印 `Air.Inst.Index` 的两条 `self-check` 行，
`@intFromEnum`／整数路径统一 `{d}`。
这些改动不改变帧版式、ABI 或放置判据本身，不落在“只有 Release* 才现形”的危险类，所以 ReleaseSafe／
ReleaseFast／ReleaseSmall **未在本指纹复跑**，不隐含通过。

语料 **677 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
