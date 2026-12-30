# 失败处理：拒绝通道、诊断与返回约定

本档规定 lowering pass 的拒绝通道、失败分类、fail-fast 原语、诊断日志与返回类型约定。
规则约束本 pass 的新代码。

## 1. 拒绝通道与机制选择

| 机制 | 用途 | 位置 |
|---|---|---|
| `Failure` + `error.ZLoweringFail` | 嵌套 decoder／expansion 拒绝 | 任意步骤 |
| `return false` | 普通谓词否定或 append 前无原因拒绝 | 调查与装配 gate（append 前） |
| `sink.fail` / `sink.absorb` | 记录首个失败／在边界消费 tag | `FailureChannel.FailureSink` |
| `alwaysAssert` / `abortCompilation` / `requirePresent` | always-on 内部不变量失败 | 见第 3 节 |
| `unreachable` / `.?` | 禁用；release 构建下是未定义行为 | 见第 3 节 |

`Failure` + `error.ZLoweringFail` 用于嵌套 decoder／expansion 拒绝：拒绝时把原因交给
`sink.fail` 并返回 `error.ZLoweringFail`。tag 承担控制流，原因走侧通道
（与 Sema 的 `error.AnalysisFail` + `zcu.failed_analysis` 同形）；拒绝因此走真实错误路径，
`errdefer` 在每条拒绝路径上生效。

`return false` 用于普通谓词回答“不”，或 append 前的无原因判定；append 前的拒绝不改 AIR，
调用方回退或向上传递。

`sink.fail(failure)` 记录原因并返回 tag，只在槽为空时写入（sticky，最早一次生效）。
`sink.absorb(err)` 是 body 边界唯一消费者：收下 `error.ZLoweringFail` 并断言原因已记录，
`OutOfMemory`／`AnalysisFail` 原样传播。sink 归 body 边界所有；body 级对象
（如 `Session`、`Plan`、`Emitter`、`EmittedBody`、`BodyPrologue`）的字段统一为 `failure_sink`，
局部量与参数统一为 `sink`。

`assert*` 是高层具名断言（`assertMatches`、`assertGraphEdges` 等），失败也走
`abortCompilation`。`unreachable` 与 `.?` 的禁用由 gate `unwrap` 保证。

选择机制时按以下顺序判断：

1. 普通谓词不匹配：`return false`。
2. 嵌套步骤无法继续：`return sink.fail(failure)`，原因与 tag 写在同一行。
3. body 边界：用 `sink.absorb(err)` 收下 tag，终端报告读取 `sink.first`。
4. 自产出的不变量：`check*` 回滚并返回 `internal.check`。
5. 内部不变量或 gate 已保证不可能：语句位置用 `alwaysAssert`，值位置用
   `requirePresent` 或 `abortCompilation`。

具体档位由第 2 节的分桶表与判定流程决定。
gate 上的 `return false` 是有探针覆盖的规范条款，不因精简行数而删除。

没有活调用方或没有诊断记录的通道不引入：`return .rejected`、
`todo(cond, why)` 不在本 pass 使用。新增调查联合或缺口日志前，先给出活调用方与一条诊断记录。

## 2. 失败分类与报文

用户裁定（2026-10-20）：失败按修复者分档，不按检查所在位置分档。
每新增一个检查就确定其档位，不逐次重新推导。

用户裁定（2026-11-15）：分类轴只回答谁能修复，运输轴回答能否把 `Failure` 带回；
两轴独立，与严重性无关。`Failure.Internal` 表示归责对象是编译器自身。
`internal` 的终端报告是内部编译器错误（ICE，internal compiler error）：
`reportInternalFailure` 以 `z lowering pass: internal compiler error` 开头，附加 note
`this is a compiler bug, not a problem with the program`，再按 `check`／`decode` 点名。
`decode` 也走 ICE；同一事实在别处 panic 时按本节规则归位。

| 失败对象 | 能带回 `Failure`（回滚并给定位诊断） | 带不回（panic） |
|---|---|---|
| 用户能改 | `shape`：`nesting_limit`、`spawn.*` | 不存在：形状必须能措辞 |
| 用户改不了 | `internal.check`／`internal.decode`／`internal.unlowered_z_inst` | `abortCompilation`／`alwaysAssert` |

无法措辞的形状成员进不了 `Shape`：`reportShapeFailure` 对 `Shape` 穷尽 switch，
因此 panic 路径只属于 `internal` 或内部不变量，无法用于报告形状失败。

`Failure` 顶层只有两个类：`shape` 是用户能改的形状，`internal` 是编译器自己的产出未通过检查。
`internal` 的 `check`／`decode` 与 `Shape` 的成员只作为措辞和日志的 payload。
`FailureSink.first` 是 `?Failure`，只在空槽时写入：最早一次拒绝成为终端报告读取的结果，
未记录时为 `null`。`internal` 还有一个 `.unlowered_z_inst`：普通函数留下的协程指令不进 `first`，
只在没有已记录失败时作为终端报告的 fallback。

两个类各自的成员只能装本类能够措辞的内容：

| 类 | 成员 | 装什么 |
|---|---|---|
| `shape` | `nesting_limit`、`spawn{frame_too_large\|alignment_too_large}` | 用户改源码可避开的构造 |
| `internal` | `check{emitted_body\|lowered_air\|plan_audit\|body_tree_audit\|operand_walk}` | 对自己产出的验证及结论 |
| `internal` | `decode{air\|callee\|spawn\|drive}` | 读取输入体或 callee 失败 |
| `internal` | `unlowered_z_inst{tag}` | 普通函数残留协程指令的 fallback |

`shape` 成员覆盖两类用户改源码即可避开的情况：控制流嵌套上限；`@spawn` 分配体积或对齐
装不进任务头 u32 `alloc_size`／u16 `alloc_align` 字段。`internal` 的 `check` 覆盖对自己产出的
验证及其结论，其中 `operand_walk{tag}` 是走查自身的覆盖检查：每个 tag 都有 schema form，
只能由自检触发。`internal` 的 `decode` 覆盖对拿到的体或其点名的 callee 的读取失败：
前端布局、容器体、自己派生的 plan、spill 候选，以及 `zcall` 指向的 callee 的体与推断错误集。
`unlowered_z_inst{tag}` 是普通函数留下的协程指令，只作终端报告的 fallback。

这条边界可由编译器检查：`reportShapeFailure`／`reportInternalFailure` 对各自的 union 穷尽 switch，
无法措辞的成员无法加入；`spawnRefusal` 的类型只留两条出路（带尺寸或对齐的 `shape.spawn`，
或 `.decode.spawn`），因此“形状失败但没有结构化原因”不可表示。

| 档 | 判据：检查失败时用户能改什么 | 机制 |
|---|---|---|
| 用户可写的形状 | 修改源码即可避开，即使原因只是尚不支持 | `shape` 拒绝；终端报告带定位诊断 |
| 编译器自检 | 编译器检查自己刚生成的体 | `check*` 返回 `internal.check`，回滚后按 `Failure` 措辞 |
| 内部不变量 | 与用户程序无关的编译期矛盾 | `alwaysAssert`／`abortCompilation`，带矛盾事实 panic |

用户可写的形状用 `return sink.fail(failure)` 拒绝（append 前无改动），原因由 body 边界的
`first` 收到，终端报告按 `shape` 成文，并给出定位诊断。

`check*` 族包括 `AirChecks.checkLoweredAir`、`EmittedBody.check`、`EmittedBody.checkSlotAlign`、
`Plan.checkPlan`。zfn 体在 snapshot 内：失败由 `Session.rollback` restore AIR、drop publication
并写回滚行，再由 body 边界按返回的 `Failure` 措辞；各 check 与拒绝共用这一条回滚路径，
不各写一行。自检失败是 `internal.check`；`EmittedBody.check` 的走查未建模（unmodeled）是
`internal.check.operand_walk`。自检不 panic。

内部不变量覆盖与用户程序无关的编译期矛盾：编译器两层说法不一致，或登记与数据模型法规冲突。
机制由判据决定：布尔不变量用 `alwaysAssert`，直接陈述矛盾事实用 `abortCompilation`，
均带被违反的事实 panic；判据是带不回去。

### 2.1 判定流程

写新检查时按顺序提问，前一个答“是”即停：

1. 用户能改源码避开吗？能 → `shape`，并且必须有一个能措辞的成员（如 `shape.spawn`）。
   只有用户源码能避开的构造才进 `Shape`；走查覆盖不到的指令（`operand_walk`）只能是
   `internal.check`。
2. 调用点能返回 `Failure` 吗（error union、能到 body 边界）？不能（纯 `u32` helper、
   `orelse` 值位置）→ 先判断 helper 签名能否改为可失败；抬不动才用
   `alwaysAssert`／`abortCompilation`。
3. 能返回，但返回路径会泄漏或留下半套状态吗？拒绝走 `error.ZLoweringFail`，因此
   `errdefer` 在每条拒绝路径上执行；先确认清理挂在 `errdefer` 上，再把检查前移。
   清理确实装不进 `errdefer` 时才 panic，并在报文里写清为什么不能返回。
4. 都能 → 读输入的体或表失败（Sema 布局、容器体、自己派生的 plan、spill 候选、callee 体）→
   `internal.decode`；验证自己刚写出的东西失败 → `internal.check`。
5. 同一事实只能有一个通道。改代码时 grep 同一句读取或同一个 origin：两处不一致时，
   至少一处陈旧。

图构造读取同一张 body tree 时也走这条规则。`EmissionOrder.bodyEntry` 的体表查询与
`SuspensionGraph.build` 的 `fallThrough`、`fallOffBody`、`bodyContainerContinuation`、
`bodyContainerEntry` 返回 `?u32`；`null` 由调用点按 `suspension-graph-<step>` 记 `.decode.air`
并返回 `Failure`。`SpawnSite.decode` 在拷贝后第二次读取 callee 类型时，由
`errdefer site.deinit` 释放副本，再走同一个 `spawnRefusal`。保持原分类的站点包括 `decode`
的阶段级 `decode` origin、其余 `spawnRefusal` 的 `.decode.spawn`、
`internal.unlowered_z_inst` 的 fallback，以及仅由走查覆盖自检产生的
`internal.check.operand_walk`。仍然 panic 的站点无法带回 `Failure`：`runPipeline` 的
顺序／记账矛盾、`lowerFnBody` 的前置条件、frame layout 与 task head 的 `alwaysAssert`；
它们没有可装的 `Failure` 成员，或没有函数级定位。

用户报文的写法：同一类“这里不允许”统一用 `is not allowed in/outside …`；报文带主语与单复数，
例如 `@spawn args: expected 1 argument, found 2`，`args`／`target` 还给出实际类型；
递归拒绝补 note，说明子帧按值内联进父帧，环需要无限帧类型。每条 guard 的整句报错文案都由
调用点原样传给 helper（如 `zFnScopeTopOrFail`），guard 清点工具才能从调用点读到完整消息。

`abortCompilation` 是唯一的 always-on `noreturn` 出口；`alwaysAssert` 失败时转到它。
不存在独立的 gate facade；“gate 已保证不可能”这一语义只写在具体报文里，值位置由
`abortCompilation` 直接承担。`check*` 自检族设计上不 panic：回滚已还原体，定位报告仍可生成，
一个坏体不会隐藏编译的其余部分。其他退出路径都是拒绝。

现有分类示例：

- 体同时含源级 `zcall` 与 `@yield`（前端只放行其中之一）→ `abortCompilation`。
- Task 头偏离发射器使用的 layout 常量（字段移位、类型变化、state 变体重排）→
  `abortCompilation`，因为该头类型来自编译器自己的 `lib/std/co.zig`。
- zfn 已完成 lowering 却没有快照 → `abortCompilation`。
- 零宽 `switch` 操作数 → 单值类型折叠成一条分支；无值类型才拒绝。Sema 已拒绝该形状，
  这条分支是防 Sema 行为变化的哨兵，报文为 `internal.decode` 的 ICE，不按用户形状处理；
  origin `body-walk-switch-zero-width` 只进 debug log。
- `check*` 失败 → zfn 体回滚，并按返回的 `Failure` 分类措辞：自检为 `internal.check`，
  报文说 `internal compiler error`，自检 token 进 note；`EmittedBody.check` 的走查未建模
  （unmodeled）为 `internal.check.operand_walk`，报文点名指令。回滚行 `rollback:` 由
  `Session.rollback` 统一写。

两条规则：

- 检查不因报文好看而换档：混用形状的 guard 使用 `abortCompilation`，因为前端只放行其中之一，
  走到这里说明两层不一致。
- `abortCompilation` 的报文必须点名两个互相矛盾的事实，不能只写 `unreachable`；
  该词本身在第 3 节禁用。

ICE 报文不属于 log schema：`abortCompilation` 的调用点是崩溃现场给人在终端读的散文，
由 helper 统一加 `z_lowering ICE: ` 前缀；不要求事件头或 `key=value` 字段，也不由
`log-schema` 检查。约束有三条：所有 ICE 都经这个 helper（禁止第二处 `std.debug.panic`）；
报文陈述两个互相矛盾的事实；不加句号。变量数据可以内联，也可以放在末尾括号里（如
`stale body handle (off=... len=... taken=... live=...)`），不强制改成字段。

同一档位在报文里也分族：`Failure` 顶层只有 `shape`／`internal` 两类，措辞不共用。
`shape` 的成员（`nesting_limit`／`spawn`）点名用户写的构造；`internal.check`
（`emitted_body`／`lowered_air`／`plan_audit`／`body_tree_audit`／`operand_walk`）说明编译器
自己的产出未通过检查；`internal.decode`（`air`／`callee`／`spawn`／`drive`）说明某一步
无法读取拿到的体。每个成员的 note 与自己的名字同词（`the emitted body`／`the lowered AIR`／
`the plan audit`／`the body tree audit`），除 `plan_audit` 外都带一个只有本族能拼出的 token：

- `check.emitted_body`：note 为 `the emitted body failed`，后接反引号括起的 `<token>`。
- `check.body_tree_audit`：note 为 `the body tree audit failed`，后接反引号括起的 `<token>`。
- `check.lowered_air`：note 为 `the lowered AIR failed`，后接反引号括起的 `<token>`；
  token 点名坏的是哪条不变量（`lowered-z-inst-remaining`、
  `lowered-dangling-or-out-of-order-use` 等），不把几种可能并列给读者猜。
- `check.plan_audit`：note 为 `the plan audit could not account for this body: <reason>`。
  审计的结论本身就是一句可行动的话，每句 verdict 各自成句，换成 token 只会多出一张对照表
  （见 `docs/naming.md` §10）。
- `check.operand_walk`：note 为 `the operand walk could not model`，后接反引号括起的 `<tag>`。
- `decode.*`：note 为 `could not read <subject>`，后接括号中的反引号 `<token>`；
  subject 由成员给出
  （`this body`／`the callee of this zcall`／`the spawn parts Sema emitted`／
  `the @resume or @cancel drive`）。

token 按 `EmittedBodyViolation.token()`／`LoweredAirViolation.token()`／
`BodyTree.Audit.token()`／原样 origin 拼写。`LoweredAirViolation` 的八个 token 与
`air-check:` 行是同一个字符串（统一带 `lowered-` 族前缀与不变量本名，包括
`lowered-z-inst-remaining`），所以 `grep lowered-z-inst-remaining` 同时命中日志行、ICE note
与 `unlowered:` 的 `failure_detail=`。八个都带 `lowered-`，因为
`Failure.debugDetail()`／`failure_detail=` 只携带 token、不带 check 成员名；去掉前缀会让
日志记录丢失族别。`z_inst_remaining` 读作“lowered AIR 中仍有协程指令残留”，
在 `unlowered_z_inst` 上机械加前缀会读成双重否定 `lowered-unlowered-z-inst`。
顶层 `Failure.Internal.unlowered_z_inst` 保持不变：它是失败类别与 fallback 证据，
不属于 `LoweredAirViolation` 的 token；`debugDetail()` 返回具体 tag 名。

三条族前缀的词数不同（`emit-verify-` 与 `body-tree-` 两词，`lowered-` 一词）：前缀点名产出或
审计（发射期的体检查／提交后的整份 AIR／输入体树），token 余下部分点名不变量。
`emit-verify-` 的第二个词说明这是一条裁决记录，与 `emit:` 相位行区分；`lowered-` 前缀让
note 主语与 token 前缀不重复，并保持 token 长度可控。读者按这组前缀即可解码。

`BodyTree.Audit` 的七个 `air_table_*` 表检查加 `yield_table` 平铺计数属于
`internal.check.body_tree_audit`：七张表容量与平铺 `z_yield` 计数无法由程序形状触发。
由体树走查造成的 shape 只剩 `nesting_limit` 一个成员，它是唯一由程序形状造成的降级；
`body-walk-*`／`call-*`／`arg-count` 等 origin 同样进 `.decode`（`air`、`callee` 与
`body-walk-` 派生的容器后缀）。它们读的是“计划、体树或 walk 与自己刚读的体对不上”，
没有程序能触发；按用户形状报告会把编译器 bug 说成用户的写法问题。

### 2.2 回滚边界

zfn 的体由 `Session.init` 在 `lowerZFnBody` 入口、drive 展开之前取 snapshot
（`Session.deinit` 释放）：`lowerZFnBody` 在 `defer session.deinit()` 之后注册
`errdefer session.rollback()`。因此 `runPipeline` 的任一错误（拒绝、`OutOfMemory`／
`AnalysisFail` 或流水线末段自检失败）都会先 restore AIR、drop publication 并写一行
`rollback:`，再由 body 边界报告 `sink.first`（`sink.absorb` 收下 `error.ZLoweringFail` 或
原样传播运输错误）。`AirChecks.checkLoweredAir` 是 `verify` 结束前的最后自检，
失败后同样走 `errdefer` 回滚。普通函数不取 snapshot：展开是原位改写，失败后留下协程指令；
终端报告优先用已记录 `sink.first`，没有记录时才用 unlowered tag。这个不对称是有意的：
普通函数留下的未降指令是证据，zfn 的 frame／plan 是一体的，半套不能留。

### 2.3 失败原点助手

失败在两处留痕：`log.debug("failure: decode")` 给 debug 日志，`Failure` 值给调用方
（`fail` 把它记进 sink）。两处分开写会让日志点名一个报文永远拿不到的原点，
用户只看到没有原因的 `internal compiler error`。原点是“哪一步拒绝”的唯一记录。

本文件里的每一行 `failure:` 都由失败助手写出，每个助手都返回一个已分类的 `Failure`
（`spawnRefusal` 经 `sink.fail` 记录同一个值并产出 tag）。助手是封闭集合：

| 助手 | 返回的失败 | 用途 |
|---|---|---|
| `Failure.decodeAir` | `internal.decode.air{origin}` | 读取前端布局、容器、plan／普查表、spill 失败 |
| `Failure.decodeAirFmt` | 同上（日志带该原点字段） | 需要指令／body 细节 |
| `Failure.decodeCallee` | `internal.decode.callee{origin}` | 读取 `zcall` 点名的 callee 失败 |
| `Failure.operandWalk` | `internal.check.operand_walk{tag}` | 走查覆盖自检；note 用 tag |
| `Failure.decodeDrive` | `internal.decode.drive{origin}` | `@resume`、`@cancel` 步骤读取失败 |
| `Failure.emittedBody` | `internal.check.emitted_body{violation}` | 发射期体检查的六项裁决 |
| `spawnRefusal` | `shape.spawn` 或 `internal.decode.spawn{origin}` | `@spawn` 展开拒绝；写日志并交 `sink.fail` |

`Failure.decodeCallee` 覆盖读不动 `zcall` 点名的 callee 的情况：`callee-analysis` 表示无法确保
它的体，`callee-ies-unresolved` 表示它的推断错误集仍开着。`Failure.decodeDrive` 覆盖
`@resume`／`@cancel` 家族：前端拒过操作数形状，其余是 drive 步骤自己的查找。
`Failure.operandWalk` 在原点能点名指令时让 ICE note 用 tag；origin 只进日志。
`spawnRefusal` 写 `spawn-refusal: <origin>`，把 `Failure` 交给 `sink.fail` 并返回 tag；
带尺寸或对齐的两档用 `shape.spawn{frame_too_large|alignment_too_large}`，
其余用 `.decode.spawn{origin}`。

`Failure.emittedBody` 的 `violation` 是六个 `EmittedBodyViolation` 成员：`duplicate`（指令重放）、
`label_id_duplicate`（两条 `z_label` 共用 id）、`dominance`、`slot_align`、`exit_pair`
（共享出口为 done／yield 后的两条 `ret`）、`missed_ref`。前五项来自提交 gate：`EmittedBody.check`
对发射器交出的平坦体跑一次，就在它成为 AIR main block 之前；`missed_ref` 也可能来自用户索引
与前导重写。`EmittedBody.checkFlatBranchArgs` 检查 flat `z_br`／`z_cond_br`／`z_switch_br` 与
`z_label(T)` 的目标／类型契约；其违规按内部不变量用 `abortCompilation`，不占 `Failure` token。

表中 `Failure` 命名空间下的六个声明按 `docs/naming.md` §12 的 decl literal 规则，在期望类型为
`Failure` 的位置书写（`sink.fail(.decodeAir("..."))`）；需要完整命名空间时写
`Failure.decodeAir(...)`。上表的 `origin` 形参全部是 `comptime`（`.decodeAir`、
`.decodeAirFmt`、`.decodeCallee`、`.operandWalk`、`.decodeDrive`、`spawnRefusal`）：日志记录
与 `Failure` 载荷取自同一个静态串，运行时拼出的 origin 编译不过。`.emittedBody` 不接 origin，
它的 token 来自 `violation`。`Failure.decodeAir` 的 `decode` origin 是阶段级的：多个 guard 都记
`decode`，可观测性按 decoder 阶段汇总，不按单个 guard；这不改变失败分类，报文仍是
`.decode.air`。


操作数走查的调用点直接使用 `.operandWalk("operand-walk", tagOf(...))`，不保留固定 origin 的
包装；`operand-walk` 只进日志，tag 进 payload。

第一个失败的记账只有一处：body 边界的 `FailureSink`。`sink.fail(failure)` 是它唯一的写入者，
并且只在槽空时写（sticky），所以最早那次拒绝胜出。`TaskDrive.expand`／`TaskSpawn.expand`
这两个 expansion 循环把每个站点的拒绝交给 sink；扫完剩余站点后，若本轮有站点被拒再
`return error.ZLoweringFail`。扫描不停是为了不让拒绝顺序改变未降 `z_spawn` 的集合；
tag 必须回传，否则调用方会拿含未展开指令的体继续建表。`sink.absorb(err)` 是边界唯一的
消费者：收下 tag 并断言原因已在。`work/gates/check-failure-origins.py`（gate `failure-origins`）
检查 origin 日志的归属、sink 写入者的唯一性与 sticky guard，以及 `.failure` 值返回与
`FailureOr` 不得复现；新增拒绝点必须选一个助手，或把新助手连同它的族一起登记。

## 3. fail-fast 原语与构建模式

pass 的安全网不能取决于编译器自身的构建模式，always-on 原语因此在设计上与构建模式无关：

- `abortCompilation(fmt, args)`：唯一的 always-on、`noreturn` 内部失败出口（`std.debug.panic`）。
  所有 `alwaysAssert` 失败都汇入这里；没有第二个 panic 出口。它也用于必须有值的表达式位置
  （`orelse`、`catch`、`else =>`、`return`）。
- `alwaysAssert(ok, why, args)`：语句位置的 always-on 不变量断言；失败时调用 `abortCompilation`。
  `args` 是 `anytype`，与 `abortCompilation` 同一拼法：不变量能用数字或标签说清“哪两处对不上”时
  就写进报文；没有参数时给空元组 `.{}`。
- `requirePresent(optional, why, args)`：值位置的同一档：解包查表想必命中的 optional。
  命中返回该值，未命中走 `abortCompilation`；`why` 与 `args` 与上面两个同形。
  它是 `.?` 的唯一替代（见下段）。

本 pass 禁用 `unreachable`：编译器一旦带优化构建，它就是未定义行为，guard 可被优化掉，
随后拿着垃圾继续执行。`.?` 是同一承诺的另一种拼法（`x.?` 即 `x orelse unreachable`），
同样禁用：值位置写 `requirePresent`，其余写 `abortCompilation` 或 `alwaysAssert`。
eager `abiSize`／`abiAlignment` 同样直接断言布局已解析并命中 `unreachable`，
一律改走 `abiSizeSema`／`abiAlignmentSema`。gate `unwrap` 对整份 pass 源码执行这些禁令检查：
注释与字面量先抹空，`test` 声明按源码索引的 span 豁免，并证明豁免的两半都还在。

构建模式：`work/build.sh` 把 stage3 固定在 ReleaseSafe（`-DZIG_STAGE3_OPTIMIZE=ReleaseSafe`）：
安全检查、`std.debug.assert`、panic 文本与调试符号都在，崩溃仍是带 file:line 的栈，
而编译器编译语料比 Debug 版快一个数量级。ReleaseFast／Small 是不可用的一档：那里
`unreachable` 是真未定义行为，panic 变成无输出的 SIGSEGV 且被 strip。`work/build.sh` 另传
`-DZIG_STAGE3_DEV_DIAGNOSTICS=on`，由 `CMakeLists.txt` 翻译成 `-Dlog -Ddebug-extensions`
（两者的默认值只跟 Debug 走；单独设置 optimize 不会隐式带上它们），`src/main.zig` 的
`log_level` 与分配器两项按 `builtin.mode` 的选择也把 ReleaseSafe 划到开发档；这些只作用于
编译器自身。被编译程序的优化级别（`ZIG_CO_ZFLAGS=-OReleaseFast`）与上述无关：
pass 运行在编译器进程内，不在目标程序中。

## 4. 诊断日志契约

<!-- log-schema-table: begin -->
每条诊断行都是给以后 grep 它的人的契约；这个集合是封闭的，每个成员都有写明用途。
`work/gates/check-log-schema.py`（gate `log-schema`）在源码里校验事件头与字段名，
并从本节提取事件集合与 `EVENTS` 对账（缺一行或多一行都失败）；扫描范围由
`log-schema-table` 的 begin/end 注释界定，改标题不会让它失配。本表是它的读者版，
两者必须在同一批维护。新增一行必须同时修改代码、本表和 gate。

查看方式：`log.debug` 需要开启 scope 过滤，Debug 构建本身不会自动输出；加
`--debug-log z_lowering`，或全量运行时用
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`。
普通调用下 grep 拿不到这些行，容易误以为机制未运行；`alloc-placement` 与
`locals-placement` 是放置问题的观测口。

### 4.1 词法

- 事件头是行首第一个 token，使用小写 kebab-case，后接 `:`（`frame-bytes:`、`alloc-promotion:`、
  `operand-walk:`、`failure:`、`spawn-refusal:`）。没有例外。
- 失败与自检事件在冒号后先给出一个 subject：`failure: decode`、`spawn-refusal: frame-too-large`、
  `spawn-refusal: alignment-too-large`、`air-check: lowered-z-inst-remaining tag=...`。
  subject 是单个 kebab token；其余事件直接进入 `key=value`。
- 字段是小写 snake_case 的 `key=value`，单个空格分隔；行尾不跟说明句或括号状态。
- 数字用 `{d}`，布尔用 `{}`（`true`/`false`）；直接打印 `Air.Inst.Index` 用 `%{d}`，
  先 `@intFromEnum` 成整数则用 `{d}`。`InternPool.Index` 必须先 `@intFromEnum` 再用 `{d}`，
  不能直接 `{}`（枚举的默认格式是成员名）。
- 值用 tag 名（`@tagName`，snake_case）或 origin/context token（kebab-case）；自由文本只允许作为
  最后一个字段的值（`plan-audit-fail` 的 `reason=`、`unlowered` 的 `failure_detail=`），且字段名要
  说明它是文本。`reason=` 也用于 `@tagName` 的 token（`body-tree`、`alloc-promotion`），
  不要一律当文本解析。
- 数据流字段用 `def`/`use` 命名：`def_pos`、`def_block`、`use_inst`、`use_tag`、`use_pos`。
  代码和注释里的 `user` 仍表示 AIR 使用指令（`UsersIndex`、`user` 参数），不进入日志字段；
  日志不写 `user=`。

### 4.2 失败与自检

- `failure: <origin> ...`：每个由失败助手写出的记录点名一个失败点，用名字不用编号；origin
  通常点名步骤，同阶段的多个 decoder guard 允许共用 `decode`（阶段级粒度）。计数就是数这些行，
  而一个新加的失败如果没有 origin，正是静默拒绝藏起来的方式。origin 会有歧义时带后缀
  （`body-walk-<shape>`、`emit-verify-<kind>`、`call-<kind>`、`yield-<kind>`）。
  这一行只由失败助手写（第 2.3 节的封闭集合，gate `failure-origins` 守着），所以“日志里有
  origin”与“报文拿得到原因”是同一件事；origin 本身只进日志，用户报文按族措辞。
  部分 `Failure` 由局部直接构造：`runPipeline` 末段 `verify` 的 `internal.check.lowered_air`
  （回滚行 `rollback: func=...`）、`Plan.build` 的 `internal.check.body_tree_audit`／
  `shape.nesting_limit`／`internal.check.plan_audit`（`body-tree:`／`plan-audit-fail:` 旁注）。
  gate 检查“每行 `failure:` 出自助手”。
- `spawn-refusal: <origin>`：`@spawn` 展开拒绝的专用事件；`origin` 只进日志。两个结构化 origin
  进 `shape.spawn`：`frame-too-large` 带分配／帧／上限三个字节数，`alignment-too-large` 带对齐
  与上限；其余 `.decode.spawn` 调用对应前端造好的部件读不回来。
- `air-check: <violation> ...`：lowered 体的八条不变量自检失败。只有不变量真的破了才打。
  `violation` 是封闭 token：`LoweredAirViolation` 的八个 token（统一带 `lowered-*` 族前缀），
  由 `AirChecks.logViolation` 一个助手写出并原样返回 `LoweredAirViolation`，调用方再把它放进
  `Failure`；所以日志行与 ICE note 里的 token 是同一个字符串。字段规则：每条都点名它在体里的
  位置；读得到指令的给 `inst=`，读不到指令的给引起失败的那个量（`payload_offset=`／`body_len=`／
  `air_len=`，或 `depth=`／`cap=`）；能读 tag 的五条（`lowered-nested-body-unreadable`、
  `lowered-structural-ref-absent`、`lowered-z-inst-remaining`、`lowered-operand-walk-missed-ref`、
  `lowered-dangling-or-out-of-order-use`）再给 `tag=`，`lowered-operand-walk-missed-ref` 另带
  `target_inst=`／`payload_kind=`／`payload_offset=`（来自 `Operands.scanMissedRefs` 的记录）。
- `operand-walk: dangling-operand inst=...`：操作数走查自身的不变量检查：`check` 可见性作用域
  不包含该操作数。它和 lowered AIR 的 `air-check:` 分开；失败仍由调用方的 `Failure` 通道拒绝。
- `rollback: func=...`：zfn 事务回滚通知。`Session.rollback` 在 `lowerZFnBody` 的任一错误出口
  写一行，随即将快照还原（体回到降级前的形态）并 drop publication。拒绝、`OutOfMemory`／
  `AnalysisFail`、`AirChecks.checkLoweredAir` 与 `EmittedBody.check`／`EmittedBody.checkSlotAlign`／
  `Plan.checkPlan` 共用这一条路径，各步不另写回滚行。
- `unlowered: func=... z_insts=... failure_class=... failure_detail=...`：未展开协程指令的条件行。
  它在本来就失败的分支上保持 `log.debug`：那条分支之所以跑，是因为用户的错误已经记下，
  常开通道会在旁边添一条编译器形状的行。干净那条分支不写这一行（它走
  `Diagnostics.reportFailure` 的 ICE 诊断，用户必须看到），所以这个事件只有一个站点，
  也就没有“是否已在失败”这个字段；一个恒为真的布尔只会让读者以为另有一个假的分支。
- `plan-audit-fail: func=... reason=...`：`checkPlan` 自己没能把体对上账；原因只进日志，
  用户报文是 `internal.check.plan_audit` 的泛化措辞。

操作数走查的静态覆盖由 `check-walk-lockstep.py` 与 `check-air-data-lockstep.py` 承担；
`EmittedBody.check` 的各拒绝路径由源码与语料覆盖，没有动态注入证据。
动态注入通道只在存在活调用方与诊断记录时引入。

### 4.3 阶段与帧计数

- `debug-drop: func=... inst=... name=... reason=...`：lowering 丢弃一条无法证明 home 的
  调试记录（`no-home`／`cross-suspend`／`cleanup-clone`／`no-param-pointer`／`no-name`）；
  它是调试可见性的边界测量值，与运行时行为无关。记录提升到 prologue 时也会标入
  `FlatBody.debug_dropped`，但以同一 AIR 指令在 prologue 发射，不产生该事件。
- `plan: func=... air_len=...` 与 `emit: func=... bodies=... suspend_points=...`：每个 zfn 体
  各一行，在过滤日志里把一个函数的 lowering 过程括起来。
- `z-inst-counts: func=... is_zfn=... z_insts=... z_yield=... z_call=... z_task=... z_spawn=... z_resume=... z_cancel=...`：
  含协程指令的普通函数与所有 zfn 体各一行（无协程指令的普通函数在入口扫描后直接返回，
  不打印）；残留协程指令逃到后端时，这是第一刀。
- `body-tree:` 每函数的体树结论：体／挂起点数、是否 loop body、完整性及其原因／自审结果。
  字段顺序为 `func`、`bodies`、`yield_sites`、`in_loop_body`、`complete`、`reason`、`audit`。
- `frame-bytes: func=... pc= params= locals= child= total= align=...`：帧字节计数
  （`work/instruments/frame-bytes.py` 按这个确切形状解析，连组名一起）。`align` 是字节，
  且因帧首字段恒为 pc 而至少为 1：仪器拿它做取模除数，读到 0 会崩，不会给出错答。
- `frame-padding: func=... pc= params= locals= child= tail=...`：每个分组的 padding。

### 4.4 加载事件

`param-load`、`register-value-load`、`resume-value-load` 与 `call-result-load` 共用
`src/z_lowering/SlotLoads.zig` 的七项 `LoadAnchorKind` 枚举：`def_reader`、`continuation`、
`body_first`、`cycle_container`、`entry`、`branch`、`delivery`。下面各事件的“闭集”是该事件
可产生的子集；枚举全集为 `LoadAnchorKind`。`anchor` 是该定义第一条 load 所在组的落点：
指令锚点报那条 AIR 指令，`entry` 没有指令、用 def 作哨兵；一个定义分处多个锚点时仍只报最早
那条，`loads` 数全部。cleanup body 的 reader 与普通 reader 走同一套分组；
`LoadAnchorKind` 没有 cleanup 专用档，`body_id` 是形参自己 body 的编号（当前为 0），
cleanup reader 不产生补充行。

- `param-crossing: func=... def=... crossing=... passing=...`：每个多值 `.arg` 一行（单值参数
  没有 `.arg`，也没有这一行）。`crossing` 取 `none`／`crossed`（任一 emitted reader 与 `.arg`
  之间有挂起点跨越，`unknown` 计入 `crossed`）；`passing` 取 `stack`／`frame`，与 `crossing`
  一一对应（`none` ⇔ `stack`、`crossed` ⇔ `frame`）。它记录 `ParamFact.init` 的判据，
  是 `frame.params` 槽数下降的分子与 `param-load` 两档的区分来源；`check-param-crossing.py` gate
  校验该对应关系，并要求两类都出现。
- `param-load:` 每个有 reader 的形参一行；字段顺序为 `func`、`def`、`body_id`、`anchor`、
  `anchor_kind`、`readers`、`loads`，可选 `reason`。`body_id` 是形参自己的 body（0），
  `anchor` 是这组 reader 的第一条 load 的落点（`entry` 时是 def 本身，`branch` 时是那条
  `cond_br`），`anchor_kind` 是闭集
  `def_reader`／`body_first`／`cycle_container`／`entry`／`branch`。`readers` 含 cleanup reader，
  `loads` 是该形参真正铺下的条数（首条 load 为 `entry` 时其余组全部并入，所以通常为 1）。
  `stack` 参数（由 `param-crossing` 标出）没有 `entry` 锚点：它的 load 从 `params` 指针指向的
  tuple 字段派生，只在 anchor 处出现，`reason` 只有可能为 `cycle_container` 的 `admissible`。
  `frame` 参数的 `reason` 在首条 load 为 `entry`（`root-not-before`／`anchor-crosses-suspend`，
  即 preheader 两问之一的否）或 `cycle_container`（`admissible`）时出现。它同时是插入判定的
  诊断和 census 测量值；`param-load` gate 按 `param-crossing` 区分两档并校验落点。
- `register-value-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...`：
  每个跨挂起的寄存器值定义一行（`FrameSlotSource.register_value`），只在它至少铺下一条 load 时
  打印（行缺席就是零，与 placement 家族同一约定）。`readers` 是被这个槽服务的 reader 数，
  `loads` 是实际铺下的 load 数，两者相等就是 per-reader 回退，差值就是共享节省的条数；
  `readers/loads` 是 load 共享唯一的收益观测面（`register-value-placement` 统计放置数量，
  `loads` 统计 load 条数）。`anchor` 是该定义第一条 load（按发射位置最早的那一条）的落点，
  `anchor_kind` 是它的闭集类别：`def_reader`（未共享：load 就压在读它的 reader 上）、
  `body_first`（覆盖全组的最早 anchor，一条 load 服务全组：同 body 的最早 reader
  或它支配的 block／父体 reader）、
  `cycle_container`（环容器的 preheader 一条 load 服务通过 drive-root 与同段证明的结构环组）、
  `branch`（条件分支：组员分处臂内与臂外、且某条路径读到两个组时，一条 load 压在分支前；
  这个分支沿属主链穿过 `block`／`loop` body 找到，臂不需要直接持有锚点）。一个定义的 load
  分处多个锚点时，这一行报最早的那一条，`loads` 仍然数全部。
  `check-register-value-load.py`（gate `register-value-load`）拿它和 pre-opt IR 里的静态
  load 数对账。
- `resume-value-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...`：
  每个 `@yield` resume value 一行，两种放置共用这一个事件：frame（跨过下一个挂起点，
  continuation 的 save 写帧槽）与 direct（不占槽，读 driver 每次 dispatch 重写的 `.resuming`
  payload）。`def` 就是那条 `z_yield`；字段含义与 `register-value-load` 相同，同样只在至少
  铺一条 load 时打印。无 emitted reader 的 `@yield` 不发任何 task/state 或 payload 指针材料，
  也不发这一行；`ResumeArg = void` 走 `resume_value_zero_width`，同样无 payload 材料
  （`tests/zfn-resume-value-no-reader.zig`、`tests/zfn-resume-value-void.zig` 与 gate 覆盖）。
  未共享的帧放置报 `continuation`（槽在 yield continuation 之后才被填），未共享的直投放置报
  `def_reader`；当 zfn 的 `ret_location` 是 `.direct` 时，直投半边在 yield continuation 先发
  一条 payload 快照 load（同样报 `continuation`，不占帧槽），再重定向全部 reader，避免 root 的
  `.done`/`.resuming` 共享载荷被结果字段写提前覆盖。非快照路径的两种放置共用
  `groupReaders`／`preheaderFor` 的分组，所以 `body_first`（覆盖全组的最早 anchor，同 body 或
  它支配的 block／父体 reader）与 `cycle_container`（环 preheader，通过 drive-root 与同段证明的
  结构环组）也都在这个事件里。`delivery` 在枚举全集里；resume value 的 cleanup reader 不可构造
  （zfn 不能混用 `zcall` 与 `@yield`，`tests-reject/rej-mix-yield-zcall.zig`）。`delivery`（恢复点）
  要成立得有一条路径读到两个组的读者：`tests/zfn-resume-value-load-direct-switch.zig` 覆盖
  `@yield` 后接 `switch` 的形状（case reader 与 join reader 都由 yield 恢复点前的一条 load 服务，
  `readers=2 loads=1`）。`readers/loads` 是两种放置共同的收益观测面：`readers` 数该 `@yield` 的
  全部 reader，`loads` 只数帧槽 load；frame 半边与 save 同段的 reader 用 save 的 payload load，
  因此可以出现 `readers > loads`，而 `readers == loads` 仍是每 reader 一条槽 load 的形态。
  `check-resume-value-load.py`（gate `resume-value-load`）同时读 frame 与 direct 两半；同一个
  `@yield` 只会出现在其中一行。gate 另检查两个无 reader 用例
  （`tests/zfn-resume-value-no-reader.zig` 与 `tests/zfn-resume-value-void.zig`）的 pre-opt IR：
  无 task-field／payload 指针、无 load 行、`frame-bytes locals=0`，有运行期位者仍记 `direct`
  且 `frame=0`，void 不进 placement 事件。
- `call-result-load:` 第三个存储：每个 runtime-bit 且未走 caller-result 委托的 `zcall` 站点
  一行；`call_result_requests` 全体，委托站点没有我们的 load（见
  `CallSites.collectCallResults`/`call_result_delegated`）。字段顺序为 `func`、`def`、
  `anchor`、`anchor_kind`、`readers`、`loads`；只在至少铺一条 load 时打印；无 reader 站点仍有
  合法 `.stack` 槽但不装 load。存储由 callee 终态写：它在 `ret` 处通过调用时传入的结果指针
  落值，而这次写发生在 caller 恢复 continuation 之前，所以锚点只要在 continuation 之后就能
  服务全部 reader。
  `.stack`（共享 entry-zone alloca 中按站点类型 bitcast 的指针（`FlatBody.call_result_stack`），
  读全在同段）与 `.frame`（`call_result` 帧槽，读跨挂起）都走与落槽 register value 相同的
  `groupReaders` 分组，报 `body_first`／`cycle_container`／`def_reader`／`branch`／`delivery`；
  `.frame` 的未共享锚点报 `continuation`，`.stack` 的未共享锚点报 `def_reader`。loop-switch
  dispatch 是普通 reader：其 operand 先 load 成普通值，直接作为 `z_br(head, value)` 的分支
  实参回到 head 块参数 phi，head 没有专用存储槽。`readers/loads` 是收益观测面，
  `readers == loads` 就是回退形态。`check-call-result-load.py`（gate `call-result-load`）拿它和
  pre-opt IR 里通过结果指针的 load 数对账。
- `block-param-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...`：
  有运行期位的块参数（物化 `z_label(T)`）按 def 一行，与 `register-value-load` 同形：定义在
  label 处，读者是分组后的槽 load。`def` 是物化 label 指令的 index，`anchor_kind` 取
  `SlotLoads` 的既有闭集；`readers` 是跨挂起读者数，`loads` 是实际铺下的条数。零宽／void
  块参数没有运行期位、不建槽、没有这一行。`check-block-param-load.py`（gate
  `block-param-load`）拿它和 pre-opt IR 的槽 load 对账。
- `alloc-load: func=... def=... anchor=... readers=... loads=...`：单 store `alloc` 的前向替换：
  `anchor` 是保留下来的第一条直接 load，`readers` 是最终由它服务的 reader 数，`loads=1` 是
  保留下来的 load 条数；这个窄规则不插入新 load，也不扩展 `anchor_kind` 闭集。不满足单 store、
  同段、无遮蔽写与无 spilled load 时没有这一行。`check-alloc-load.py`（gate `alloc-load`）
  拿它和 pre-opt IR 对账。

### 4.5 放置事件

placement 事件共享两件事：`func` 是所属 zfn 的 `InternPool.Index`，`total` 是事件覆盖的值数，
`*_bytes` 是各放置承载的字节和；出现哪些放置名以逐条 bullet 为准（`alloc` 没有 `direct`；
`ret-location`、`resume-value`、`register-value` 与 `block-param` 没有 `stack`），各放置计数之和
等于 `total`。

发射条件：六个逐类事件与 `locals` 都只在覆盖至少一个值时发；行缺席就是零，聚合工具的分母
因此是“带该事件的体”。每个 body 的打印顺序固定为 `alloc` → `call-result` → `ret-location` →
`resume-value` → `block-param` → `register-value` → `locals` → `frame-bytes` → `frame-padding`；
这是 `PlacementAudit.report` 的打印顺序（入口先输出 placement 计数与聚合，再输出帧字节分解），
不由 `FrameSlotSource` 的成员序推导，`locals` 是聚合，排在所有成员事件之后。

placement、frame 与 load 等逐函数事件都把 `func=` 紧跟事件头，归属直接按该字段认领，不依赖
日志先后或后续 `emit: func=N` 的区块边界；同一函数的多行即使与其它函数的分析交错，也按
`func` 分组。`emit:` 仍只作为函数 lowering 起止的阶段标记，不承担 placement 归属。

字段顺序是消费者契约：`func=` 固定是事件头后的第一个字段（与 `param-load`／`alloc-load` 等
一致）；`check-placement-reach.py` 检查它读取的放置计数（`call-result` 的 `direct`／`stack`／
`frame`、`block-param` 的 `direct`／`frame`、`resume-value` 的 `direct`／`frame` 与 `block-param`
的 `direct_bytes`／`frame_bytes`）以及 `call-result` 的字节尾；`check-param-stack.py` 按 `func`
直接汇总 placement 行；`frame-bytes.py` 依赖 `locals` 的整条尾巴，改坏这个形状不会报错，
只会让对应的聚合段空掉。在行中间插字段是破坏性变更，末尾追加属于兼容变更。

- `locals-placement:` 每个落成的体上，上面六个逐类事件覆盖的全部值按放置分成
  direct／stack／frame 三档，外加该帧自己的帧字节与最大槽字节。`total` 就是六个 `total`
  之和，`direct`／`stack`／`frame` 各自是相应事件的加和；`register_value` 的 `direct` 是唯一
  没有表可走的一项，由该类 `total` 减去已落槽数得到；源码在求和循环之后单独加一次。
  `frame` 就是整个 `locals` 组：该帧每个局部字段都有唯一的产出判决
  （`FrameSlotSource`），所以这个数就是组内字段数；源码里
  `alwaysAssert` 检查这条分区等式，再印一个同值的别名字段只会让人以为有两个独立测量值。
  `frame_bytes - max_slot_bytes` 给出槽位复用最多还能省多少的上界。
  `work/instruments/frame-bytes.py` 聚合这行，槽字节与帧表对不上就退出。字段顺序为 `func`、
  `total`、`direct`、`stack`、`frame`、`direct_bytes`、`stack_bytes`、`frame_bytes`、
  `max_slot_bytes`。
- `alloc-placement: func=... total=... stack=... frame=... stack_bytes=... frame_bytes=...`：
  每个落成的帧上，`.alloc` 局部（用户 `var` 与编译器生成的局部）的放置：留在原生栈的进
  `stack`，其余进 `frame`；两个 `*_bytes` 是各自类型的字节和。`crosses_suspend` 的比较锚点
  可以是支配其余 use 的直接初始化 store（否则仍是 `.alloc`），见 `docs/z-spec.md` §3.1。
- `register-value-placement:` 每个落成的帧上，发射顺序提供了多少个有运行期位的寄存器值定义
  （`total`；零宽定义不在分母里，它永远拿不到槽），以及它们各自的去处：`direct` 是读者直接
  读产生它的那条指令（不额外分配任何存储，与 `call-result`／`resume-value` 的 `direct`
  同一个意思），`frame` 是跨挂起时它停车的帧槽（`locals` 组里 `FrameSlotSource.register_value`
  那些）。没有 `stack`：寄存器值没有 entry-zone alloca 这个可能的终点，
  只有“自己的指令”或“帧”。这行记在落槽的
  地方，不记在分析跑的地方：计划重建会用同样的集合重跑一遍分析，记在那里会把同一个体数两次。
  字段顺序为 `func`、`total`、`direct`、`frame`、`direct_bytes`、`frame_bytes`。

投递放置计数共用同一组字段含义：`total` 是该事件覆盖的值数，`direct`／`stack`／`frame` 是
各放置的数量，`*_bytes` 是该放置承载的类型的字节和（`work/gates/check-placement-reach.py`
解析这些形状，并断言每个放置仍被命中）。四个事件分别为：

- `call-result-placement:` 字段为 `func`、`total`、`direct`、`stack`、`frame`、
  `direct_bytes`、`stack_bytes`、`frame_bytes`、`alloca`、`alloca_bytes`、`alloca_align`。
- `ret-location-placement:` 字段为 `func`、`total`、`direct`、`frame`、`direct_bytes`、
  `frame_bytes`。
- `block-param-placement:` 字段为 `func`、`total`、`direct`、`frame`、`direct_bytes`、
  `frame_bytes`。
- `resume-value-placement:` 字段为 `func`、`total`、`direct`、`frame`、`direct_bytes`、
  `frame_bytes`。

调用结果的 `direct` 只计 caller-result 委托（写 caller 隐藏结果位置，0 槽 0 load 0 store）；
`stack` 是共享 entry-zone alloca 中的站点数，`frame` 是 `locals` 槽；`alloca`（0/1）、
`alloca_bytes`、`alloca_align` 描述那一个物理共享槽，与逐站点字节和 `stack_bytes` 区分。
无 reader 站点仍计入 `stack`／`frame`。`ret-location-placement` 记一个 zfn 自己的 `ret_ptr`
结果位置：`direct` 是直接重定向到 caller 隐藏结果位置（0 槽 0 copy），`frame` 是
`frame.locals` 的 `ret_frame_slot` 槽加终态 `ret_load` 复制；没有 runtime-bit `ret_ptr` 的体
不进入该事件。`block-param-placement` 的分母覆盖 `BlockParams` 物化的全部有运行期位标签：
源容器 join、合成 loop-switch head 与 stack 参数 merge；后两者没有源读者，必为 `direct`，
不产生 `block-param-load` 或帧槽。无 emitted reader 的有运行期位 `@yield` 仍计入
`resume-value-placement` 的 `direct`（空 reader 集跨不过挂起），但不占槽、不发 load 或指针
材料；`ResumeArg = void` 不进入该事件。

### 4.6 提升与逃逸

- `live-across-suspend: func=... kind=... use_inst=... anchor=...`：跨挂起点存活计数
  （`work/gates/check-live-across-suspend-reach.py`；`frame-bytes.py` 也读它）。名字说的是性质：
  一个值要活到挂起点之后（`live across a suspend point`，与寄存器分配里的 `live across a call`
  同构），而 `kind` 说的是哪个放置路径在问（`z_value`＝一条协程指令的产出，即调用结果或
  `@yield` resume 值／`block_param`／`register_value`／`alloc`）。它按放置路径归类，与
  `FrameSlotSource` 的来源划分不同：调用结果与 resume 值共用 `z_value`，因为它们共用同一句
  segment 查询，而它们在帧里落两个不同的来源。本 pass 只有两个挂起原语 `@yield` 与 `zcall`，
  所以 `suspend` 就是准确的词，也与 `z-spec.md` §3.1 “跨挂起存活”那句同源。这行只在发射序
  看不出的那一种上打：读在挂起之前写下、而环回把它带到挂起之后再跑一次。其余跨挂起由位置
  本身就能读出，不必再记一行；锚点根本到不了的读（cleanup 体由 cancel arm 进入）也不打这一行，
  它需要帧槽的理由不同（它在 cancel drive 里跑，不经环回跨过挂起），不在这条计数里。判定用
  的是同一张图（`SuspensionGraph`），提升理由因此只有一个 `crosses_suspend`：理由名说判据，
  事件说形态，`grep live-across-suspend` 与 `grep crosses_suspend` 各查各的。
- `alloc-promotion: func=... inst=... reason=...`（首行主理由）与
  `alloc-promotion: func=... inst=... also_reason=...`（后续次理由行）：提升与按需放置两种
  分析要 grep 的分类行（机制判据见 `docs/z-spec.md` §3.1 与 `docs/maintenance.md` §1.2.7）。
  `reason=` 就是判断某个保守选择是真缺口还是冗余时用的分类，所以这些名字是分析的一部分。
  `reason=` 的取值只有 `crosses_suspend`／`address_escape`，主理由按严重度 `address_escape` >
  `crosses_suspend` 选取；其余已触发的后续行仍用 `alloc-promotion` 事件与同一格式（`inst` 相同，
  字段为 `also_reason`）。`log-schema` 的 `PROMOTION_REASONS` 断言源码 enum、`.note` 生产者与
  词表相等。alloc 或使用不在发射序里不构成 reason：那是 body 收集与走查不一致的内部不变量，
  `abortCompilation` 报 ICE。
- `alloc-state-join: func=... inst=... existing=... incoming=...`：同一条值在两条路径上带来不同
  `PointerFlow.State`、且显式 `PointerFlow.joinState` 无法表示合并（cell 与任何非 cell、或两个
  不同 cell 状态）时的记录：值可能两种形状都成立，局部必须进帧，放置理由仍是
  `address_escape`，而事件点名实际原因，使真实发布与合并回退在日志里可区分。`existing`／
  `incoming` 是 `PointerFlow.State` 的成员名。
- `alloc-escape: func=... inst=... use_inst=... tag=... state=...`：一条 use 把某个 `.alloc` 的
  地址送出闭包时逐条记录（`tag` 是那条 use 的 AIR tag，`state` 是判定时 tracked 值的
  `PointerFlow.State`）。`alloc-promotion` 的首行 `reason=` 与后续行 `also_reason=` 给出主次
  理由关系，这一个给归因：同一个 `address_escape` 可能来自普通 call、`ret`、loop-switch、
  原子操作的值位置或 `try_ptr`，修法各不相同，看 tag 就知道是哪一类。同一 alloc 的每个逃逸
  use 各一行；不合并成计数，因为“哪条 use”正是要查的东西。

<!-- log-schema-table: end -->

## 5. 没有 fixture 的 guard

`tests-reject/` 是拒绝的规范；有四类 guard 不在语料里，这里记录不覆盖它们的理由，
避免下一轮盘点把它们当成漏掉的覆盖项：

- 库契约（`std.co` 缺失、`std.co.Task`／`DriveStatus`／`spawn_alloc` 找不到、DriveStatus 变体
  不是 `(yielded, done)`、`@Task()` 建不出来）。这些描述发行版里的 std 被替换的情况，
  本 fork 的完整发行版里写不出来；要让它们进入 reject 语料，需要矩阵具备替换 `std` 模块的能力，
  这属于 run 脚本的能力。
- 前端先行拦下，fork 的副本永远轮不到：`{s}return type '{f}' not allowed`
  （opaque 返回类型由上游 `opaque return type … not allowed` 先拒）。保留该检查是为了维持
  上游的检查形状，没有活 fixture。
- 前端已造好，pass 只读回：`spawnRefusal` 无尺寸调用、`decodeDrive`、`decodeCallee`
  （`callee-analysis`／`callee-ies-unresolved`）、`decodeAir`／`decodeAirFmt` 与 `body-walk-` 派生的
  容器后缀都读 Sema 自己几十行前刚发射的东西（`z_call`／inner `.call`／隐藏实参、`spawn_alloc` 的
  四参调用）或 pass 自己派生的 plan／体树表；DriveStatus 已由 Sema 在任务类型派生时发布，
  不由 drive 读取时临时命名。
  Sema 先 `checkZCallArity`／`checkCallArgumentCount`／`isZFn` 检查才发射，所以前端能拒的形状在
  前面就拒了（`rej-spawn-not-zfn`、`rej-spawn-args-not-tuple`、`rej-resume-task-operand` 等）。
  剩下三个看似形状、实际不可达的构造是：`switch` 操作数是 zcall 结果、`if` 条件是 zcall 结果、
  零宽操作数带 case item。前两个由 `tests/zcall-result-{condition,switch-operand}.zig` 证明走查
  拿到的是寄存器值，call site 不参与；第三个要 `hasRuntimeBitsSema == false` 且
  `singleValueRef == null` 还要有 case item，而这样的类型没有可写的 item（Sema 拒掉任何
  coerce 不进操作数类型的 item）。三者都不可达，所以整族进 `.decode`。
- pass 内部不变量（`abortCompilation` 报文、`zfn callee must be …` 这类防御态、
  `BodyTree.Audit` 的七个 `air_table_*` 表检查加 `yield_table` 平铺计数）。用户写什么都造不出来；
  它们由 `alwaysAssert`／`abortCompilation` 的常开断言守着，不靠语料。`BodyTree.Audit` 这八个
  各有自己的 token（`body-tree-air-table-{block,cond,try,try-ptr,inline,cleanup,switch}`、
  `body-tree-yield-table`），报文与 `internal.check` 同一套措辞（`internal compiler error` +
  `compiler bug, not a problem with the program` + 点名 token 的 note）；触发时读到的人会看到
  bug 声明，不会误以为某个 zfn 形状不受支持。

语料覆盖的另一半在注解：`tests-reject/` 的 `// error:` 与 `// note:` 都由
`check-reject-annotations.py` 逐条对账（note 是诊断的第二句话，同样算契约），note 被删掉或改写
同样失败。这条 gate 只认带 `path:line:col:` 前缀的日志行，所以被回显的源码片段（列首的
`// error:` 注解本身）不会冒充一条诊断。

note 的一个固定用途是补位置：拒绝点在 A、要改的东西在 B 时，报文点名 B 的名字，note 用
`<名字> declared here` 指到 B 的声明（`ZContext.Result`／`ResumeArg` 是这一族的用例：
拒绝发生在 zfn、`@spawn` 或 `@task()`，而类型写在 context 里）。没有这条 note，用户会去改
报错位置所在的那个 zfn。

排查时临时加的探针不保留：探针回答了它的问题之后，结论进 `docs/`，探针删掉；值得保留的东西
并入上面的表，同时写清契约（形状与消费者）。

## 6. 返回类型约定

- `bool`：`true` 表示接收或降级成功；`false` 表示普通谓词的“不”或 append 前的无原因判定。
  嵌套步骤的拒绝经 `return sink.fail(failure)` 同时交出原因与 tag；不变量破坏用
  `abortCompilation`。
- `?T`：真正的可选查找；`null` 表示“没有这个对象”，永远不携带失败。例如
  `resolveTerminalHook`（没有 hook）与 `callResultLocation`（没有投递目标）。真正的 absence
  保持可选返回，不用 `Failure` 承载。
- `FailureChannel.Error!T`（`Zcu.SemaError || error{ZLoweringFail}`）：pass 内部可失败步骤的
  唯一形状。拒绝返回 `error.ZLoweringFail`，原因由 `sink.fail` 记在该 body 的
  `FailureSink.first`；`OutOfMemory`／`AnalysisFail` 原样传播，边界 `absorb` 收下 tag。
  `Failure` 区分 `shape`／`internal`，tag 不承载类别。
- `Zcu.SemaError!T` / `!?T`：对外的可失败（可带可选）；错误只包含 `OutOfMemory` 与已记录
  诊断的 `AnalysisFail`；形状失败走 `error.ZLoweringFail`，它不在 `Zcu.SemaError` 中，
  漏出边界会编译失败。这里的 `?T` 仍按上一条解释。
  操作数走查按模式返回类型化结果：`check`／`checkOwnPayload` 返回 `SemaError!bool`
  （false 只回答可见性检查），`find`／`replace`／`replaceOwnPayload` 返回 `SemaError!bool`
  （只回答目标是否命中），`collect` 返回 `SemaError!void`（分配失败留在 error 通道）。
  只读 walker 没有 replace 入口；caller 先 `try`，再对 check 的 false 走失败账本。
  没有能驱动走查的 Sema 级 fixture 来测 `failing_allocator` 路径；OOM 通道由类型系统与调用
  顺序保证。
- `!bool`：可失败谓词。
- `void` / `!void`：过程（不可失败／可失败）。
- `abortCompilation`：`noreturn`，终止编译；只用于编译器自己的不变量。
- `*Of` 识别器：把挂起点结构快照下来，或返回 null；调查期间不改写 AIR（改写只发生在装配阶段）。
