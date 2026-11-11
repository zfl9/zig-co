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

当前没有 open 条目；§1.9 是已核对保留清单，不列为 open。

每条都带函数名与锚点；行号只是定位提示，源码改动后会漂，按函数名与锚点重新定位。

§1.1–§1.8、§1.10 与 §2–§3 是留空的旧编号（每一项的判词都在 `closed-issues.md`），§4／§5 的引用因此不漂移。

### 1.9 已核对、保留的兜底（不列为 open）

以下按当前证据是真实缺失或安全方向，不能为了“全部 abort”而改：

- `classifySuspendCrossing` 的 `.unknown`：cleanup body 的读、发射序之外的指令、suspend 没有
  continuation（`availabilityPoint` 返回 null）；`.unknown` 已按“分离”处理。
- `readerIsEmitted` 跳过 `emitsNothing`／`store_filled`：它们不是会执行的 reader。
- `BodyPrologue.rewriteStorage` 的 `fallback_to_prologue`：drive root 多根／无根、container 在 root
  之前、同 container 的 root 不一致；这是图上的真实选择。
- main body 的 `bodyRefFromOwner` owner null、空 body／空 arm 的 `bodyEntry no_node`、body 结束的
  `fallThrough`、main body 的 `emitBody join == null`。
- `singleValueRef` 返回 null（多个可能值）、`resolveTerminalHook` 找不到 `on_finish`、
  `widerChildFrameType` 的 null 累加器、`taskTypeOfZFn`／`publishedDriveStatusType` 的 null（调用者会
  显式转 failure）、`callTailShape` 返回 null（不是纯 return 尾）。
- `classify` 的 `else => escape`、`valueContainerReadsStayInSegment` 无 delivery 时比较 reads、
  `ensureScratch` 的 `availabilityPoint` null。
- `callContinuationIsPureReturn` 缺 body／site 时答 `false`：`false` 是保留 cancel guard 的安全
  方向；`trackedOperandState` 找不到 state 时 `.escape = true`（users index 报告的 tracked
  user 至少一个 operand 有 state）；`relinkSiteArgs` 的 `getPtr orelse return`（非 `z_call`
  的用户本来就没有调用参数表）；`assertBodyShape` 的 `depth > max_body_nesting` 直接 `return`
  （自检在深层截断）。
- `findNextExpansionInstRec`／`locateInstRec` 的 nesting cap、`assertHiddenRegionsStayTyped` 对用户
  `@memcpy` 的排除（用户可构造，不能 abort）、`reportFrameBytes` 的 `abiAlignment orelse 0`
  （诊断日志）。

所有 `Failure.Internal` 的 `decode`／`check` 路径已经是报告型 ICE：`EmissionOrder.recordBody` 失败、
`buildPlan` 的 body-tree／plan audit、emitter 的 child／join／continuation 缺失、`decodeCallSite`、
`decodeDriveInputs`、`splitBodyParams`、`placeReads` 的 single-value、`checkLowered`／
`checkEmitOrder`／`checkEmittedBody`；`abortCompilation`／`alwaysAssert` 已经是 panic 型 ICE。
没有任何已确认的“用户能造出来却被 abort”的形状；`walkUnsupportedNote` 的 `else => abort` 由
`check-walk-lockstep` 和 `check-tag-placement` 在构建期守住。

没有 open 条目时的口径：新症状先按本文档头部的分类写成一条带回钉的条目，再动手；已关闭条目的
判词与重开判据在 `closed-issues.md`，包括放置判据的三条严格化（`buildSuspensionGraph`、
`LocalAddressFlow.classify`、`zInstResultReadsStayInSegment`）、前置检查已证明不可达的静默跳过、
`OperandWalker.collect` 的 OOM 通道、`InstLoc.owner` 解包，以及取证后收口的两条：
`analyzeSpills` 的 void definition（“invariant break” 是错注释，真正的规则是“零位值没有可搬的
状态”）与 `singleValueRef` 的 comptime abort（前端已在降前拒绝，abort 是断言）。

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

指纹 `976ec878946dc18600aa694d830b3a1255fb6f583670d042d8e0743702ce608d`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **677/677 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **100/100 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**；
`./work/run-probe.sh` **11/12**（唯一 CRASH 是 `tests-probe/void-switch-plain.zig`：它是“零位
loop-switch 操作数在普通函数里本来就致命”的对照，不是回归）；`tests-bug/` 空。
本指纹上的收口：**挂起关系只有一套拼法**——类型与查询是 `SuspendCrossing`／
`classifySuspendCrossing`（四态 `none`／`forward`／`back_edge`／`unknown`），同族谓词是
`crossesSuspend`／`crossesSuspendBothWays`，可用点查询是 `availabilityPoint`，四态的否定档
`.none` 就是保住栈籍的那一档。纯改名：判据、放置、帧版式与 ABI 均未变，
`rename-identifiers.py` 的字节级证明覆盖每一次替换；`placement-reach`／`local-address-reach`／
`live-across-suspend-reach` 的每例计数逐项不变。ReleaseSafe／ReleaseFast／ReleaseSmall
**未在本指纹复跑**，不隐含通过。

以下机制与钉子是前一指纹收口的判词，本指纹未改动，照旧成立：
**“发射器不落指令的记录不是读者”是一个判据、两问两答**——槽与 load 侧
（`analyzeSpills`、`emitSpills`、`placeReads`）问 `emitsNothing`（`TagSets.emits_nothing`：`dbg_var_val`／
`dbg_var_ptr`／`dbg_arg_inline`），与参数侧的 `readerIsEmitted` 同答；投递竞争侧（`countReads`）问较窄的
`readsNothing`，把内联参数记录算作竞争者是对那一问的保守答。语料上这条跳过只命中一次
（`tests/inline-helper-resume-in-zfn.zig` 内联 `drive` 的 `task` 参数记录，`placeReads` 路径 ⇒ 少一条
死 load），`frame-bytes` 与 `spills-placement` 的每例逐组读数与前一指纹逐项相同，所以它不动任何放置。
`void` 定义的跨挂起读者是 ICE（零位值没有可搬的状态，跳过上述记录后还能命名它的读者就是前后端
分歧）。`singleValueRef` 的 `error.ComptimeReturn`／`error.ComptimeBreak` 是断言型 ICE：`lowerFnBody`
只从 `PerThread.analyzeFnBodyInner`（运行时 AIR 路径）进入，而进入 z body 的每条路（`zcall`、`@spawn`、
`@resume`、`@cancel`、`@yield`、普通调用）都在 comptime 块里被前端拒绝；可见的一半由
`tests-reject/rej-call-zfn-in-comptime.zig` 钉住（首错 `function is a zfn; call it with 'zcall'`）。
本指纹上的门 `zfn-param-load` 有 15 个 pin（含 `zfn-param-cleanup-two-params`），每个 pin 的每条
形参 load 都必须有使用者（死 load 即红）；序言 all-uses sweep 排在全部放置之后。promotion 分类
收敛为两条可达理由（`crosses_suspend`／`address_escape`）；alloc 或使用不在发射序是
内部不变量（`abortCompilation`），不是 reason；promotion 判定返回 `LocalPlacement`
（`.stack`／`.frame(reason)`），`SlotLayout.init` 的调用点用穷尽 `switch`；`log-schema`
同时正向与反向检查事件／字段，并把 `failure-handling.md` 的「诊断」段与 `EVENTS` 对账，
`logLoweredAirViolation` 的 call-site `fmt` 也受检；`sweep-gate-teeth.sh` 32/32（含 helper fmt 与
文档表两条新 mutation）。`no_segment`／`not_laid_down` 判据删除（不在走查 → `abortCompilation`），
`local-no-segment` 事件删除（详见
`closed-issues.md` 的「序言 all-uses sweep 排在全部放置之后」「promotion 分类收口」与
「log-schema 双向 membership 与文档表对账」，以及 `perf-baseline.md` §2.25）。
`zInstResultReadsStayInSegment` 与 `valueContainerReadsStayInSegment` 的读侧改读 `UsersIndex`，容器投递侧读
`EmissionOrder.branches_of`；`SpawnSites` 把 `z_spawn` 内层调用的 drive 实参表解码一次，local flow
不再逐 local 扫 order；`countReads` 仍是发射序之前唯一的逐定义 body-tree 扫描
（call-result 表，注释已写明）。
`bodyEntry` 对越界或发射序未访问的 body id abort（`alwaysAssert(recorded_bodies[body_id])`）；
空体仍返回 `no_node`。
`placement-reach`／`local-address-reach`／`live-across-suspend-reach` 的每例计数逐项不变。
形参 reader 分类中的 body／cleanup owner／首成员／cycle container 缺项是内部不变量（abort），
序言回退只剩多根、容器在 root 之前与同 container 的 root 不一致。

语料 **677 例**、reject **100 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
