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

以下条目来自 2026-11-10 对 `src/z_lowering.zig` 的日志／schema／分类只读审计（切树指纹
`e1b9750e`），审计本身未改代码。结论先行：**事件名、字段名、`check-log-schema.py` 的 allowlist
与 `failure-handling.md` 的日志表目前同批一致**（34 个事件、44 条 `log.*`、38 个 helper 字段；
无 `getenv`／`ZIG_CO_`，无 `std.debug.print`，只有一条 `log.err`）；残留集中在 **UsersIndex 的
消费者**（三处仍逐定义全扫）、**gate 的单向牙齿**（`logLoweredAirViolation` 的 call-site fmt
不受检，allowlist 与文档表无反向断言），以及 **注释层的历史叙事与格式规则**。
**已关闭**：序言 all-uses sweep 覆盖 cleanup／preheader 放置；promotion 分类收敛为三条可达理由，
`no_segment` 更名 `not_laid_down`、`local-no-segment` 事件删除（判词见 `closed-issues.md` 的
「序言 all-uses sweep 排在全部放置之后」与「promotion 分类收口」）。

### `log-schema` 只做单向 membership，`logLoweredAirViolation` 的 fmt 不受检（open，schema／工具）

**分类**：门的牙齿缺口；当前事件／字段集合本身是干净的。

**现状**：`check-log-schema.py` 只检查“代码里出现的 event/field 已在 allowlist”，不检查
“allowlist 里的每个 event/field 仍被使用”，也不检查 `failure-handling.md` 的表与 allowlist 相等；
`reason=` 的取值原先不在词表（`PROMOTION_REASONS` 已补上）。最具体的缺口是 `logLoweredAirViolation`
（`src/z_lowering.zig:406`）不在 `FMT_HELPERS`（gate `:179`）：它本身是 `log.debug("self-check: {s} " ++
fmt, ...)`，而 11 个 call site（`:3430`–`:3640`）的 `fmt` 字面量（`payload_offset`／`body_len`／
`depth`／`cap`／`target_inst` 等）从未被检查。实测：把 `:3434` 的 `body_len={d}` 改成
`body_lenX={d}`，`check-log-schema.py --file` 仍打印 `OK ... 34 event names`。

**修法**：把 `logLoweredAirViolation` 加进 `FMT_HELPERS`（它的第一个字面量就是 `fmt`，与
`emittedBodyFailure` 相同）；加反向集合断言（每个 `EVENTS`／`FIELD_KEYS` 至少命中一次）；
从 `docs/failure-handling.md` 提取 `` `event: `` 表并与 `EVENTS` 比较。`PROMOTION_REASONS`
已在 promotion 分类收口时落地（见 `closed-issues.md` 的「promotion 分类收口」），本项只剩 helper
fmt、反向 membership 与文档表对账。`sweep-gate-teeth.sh` 可为这个 helper 加一条 mutation。

**验收**：上面的 doctored copy 必须报红；`gates.sh` 全绿；无行为变化。

**回归钉**：`log-schema` 与 `sweep-gate-teeth.sh` 的新 mutation；`failure-handling.md` 的表成为
gate 的输入，而不是纯人工承诺。

### `UsersIndex` 注释说“所有消费者都用索引”，三处仍逐定义全扫（open，技术债）

**分类**：旧“逐对 operand walk”架构的遗留；正确性无碍，成本与注释不一致。

**现状**：`buildUsersIndex` 的注释（`:7929`）说“Every consumer used to walk every instruction once
per definition, so the index turns a per-pair operand walk into a per-instruction one”；但仍有：
`countReads`（`:7784`，在 index 之前，`:11569` 调用）、`zInstResultReadsStayInRun`（`:8575`，
`:8585` 的 `for (0..inst_count)` 对每个 `z_inst` 调 `walkInstruction(.find)`）、
`valueContainerStaysOnStack`（`:8688`，`:8703` 同样）。后两者在 index 之后（`analyzeSpills`／
`SlotLayout`），可以用 `order_walk.users.usersCursor` 取已报告的 reader，再对 `br` target 与
missed-ref 做定点补充；`countReads` 在 plan tables 阶段，需要把 index 构建前移，或明确保留 O(n)
并改掉“所有消费者”的注释。

**修法**：优先改 `zInstResultReadsStayInRun` 与 `valueContainerStaysOnStack`（索引已在手，收益直接）；
`countReads` 单独评估（它只需要“这个 z 指令有没有别的 laid-down 读者”，可改成一次索引查询）。
若暂不改，至少把 `:7929` 改成现在时的事实，并记录“仍有三个 O(defs × air_len) 扫描”的例外。

**验收**：改索引时用 `check-local-address-reach.py`／`check-live-across-suspend-reach.py` 的计数
确认放置不变；`run-tests` 全量；如需报成本，用 `perf-baseline.md` 的编译时间／计数口径。

### 历史叙事注释与格式规则（open，清理）

**分类**：AGENTS §2 的“记现状与理由，不记改动史”；另一条是格式规则不一致。

- 历史叙事：`Separation.forward` 的“retired segment-number criterion”（`:6876`）、
  `buildUsersIndex` 的“used to walk”（`:7929`）、spill 类型的“took the same path”（`:8045`）、
  `lowerFnBody` 的“shape used to fall through every route”（`:1985`）、
  `assertFrameSignature` 的“comparing emission segments”（`:11277`）、
  `dominatorIntervals` 的“used to run”（`:10444`）与 `checkEmittedBody` 的“used to hold”（`:10805`）。
  这些句子读起来像 changelog；改成现在时的规则／理由即可，不改行为。
- 格式规则：`failure-handling.md` 说“直接打印 `Air.Inst.Index` 用 `%{d}`，先 `@intFromEnum` 成
  整数则用 `{d}`”，但 `:3451`／`:3594`／`:3598`／`:3611`／`:4317`／`:4338` 都在 `@intFromEnum`
  后用 `%{d}`。`%` 是字面量，输出同样是 `%` + 十进制，所以不是行为问题；要么统一代码，要么把
  规则改成“`inst=` 字段带 `%` 前缀”。

**验收**：`git diff` 只动注释／格式；`log-schema` 与 `run-tests` 抽样。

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

指纹 `d1947c99ebc3c3dcb9b813301cce19f98d9725feba355b8b12a93b70442a7640`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **677/677 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本指纹上的门 `zfn-param-load` 有 15 个 pin（含 `zfn-param-cleanup-two-params`），每个 pin 的每条
形参 load 都必须有使用者（死 load 即红）；序言 all-uses sweep 排在全部放置之后。promotion 分类
收敛为三条可达理由（`not_laid_down`／`crosses_suspend`／`address_outlives_run`），`log-schema` 的
`PROMOTION_REASONS` 断言 enum 成员、`.note` 生产者与词表相等；`no_segment` 更名 `not_laid_down`，
`local-no-segment` 事件删除（详见 `closed-issues.md` 的「序言 all-uses sweep 排在全部放置之后」与
「promotion 分类收口」，以及 `perf-baseline.md` §2.25）。
这些改动不改变帧版式、ABI 或放置判据本身，不落在“只有 Release* 才现形”的危险类，所以 ReleaseSafe／
ReleaseFast／ReleaseSmall **未在本指纹复跑**，不隐含通过。

语料 **677 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
