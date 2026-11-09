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

### 1.5 放置判据的维护契约未落盘（open，文档/维护）

**现状（2026-11-09 收口）**：判据侧的四个节点已全部落地——发射序控制流图（`SuspensionGraph`）、
五条按需提升路径统一到 `crossesSuspend`、B 类 escape 的 `br` 派生、spawn 展开审计改读跨挂起并让
`seg_of` 退役。机制与读数在 `docs/discussions/2026-11-09-cfg-reachability-placement.md` 的 §4、§8、
§11、§12，判词在 `closed-issues.md` 的「跨挂起存活的判据」与「地址经块结果传递」两行。本条是紧接着
要做的一件事：把“新增一个 tag / 挂起点 / 容器时得同步什么”写成可执行的规则，路径见下面的**目标**。

**分类**：文档/维护契约，不是运行期性能问题，也不是 pass 内部正确性缺陷。目标是把“新增/修改
lowering 时必须同步哪些表、注释、门和测试”写成可执行的规则；不改变当前放置行为。

**症状**：`LocalAddressFlow` 的 `classify` 用 `else => escape` 兜住“看见但读不懂”的 use，但
`OrderWalk` / `SuspensionGraph` / `UsersIndex` / 隐藏 z 操作数的完整性没有同等的成文清单。相关
规则目前散在 `z-spec.md` §3.1、`docs/discussions/2026-11-09-cfg-reachability-placement.md`、
`docs/discussions/2026-11-07-local-address-placement-escape-analysis.md`、源码注释和锁步门里；
不同读者会得到不同的“新增一个 tag 要改什么”的答案。尤其注意，旧清单里的
`useIsLoopCarried` / `suspendPointRunsAfterUse` / `isValueRedefinedBefore` 已被 CFG 可达性取代，
`local-promotion` 的 reason 词表也已是 `no_segment`／`crosses_suspend`／`address_outlives_run`／
`missed_ref`／`unmodeled_operands` 五条；不能再按旧段号/回边屏障写维护规则。

**机理**：分类表的 fallback 只保证“节点看见了但分类不懂”的 use 安全；新增 suspend/control-flow/
container/z 操作数时，如果 `OrderWalk`、`SuspensionGraph` 或 `UsersIndex` 没看见该 use，fallback
不会触发，结果是真实的漏提。反过来，新增 access/derive tag 只加分类、不加正反钉，也无法证明
判据没有被写反。两类风险必须分开记录。

**目标**：按三步落盘，暂不改代码行为：

1. 在 `docs/discussions/2026-11-09-cfg-reachability-placement.md` 增加“维护契约：新增 suspend /
   control-flow / z 操作数 / AIR tag 时必须同步什么”。至少覆盖：
   - 新增 caller suspend point：`OrderWalk.walk`、`suspend_points`、`SuspensionGraph` 的
     `resume_of`／`ordinal_of`／`suspend_nodes`／`separation`，以及 `z_yield`/`z_call` 之外的
     新形状测试；
   - 新增 container/control-flow tag：`OrderWalk` 的成员链（`first_of`／`next_in_body`／
     `node_body`）与 `buildSuspensionGraph` 的边规则，`check-body-container-lockstep.py` 的
     覆盖；
   - 新增 z 原语或隐藏操作数：`UsersIndex` 或专用扫描（`checkSpawnArgs` / `Air.ZSpawn.first_call`
     是前例）、`Air.Call`／`Air.ZSpawn` 布局锁步、AIR 门；
   - 新增 access/derive AIR tag：`classify` 的分类与正反钉；读不懂时保持 `escape`；
   - 改 carrier/cell：保持一位 carrier 的安全方向（若扩成字段位图，未知/动态/超宽必须饱和）；
     cell 只跟直接 alloc 的一层内容，`memcpy`/二级 cell 保持 escape；
   - 改 integer roundtrip：检查构建下 `@ptrFromInt` 的 `bit_and`，不要断言 Debug/ReleaseFast
     放置一致；
   - 改 reason/log：只使用当前五条 reason，保持 `local-promotion` 事件与门读数一致。
2. 在 `OrderWalk`、`SuspensionGraph`、`classify`、`checkSpawnArgs` 的源码注释各写一条短规则，
   规则本身说明“同步什么”，不写 `docs/` 路径（源码注释必须自足，`check-source-doc-refs.py` 守）。
3. 对旧清单逐条做一次审计（保留/改写/删除），把“已由 CFG 取代”的 `loop_carried` 屏障和
   “先 record-only”这类与当前纪律冲突的条目明确退役；只有审计发现**当前确实缺少门/测试**的
   项，才另开 open 条目，带症状、修法、验收和回归钉。

**不做什么**：不把整份维护清单塞进 `open-issues.md`；不改当前放置行为；不改 `tests/` 的值断言；
不新增用户可见拒绝；不复制 `z-spec.md` 的判据正文；不把“新增门”当作“先加门再想语义”。

**验收**：

1. 设计稿出现“维护契约”一节，覆盖上述变更面，并明确旧 `loop_carried`/`record-only` 条目的状态。
2. 四处源码注释各有一条可执行的同步规则，且不引用 `docs/` 文件或临时对话。
3. 旧清单审计表完成：每条标为“已有规则/已有门/已过时/缺口”；缺口才进入新的 open 条目。
4. 该轮只改文档与注释时，`section-map`、`glossary`、`spec-refs`、`source-doc-refs` 全绿；
   若同时改源码，再跑全量 `run-tests`、`run-reject`、`run-unit`、`gates` 与 Release*。

**回归钉**：当前 CFG 判据的钉子 `tests/local-loop-exit-not-carried.zig`、
`tests/local-derived-address-{same-segment,cross-segment,loop-carried}.zig`、
`tests/local-br-block-result.zig`、`tests/loop-carried-local.zig`；门
`local-address-reach`、`live-across-suspend-reach`、`check-body-container-lockstep.py`、
`check-walk-lockstep.py`、`check-air-data-lockstep.py`。

**读数**：当前水线以 `open-issues.md` §5 为准；本条不新增性能读数，只要求维护契约落盘后，
后续新增 tag 的改动能引用同一组门与钉子。

**参考**：`src/z_lowering.zig` 的 `OrderWalk`、`SuspensionGraph`、`LocalAddressFlow`、
`classify`、`checkSpawnArgs`；`docs/z-spec.md` §3.1；`docs/closed-issues.md` 的
「跨挂起存活的判据」与「局部地址放置」；`docs/discussions/2026-11-09-cfg-reachability-placement.md`
§3、§5、§8；`docs/failure-handling.md` 的 lockstep 门说明。

### 1.6 函数体落空会走进 yielded edge（open，健壮性）

**分类**：发射器尾部的结构契约，不是当前可触发的错值。

**症状**：`emitBody` 收尾的注释写的是“函数体没有 join，落空即继续走进 caller 紧随其后追加的尾部”，
而 `emitPlan` 改成先 `flushYieldEdges()`（每个 `zcall` 站点的 `store pc = ordinal + 1; z_br yield_label`
块）再铺 shared done/yield exit pair。于是“函数体落空”的落点从 `done_label: ret .done` 变成第一个
yielded edge 块：会写一条 resume ordinal 再 `ret .yielded`。

**机理**：Sema 的 AIR 体总以 terminator 或自身以 terminator 收尾的容器结束，所以今天到不了那条
边；但这条契约既没写进注释也没被断言：新增的 `exit_pair` 只数“恰好两条 native ret、各自紧跟
done/yield 标签”，而落空不改这两个数；`checkEmitOrder` 的支配校验甚至会照 `collectBlockTargets`
的“无 terminator 就落进下一块”把这条边接上，于是它看起来跟普通边一样。

**修法**：二选一。① 把 `flushYieldEdges()` 挪到 exit pair **之后**（label id 与位置无关：
`checkEmittedBody` 按 id 建块表，`zcall-pc-store` 门断言的是“store 在 yielded 目标块、该块只有
call 块一个前驱”，与块位置无关）；② 保持顺序，把落空变成显式跳（`join == null` 时也追加
`z_br done_label`），或对“body 0 不以 branch 收尾”加一条 `abortCompilation`。

**验收**：`emitBody` 尾部的注释按新顺序改写（现状描述，不写变更史）；`tests/zcall-pc-store.zig`、
`tests/zcall-tail-cancel-*.zig` 与门 `zcall-pc-store`、`zcall-tail-cancel` 仍绿；若选 ②，用
`tests-probe/` 先证伪再转正一条断言。

**不做什么**：不为这条边加 shadow 门；不改 emitter 的两条 native ret 形状。

**回归钉**：门 `zcall-pc-store`（它已断言 yielded edge 块的前驱集合 = {call 块}，落空边一旦接进去
就红）；`checkEmittedBody` 的 `exit_pair` 块。

### 1.7 `SuspensionGraph.resumes_can_reach` 没有读者（open，代码卫生与编译期成本）

**分类**：死状态，不改任何判定；影响的是每次定义查询的扫描量与读代码的人。

**症状**：这张 `node_count × words` 的行集在 `buildSuspensionGraph` 里分配、置零、按每个挂起点的
续点播种，并参与那份 `while (changed)` 不动点，但**没有任何读者**：`separation` 用的是
`ensureScratch` 里按定义现算的 `cut_rows`。

**机理**：判据从“两张全局表（`can_reach_suspend` ∩ `resumes_can_reach`）”收敛成“一张全局表 ∩
一张按定义剪枝的行集”时，`cut_rows` 接替了 `resumes_can_reach` 的位置，后者没跟着退役。它还把
`changed` 置真，因此每次 sweep 都可能多跑一轮；而 `ensureScratch` 每换一个定义就重算一遍，这笔
成本乘在“定义数 × 节点数 × words”上。`SuspensionGraph` 的字段注释现在把它与 `can_reach_suspend`
并列描述成“回答每个放置规则的那两行”，读者会顺着注释去找它的消费者。

**修法**：二选一。① 删字段、删播种、删那半 sweep，并把 `separation` 的 doc 改成“一张 `cut_rows`
表按定义重建”；② 让 `ensureScratch` 以它为基础（复制 use 所在节点的行再剪 def 路径），省掉每次
定义的整轮前向传播。

**验收**：`run-tests`/`run-reject`/`run-unit`/`gates` 全绿，且 `alloc-placement`、`spills-placement`、
`locals-placement`、`frame-bytes` 的读数逐项不变（这条只改分析过程，不该改任何判定）。

**回归钉**：无新钉子；`local-address-reach` 与 `live-across-suspend-reach` 的计数必须逐字节一致。

### 1.8 `bodyIsInLoop` 缺失属主 body 时的回退方向与注释相反（open，保守方向一致性）

**分类**：一致性（代码与注释相反），代价只在性能；不影响正确性。

**症状**：`body_tree.body_of.get(owner) orelse return false` 在“找不到属主 body”时回答“不在环里”，
而同一函数开头的注释写的是“owner 关系成环是 body-tree bug，按环内处理才是放置的保守答案”。

**机理**：环判定的两个方向代价不同：误判“在环内” ⇒ 该形参保留序言 load（一次 drive 一条，退化到
旧基线）；误判“不在环内” ⇒ per-reader load 落进循环（每轮一条）。正确性不受影响（形参槽
write-once，per-reader load 仍支配自己的读者），所以这是一条“读者会按注释改代码”的不一致。

**修法**：让代码跟注释一致（缺失属主 body ⇒ `return true`），或把注释改成“缺属主 body ⇒ 视为
不在环内，代价是每轮一条 load”并写明为什么接受。

**验收**：门 `zfn-param-load` 四例三落点不变（`late` 的读者块、`loop` 的 `Entry`、`both` 的两侧）。

**回归钉**：门 `zfn-param-load`；`tests/zfn-param-{late-done,sparse-read,loop-switch,both-mut}.zig`。

### 1.9 `exit_pair` 断言靠 `||` 短路才不越界（open，可读性）

**分类**：自检断言的可读性，不是缺陷。

**症状**：`tagOf(sema, body[done_at + 1])` 只在 `native_ret_positions[0] == done_at + 1` 时求值
（`or` 短路），此时下标必有效；yield 那侧同理。逻辑对，但 grep 不到任何“这个下标没检查、靠什么
保证”的说明，改这个断言的人会以为漏了边界检查。

**机理**：断言本身在写一条“恰好两条 native ret、各自紧跟 done/yield 标签”的结构性质，`or` 的
求值顺序是这条性质的一部分（相等 ⇒ 位置存在），不是顺手写法。

**修法**：显式写出 `done_at + 1 < body.len` 前置，或在该分支上补一句注释说明短路是刻意的。

**验收**：`./work/build.sh` 绿；无行为变化。

### 1.10 `SuspensionGraph` 没有单测（open，测试缺口）

**分类**：测试覆盖缺口，不是已知缺陷。

**症状**：五个放置站点收敛到 `separation` 一个判定、`LocalPromotionReason` 从六条降到五条、
`live-across-suspend` 只在“发射序看不出的那一种”上打，但单测数前后都是 76/76，`SuspensionGraph`
一行单测也没有。

**机理**：`separation`/`ensureScratch` 是纯切片运算（`reach`/`cut_rows` 位集 ＋ `pos_of` 一张
`InstTable`），设计档里那四条实现期修正正是“边界形状”：绕回定义的路径剪枝、种子不落在 def 上、
cleanup 体不可达时按发射序、`witness >= use` 判回边。语料只能通过 `alloc-placement` /
`spills-placement` 的计数间接观察；把剪枝写成“def 在 loop 里才剪”会让 `switch_dispatch` 形状
静默丢精度而全绿。相比之下 `brNamesContainer` 这种小得多的规则已经有单测。

**修法**：手搓 `SuspensionGraph`（字段都是普通切片）＋一个只填 `pos_of` 与 `suspend_points` 的
`OrderWalk` 桩，为四条修正各写一条 `test`；`ensureScratch` 不需要 `Sema`。

**验收**：`./work/run-unit.sh` 单测数上升且新例全绿；不放宽任何既有语料或门。

**回归钉**：四条新 `test` 块本身；门 `live-across-suspend-reach`、`local-address-reach` 的计数不变。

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

指纹 `6628696b44330ba43d37616c82a2e529a43f6849947ddf4a61dfb093b114a0df`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh` **663/663 PASS**；`./work/run-reject.sh` **98/98 REJECT**；
`./work/gates.sh` **40/40 pass / 0 red / 0 skip**。全量 ReleaseSafe **663/663**；全量 ReleaseFast
**662/663**，唯一 `resume-after-done-panics` 是 Debug/ReleaseSafe-only 的 guard panic 用例（Fast 无
safety guard，按设计不适用）；`-OReleaseSmall` 未在本指纹复跑。

语料 **663 例**（本轮新增 16 例）：`zcall-pc-store`、`zcall-tail-cancel-{pure,cleanup}`、
`zcall-tail-effect` 四例钉 pc store 与 cancel guard；
`local-derived-address-{same-segment,cross-segment,loop-carried}`、`local-call-return-address`、
`local-drive-arg-{same-run,cross-segment}`、`local-br-block-result`、`local-loop-exit-not-carried`、
`zfn-param-{late-done,sparse-read,loop-switch,both-mut}` 十二例钉放置；reject 语料 **98 例**。门新增
`zcall-pc-store` 与 `zcall-tail-cancel`，前者读 yielded 边的 pc store 位置，后者读纯 tail 的
guard 省略与保留 guard 的 `{1, 2000}` 权重。帧字节与放置读数见 `perf-baseline.md` §2.19；
本项的 AIR/IR 与权重读数见 §2.22。

形状读数随条目走：本指纹上的循环普查是 pre-IR **39 lost/1,125 zfn**（37 用例），`-OReleaseFast`
后 **10 lost／2 natural／27 无环**，判词与逐例读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改
单入口」；本文只记验证读数，不复述各条的形状读数。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
本文仍留的 1.4 里标注 `9c1dcbeb` 的是本轮审计构建的形状读数；该构建不是 §5 水线，未做全量水线
复测，水线仍以本节指纹为准，改动编译器后需重建重测。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
