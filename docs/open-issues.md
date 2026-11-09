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
与 `failure-handling.md` 的日志表目前同批一致**（35 个事件、46 条 `log.*`、38 个 helper 字段；
无 `getenv`／`ZIG_CO_`，无 `std.debug.print`，只有一条 `log.err`）；残留集中在 **promotion 分类**
（声明五条、可达三条）、**退役段号词法**（`no_segment`／`local-no-segment` 及外围 `segment`／
`loop_carried` 注释）、**gate 的单向牙齿**（`logLoweredAirViolation` 的 call-site fmt 不受检），
以及本轮 cleanup-entry 新放置的**序言 sweep 覆盖顺序**缺口。

### cleanup entry 的共享形参 load 可被序言 all-uses sweep 覆盖（open，放置／诊断）

**分类**：放置优化与诊断准确性，不是错值。序言 load 与被覆盖的 cleanup load 读同一个帧槽，
所以被覆盖的 reader 仍读到正确参数；损失的是 cleanup 每任务一次的静态成本（退回每个 drive 一条）
和一条死 load，同时 `param-cleanup-load` 的 `reader_count` 与 `param-root-set` 的 `placement`
会说一个没有发生的放置。

**现状**：`BodyPrologue.rewriteStorage` 在 `prologue_readers` 非空时先发射序言 load 并调用
`redirectUses(inst_count, arg_inst, ...)`（`src/z_lowering.zig:12526-12538`），**之后**才处理
cleanup 组（`:12540-12553`）与 `groups`／`plain_readers`（`:12555-12568`）。`redirectUses` 遍历
`0..inst_count` 的每条原始指令，把所有剩余的 `arg_inst` 操作数改成序言 load；cleanup reader 的
操作数已经不再是 `arg_inst`，于是随后的 `redirectRead`（`:12772`）走 `walkInstruction(.replace)`
时找不到旧值，**静默 no-op**。cleanup load 被 `registerLoad` 挂在首成员前，但没有任何读者；
`param-cleanup-load` 仍按 `group.readers.items.len` 打印 `reader_count`。

**机理**：`prologue_readers` 非空 + cleanup 组同时存在有两条来路：①普通 reader 退回序言
（`driveRootSet` 返回 `multiple`、根在容器内、图节点缺失等，`fallback_to_prologue` 为真），
②cleanup reader 自己退回序言（cleanup body 或首成员缺失、属主链 `.missing`）。①的现实形状：
循环体里在 `zcall leaf(k)` 之前还有另一个 `zcall`（`zcall` 不切同 drive 环），或循环本身位于一个
`@yield` 之后；这让 `zcall leaf(k)` 的 `k` reader 成为环 reader，且 `driveRootSet` 返回
`multiple`（首驱根 + 前一个挂起点的续点根）。这时 `prologue_readers` 含 `zcall` reader，sweep 把
cleanup reader 一并改成序言 load。②时 `fallback_to_prologue` 为假，sweep 还会顺手覆盖本应去
preheader／reader 旁的普通 reader。

**修法**：把 `redirectUses` 的 all-uses sweep 移到**全部** `redirectRead`／`loadRedirect` 之后，
一次收尾；序言 load 仍可在前面发射（它只要求支配所有读者，块内顺序不影响）。或让 sweep 跳过
cleanup 组／`groups`／`plain_readers` 的用户。`redirectRead` 应返回／断言“确实替换了一个引用”，
让双重改写在 Debug 构建里响亮失败，而不是静默留下死 load。

**验收**：新增或扩展现有用例，让参数同时出现在多根环 reader 与 cleanup reader 中（最小的改法是把
`tests/zfn-param-cleanup-loop.zig` 的循环体改成先一个 `zcall`、再 `zcall leaf(k)`，或把整个 loop
放到一个 `@yield` 之后）；`zfn-param-load` 的 `cleanup-entry` shape 不只检查 cancel target 里有
load，还要检查这条 load 的结果被 cleanup body 内的 reader 使用；全量矩阵与 Release*。

**回归钉**：上述用例；`param-cleanup-load` 的 `reader_count` 与真实重定向数一致；`zfn-param-load`
的 `cleanup-entry` pin 增加“load 有使用”的判据（当前只查存在性，死 load 也能绿）。

**参考**：`src/z_lowering.zig` 的 `rewriteStorage`／`redirectUses`／`redirectRead`／
`registerLoad`；`work/tools/gates/check-zfn-param-load.py` 的 `cleanup-entry` 分支；
`docs/perf-baseline.md` §2.24；`docs/closed-issues.md` 的「cleanup body 的形参 load 按一次性入口放置」
（该行的“重定向全部 reader”在本混合形状下尚未成立，重开判据没有覆盖它）。

### `LocalPromotionReason` 声明五条，只有三条可达（open，分类／日志）

**分类**：日志词表与 spec 的同步债，不是行为缺口。两个成员永远打印不出来，却被文档、spec 与讨论稿
当作现行分类引用。

**现状**：`LocalPromotionReason`（`src/z_lowering.zig:8068`）有
`no_segment`／`unmodeled_operands`／`missed_ref`／`crosses_suspend`／`address_outlives_run` 五个成员；
`LocalAddressFlow.note` 只出现三张 reason，共四处调用：`no_segment`（`:8225`）、`crosses_suspend`（`:8234`）、
`address_outlives_run`（`:8527`，以及 `:8239` 的 `merge` 状态冲突）。`unmodeled_operands`（`:8075`）全文只
出现声明本身；`missed_ref`（`:8079`）只以 `Failure.Internal.Check.EmittedBodyViolation.missed_ref`、
`LoweredAirViolation.operand_walk_missed_ref` 等**同名 token** 出现，从未作为 promotion reason 被
`note`。原因是两种形状在放置前就把整个 body 拒绝了：`buildUsersIndex` 对
`missed_refs[inst_idx]` 返回 `emittedBodyFailure(.missed_ref, ...)`（`:7965`），对
`!outcome.ok` 返回 `instructionFailure("operand-walk", ...)`（`:7972-7975`）；
`localStaysOnStack` 根本走不到这两种情况。`trackedOperandState` 的
`if (!outcome.ok) return .address;`（`:8249`）是同一不可达分支，且它把“读不懂”降级成裸地址，
与 `LocalPromotionReason.unmodeled_operands` 注释承诺的“无法证明隔离”方向相反；今天靠
`buildUsersIndex` 的前置拒绝才没有后果。

**文档漂移**：`z-spec.md` §3.1 的 ①–⑤（`:258-263`）与 §6 第 7 条（`:524`）把 `missed_ref` 写成
“进帧并报 log.err”；现行代码是**拒绝整个 body**（`emit-verify-missed-ref` 或
`operand-walk`），没有进帧。`z-lowering-maintenance.md:128-129/133/184`、
`closed-issues.md:32/51/58`、`discussions/2026-11-04-placement-family.md:107/397`、
`discussions/2026-11-07-local-address-placement-escape-analysis.md:331-340/599`、
`discussions/2026-11-09-cfg-reachability-placement.md:386-387/561` 与
`discussions/2026-10-26-promotion-and-spill-on-demand.md:12-13/670` 都仍写“五条”。
2026-11-07 的讨论稿明说保留这两个成员是“为了不改变日志词表与外部工具的解析面”；今天没有任何工具
解析它们：`frame-bytes.py` 的 `PROMOTION_RE` 是 `(\w+)` 通配，`check-live-across-suspend-reach.py`
也是通配，`check-local-address-reach.py` 只硬编码 `crosses_suspend`／`address_outlives_run`。
`conventions.md` §7.2 已把“保留旧日志键以免动 schema”列为禁止项，这条兼容理由已失效。

**修法**：删掉两个成员；把 `localStaysOnStack`／`decide` 的 out-param 改成
`?LocalPromotionReason`（`null` = 留栈），或保留 bool 但在 `localStaysOnStack` 的每条 false
路径上 `alwaysAssert` reason 已写；删掉 `SlotLayout.init` 的 `.no_segment` 死初始化
（`:11850`）；把 `trackedOperandState` 的不可达 fallback 改成 `abortCompilation`（保留守卫，但不再
降级成 `.address`）。同一批改 spec 的 ④/⑤（改成“users index 在放置前拒绝”）、maintenance §2.7／§3、
closed-issues 的 32/51/58 行、上述讨论稿的现行锚点；`perf-baseline.md` 的历史 reason 读数是测量水线，
不重写。

**验收**：无行为变化；`log-schema` 与读日志的门；全量 `run-tests` 抽查（该删除不改变任何放置）；
任何构建日志里不再出现 `reason=missed_ref`／`reason=unmodeled_operands`。

**回归钉**：给 `check-log-schema.py` 加 `PROMOTION_REASONS` 词表，断言“源码 enum 成员 == 至少一处
`.note(.x` 的生产者 == 词表”；这样以后新增或删除 reason 必须同批改 gate 与文档。删除成员时同步删除
`docs` 里的五条枚举，避免再次出现“声明的词表大于可打印的词表”。

**参考**：`LocalPromotionReason`、`LocalAddressFlow.note`／`decide`、`localStaysOnStack`、
`buildUsersIndex`、`trackedOperandState`；`work/tools/gates/check-log-schema.py`；
`work/tools/instruments/frame-bytes.py`；`work/tools/gates/check-live-across-suspend-reach.py`。

### `no_segment`／`local-no-segment` 是退役段号模型的词法（open，术语）

**分类**：命名与本仓库自己的 §7.2 纪律冲突；未改行为。

**现状**：`LocalPromotionReason.no_segment`（`:8072`）的注释自认“The name is the one the counts and
the log schema use; the question behind it is membership in the order walk, not a segment number”；
`local-no-segment`（`:8221`／`:8573`）是同一判据的子规则诊断。2026-11-09 的讨论稿（`:453`）也记着
“`no_segment` 这个名字保留——门与日志 schema 用它”。这正是 §7.2 禁止的“旧日志键反向约束代码”：
名字说段号，判据说 order walk 成员关系。建议一次改成 `not_laid_down`（reason）／
`local-not-laid-down`（事件）：`src` 的两处 `note` 与两处 `log`、`check-log-schema.py` 的 `EVENTS`、
`failure-handling.md` 的事件表、`z-spec.md` §3.1 ①、`z-lowering-maintenance.md` §2.7／§3、
`closed-issues.md:32/51`、讨论稿的现行锚点；`perf-baseline.md` 的历史 `no_segment` 行是读数，保留。
没有测试硬编码这个 token（`check-local-address-reach.py` 不查它，`frame-bytes.py` 是通配），改名
不会碰行为。

**外围同类残留**（单独扫，别把历史读数一起改）：`work/gates.sh:321` 仍说“a loop back edge must
report loop_carried”，而 gate 实际查的是 `crosses_suspend`；
`check-local-address-reach.py` 的 docstring 与用例名仍是 `same-segment`／`cross-segment`；
`tests/` 里约 104 个文件用 `segment`／`segs` 描述 run（其中含 “Boundary survey” 历史记录）；
`tests/local-br-block-result.zig` 的用例名 `loop_carried` 也是退役 reason 名。代码与 gate 的判据
本身已是 run／`crosses_suspend`；这些是注释／用例名层，改名要单独扫。

**验收／回归钉**：`log-schema`；全仓 grep 旧 token 只应命中历史读数与讨论稿的“当时记录”段落；
`docs/failure-handling.md` 与 `z-spec.md` 同批。

### `log-schema` 只做单向 membership，`logLoweredAirViolation` 的 fmt 不受检（open，schema／工具）

**分类**：门的牙齿缺口；当前事件／字段集合本身是干净的。

**现状**：`check-log-schema.py` 只检查“代码里出现的 event/field 已在 allowlist”，不检查
“allowlist 里的每个 event/field 仍被使用”，也不检查 `failure-handling.md` 的表与 allowlist 相等；
`reason=` 的取值完全不在它的词表里。最具体的缺口是 `logLoweredAirViolation`
（`src/z_lowering.zig:406`）不在 `FMT_HELPERS`（gate `:172`）：它本身是 `log.debug("self-check: {s} " ++
fmt, ...)`，而 11 个 call site（`:3430`–`:3640`）的 `fmt` 字面量（`payload_offset`／`body_len`／
`depth`／`cap`／`target_inst` 等）从未被检查。实测：把 `:3434` 的 `body_len={d}` 改成
`body_lenX={d}`，`check-log-schema.py --file` 仍打印 `OK ... 35 event names`。

**修法**：把 `logLoweredAirViolation` 加进 `FMT_HELPERS`（它的第一个字面量就是 `fmt`，与
`emittedBodyFailure` 相同）；加反向集合断言（每个 `EVENTS`／`FIELD_KEYS` 至少命中一次）；
从 `docs/failure-handling.md` 提取 `` `event: `` 表并与 `EVENTS` 比较；加
`PROMOTION_REASONS`（见上一条）。`sweep-gate-teeth.sh` 可为这个 helper 加一条 mutation。

**验收**：上面的 doctored copy 必须报红；`gates.sh` 全绿；无行为变化。

**回归钉**：`log-schema` 与 `sweep-gate-teeth.sh` 的新 mutation；`failure-handling.md` 的表成为
gate 的输入，而不是纯人工承诺。

### `UsersIndex` 注释说“所有消费者都用索引”，三处仍逐定义全扫（open，技术债）

**分类**：旧“逐对 operand walk”架构的遗留；正确性无碍，成本与注释不一致。

**现状**：`buildUsersIndex` 的注释（`:7937`）说“Every consumer used to walk every instruction once
per definition, so the index turns a per-pair operand walk into a per-instruction one”；但仍有：
`countReads`（`:7792`，在 index 之前，`:11588` 调用）、`zInstResultReadsStayInRun`（`:8594`，
`:8604` 的 `for (0..inst_count)` 对每个 `z_inst` 调 `walkInstruction(.find)`）、
`valueContainerStaysOnStack`（`:8707`，`:8722` 同样）。后两者在 index 之后（`analyzeSpills`／
`SlotLayout`），可以用 `order_walk.users.usersCursor` 取已报告的 reader，再对 `br` target 与
missed-ref 做定点补充；`countReads` 在 plan tables 阶段，需要把 index 构建前移，或明确保留 O(n)
并改掉“所有消费者”的注释。

**修法**：优先改 `zInstResultReadsStayInRun` 与 `valueContainerStaysOnStack`（索引已在手，收益直接）；
`countReads` 单独评估（它只需要“这个 z 指令有没有别的 laid-down 读者”，可改成一次索引查询）。
若暂不改，至少把 `:7937` 改成现在时的事实，并记录“仍有三个 O(defs × air_len) 扫描”的例外。

**验收**：改索引时用 `check-local-address-reach.py`／`check-live-across-suspend-reach.py` 的计数
确认放置不变；`run-tests` 全量；如需报成本，用 `perf-baseline.md` 的编译时间／计数口径。

### 历史叙事注释与两条小的一致性债（open，清理）

**分类**：AGENTS §2 的“记现状与理由，不记改动史”；另两条是死初始化与格式规则不一致。

- 历史叙事：`Separation.forward` 的“retired segment-number criterion”（`:6884`）、
  `buildUsersIndex` 的“used to walk”（`:7937`）、spill 类型的“took the same path”（`:8053`）、
  `lowerFnBody` 的“shape used to fall through every route”（`:1985`）、
  `assertFrameSignature` 的“comparing emission segments”（`:11296`）、
  `dominatorIntervals` 的“used to run”（`:10463`）与 `checkEmittedBody` 的“used to hold”（`:10824`）。
  这些句子读起来像 changelog；改成现在时的规则／理由即可，不改行为。
- 死初始化：`SlotLayout.init` 的 `var promotion_reason: LocalPromotionReason = .no_segment;`
  （`:11850`）永远会被 `localStaysOnStack` 覆盖；纳入 `?LocalPromotionReason` 改造（见五条那条）。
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

指纹 `e1b9750e90a4bf8228b031a1157efcb36de1b594c02f831cd83ba2d46bb30b96`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **675/675 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本项改形参 load 的放置判据与 `param-cleanup-load` 事件，按“改放置判据”的口径补齐全量 Release*：
ReleaseSafe **675/675**、ReleaseFast **674/675**、ReleaseSmall **674/675**（唯一
`resume-after-done-panics` 为 safety-only）。未跑的模式不隐含通过。

语料 **675 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
