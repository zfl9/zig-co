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

当前 open 条目见 §1.1–§1.7。2026-11-10 上一轮对 `src/z_lowering.zig` 的日志／schema／分类审计
所发现的条目已全部关闭：序言 all-uses sweep、promotion 分类、`log-schema` 的双向 membership、
`UsersIndex` 的放置消费者，以及历史叙事注释与 `%{d}` 格式规则；判词见 `closed-issues.md` 的同名
条目。审计基线指纹 `e1b9750e` 与当时的读数属于历史，当前水线见 §5。

本轮（2026-11-10）对 `src/z_lowering.zig` 的静默兜底做了一次盘点：156 处 `orelse`、34 处 `.?`、
57 个 `else` 分支、37 处 `alwaysAssert`、110 处 `abortCompilation` 逐类过了一遍。源码未改，基线
指纹仍是 `70564e08`；下文的行号以该指纹为准，条目实施后行号会漂，按函数名和锚点重新定位。这些
条目尚未实施，§5 的水线不代表已修复。

§2–§3 是留空的旧编号（每一项的判词都在 `closed-issues.md`），§4／§5 的引用因此不漂移。

### 1.1 `buildSuspensionGraph` 的缺边静默落空

- **位置**：`src/z_lowering.zig` 的 `buildSuspensionGraph`：`try_lowered` 的 flag／payload／try body
  （7672／7673／7675）、block／inline／loop 子体（7706）、cond 的 then／else（7711／7714）、switch
  的 case／else（7724／7728）、`repeat` 的 loop body（7742）、`switch_dispatch` 的 head（7751）、
  suspend point（7769）；以及 `fallOffBody` 的 child body owner（7558）、`containerContinuation` 的
  lowered-try payload（7572／7573）、`bodyEntry` 的越界 body id（7522）。
- **症状**：查找失败走 `continue`、`if` 无 `else` 或 `orelse no_node`，graph 少一个节点或一条边。
  `separation` 会因此把实际跨 suspend 的读答成 `one_run`，该 spill／放置的值没有拿到应有 slot。
  这不是“少一个优化”，而是放置判据读了一张不完整的 CFG。
- **机理**：`buildSuspensionGraph` 只在 `OrderWalk.walk` 成功后构建；成功的 walk 已记录每个 try 的
  flag／payload／try body、每个容器子体、每个 switch head 和每个 suspend point。miss 只能是
  body tree、plan、walk 三者不一致，程序形状造不出来。
- **修法**：这些位置改为 `abortCompilation`（bool 位置用 `alwaysAssert`）。`bodyEntry` 保留空 body
  的 `no_node`，只对非 `no_node` 的越界 body id abort；`appendEdge(no_node)` 是合法的空体和终结符，
  不动。
- **验收／回归钉**：`buildOrderWalk` 的成功路径＋全量语料；`SeparationFixture` 的 `.unknown`
  单测不变；`placement-reach`／`live-across-suspend-reach` 的每例计数逐项不变。新 abort 不应在
  语料命中；命中即说明“body 必在 walk 中”的证明有洞，先补证明或定义放置规则，不恢复静默缺边。

### 1.2 地址流丢失 tracked state

- **位置**：`LocalAddressFlow.classify`，`src/z_lowering.zig:8273`。
- **症状**：`self.states.get(tracked) orelse return .{}`。`.{}` 表示这条 use 不 access、不 escape、
  不 derive，也就是直接忽略。真实地址访问可能因此没被看到，local 留在 stack 上，resume 后读到
  旧 stack 地址。
- **机理**：`worklist` 只在 `init`（先 `states.put(local_inst, .address)`）和 `merge`（先
  `states.put(result, state)` 再 append）增长；`classify` 的 `tracked` 只来自 `worklist`。miss 只能是
  内部表丢了条目。注意 `.{}` 不是保守方向：真正的保守答案是 `.escape = true`（进 frame）。
- **修法**：`abortCompilation("local address flow lost the state of a tracked use: inst=...")`。如果
  将来真出现合法 miss，第一版兜底必须是 `.escape = true` 并附形状说明，不能继续返回 `.{}`。
- **验收／回归钉**：`local-address-reach` 的每例计数逐项不变；全量 Debug＋单测＋reject＋门。若新
  abort 在语料命中，先检查 `worklist`／`states` 的写入协议，不能把 abort 改回忽略。

### 1.3 `zInstResultReadsStayInRun` 的 pos miss

- **位置**：`src/z_lowering.zig:8606`。
- **症状**：`if (!order_walk.pos_of.contains(z_inst)) return false;`。`false` 会走 frame slot；方向是
  安全的，但静默掩盖了“z 指令不在 order walk”这个模型不一致。
- **机理**：调用者只传两类指令：`call_result_slot_requests`（`collectSites` 扫全部 body tree）和
  `yield_slot_requests`（`collectStorage` 扫全部 body tree）。`OrderWalk.walk` 覆盖 main、每个 cleanup
  及其递归子体，所以 `z_inst` 必在 `pos_of`。
- **修法**：`abortCompilation("a z instruction carrying a placement request is outside the order walk")`。
- **验收／回归钉**：`call-result-placement`／`resume-value-placement` 的每例计数不变；全量套件。
  若命中，先修 `collectStorage`／`collectSites` 与 walk 的覆盖关系，不恢复 `false`。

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

### 1.5 collect 路径的不可读 body 跳过

- **位置**：`collectSites` 的第二／第三个循环（11527／11584）、`collectStorage`（11648）、
  `collectBodyTagged`（9292）。
- **症状**：`bodyRefFor(...) orelse continue`，读不到成员就跳过整条 body，且不报错误。
- **机理**：`collectSites` 的第一个循环（11471）已经对任何不可读 body 返回
  `decodeAirFailure("body-members")`；`collectStorage` 和 `collectBodyTagged` 调用前 `buildPlan` 的
  `checkPlan` 已用 `"tabled body without readable members"` 拒绝过同类形状。后续 miss 不可达。
- **修法**：改为 `alwaysAssert`／`abortCompilation`，把“前面已经证明可读”写成机制；保留
  `checkPlan` 作为 plan 层的唯一拒绝点。
- **验收／回归钉**：全量套件；`checkPlan` 的 plan-audit 用例不变；新 abort 不在语料命中。

### 1.6 冗余的 `pos_of.contains` 守卫

- **位置**：`analyzeSpills` 的 `def`／`user` 守卫（8025／8034），`emitSpills` 的 `user` 守卫（12818）。
- **症状**：`!pos_of.contains(...)` 时 `continue`，静默跳过该 def／user。
- **机理**：`def` 直接来自 `order_walk.order`，不可能不在 `pos_of`；`user` 来自 `users` index，而
  `buildUsersIndex` 只收 `pos_of.contains(user)` 的指令（7971）。三处都是“已经成立再检查一遍”。
- **修法**：改为 `alwaysAssert`，并把原因写成“来源保证 membership”，避免以后有人把它当成可发生的
  分支。
- **验收／回归钉**：`spills-placement`／`local-address-reach` 计数不变；全量套件。

### 1.7 `InstLoc.owner` 的裸 `.?`

- **位置**：`bodyContaining` 的 5008／5009／5010／5011／5013／5015，`writeInstBody` 的
  5122／5126／5134／5143，共 10 处。
- **症状**：对非 main body 直接 `inst_loc.owner.?`；`InstLoc` 的文档只保证 main 的 owner 为 null。
  如果定位器或调用者将来破坏这个合同，ReleaseFast 下是未定义行为，而不是明确的 ICE。
- **机理**：`InstLoc` 的每个非 main 分支都由 `locateInstRec` 构造并带 owner；这些 arm 又都排除了
  `.main`，所以 null 只能是内部模型破损。
- **修法**：提取 `ownerOf(loc)`（或同类 helper），null 时
  `abortCompilation("located {s} body without an owner", ...)`；10 处统一走 helper。
- **验收／回归钉**：全量套件；`bodyContaining`／`writeInstBody` 的现有 locator 用例。其余 24 处
  `.?`（含 2 处测试断言）都是同一作用域刚 `get`／`contains` 过的局部解包，本轮不改。

### 1.8 已核对、保留的兜底（不列为 open）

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
- `callContinuationIsPureReturn` 缺 body／site 时返回 false（保留 cancel guard）、
  `trackedOperandState` 找不到 state 时 `.escape = true`、`classify` 的 `else => escape`、
  `valueContainerStaysOnStack` 无 delivery 时比较 reads、`ensureScratch` 的 `runStart` null。
- `findNextExpansionInstRec`／`locateInstRec` 的 nesting cap、`assertBodyShape` 的 depth 返回
  （body-tree cap 已先拒绝）、`assertHiddenRegionsStayTyped` 对用户 `@memcpy` 的排除
  （用户可构造，不能 abort）、`reportFrameBytes` 的 `abiAlignment orelse 0`（诊断日志）。
- `relinkSiteArgs` 的 `getPtr orelse return`：非 `z_call` 的 user 本来就没有调用参数表可 relink；
  只有 `z_call` 缺表才是 bug，当前 map 完整。
- `Walker.collect` 的 OOM → `ok = false`：这是真实分配失败，不是内部不变量；但调用者可能把它
  误报成 shape，属于另一个分类问题，不在本轮静默兜底清单里。

所有 `Failure.Internal` 的 `decode`／`check` 路径已经是报告型 ICE：`OrderWalk.walk` 失败、
`buildPlan` 的 body-tree／plan audit、emitter 的 child／join／continuation 缺失、`decodeCallSite`、
`decodeDriveInputs`、`splitBodyParams`、`placeReads` 的 single-value、`checkLowered`／
`checkEmitOrder`／`checkEmittedBody`；`abortCompilation`／`alwaysAssert` 已经是 panic 型 ICE。
本轮没有发现“用户能造出来却被 abort”的确认问题；`walkUnsupportedNote` 的 `else => abort` 由
`check-walk-lockstep` 和 `check-tag-placement` 在构建期守住。

各条修复后的共同验收：重建后 `BUILD OK`；Debug 677/677、`./work/run-unit.sh` 82/82、
`./work/run-reject.sh` 99/99、`./work/gates.sh` 41/41；对应 `*-placement`／`*-reach` 事件逐项不变；
新 abort 不在语料命中。先做会改变放置判据的三条（`buildSuspensionGraph`、`LocalAddressFlow.classify`、
`zInstResultReadsStayInRun`），再做严格化（collect、冗余 contains、owner helper），
`analyzeSpills` 的 void definition 先取证再定。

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
