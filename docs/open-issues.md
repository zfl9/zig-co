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

### 批量编译中推断错误集 zfn 触发 InternPool 函数声明断言（open，编译器）

**分类**：编译器崩溃；只在 batch unit（多个 case 模块共享一次编译）里出现，单文件编译不复现。

**症状**：`./work/run-tests.sh` 生成的批量根同时包含 `tests/zfn-inferred-ret.zig`（推断错误集
zfn）与 `tests/zfn-erru-multitask.zig` 或 `tests/zfn-erru-nested.zig` 时，stage3 在
`src/InternPool.zig` 的 `getFuncDeclIes`（`.existing => unreachable`）中止，栈经
`src/Sema.zig` 的 `funcCommon`／`zirFuncFancy`；终端只留下
`Panicked while dumping inner panic stack: reached unreachable code`。三个文件各自单文件编译、运行都正常。

**机理**：批量根把多个 case 模块放进同一 compilation/InternPool。带推断错误集的 zfn（`!T`）在
`funcCommon` 里登记函数声明时，`getFuncDeclIes` 的缓存已经存在一个 tentatively inserted 的函数类型，
代码走 `.existing => unreachable`。单文件时每个模块只有一个这样的声明，批量后同一编译里同时出现
多个推断错误集与 error-union 用例，触发这条断言。断言不是语义拒绝，是编译器状态未覆盖批量形状。

**现状（临时 workaround）**：`work/tools/gen-case-batches.py` 把含推断错误集 zfn 的 case 全部标为
legacy（单文件编译）。这是根因的临时绕行；unit 尺寸上限已去掉，生成器只按 `ZTaskContext` 的
`Result`／`ResumeArg` 兼容键分组。2026-11-09 在指纹 `56785bdc` 上实测：含 474 例的单个 unit
编译通过，未复现 `getFuncDeclIes` 断言；因此尺寸不是必要护栏，真正避开崩溃的是 legacy 规则。

**修法**：在 `getFuncDeclIes`／`funcCommon` 处理 tentatively inserted 函数类型时，允许推断错误集的
第二次登记命中既有条目，或让批量编译的 InternPool 不把两个独立模块的同形声明当成冲突；修后删除
生成器的 inferred-error-set legacy 规则，只保留 context key。

**验收**：一个批量根同时包含上述三个用例时编译通过并运行；`./work/run-tests.sh` 全量 0 crash；
生成器 `--check` 仍覆盖每个 case 一次；无尺寸上限的全量矩阵仍绿。

**回归钉**：`tests/zfn-inferred-ret.zig`、`tests/zfn-erru-multitask.zig`、
`tests/zfn-erru-nested.zig`；批量根形状由 `work/tools/gen-case-batches.py --check` 与
`work/tools/gates/check-case-batches.py` 看住。

**参考**：`src/InternPool.zig` 的 `getFuncDeclIes`；`src/Sema.zig` 的 `funcCommon`／
`zirFuncFancy`；`work/tools/gen-case-batches.py` 的 inferred-error-set 检测；
`work/tools/gates/check-case-batches.py`。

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

**修法**：cleanup reader 单独分类（`cleanupBodyOf` 返回 cleanup body id），每个 cleanup body 在
**首成员**挂一条共享 load（`loads_by_user[first_inst]`；`emitBody` 的成员钩子在首成员前发射），
重定向该 body 的全部 reader；不查 owner 环频率，也不因 cleanup 内部循环退回序言。cleanup body
或首成员缺失才退回序言。`hasCycleWithinDrive` 只用于非 cleanup reader。

**验收**：cleanup 两侧测试的落点从“owner 环→序言／owner 外→每 reader”统一成“cleanup body 首成员
一条”；cleanup 内部循环的用例证明仍是一条；门 `zfn-param-load` 的 `cleanup-reader` pin 与
`param-cleanup-load` 事件；全量矩阵 ＋ Release*。

**回归钉**：`tests/zfn-param-cleanup-{outside,loop}.zig`；新增 cleanup 内部循环用例；
`param-cleanup-load`；`check-zfn-param-load.py`。

**参考**：`src/z_lowering.zig` 的 `emitCancelGuard`／`cleanupBodyFor`／`readerRepeatsWithinDrive`／
`cleanupOwner`；`docs/closed-issues.md` 的「序言无条件 load 全部用户形参」；
`docs/discussions/2026-11-09-param-load-placement-on-the-cfg.md` §4.2。

### cleanup body 的表示：side table 还是 zcall payload（open，表示面）

**分类**：表示面重构候选。用户提出：把 cleanup body 挂在 zcall 指令自己的 payload 上，是否比
`(func, 站)` 的 side table 少特判、少 bug。

**症状**：无已知缺陷；这是复杂度账，不是故障。

**现状**：`zirZDeferCleanup` 把成员写进 `air_extra`，把 `{off, len}` 记到
`Zcu.z_cleanup_ranges[(func_index, owner_ref)]`；`BodyTree.run` 再抄出 `cleanup_ranges`／
`cleanup_owners`／`cleanup_bodies` 三张平行表，cleanup body 的 `owner` 是 null，身份是
`BodyKey.cleanup_ordinal`。发射层零特例：`emitCancelGuard` 用
`emitBody(cleanup, done_label)` 铺下它。代价全在发射之前，四处可见：

- 发现：`findUnskipped`／`locateInstBody`／`assertLoweredAir` 各有一段 `CleanupBodyIter` 循环，
  因为任何容器 payload 都不引用它；
- 身份：`cleanupBodyForSite` 线性扫 `cleanup_owners`，`cleanupOwner` 经 ordinal 回查站点；
- 改写与回滚：`writeCleanupBody` re-point 表项，`AirSnapshot.cleanups` 单独快照它（`air_extra`
  的回滚不会带着表项一起退）；
- 契约：`cleanups_used` ＋ 发射后的 `abortCompilation` 记“这个 range 被 splice 过”。

以 body tree 为输入的枚举不需要额外入口（`collectBodyTagged`、order walk 的 cleanup 循环、
plan 的 `body_label`），因为 cleanup body 已经被表成 body；分界线在“从 main body 递归”还是
“遍历 body tree”。

**机理**：zcall 在 AIR 里是单条 `z_call`，cancel arm 由发射器合成，所以 Sema 分析 cleanup 时没有
一条现成的 guard 臂可挂。side table 是当时的表示选择，不是语义要求。它的代价形状是**记忆清单**：
每新增一个整体扫描器，作者必须知道 cleanup 不在任何容器的 payload 里。这个形状已经出过一次实测
缺陷：`tests/cancel-cleanup-two-sites.zig` 记着站点→cleanup 曾按 `cleanup_body_base + i` 推算，
前一个 cleanup 的嵌套 then-body 让第三个站点拿到别人的 cleanup，重复发射被 duplicate 检查抓住。

**修法（候选，未决）**：`z_call` 的 payload 已经带一个尾词（inner `.call` 的 index，`src/Air.zig`
的 `z_call` doc 写明，Sema 的 `zirZCall` 按 `Air.Call` 字段数 + 1 预留）。把尾词扩成三个
（inner index ＋ `{cleanup_off, cleanup_len}`），成员仍留在 `air_extra` —— AIR 没有重编号机制，
而 cleanup 在 zcall payload 写完之后才被分析，成员无法内联到 payload 之前；差的是**这对词住在
指令上**。cleanup 分析完按 index 回填，`expandSpawnOne` 对 `alloc_call_payload + 2/3` 的 hidden
参数回填是现成先例。`BodyTree.walkBody` 遇到 `.z_call` 时读这对词，把 cleanup 表成
**owner = `z_inst` 的 `.cleanup_body` 子 body**（`addBody` 的 parent-first 断言由“zcall 是已走查
body 的成员”直接满足）。`replaceZInstWithNoOp` 从不作用于 z_call（发射器只是不在扁平体里列出它），
所以 payload 在整条 lowering 期间都可读，包括发射后的接线检查。

删掉的：`Zcu.z_cleanup_ranges` 与它的 mutex 协议、`FuncCleanup`／`CleanupBody`／`CleanupBodyIter`／
`copyFuncCleanups`、`BodyTree` 的三张 cleanup 平行表与一致性断言、`BodyKey.cleanup_ordinal`、
`cleanupBodyForSite` 退化成 `childBodyId(owner, .cleanup_body, .none)`（仍是线性查表，但不再有独立
站点表）、`cleanupOwner` 的 ordinal 间接、`AirSnapshot.cleanups`、`cleanups_used`（契约由“有 cleanup
子 body 的站点不被 `collectCallTails` 省略”＋`emitCancelGuard` 的结构直接成立）。发现入口从
“迭代器 ＋ 循环”变成递归里的一条 `.z_call` 臂（`findUnskippedRec`／`locateInstRec`／
`assertBodyShape` 各一条），body tree 驱动的枚举不再需要单独循环。

留下的：`fallOffBody` 的 `.cleanup_body => no_node`（出口是 done label，不是容器的 join）；发射器
只在 guard 臂铺它；range 改写仍要 append ＋ re-point（只是从表项换成 payload 两词）。

成本与风险：`z_call` payload 布局 +2 词，要同步 `src/Air.zig` 的 doc、`Sema.zirZCall` 的预留、
`Sema.zirZDeferCleanup` 的回填、`decodeCallSite` 的读取，`src/Air/print.zig` 的 `writeZCall` 若打印
范围要跟着改。`writeCleanupBody` 之后该 zcall 不能再被改成 `dbg_empty_stmt`；当前顺序满足（所有
展开在发射之前，z_call 本来也不被替换），这条要写成 `writeCleanupBody` 的前置条件。

**验收**：`Zcu.z_cleanup_ranges`、`CleanupBodyIter`、`AirSnapshot.cleanups`、`BodyKey.cleanup_ordinal`
四处从源码消失；`BodyTree` 只剩一张 `bodies` 表；`body_tree.run` 之后
`childBodyId(owner, .cleanup_body, .none)` 命中每个站点；全量矩阵与 reject 行为不变；
`./work/gates.sh` 全绿（尤其 `air-data-lockstep`、`borrows`、`zcall-tail-cancel`、`zfn-param-load`、
`local-address-reach`）。

**不做判据与重开判据**：按“无症不重构”，本条目不是待办。补齐入口钉子的成本已经量过（两条用例、
不改产品，判词见 `closed-issues.md` 的「cancel cleanup 入口清单的钉子覆盖」），所以“补钉子太贵”
不构成改表示的理由；只有下列证据之一成立才动：又一次“新增整体扫描器漏掉 cleanup”的实测缺陷
落地（不是假设）；或因别的理由要动 `z_call` payload 或 cleanup 表示，同一处顺手收掉。都不成立时，
关闭为“不做”，判词与重开判据进 `closed-issues.md`。

**回归钉**：`tests/cancel-cleanup*.zig`（含两站点、spawn、resume、task query、labeled switch、
switch arm）、`tests/defer-zcall-result.zig`、`tests/cancel-scoped-defer.zig`、
`tests/cancel-switch-call-site.zig`、`tests/zfn-param-cleanup-*.zig`、
`tests-reject/rej-spawn-align-after-cleanup-rewrite.zig`；门 `zcall-tail-cancel`、`zfn-param-load`
（`cleanup-reader`）、`failure-origins`。

**参考**：`src/Zcu.zig` 的 `z_cleanup_ranges`／`ZCleanupKey`／`ZCleanupRange`；`src/Sema.zig` 的
`zirZDeferCleanup`／`zirZCall`；`src/Air.zig` 的 `z_call` doc；`src/z_lowering.zig` 的
`CleanupBodyIter`／`BodyTree.run`／`emitCancelGuard`／`cleanupBodyForSite`／`cleanupOwner`／
`AirSnapshot`；`docs/discussions/2026-10-28-defer-errdefer-lowering.md` §7；`docs/glossary.md` 的
cancel cleanup 与 cancel guard。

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

指纹 `56ea529c1d1211c9819f80b5046b990b47d4e38ad0e173306b9daf03f065ae1a`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **673/673 PASS**（批量 unit 与 `ZIG_CO_NO_BATCH=1` 逐例各一次；
unit 尺寸上限已去掉；含 `yield-before-loop` 的 continuation-root pin）；
ReleaseSafe **673/673**；ReleaseFast **672/673**（唯一 `resume-after-done-panics` 是 safety-only 用例，
与水线一致）；`./work/run-unit.sh` **82/82**；`./work/run-reject.sh` **99/99 REJECT**；
`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。ReleaseSmall 未复跑；未跑的模式不隐含通过。

语料 **673 例**、reject **99 例**、单测 **82 例**。
形参 load 的判定在 Debug 全量上打出 `param-root-set` **35** 行（有容器的环 reader）：
**17** 个 preheader（3 个首驱根、14 个续点根）＋ **18** 个多根退回序言；**10** 例命中 preheader。门 `zfn-param-load` 覆盖 **12** 个
pin（reader／prologue／preheader／switch-preheader／cleanup-reader 五种落点；preheader 含首驱根与 continuation-root 两侧）。形参 load 的放置改动只移动 load 的
发射位置，不改帧版式与 ABI，所以 `frame-bytes.py` 与 156 形状矩阵未在本指纹复跑；不把旧指纹的
读数当作本水线的一部分。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
