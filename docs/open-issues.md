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

当前 open 条目见 §1.4 与 §1.7；§1.9 是已核对保留清单，不列为 open。

每条都带函数名与锚点；行号只是定位提示，源码改动后会漂，按函数名与锚点重新定位。

§1.1／§1.2／§1.3／§1.5／§1.6／§1.8 与 §2–§3 是留空的旧编号（每一项的判词都在
`closed-issues.md`），§4／§5 的引用因此不漂移。

### 1.4 `analyzeSpills` 的 void definition

- **位置**：`src/z_lowering.zig:8041-8042`。
- **症状**：注释说 void definition 的 use 是 invariant break，代码却 `continue`。`continue` 对 void
  本身是正确结果（void 没有存储），但它把“本不该存在的 use”吞掉了。
- **机理／待证明**：users index 包含 `dbg_var_val`／`dbg_var_ptr`，而 `Walker.visit` 会读这两个 tag
  的 operand；因此“void def 的 use”可能只是 debug record，不是真正的值读。先确认 Sema 是否会给
  void definition 发 debug record：若不会，直接 abort；若会，先在 `analyzeSpills` 跳过
  `readsNothing` 的 user，再对剩余的 void use abort。
- **修法**：按上一句的证据选择“直接 abort”或“跳过 debug record 后 abort”；不要用 `continue` 同时
  承担两种解释。
- **验收／回归钉**：`spills-placement` 的每例计数不变；若存在“void call ＋ debug record”的合法
  形状，补一条用例证明它不会触发 abort，再固化跳过规则；否则用全量套件覆盖。

### 1.7 `singleValueRef` 的 comptime abort（待确认的反向风险）

- **位置**：`src/z_lowering.zig:839-843` 的 `singleValueRef`；`typeHasOnePossibleValue` 的
  `error.ComptimeReturn`／`error.ComptimeBreak` 被转成
  `abortCompilation("asked for a single value inside a comptime frame")`。
- **症状**：这是反向风险，不是静默兜底：它可能让**用户可构造的 comptime 形状**触发 abort。`singleValueRef`
  由 `paramNeedsSlot`（帧参数、spawn／call 参数、`assertParamSlotSequence`）和 `placeReads`
  （零宽 spill／container／call result／yield／zero-width reads）调用；如果 zfn lowering 在 comptime
  frame 内发生，这两个 error 会走到 abort，用户看到的是 ICE，而不是 spec 的“comptime 内原语”拒绝。
- **机理／现状**：函数注释假设“the pass asks about resolved types outside a comptime frame”，但
  这个假设只写在注释里，没有在本函数处强制。`z-spec.md` §5.2 的窄拒绝清单包含“comptime 内原语”；
  `tests-reject/rej-{zcall,spawn,resume,cancel,yield,task}-in-comptime.zig` 已覆盖各原语，但还缺
  一条“普通 zfn 调用／最短能触达 zfn body 的 comptime 形状是否在 `lowerFnBody` 前被拒绝”的确认。
  因此本条是**待确认**，不是已确认漏洞。
- **待确认／修法**：先补一个最小 reject 用例：在 `comptime` 块里调用 `zfn`（或最小能触达该 zfn body
  的 comptime 形状），确认 Sema 在 lowering 前给出 §5.2 的拒绝。若已经拒绝，保留 abort 并把注释改成
  “前端已拒绝，本条是断言”；若未拒绝，把 abort 改成正常诊断（comptime 原语拒绝），不要留 ICE。
- **验收／回归钉**：`tests-reject` 的新例（或确认现有例覆盖）；`run-reject.sh` 在 99/99 基础上加一例；
  全量套件不出现 `asked for a single value inside a comptime frame`。若保留 abort，注释必须引用
  这条前端拒绝；若改成诊断，按 `failure-handling.md` 的措辞规则命名。
- **重开／优先级**：任何新路径让 zfn body 在 comptime 分析，都应先命中 spec 的 comptime 拒绝，而不是
  本条 abort。它是低优先的“反向风险确认”，不阻塞 §1.1–§1.3 的放置修复。

### 1.9 已核对、保留的兜底（不列为 open）

以下按当前证据是真实缺失或安全方向，不能为了“全部 abort”而改：

- `separation` 的 `.unknown`：cleanup body 的读、walk 之外的指令、suspend 没有 continuation
  （`runStart` 返回 null）；`.unknown` 已按“分离”处理。
- `readerIsEmitted` 跳过 `emitsNothing`／`store_filled`：它们不是会执行的 reader。
- `BodyPrologue.rewriteStorage` 的 `fallback_to_prologue`：drive root 多根／无根、container 在 root
  之前、同 container 的 root 不一致；这是图上的真实选择。
- main body 的 `bodyRefFromOwner` owner null、空 body／空 arm 的 `bodyEntry no_node`、body 结束的
  `fallThrough`、main body 的 `emitBody join == null`。
- `singleValueRef` 返回 null（多个可能值）、`resolveTerminalHook` 找不到 `on_finish`、
  `widerChildFrameType` 的 null 累加器、`taskTypeOfZFn`／`publishedDriveStatusTy` 的 null（调用者会
  显式转 failure）、`callTailShape` 返回 null（不是纯 return 尾）。
- `classify` 的 `else => escape`、`valueContainerReadsStayInRun` 无 delivery 时比较 reads、
  `ensureScratch` 的 `runStart` null。
- `callContinuationIsPureReturn` 缺 body／site 时答 `false`：`false` 是保留 cancel guard 的安全
  方向；`trackedOperandState` 找不到 state 时 `.escape = true`（users index 报告的 tracked
  user 至少一个 operand 有 state）；`relinkSiteArgs` 的 `getPtr orelse return`（非 `z_call`
  的用户本来就没有调用参数表）；`assertBodyShape` 的 `depth > max_body_nesting` 直接 `return`
  （自检在深层截断）。
- `findNextExpansionInstRec`／`locateInstRec` 的 nesting cap、`assertHiddenRegionsStayTyped` 对用户
  `@memcpy` 的排除（用户可构造，不能 abort）、`reportFrameBytes` 的 `abiAlignment orelse 0`
  （诊断日志）。

所有 `Failure.Internal` 的 `decode`／`check` 路径已经是报告型 ICE：`OrderWalk.walk` 失败、
`buildPlan` 的 body-tree／plan audit、emitter 的 child／join／continuation 缺失、`decodeCallSite`、
`decodeDriveInputs`、`splitBodyParams`、`placeReads` 的 single-value、`checkLowered`／
`checkEmitOrder`／`checkEmittedBody`；`abortCompilation`／`alwaysAssert` 已经是 panic 型 ICE。
没有任何已确认的“用户能造出来却被 abort”的形状；`walkUnsupportedNote` 的 `else => abort` 由
`check-walk-lockstep` 和 `check-tag-placement` 在构建期守住。

剩余两条的共同验收：重建后 `BUILD OK`；Debug 677/677、`./work/run-unit.sh` 82/82、
`./work/run-reject.sh` 99/99、`./work/gates.sh` 41/41；对应 `*-placement`／`*-reach` 事件逐项不变；
新 abort 不在语料命中。已收口的三条放置判据（`buildSuspensionGraph`、`LocalAddressFlow.classify`、
`zInstResultReadsStayInRun`）与严格化（collect、冗余 `contains`、owner helper）的判词在
`closed-issues.md`；剩下两条按此顺序：`analyzeSpills` 的 void definition 先取证再定（§1.4），
`singleValueRef` 的 comptime abort 先补一条 reject 例确认前端已在降前拒绝（§1.7）。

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

指纹 `4e9be3ab08a721947618cd9099f27604820df58acd89abe23d0d0c2d46328a13`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **677/677 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本指纹上新增的严格化：图／放置／携带请求的查表 miss 一律 **ICE**（`buildSuspensionGraph` 的节点与子体、
`bodyEntry` 的越界 id、`containerContinuation` 的未知容器与 try 替身、`LocalAddressFlow.classify` 的
`states` miss、`zInstResultReadsStayInRun` 的 pos miss）；`tabledBodyRef` 取代 `bodyRefFor ... orelse continue`
（`collectSites` 后两循环、`collectStorage`、`collectBodyTagged`）；`analyzeSpills`／`emitSpills` 的
`pos_of.contains` 改 `alwaysAssert`；`collectBlockTargets`／`collectSwitchBodyTargets` 对仍带
`.br`／`.cond_br`／`.repeat`／`.switch_dispatch` 的发射体按 tag 名 abort；`bodyOwner` 取代 10 处裸
`InstLoc.owner.?`；操作数走查的 OOM 沿 `Zcu.SemaError` 上抛（`ok = false` 只表示 tag 不可枚举）。判词与
重开判据在 `closed-issues.md`，新 abort 在语料零命中。
本指纹上的门 `zfn-param-load` 有 15 个 pin（含 `zfn-param-cleanup-two-params`），每个 pin 的每条
形参 load 都必须有使用者（死 load 即红）；序言 all-uses sweep 排在全部放置之后。promotion 分类
收敛为两条可达理由（`crosses_suspend`／`address_escape`）；alloc 或使用不在 order walk 是
内部不变量（`abortCompilation`），不是 reason；promotion 判定返回 `LocalPlacement`
（`.stack`／`.frame(reason)`），`SlotLayout.init` 的调用点用穷尽 `switch`；`log-schema`
同时正向与反向检查事件／字段，并把 `failure-handling.md` 的「诊断」段与 `EVENTS` 对账，
`logLoweredAirViolation` 的 call-site `fmt` 也受检；`sweep-gate-teeth.sh` 32/32（含 helper fmt 与
文档表两条新 mutation）。`no_segment`／`not_laid_down` 判据删除（不在走查 → `abortCompilation`），
`local-no-segment` 事件删除（详见
`closed-issues.md` 的「序言 all-uses sweep 排在全部放置之后」「promotion 分类收口」与
「log-schema 双向 membership 与文档表对账」，以及 `perf-baseline.md` §2.25）。
`zInstResultReadsStayInRun` 与 `valueContainerReadsStayInRun` 的读侧改读 `UsersIndex`，容器投递侧读
`OrderWalk.br_targets`；`SpawnSites` 把 `z_spawn` 内层调用的 drive 实参表解码一次，local flow
不再逐 local 扫 order；`countReads` 仍是 order walk 之前唯一的逐定义 body-tree 扫描
（call-result 表，注释已写明）。
`placement-reach`／`local-address-reach`／`live-across-suspend-reach` 的每例计数逐项不变。
形参 reader 分类中的 body／cleanup owner／首成员／cycle container 缺项是内部不变量（abort），
序言回退只剩多根、容器在 root 之前与同 container 的 root 不一致。
历史叙事注释已改为现在时；`%{d}` 只保留给直接打印 `Air.Inst.Index` 的两条 `self-check` 行，
`@intFromEnum`／整数路径统一 `{d}`。
本指纹上的严格化不改变帧版式、ABI 或放置判据本身。它消掉的“裸 `InstLoc.owner.?` 解包”正属于
“只有 Release* 才现形”的 UB 类（无安全检查的构建下读任意字），因此随改动补跑 ReleaseFast：
**676/677 PASS**，唯一 runfail 是 `resume-after-done-panics`（safety-only，`error.NotDone`，与各
Release* 历史水线一致）；ReleaseSafe／ReleaseSmall **未在本指纹复跑**，不隐含通过。

语料 **677 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
