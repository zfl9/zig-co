# 失败处理：拒绝通道、诊断与返回约定

> 下面的规则对本 pass 的新代码有约束力。表格里的处数是 2026-11-26 的调用点读数（不是契约），
> 口径见本节表格后的 grep 命令。

## 拒绝通道：什么情况用哪个机制

| 机制 | 处数 | 含义 | 位置 |
|---|---|---|---|
| `Failure` + `error.ZLoweringFail` | — | 嵌套 decoder/expansion 拒绝时把原因交给 `sink.fail`，并返回 `error.ZLoweringFail`；tag 只承担控制流，原因走侧通道（与 Sema 的 `error.AnalysisFail` + `zcu.failed_analysis` 同形）。这样拒绝走的是真错误路径，`errdefer` 在每条拒绝路径上都生效。 | 任意步骤 |
| `return false` | 51 | 普通谓词回答“不”，或 append 前的无原因判定；它不是失败通道本身。append 前的拒绝不改 AIR，调用方回退或向上传。 | 调查门 ＋ 装配门（append 之前） |
| `sink.fail(failure)` / `sink.absorb(err)` | 113 / 8 | `fail` 记录原因并产出 tag，只在槽空时写入（sticky，最早那次胜出）；`absorb` 是 body 边界唯一的消费者：收下 `error.ZLoweringFail` 并断言原因已在，`OutOfMemory`／`AnalysisFail` 原样返回。sink 归 body 边界所有，per-body 对象（`Session`、`Plan`、`FlatBody`、`Emitter`、`EmittedBody`、`BodyPrologue`）的字段名统一为 `failure_sink`（与类型 `FailureSink` 同名），局部量与参数统一命名 `sink`。 | `FailureChannel.FailureSink` |
| `alwaysAssert(ok, why, args)` | 62 | 本 pass 自己要守的 always-on 布尔不变量。失败 = 编译器 bug，与输入形状无关；失败转到 `abortCompilation`。`args` 与 `abortCompilation` 同形（`anytype`），无参数的地方写 `.{}`；能算出数字的不变量就把数字放进报文，崩溃现场少了“哪两个值不一致”这一层追问。 | 就地，紧挨着那条法规 |
| `abortCompilation(fmt, args)` | 96 | 唯一的 always-on、`noreturn` 内部失败出口；也用于必须有值的表达式位置（`orelse`、`catch`、`else =>`、`return`）。 | 任意位置 |
| `requirePresent(optional, why, args)` | 22 | `alwaysAssert` 的值位置形态：查表想必命中的 optional 解包。命中给值，未命中走 `abortCompilation` 并印出 `why`。它是 `.?` 的**唯一**替代拼法（见下两行）。 | 任意表达式位置 |
| `unreachable` | 0 | **本 pass 禁用**：release 构建里是未定义行为（见下文那一节）。 | — |
| `.?` | 0 | **本 pass 禁用**：`x.?` 就是 `x orelse unreachable`，与上一行同一个承诺、同一个 release 行为。查表站位一律 `requirePresent`，其余值位置用 `abortCompilation`。门 `unwrap` 读整份 pass 源码（注释与字面量先抹空、`test` 声明按源码索引的 span 豁免）并双向证明豁免仍可用；同一门还禁用 eager `abiSize`/`abiAlignment` 调用，要求走 `abiSizeSema`/`abiAlignmentSema`，因为延迟解析类型会命中其中的 `unreachable`。 | — |

`return false` 的处数包含大量普通谓词（`ValueRequests.classifyResumeValues` 等），
不能当作失败模式数；`alwaysAssert` 与 `abortCompilation` 的数字是当前调用点，不是契约。
`assert*` 是高层具名断言（`assertBodyShape`、`assertMatches` 等），失败也走
`abortCompilation`；它们不是基础原语，不单列计数。

```
grep -rho 'return false;' src/z_lowering src/z_lowering.zig | wc -l
grep -rhcE '^[[:space:]]*(alwaysAssert|abortCompilation)\(' src/z_lowering src/z_lowering.zig | awk '{s+=$1} END{print s}'
grep -rho 'requirePresent(' src/z_lowering | wc -l
grep -rhoE '\.fail\(|\.absorb\(' src/z_lowering | wc -l
```

（`alwaysAssert` 与 `abortCompilation` 数的是**行首**调用点，所以函数定义与报文散文里的那几处
同名字样不计在内；`requirePresent` 的行首定义也计入，所以读它时减一。数字是当前调用点，不是契约；
本表取自 2026-11-26 的上述 grep，2026-11-19 的历史读数不再保留。`unreachable` 与 `.?` 的 0 由门
`unwrap` 证明，不靠 grep。）

决策顺序：普通谓词不匹配 → `false`；嵌套步骤无法继续 → `return sink.fail(failure)`，原因与 tag 同一行；
body 边界 → 用 `sink.absorb(err)` 收下 tag，终端报告读 `sink.first`；自产出的不变量 → `check*`（回滚并返回
`internal.check`）；内部不变量或门已保证不可能 → 语句位置 `alwaysAssert`、值位置 `requirePresent` 或
`abortCompilation`。某个检查该落哪一档，由下面那张分桶表与“判定流程”决定。门上的那些 `return false`
是有探针覆盖的 spec 条款，永远不为了省行数删掉。

已退役，没有活调用方＋下文一条诊断记录就别重新引入：`return .rejected`（`PlantSurveyOutcome`
调查联合通道，随 `plantSurveyShape` 一起删除）和 `todo(cond, why)`（“收进来但还没实现”的缺口
日志；零调用方，helper 已删除）。

## 进程内失败：按"谁能修"分类

裁定（用户，2026-10-20）：按**谁能修**分档，不按检查坐在哪里分；每写一个新检查就把档位定下来，
不要每次重新推。

裁定（用户，2026-11-15）：分档只有一个轴——谁能修；**运输**是另一个轴——能不能带回。两个轴正交，
不是严重性两级。`Failure.Internal` 命名的是**归咎对象**（编译器自己的错），不是运输方式：`internal`
的终端报告就是用户看到的 ICE（`beginInternalError` 打 `internal compiler error`，note 说 “this is a
compiler bug, not a problem with the program”，再按 `check`/`decode` 点名）。所以“decode 应该改成
ICE”不成立——它已经是 ICE；要问的是同一条事实在另一处为什么 panic。

| | 能带回 `Failure`（回滚 + 定位诊断） | 带不回（panic） |
|---|---|---|
| 用户能改 | `shape`：`nesting_limit` / `spawn.*` | 不存在：形状必须能措辞（`reportShapeFailure` 对 `Shape` 穷尽 switch，无法措辞的成员加不进去） |
| 用户改不了 | `internal.check` / `internal.decode` / `internal.unlowered_z_inst` | `abortCompilation` / `alwaysAssert` |

`Failure` 顶层只有两个类：`shape` 是用户能改的形状，`internal` 是编译器自己的产出没过检查。
`internal` 的 `check`／`decode` 两个成员、`Shape` 的成员都是措辞和日志的 payload，不是第三种类别。
`FailureSink.first` 是 `?Failure`，且只在空槽时写入：最早的那次拒绝就是终端报告读到的那个，未记录时为 `null`。
`internal` 还有一个 `.unlowered_z_inst`：普通函数留下的 z instruction；它不是 check，也不进
`first`，只在没有已记录失败时作为终端报告的 fallback。

两个类各自的成员都只能装“本类能措辞”的东西：

| 类 | 成员 | 装什么 |
|---|---|---|
| `shape` | `nesting_limit`／`spawn{frame_too_large\|alignment_too_large}` | 用户改源码就能避开的构造：嵌套上限、`@spawn` 分配体积/对齐装不进 head 的 u32 `alloc_size`/u16 `alloc_align` 字段 |
| `internal` | `check{emitted_body\|lowered_air\|plan_audit\|body_tree_audit\|operand_walk}` | 对**自己产出**的验证及其结论；`operand_walk{tag}` 是走查自己的覆盖检查：每个 tag 都有 schema form，所以它只能被自检触发 |
| `internal` | `decode{air\|callee\|spawn\|drive}` | 对**拿到的体或它点名的 callee** 的读取不成立：前端布局、容器体、自己派生的 plan、spill 候选，以及 `zcall` 指向的 callee 的体与推断错误集 |
| `internal` | `unlowered_z_inst{tag}` | 普通函数留下的 z instruction，只作终端报告的 fallback |

这条边界是可被编译器检查的：`reportShapeFailure`／`reportInternalFailure` 对各自的 union 穷尽 switch，
所以一个“无法措辞”的成员加不进去；`spawnRefusal` 的类型也只留两条出路（带尺寸或对齐的
`shape.spawn` 或 `.decode.spawn`），旧形状里“形状失败但没有任何结构化原因”不再可表示。

| 档 | 判据：这个检查失败时，用户能改什么？ | 机制 |
|---|---|---|
| 用户可写的形状 | 改他的程序。从源码够得着，即便答案是"还不支持"。 | `return sink.fail(failure)`（append 前无改动），原因由 body 边界的 `first` 收到；终端报告按 `shape` 成文。定位诊断，绝不静默。 |
| 编译器自检 | 什么都改不了：pass 在拿自己刚写出来的体对照自己的法规。 | `check*` 降级（`AirChecks.checkLoweredAir`、`EmittedBody.check`、`EmittedBody.checkSlotAlign`、`Plan.checkPlan`）：zfn 体在 snapshot 内，失败由 `Session.rollback` restore AIR、drop publication 并写回滚行，再由 body 边界按返回的 `Failure` 措辞；各 check 与拒绝共用这一条回滚路径，不各写一行。自检失败是 `internal.check`，`EmittedBody.check` 的走查未建模（unmodeled）是 `internal.check.operand_walk`；不 panic。 |
| 内部不变量 | 什么都改不了，而且跟用户的程序无关：编译器的两层对编译器自己造的程序说法不一致，或某步登记和数据模型写的法规冲突。 | `alwaysAssert`（布尔不变量）或 `abortCompilation`（直接陈述矛盾事实）：带着被违反的事实 panic。判据是**带不回去**，不是“拒绝会误导”；三条约束见“判定流程”。 |

### 判定流程

写一个新检查时按顺序问，前一个答“是”就停：

1. 用户能改源码避开吗？能 → `shape`，并且必须有一个能措辞的成员（如 `shape.spawn`）。改不了的
   构造不许进 `Shape`：走查覆盖不到的指令（`operand_walk`）只能是 `internal.check`。
2. 这个调用点能返回 `Failure` 吗（error union、能到 body 边界）？不能（纯 `u32` helper、`orelse`
   值位置）→ 先判断 helper 签名能不能抬；抬不动才 `alwaysAssert`/`abortCompilation`。
3. 能返回，但返回路径会泄漏或留下半套状态吗？拒绝走的是 `error.ZLoweringFail`，所以 `errdefer`
   会在每条拒绝路径上执行；先确认清理挂在 `errdefer` 上（而不是手写 `deinit`＋`return`），再把检查前移。
   清理确实装不进 `errdefer` 时才 panic，并在报文里写清为什么不能返回。
4. 都能 → 读输入的体或表失败（Sema 的布局、容器体、自己派生的 plan、spill 候选、callee 体）→
   `internal.decode`；验自己刚写出来的东西失败 → `internal.check`。
5. 同一事实只能有一个通道。改代码时 grep 同一句读取或同一个 origin：两处不一致，至少一处是陈旧的。

图构造读同一张 body tree 时也走这条规则：`EmissionOrder.bodyEntry`（体表查询，归它读的那两张表所在处）与 `SuspensionGraph.build` 的 `fallThrough`、`fallOffBody`、`bodyContainerContinuation`、`bodyContainerEntry` 返回 `?u32`，`null` 由调用点按 `suspension-graph-<step>` 记 `.decode.air` 并返回 `Failure`；`SpawnSite.decode` 在拷贝后第二次读 callee 类型时由 `errdefer site.deinit` 释放副本，再走同一条 `spawnRefusal`。不改分类的站点保持原分类：`decode` 的阶段级 `decode` origin、其余 `spawnRefusal` 的 `.decode.spawn`、`internal.unlowered_z_inst` 的 fallback，以及 `internal.check.operand_walk` 只由走查的覆盖自检产生。仍然 panic 的是带不回去的站点：`runPipeline` 的顺序/记账矛盾、`lowerFnBody` 的前置条件、frame layout 与 task head 的 `alwaysAssert`——它们没有 `Failure` 成员可装或没有函数级定位。

**用户报文的写法**：同一类“这里不允许”统一成 `is not allowed in/outside …`；带主语与单复数
（`@spawn args: expected 1 argument, found 2`），args／target 还带 found 类型；递归拒绝补 note：
子帧按值内联进父帧，环需要无限帧类型。守卫入口逐字传整句（`zFnScopeTopOrFail`），守卫清点
才看得见它们。

`abortCompilation` 是唯一的 always-on、`noreturn` 出口；`alwaysAssert` 失败时转到它。没有独立的 gate 门面：
“gate 已经保证不可能”这一层语义只写在具体报文里，值位置由 `abortCompilation` 直接承担。
`check*` 自检族**故意不 panic**：回滚已经把体还原，定位报告仍然拿得到，而且一个坏体不会把整个
编译的其余部分藏起来。其余所有出口都是拒绝。

现成的例子：一个体同时含源级 `zcall` 和 `@yield`（前端只放行其中之一）→ `abortCompilation`；
Task 头偏离发射器编码的版式常量（字段移位、
类型变了、state 变体重排）→ `abortCompilation`，因为这个头类型来自编译器自己的
`lib/std/co.zig`；zfn 降完却没有快照 → `abortCompilation`；零宽度的 switch 操作数 → 单值类型
折叠成一条分支，无值类型才拒绝（Sema 已拒该形状，这条分支是防 Sema 行为变化的哨兵，报文是
`internal.decode` 的 ICE，不是“本 pass 不支持”的用户形状；origin `body-walk-switch-zero-width`
只进 debug log）；`check*` 失败 → zfn 体回滚，并按返回的 `Failure` 分类
措辞（自检为 `internal.check`，报文说 `internal compiler error`、自检 token 进 note；
`EmittedBody.check` 的走查未建模（unmodeled）为 `internal.check.operand_walk`，报文点名指令；回滚行 `rollback:` 由 `Session.rollback` 统一写）。

两条推论。一，检查不为了报文好看就换档：混用形状那条守卫是 `abortCompilation`，不是 shape
failure，因为前端已经只放行其中之一，走到这里说明两层不一致。二，`abortCompilation` 的报文要点名两个互相矛盾的事实，绝不只写
"unreachable"（下文直接禁用）。

ICE 报文不属于 log schema：`abortCompilation` 的 94 个调用点是崩溃现场给人在终端读的散文，
由 helper 统一加 `z_lowering ICE: ` 前缀；它们不要求事件头或 `key=value` 字段，也不由
`log-schema` 检查。约束只有三条：所有 ICE 都经这个 helper（禁止第二处 `std.debug.panic`）；
报文陈述两个互相矛盾的事实；不加句号。变量数据可以内联，也可以放在末尾括号里（如
`stale body handle (off=... len=... taken=... live=...)`），不强制改成字段。

**同一档位在报文里也要分族**：`Failure` 顶层只有 `shape`／`internal` 两类，措辞不共用——
`shape` 的成员（`nesting_limit`／`instruction`／`spawn`）点名用户写的构造；`internal.check`
（`emitted_body`／`lowered_air`／`plan_audit`／`body_tree_audit`）说编译器自己的产出没过检查；`internal.decode`
（`air`／`callee`／`spawn`／`drive`）说某一步读不动它拿到的体。每个成员的 note 与自己的名字同词
（`the emitted body`／`the lowered AIR`／`the plan audit`／`the body tree audit`），除 `plan_audit` 外都
带一个只有本族能拼出的 token：

- `check.emitted_body`／`check.body_tree_audit`：`the <artifact> failed \`<token>\``；
- `check.lowered_air`：`the lowered AIR failed \`<token>\``——token 点名**坏的是哪条不动量**
  （`lowered-z-inst-remaining`、`lowered-dangling-or-out-of-order-use`…），不再把三种可能并列给读者猜；
- `check.plan_audit`：`the plan audit could not account for this body: <reason>`——审计的结论本身就是
  一句可行动的话，每句 verdict 各自成句，换成 token 只会多出一张对照表（见 `conventions.md` §8.9）；
- `decode.*`：`could not read <subject> (\`<token>\`)`，subject 由成员给出（`this body`／`the callee of
  this zcall`／`the spawn parts Sema emitted`／`the @resume or @cancel drive`）。

token 按 `EmittedBodyViolation.token()`／`LoweredAirViolation.token()`／`BodyTree.Audit.token()`／原样
origin 拼写。`LoweredAirViolation` 的八个 token 与 `air-check:` 行**同一个字符串**（统一带 `lowered-`
族前缀 + 不动量本名，包括 `lowered-z-inst-remaining`），所以 `grep lowered-z-inst-remaining` 同时命中日志行、
ICE note 与 `unlowered:` 的 `failure_detail=`。八条都带 `lowered-` 是因为 `Failure.debugDetail()`／
`failure_detail=` 只携带 token 本身，不带 check 成员名，去掉后日志 transcript 会丢失族别；该成员原名
`unlowered_z_inst` 若机械加前缀会读成双重否定 `lowered-unlowered-z-inst`，因此改为 `z_inst_remaining`
（“lowered AIR 中仍有 z 指令残留”）。顶层 `Failure.Internal.unlowered_z_inst` 不变：它是失败类别/
fallback 证据，不是 `LoweredAirViolation` 的 token，`debugDetail()` 返回具体 tag 名。

三条族前缀的词数不同（`emit-verify-` 与 `body-tree-` 两词，`lowered-` 一词）不是笔误，也不为“每条前缀
词数一致”而改名：前缀点名的是**哪份产出或哪个审计**（发射期的体检查／提交后的整份 AIR／输入体树），
token 余下的部分才是那条不动量。`emit-verify-` 的第二个词说明这是一条**裁决**而不是 `emit:` 那行
相位记录；它不是 `verify*` 动词族的复活（§8.4 禁的是新函数名，这里是族名）。按产出轴统一
（`emitted-*`）会让 `emitted-dominance` 读成“被发射的支配性”——`dominance` 是性质不是东西；把前缀
改成成员名连字符化（`lowered-air-*`）则让 note 的主语与 token 前缀在同一行重复，最长 token 涨到 44 字符。
读者按这条规则就能解码，不需要 18 个 token 字面量的整形。

`BodyTree.Audit` 的七个 `air_table_*` 表检查加 `yield_table` 平铺计数是
`internal.check.body_tree_audit`，不是形状：七张表容量与平铺 `z_yield` 计数程序写什么都造不出来。
由体树走查造成的 shape 只剩 `nesting_limit` 一个成员，它是唯一由程序形状造成的降级；
`body-walk-*`／`call-*`／`arg-count` 等 45 个 origin 同样进 `.decode`（`air` 39 个，`callee` 2 个，
外加 `body-walk-` 一个前缀按 3 种容器 × 2 个后缀拼出的 6 个）——它们读的是“计划、体树或
walk 与自己刚读的体对不上”，没有任何程序能触发，报文说“不支持这个控制流形状”只会把编译器 bug
说成用户的写法问题。

### 回滚边界

zfn 的体由 `Session.init` 在 `lowerZFnBody` 入口、drive 展开之前取 snapshot（`Session.deinit` 释放）：
`lowerZFnBody` 在 `defer session.deinit()` 之后注册 `errdefer session.rollback()`，因此 `runPipeline`
的任一错误——拒绝、`OutOfMemory`／`AnalysisFail` 或流水线末段自检失败——都会先 restore AIR、
drop publication 并写一行 `rollback:`，再由 body 边界报告 `sink.first`（`sink.absorb` 收下
`error.ZLoweringFail` 或原样传播 transport 错误）。`AirChecks.checkLoweredAir` 是 `verify` 结束前
的最后自检，失败后同样走 `errdefer` 回滚。普通函数不取 snapshot：展开是原位改写，失败就留下
z instruction；终端报告优先用已记录的 `sink.first`，没有已记录失败时才用 unlowered tag。这个不对称是有意的：
普通函数留下的未降指令就是证据，zfn 的 frame／plan 是一体的，半套不能留。

### 失败原点：日志与返回值出自同一个助手

失败在两个地方留痕：`log.debug("failure: decode")` 给 debug transcript，`Failure` 值给调用方（`fail` 把它记进 sink）。
两处分开写，日志就会点名一个报文永远拿不到的原点，而用户看到的是没有原因的 `internal compiler error`。
原点不是装饰，它是“哪一步拒的”的唯一记录。

所以规则是结构性的：**本文件里的每一行 `failure:` 都由失败助手写出，每个助手都返回一个已分类的
`Failure`（`spawnRefusal` 经 `sink.fail` 记录同一个值并产出 tag）**。助手是封闭集合：

| 助手 | 返回的失败 | 用途 |
|---|---|---|
| `Failure.decodeAir`（调用点 `.decodeAir(...)`） | `internal.decode.air{origin}` | 前端布局、容器体、plan／普查表、spill 候选的读取不成立；`decode` 等阶段级 origin 可被多个守卫共用 |
| `Failure.decodeAirFmt`（调用点 `.decodeAirFmt(...)`） | 同上（日志带本原点的字段） | 需要 z instruction / body / instruction 细节的步骤 |
| `Failure.decodeCallee`（调用点 `.decodeCallee(...)`） | `internal.decode.callee{origin}` | 读不动 `zcall` 点名的 callee：`callee-analysis`（ensure 它的体）、`callee-ies-unresolved`（它的推断错误集还开着） |
| `Failure.operandWalk`（调用点 `.operandWalk(...)`） | `internal.check.operand_walk{tag}` | 原点能点名指令时，ICE note 用 tag；origin 只进日志 |
| `Failure.decodeDrive`（调用点 `.decodeDrive(...)`） | `internal.decode.drive{origin}` | `@resume`/`@cancel` 家族：前端拒过操作数形状，其余是 drive 步骤自己的查找 |
| `Failure.emittedBody`（调用点 `.emittedBody(...)`） | `internal.check.emitted_body{violation}` | 发射期对正在成形的体的六项裁决：`duplicate`（指令重放）／`label_id_duplicate`（两条 `z_label` 共用 id）／`dominance`／`slot_align`／`exit_pair`（共享出口为 done/yield 后的两条 `ret`）来自提交门（`EmittedBody.check` 对发射器交出的平坦体跑一次，就在它成为 AIR main block 之前），`missed_ref` 也可能来自用户索引与前导重写；`EmittedBody.checkFlatBranchArgs` 检查 flat `z_br`/`z_cond_br`/`z_switch_br` 与 `z_label(T)` 的目标/类型契约，违规按内部不变量 `abortCompilation`，不占 `Failure` token |
| `spawnRefusal` | `shape.spawn{frame_too_large\|alignment_too_large}` 或 `internal.decode.spawn{origin}` | `@spawn` 展开拒绝；唯一 helper 写 `spawn-refusal: <origin>`，把 `Failure` 交给 `sink.fail` 并返回 tag；带尺寸或对齐的那两档才进 shape |

表中的六个声明属于 `Failure` 命名空间，按 §7.6 的 decl literal 规则在期望类型为 `Failure` 的
位置书写（`sink.fail(.decodeAir("..."))`）；需要完整命名空间时写 `Failure.decodeAir(...)`。
上表的 `origin` 形参全部是 `comptime`（`.decodeAir`、`.decodeAirFmt`、`.decodeCallee`、
`.operandWalk`、`.decodeDrive`、`spawnRefusal`）：日志记录与 `Failure` 载荷取自同一个静态
串，运行时拼出的 origin 编译不过。`.emittedBody` 不接 origin，它的 token 来自 `violation`。

`decodeAir` 的 origin 可以是阶段级：`decode` 的多个守卫都记 `decode`，可观测性
按 decoder 阶段而非单个守卫；这不改变失败分类，报文仍是 `.decode.air`。

操作数走查的调用点直接使用 `.operandWalk("operand-walk", tagOf(...))`，不保留固定 origin 的 wrapper；`operand-walk` 只进日志，tag 进 payload。

第一个失败的记账只有一处：body 边界的 `FailureSink`。`sink.fail(failure)` 是它唯一的写入者，并且
只在槽空时写（sticky），所以最早那次拒绝胜出；`TaskDrive.expand`/`TaskSpawn.expand` 这两个 expansion
循环把每个站点的拒绝交给 sink，扫完剩余站点后若本轮有站点被拒再 `return error.ZLoweringFail`——扫描
不停是为了不让拒绝顺序改变未降 `z_spawn` 的集合，而 tag 必须回传，否则调用方会拿含未展开指令的体继续
建表。`sink.absorb(err)` 是边界唯一的消费者：收下 tag 并断言原因已在。
`work/gates/check-failure-origins.py`（门 `failure-origins`）检查 origin 日志的归属、sink 写入者
的唯一性与 sticky 守卫，以及 `.failure` 值返回与 `FailureOr` 不得复现；新增拒绝点必须选一个助手，
或把新助手连同它的族一起登记。

拒绝点的细节行（`rewrite-unmodeled …`、`walk-unmodeled …`、`spill-rewrite …`）不带
`failure:` 事件头：它们是同一个失败记录的旁注，不是另一个 failure。

## 借用纪律：AIR 表 append 会搬家

本 pass 边读 AIR 表边改它，表一长就重新分配，所以 append 之前借出来的体切片在 append 之后就是
悬垂的（三起事故：`writeBodyAt` 的 0xAA、`expandSpawnOne` v6、region 成员在 ReleaseFast 下静默
降级）。下面的规则对新代码有约束力：

- 体一律经 `BodyRef`（偏移句柄，`get()` 每次重读都从活表重新推基址）或 `BodyCursor`（循环形态，
  `next()` 每步重推）持有。**绝不**把体切片绑住再跨过可能 append 的代码。句柄活过回滚时
  `abortCompilation("stale body handle")` 绊线在所有构建模式下都会响。
- 从走查里把体交出去的 helper 返回 `BodyRef`，不返回 `[]const Air.Inst.Index`：调用方把那个切片
  绑过自己的 append，正是句柄要防的那个 bug（`bodyRefById` 的形状）。
- 所在函数可能 append 时，指令表按 `AirView.tagOf`／`tagNameOf`／`typeOf`／`typeOfIndex`／`valueOf`／
  `mustLower`／`InstView.dataAs` 每次现读，不要绑
  `.items(.tag)`／`.items(.data)` 切片。两张表是独立的：`addExtra` 只搬 `air_extra`，`writer.` 的追加搬
  `air_instructions`（通常也搬 `air_extra`）。
- 两个切片原语（`bodyOf`、`BodyRef.get`）只准立即用；结果不要绑过一条可能 append 的语句。
- `work/gates/check-borrow-lifetimes.py`（七条具名借用规则）是门，不是风格建议；动过体的遍历之后就跑一遍
  lowering pass（`src/z_lowering/`）。`slice_return` 要求返回切片函数的每个 return 都由 source-ast
  证明是所属容器（或文件根类型）own 型容器字段的 `.items` getter，`wrapper_slice` 拒绝把借用包在载体类型里（一个别名，或一个
  结构体字段）；两者都不接受未证明的返回。
- **跨调用不借**：`sema.resolveValue`、`pt.ensureFuncBodyUpToDate`（以及经它到达的
  `PerThread.analyzeFnBodyInner`）会重入 Sema。切片或 Air view 不得跨过这类调用：被调函数今天各自
  拥有自己的 AIR 表（每个体一个 `Sema`），但那条前提写在 `PerThread` 里，而借用门对跨文件调用
  假定 pure，看不见这一侧。local lowering 的 `CallSite.decode`／`TaskSpawn.SpawnSite.decode` 就是
  这条规则的两个实例：偏移先存成值，重入之后重新取表再读。

## fail-fast 原语与编译器的构建模式

pass 的安全网不能取决于编译器自己是怎么构建的，所以 always-on 原语在设计上就与构建模式无关：

- `abortCompilation(fmt, args)` —— 唯一的 always-on、`noreturn` 内部失败出口（`std.debug.panic`）。
  所有 `alwaysAssert` 失败都归到这里；没有第二个 panic 门面。
- `alwaysAssert(ok, why, args)` —— 语句位置的 always-on 不变量断言；失败时调用 `abortCompilation`。
  `args` 是 `anytype`，与 `abortCompilation` 同一拼法：不变量能用数字或标签说清“哪两处对不上”时
  就写进报文，没有参数时给空元组 `.{}`。
- `requirePresent(optional, why, args)` —— **值位置**的同一档：查表想必命中的 optional 解包。命中给
  值，未命中走 `abortCompilation`，`why`/`args` 与上面两个同形。它是 `.?` 的唯一替代（见下一段）。

所以本 pass **禁用 `unreachable`**：编译器一旦带优化构建，它就是未定义行为，守卫可以被优化掉，
然后拿着垃圾继续执行。**`.?` 是同一件事的另一种拼法**（`x.?` 即 `x orelse unreachable`），同样禁用：
值位置写 `requirePresent`，其余写 `abortCompilation`/`alwaysAssert`；eager `abiSize`/`abiAlignment` 同样直接断言布局已解析并命中 `unreachable`，一律改走 `abiSizeSema`/`abiAlignmentSema`。门 `unwrap` 对整份 pass 源码
钉住这些禁令（注释与字面量先抹空，`test` 声明按源码索引的 span 豁免，并证明豁免的两半都还在）。AIR 绊线
（`AirChecks.assertBodyShape`）现在也在所有构建模式下跑；只有它那条"仅诊断"的分配失败路径会提前返回。

构建模式：`work/build.sh` 把 stage3 钉在 ReleaseSafe（`-DZIG_STAGE3_OPTIMIZE=ReleaseSafe`）：
安全检查、`std.debug.assert`、panic 文本与调试符号都在，崩溃仍是带 file:line 的栈，而编译器
编译语料比 Debug 版快一个数量级。ReleaseFast/Small 才是不能用的一档——那里 `unreachable` 是
真未定义行为，panic 变成无输出的 SIGSEGV 且被 strip。`work/build.sh` 另传
`-DZIG_STAGE3_DEV_DIAGNOSTICS=on`，由 `CMakeLists.txt` 翻译成 `-Dlog -Ddebug-extensions`（两者的
默认值只跟 Debug 走；单独设 optimize 不会隐式带上它们），`src/main.zig` 的 `log_level` 与分配器
两项按 `builtin.mode` 的选择也把 ReleaseSafe 划到开发档；都只落在编译器自身。**被编译程序**的
优化级别（`ZIG_CO_ZFLAGS=-OReleaseFast`）跟上面这些无关：pass 跑在编译器进程里，不在目标里。

## 诊断：哪些日志行必须保留

<!-- log-schema-table: begin -->
每一条诊断行都是跟"以后来 grep 它的人"的契约，所以这个集合是封闭的，每个成员都有写明用途。
`work/gates/check-log-schema.py`（门 `log-schema`）在源码里钉住事件头与字段名，并从本节提取
事件集合与 `EVENTS` 对账（缺一行、多一行都报红）；扫描范围由 `log-schema-table` 的 begin/end 注释
界定，改标题不会让它失配。本表是它的读者版，两者必须同批维护。要加一行，必须同时改代码、本表和门。

怎么看：`log.debug` 需要开 scope 过滤，Debug 构建本身**不**代表就会打 —— 加
`--debug-log z_lowering`，或者全量跑时用 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`。
普通调用下 grep 什么都拿不到，看起来和"这行根本不存在"一模一样（有人为此绕过一次弯路：
`alloc-placement`/`locals-placement` 是按需提升的观测口，过滤没开就像机制没干活）。

### 词法

- 事件头是行首第一个 token，小写 kebab-case，后接 `:`（`frame-bytes:`、`alloc-promotion:`、
  `operand-walk:`、`failure:`、`spawn-refusal:`）。没有例外。
- 失败与自检事件在冒号后先给一个 **subject**：`failure: decode`、`spawn-refusal: frame-too-large`、
  `spawn-refusal: alignment-too-large`、`abi-size-fail: drive-arg-size err=...`、
  `air-check: lowered-z-inst-remaining tag=...`。subject 是单个
  kebab token；其余事件直接进 `key=value`。
- 字段是小写 snake_case 的 `key=value`，单个空格分隔；行尾不再跟说明句或括号状态。
- 数字用 `{d}`，布尔用 `{}`（`true`/`false`）；直接打印 `Air.Inst.Index` 用 `%{d}`，先
  `@intFromEnum` 成整数则用 `{d}`。`InternPool.Index` 必须先 `@intFromEnum` 再用 `{d}`，不能直接 `{}`
  （枚举的默认格式是成员名）。
- 值用 tag 名（`@tagName`，snake_case）或 origin/context token（kebab-case）；自由文本只允许作为
  最后一个字段的值（`plan-audit-fail` 的 `reason=`、`unlowered` 的 `failure_detail=`），且字段名要说明
  它是文本。`reason=` 也用于 `@tagName` 的 token（`body-tree`、`alloc-promotion`），不要一律当文本解析。
- 数据流字段用 `def`/`use` 命名：`def_pos`、`def_block`、`use_inst`、`use_tag`、`use_pos`。代码和注释里
  的 `user` 仍表示 AIR 使用指令（`UsersIndex`、`user` 参数），不进入日志字段；日志不写 `user=`。

### 失败与自检

- `failure: <origin> ...` —— 每个由失败助手写出的记录点名一个失败点，用名字不用编号；origin
  通常点名步骤，同阶段的多个 decoder 守卫允许共用 `decode`（阶段级粒度）。计数就是数这些行，而一个新加的
  失败如果没有 origin，正是静默拒绝藏起来的方式。origin 会有歧义时带后缀
  （`body-walk-<shape>`、`emit-verify-<kind>`、`call-<kind>`、`yield-<kind>`）。
  这一行只由 failure 助手写（上一节的封闭集合，门 `failure-origins` 守着），所以"日志里有 origin"与
  "报文拿得到原因"是同一件事；origin 本身只进日志，用户报文按族措辞。不是所有 `Failure` 都走助手：
  `runPipeline` 末段 `verify` 的 `internal.check.lowered_air`（回滚行 `rollback: func=...`）、`Plan.build` 的
  `internal.check.body_tree_audit`／`shape.nesting_limit`／`internal.check.plan_audit`（`body-tree:`／`plan-audit-fail:` 旁注）
  是局部直接构造；门检查“每行 `failure:` 出自助手”，不是“所有 `Failure` 必须由助手构造”。
- `spawn-refusal: <origin>` —— `@spawn` 展开拒绝的专用事件；`origin` 只进日志。两个结构化 origin
  进 `shape.spawn`：`frame-too-large` 带分配/帧/上限三个字节数，`alignment-too-large` 带对齐与上限；
  其余 31 处调用（29 个不同 origin）是 `.decode.spawn`（前端造好的部件读不回来）。
- `abi-size-fail: <subject> err=...` —— `abiSizeOrFail` 的测量失败。它返回 `SemaError` 而不是
  `Failure`，所以不属于 `failure:` 家族；subject 由 `TaskAbi.SizeSite` 枚举给出。
- `air-check: <violation> ...` —— lowered 体的八条不动量自检失败。只有不变量真的破了才打。
  `violation` 是封闭 token：`LoweredAirViolation` 的八个 token（统一带 `lowered-*` 族前缀）——由
  `AirChecks.logViolation` 一个助手写出并原样返回
  `LoweredAirViolation`，调用方再把它放进 `Failure`；所以日志行与 ICE note 里的 token 是同一个字符串。
  字段规则：每条都点名它在体里的位置；读得到指令的给 `inst=`，读不到指令的给引起失败的那个量
  （`payload_offset=`／`body_len=`／`air_len=`，或 `depth=`／`cap=`）；能读 tag 的五条（`lowered-nested-body-unreadable`、
  `lowered-structural-ref-absent`、`lowered-z-inst-remaining`、`lowered-operand-walk-missed-ref`、
  `lowered-dangling-or-out-of-order-use`）再给 `tag=`，`lowered-operand-walk-missed-ref` 另带
  `target_inst=`／`payload_kind=`／`payload_offset=`（来自 `Operands.scanMissedRefs` 的记录）。
- `operand-walk: <violation> inst=...` —— 操作数走查自身的不变量检查：`dangling-operand`（`check`
  可见性作用域不包含该操作数）与 `replace-on-read-only-walker`（没有可写槽却收到替换）。它和 lowered
  AIR 的 `air-check:` 分开；失败仍由调用方的 `Failure` 通道拒绝。
- `rollback: func=...` —— zfn 事务回滚通知：`Session.rollback` 在 `lowerZFnBody` 的任一错误出口写一行，
  随即将快照还原（体回到降级前的形态）并 drop publication。拒绝、`OutOfMemory`／`AnalysisFail`、
  `AirChecks.checkLoweredAir` 与 `EmittedBody.check`／`EmittedBody.checkSlotAlign`／`Plan.checkPlan` 共用这一条路径，
  各步不另写回滚行。
- `unlowered: func=... z_insts=... failure_class=... failure_detail=...` —— unlowered z 指令的条件行。它在
  **本来就失败**的分支上保持 `log.debug`：那条分支之所以跑，是因为用户的错误已经记下，常开通道会在旁边
  添一条编译器形状的行。干净那条分支不写这一行（它走 `Diagnostics.reportFailure` 的 ICE 诊断，用户必须看到），
  所以这个事件只有一个站点，也就没有“是否已在失败”这个字段——一个恒为真的布尔只会让读者以为另有一个假的分支。
- `plan-audit-fail: func=... reason=...` —— `checkPlan` 自己没能把体对上账；原因只进日志，用户报文是
  `internal.check.plan_audit` 的泛化措辞。

已退役：`operand audit: ...` 随 `ZIG_CO_AUDIT_AIR_OPERANDS` 一起删除；`zverifier` 门随
`ZIG_CO_ZVERIFY_MUTATE` 一起删除。操作数走查的静态覆盖仍由 `check-walk-lockstep.py` 与
`check-air-data-lockstep.py` 承担；`EmittedBody.check` 的四个拒绝路径只剩源码与语料覆盖，不再有
动态注入证据。`cfg split: TODO ...` 随 `todo` 缺口 helper 一起删除；只有出现活调用方才重新引入。

### 阶段与计数

- `debug-drop: func=... inst=... name=... reason=...` —— lowering 丢弃一条无法证明 home 的
  调试记录（`no-home`／`cross-suspend`／`cleanup-clone`／`no-param-pointer`／`no-name`）；它是调试
  可见性的边界读数，不是运行时行为。记录提升到 prologue 时也进 `debug-dropped`，但会以同一 AIR
  指令在 prologue 发射，不产生该事件。
- `plan: func=... air_len=...` 与 `emit: func=... bodies=... suspend_points=...` —— 每个 zfn 体各一行，
  在过滤日志里把一个函数的降层过程括起来。
- `z-inst-counts: func=... is_zfn=... z_insts=... z_yield=... z_call=... z_task=... z_spawn=... z_resume=... z_cancel=...`
  —— 每函数 z 指令计数；残留 z 指令逃到后端时，这是第一刀。
- `body-tree: func=... bodies=... yield_sites=... in_loop_body=... complete=... reason=... audit=...` —— 每函数
  的体树结论（体/挂起点数、是否 loop body、完整性及其原因/自审结果）。
- `drive-expansion-failures: failed_expansions=...` —— drive 展开循环里展开失败、留给 unlowered
  报告的 z 指令数；不写成 `failure:` 记录。
- `frame-bytes: func=... pc= params= locals= child= total= align=...` —— 帧字节计数
  （`work/instruments/frame-bytes.py` 按这个确切形状解析，连组名一起）。`align` 是字节，且因
  帧首字段恒为 pc 而至少为 1：仪器拿它做取模除数，读到 0 会崩，不会给出错答。
- `frame-padding: func=... pc= params= locals= child= tail=...` —— 每个分组的 padding。
- 四个 `*_load` 事件（`param-load`／`register-value-load`／`resume-value-load`／`call-result-load`）共用
  `src/z_lowering/SlotLoads.zig` 的七项 `LoadAnchorKind` 枚举：`def_reader`／`continuation`／
  `body_first`／`cycle_container`／`entry`／`branch`／`delivery`。下面各事件的“闭集”是该事件
  可产生的子集，不是枚举全集。`anchor` 是该定义第一条 load 所在组的落点：指令锚点报那条 AIR 指令，
  `entry` 没有指令、用 def 作哨兵；一个定义分处多个锚点时仍只报最早那条，`loads` 数全部。
  cleanup body 的 reader 与普通 reader 走同一套分组，不再有 cleanup 专用 anchor kind，也不再有
  `body_id != 0` 的补充行；`body_id` 仍保留为形参自己 body 的编号（当前为 0）。
- `param-crossing: func=... def=... crossing=... passing=...` —— 每个多值 `.arg` 一行（单值参数没有
  `.arg`，也没有这一行）。`crossing` 取 `none`／`crossed`（任一 emitted reader 与 `.arg` 之间有挂起点
  跨越，`unknown` 计入 `crossed`）；`passing` 取 `stack`／`frame`，与 `crossing` 一一对应
  （`none ⇔ stack`、`crossed ⇔ frame`）。它记录 `ParamFact.init` 的判据，是 `frame.params` 槽数
  下降的分子与 `param-load` 两档的区分来源；`check-param-crossing.py` 门钉住关系与两类都出现。
- `param-load: func=... def=... body_id=... anchor=... anchor_kind=... readers=... loads=... [reason=...]`
  —— 每个有 reader 的形参一行：`body_id` 是形参自己的 body（0），`anchor`
  是这组 reader 的第一条 load 的落点（`entry` 时是 def 本身，`branch` 时是那条 `cond_br`），
  `anchor_kind` 是闭集 `def_reader`／`body_first`／`cycle_container`／`entry`／`branch`。
  `readers` 含 cleanup reader，`loads` 是该形参真正铺下的条数（首条 load 为 `entry` 时其余组
  全部并入，所以通常为 1）。`stack` 参数（由 `param-crossing` 标出）没有 `entry` 锚点：
  它的 load 从 `params` 指针指向的 tuple 字段派生，只在 anchor 处出现，`reason` 只有可能为
  `cycle_container` 的 `admissible`。`frame` 参数的 `reason` 在首条 load 为 `entry`
  （`root-not-before`／`anchor-crosses-suspend`，即 preheader 两问之一的否）或
  `cycle_container`（`admissible`）时出现。它同时是插入判定的诊断和 `perf-baseline.md` 的
  census 读数；`param-load` 门按 `param-crossing` 区分两档钉落点。
  该事件的前身 `param-load-placement` 按 reader 逐个报，`param-cleanup-load` 曾是独立的 per-body
  行，读数按当时的名字引用（`perf-baseline.md` §2.23、§2.25）。
- `register-value-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...` —— 每个跨挂起的
  寄存器值定义一行（`FrameSlotSource.register_value`），只在它至少铺下一条 load 时打印（行缺席就是零，
  与 placement 家族同一约定）。`readers` 是被这个槽服务的 reader 数，`loads` 是实际铺下的 load 数，两者
  相等就是 per-reader 回退，差值就是共享节省的条数——`readers/loads` 是 load 共享唯一的收益观测面
  （`register-value-placement` 数的是放置，不是 load）。
  `anchor` 是该定义第一条 load（按发射位置最早的那一条）的落点，`anchor_kind` 是它的闭集类别：
  `def_reader`（未共享：load 就压在读它的 reader 上）、`body_first`（覆盖全组的最早 anchor 一条 load
  服务全组：同 body 的最早 reader，或它支配的 block/父体 reader）、`cycle_container`（环容器的 preheader
  一条 load 服务通过 drive-root 与同段证明的结构环组）、`branch`（条件分支：组员分处臂内与臂外、
  且某条路径读到两个组时，
  一条 load 压在分支前；这个分支沿属主链穿过 `block`／`loop` body 找到，臂不需要直接持有锚点）。
  一个定义的 load 分处多个锚点时，这一行报最早的那一条，
  `loads` 仍然数全部。`check-register-value-load.py`（门 `register-value-load`）拿它和 pre-opt IR 里的静态 load 数对账。
- `resume-value-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...` —— 每个 `@yield` resume
  value 一行，两种放置共用这一个事件：**frame**（跨过下一个挂起点，续点的 save 写帧槽）与
  **direct**（不占槽，读 driver 每次 dispatch 重写的 `.resuming` payload）。`def` 就是那条 `z_yield`；
  字段含义与 `register-value-load` 相同，同样只在至少铺一条 load 时打印。无 emitted reader 的
  `@yield` 不发任何 task/state 或 payload 指针材料，也不发这一行；`ResumeArg = void` 走
  `resume_value_zero_width`，同样无 payload 材料（`tests/zfn-resume-value-no-reader.zig`、
  `tests/zfn-resume-value-void.zig` 与门钉住）。未共享的帧放置报
  `continuation`（槽在 yield 续点之后才被填），未共享的直投放置报 `def_reader`；当 zfn 的
  `ret_location` 是 `.direct` 时，直投半边在 yield 续点先发一条 payload 快照 load（同样报
  `continuation`，不占帧槽），再重定向全部 reader，避免 root 的 `.done`/`.resuming` 共享载荷被结果字段
  写提前覆盖。非快照路径的两种放置共用 `groupReaders`／`preheaderFor` 的分组，所以 `body_first`
  （覆盖全组的最早 anchor，同 body 或它支配的 block/父体 reader）与 `cycle_container`（环 preheader，
  通过 drive-root 与同段证明的结构环组）也都在这个事件里。
  `delivery` 在枚举全集里；resume value 的 cleanup reader 不可构造
  （zfn 不能混用 `zcall` 与 `@yield`，`tests-reject/rej-mix-yield-zcall.zig`）。`delivery`（恢复点）
  要成立得有一条路径读到两个组的读者：
  `tests/zfn-resume-value-load-direct-switch.zig` 钉住 `@yield` 后接 `switch` 的形状（case reader 与
  join reader 都由 yield 恢复点前的一条 load 服务，`readers=2 loads=1`）。
  `readers/loads` 是两种放置共同的收益观测面：`readers` 数该 `@yield` 的全部 reader，`loads` 只数帧槽
  load；frame 半边与 save 同段的 reader 用 save 的 payload load，因此可以出现 `readers > loads`，而
  `readers == loads` 仍是每 reader 一条槽 load 的形态。
  `check-resume-value-load.py`（门 `resume-value-load`）同时读 frame 与 direct 两半；同一个
  `@yield` 只会出现在其中一行。门另读两个无 reader pin（`tests/zfn-resume-value-no-reader.zig`
  与 `tests/zfn-resume-value-void.zig`）的 pre-opt IR：无 task-field／payload 指针、无 load 行、
  `frame-bytes locals=0`，有运行期位者仍记 `direct` 且 `frame=0`，void 不进 placement 事件。
  更名（2026-11-30）：旧 `spill-load` 同时覆盖寄存器值与 frame 半边的 resume value，旧
  `payload-load` 覆盖 direct 半边；现按来源拆成 `register-value-load` 与 `resume-value-load`。更名前的
  读数按当时的名字引用（`perf-baseline.md` §2.36 起），数字不变。
- `call-result-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...` —— 第三个存储：每个
  runtime-bit 且未走 caller-result 委托的 `zcall` 站点一行（`call_result_requests` 全体；
  委托站点没有我们的 load，见 `CallSites.collectCallResults`/`call_result_delegated`），
  字段与另两个 load 事件相同，只在至少铺一条 load 时打印；无 reader 站点仍有合法 `.stack` 槽但
  不装 load。存储由 callee 终态写：它在 `ret` 处通过调用时传入的结果指针落值，而这次写发生在
  caller 恢复续点之前，所以锚点只要在续点之后就能服务全部 reader。`.stack`（共享 entry-zone
  alloca 中按站点类型 bitcast 的指针（`FlatBody.call_result_stack`），读全在同段）与 `.frame`（`call_result` 帧槽，读跨挂起）
  都走与落槽 register value 相同的 `groupReaders` 分组，报 `body_first`／`cycle_container`／
  `def_reader`／`branch`／`delivery`；`.frame` 的未共享锚点报 `continuation`，`.stack` 的未共享
  锚点报 `def_reader`。loop-switch dispatch 是普通 reader：其 operand 先 load 成普通值，直接作为
  `z_br(head, value)` 的分支实参回到 head 块参数 phi，head 没有专用存储槽。`readers/loads` 是收益
  观测面，`readers == loads` 就是回退形态。`check-call-result-load.py`（门 `call-result-load`）拿它和
  pre-opt IR 里通过结果指针的 load 数对账。
- `block-param-load: func=... def=... anchor=... anchor_kind=... readers=... loads=...` —— 有运行期位的块参数
  （物化 `z_label(T)`）按 def 一行，与 `register-value-load` 同形：定义在 label 处，读者是分组后的槽 load。
  `def` 是物化 label 指令的 index，`anchor_kind` 取 `SlotLoads` 的既有闭集；`readers` 是跨挂起读者数，
  `loads` 是实际铺下的条数。零宽/void 块参数没有运行期位、不建槽、没有这一行。
  `check-block-param-load.py`（门 `block-param-load`）拿它和 pre-opt IR 的槽 load 对账。
- `alloc-load: func=... def=... anchor=... readers=... loads=...` —— 单 store `alloc` 的前向替换：
  `anchor` 是保留下来的第一条直接 load，`readers` 是最终由它服务的 reader 数，`loads=1` 是
  保留下来的 load 条数；这个窄规则不插入新 load，也不扩展 `anchor_kind` 闭集。不满足单 store、
  同段、无遮蔽写与无 spilled load 时没有这一行。`check-alloc-load.py`（门 `alloc-load`）
  拿它和 pre-opt IR 对账。
- placement 事件共享两件事：`func` 是所属 zfn 的 `InternPool.Index`，`total` 是事件覆盖的值数，`*_bytes` 是各放置承载的字节和；出现哪些
  放置名以逐条 bullet 为准（`alloc` 没有 `direct`；`ret-location`、`resume-value`、`register-value` 与
  `block-param` 没有 `stack`），各放置计数之和等于 `total`。
  发射条件：六个逐类事件与 `locals` 都只在覆盖至少一个值时发 —— 行缺席就是零，聚合工具的分母因此是
  "带该事件的体"而不是"所有体"。每个 body 的打印顺序固定为 `alloc` → `call-result` →
  `ret-location` → `resume-value` → `block-param` → `register-value` → `locals` →
  `frame-bytes` → `frame-padding`；这是 `PlacementAudit.report` 的打印顺序（入口先输出
  placement 计数与聚合，再输出帧字节分解），不由 `FrameSlotSource`
  的成员序推导，`locals` 是聚合，排在所有成员事件之后。
- placement、frame 与 load 等逐函数事件都把 `func=` 紧跟事件头，归属直接按该字段认领，不再依赖
  日志先后或后续 `emit: func=N` 的区块边界；同一函数的多行即使与其它函数的分析交错，也按 `func`
  分组。`emit:` 仍只作为函数降层起止的阶段标记，不承担 placement 归属。
- 字段顺序是消费者契约而不是排版：`func=` 固定是事件头后的第一个字段（与 `param-load`／
  `alloc-load` 等一致）；`check-placement-reach.py` 钉它读的放置计数（`call-result`
  的 `direct` / `stack` / `frame`、`block-param` 的 `direct` / `frame`、`resume-value` 的
  `direct` / `frame` 与 `block-param` 的 `direct_bytes` / `frame_bytes`）以及 `call-result` 的字节尾；`check-param-stack.py` 按 `func`
  直接汇总 placement 行；`frame-bytes.py` 钉 `locals`
  的整条尾巴，改坏这个形状不会报错，只会让对应的聚合段空掉。在行中间插字段是破坏性变更，末尾追加不是。
- `locals-placement: func=... total=... direct=... stack=... frame=...
  direct_bytes=... stack_bytes=... frame_bytes=... max_slot_bytes=...` ——
  每个落成的体上，上面六个逐类事件覆盖的**全部**值按放置分成 direct / stack / frame 三档，外加该帧
  自己的帧字节与最大槽字节。`total` 就是六个 `total` 之和，`direct` / `stack` / `frame`
  各自是相应事件的加和；`register_value` 的 `direct` 是唯一没有表可走的一项（它由该类 `total`
  减去已落槽数得到），源码在求和循环之后单独加一次。`frame` 就是**整个
  `locals` 组**：该帧每个局部字段都有唯一的产出判决（`FrameSlotSource`），所以这个数**就是**组内
  字段数；源码里 `alwaysAssert` 钉住这条分区等式，再印一个同值的别名字段只会让人以为有两个独立读数。
  `frame_bytes - max_slot_bytes` 给出槽位复用最多还能省多少的上界。`work/instruments/frame-bytes.py`
  聚合这行，槽字节与帧表对不上就退出。
- `alloc-placement: func=... total=... stack=... frame=... stack_bytes=... frame_bytes=...` ——
  每个落成的帧上，`.alloc` 局部（用户 `var` 与编译器生成的局部）的放置：留在原生栈的进 `stack`，
  其余进 `frame`；两个 `*_bytes` 是各自类型的字节和。`crosses_suspend` 的比较锚点可以是支配其余
  use 的直接初始化 store（否则仍是 `.alloc`），见 `docs/z-spec.md` §3.1。
- `register-value-placement: func=... total=... direct=... frame=... direct_bytes=... frame_bytes=...` ——
  每个落成的帧上，发射顺序提供了多少个**有运行期位**的寄存器值定义（`total`；零宽定义不在分母里，
  它永远拿不到槽），以及它们各自的去处：`direct` 是读者直接读产生它的那条指令（不额外分配任何存储
  —— 与 `call-result` / `resume-value` 的 `direct` 同一个意思），`frame` 是跨挂起时它停车的帧槽
  （`locals` 组里 `FrameSlotSource.register_value` 那些）。**没有 `stack`**：寄存器值没有 entry-zone
  alloca 这个可能的终点，只有"自己的指令"或"帧"。这行记在**落槽**的地方，不记在分析跑的地方：
  计划重建会用同样的集合重跑一遍分析，记在那里会把同一个体数两次。
- `call-result-placement: func=... total=... direct=... stack=... frame=... direct_bytes=... stack_bytes=...
  frame_bytes=... alloca=... alloca_bytes=... alloca_align=...` /
  `ret-location-placement: func=... total=... direct=... frame=... direct_bytes=... frame_bytes=...` /
  `block-param-placement: func=... total=... direct=... frame=... direct_bytes=... frame_bytes=...` /
  `resume-value-placement: func=... total=... direct=... frame=... direct_bytes=... frame_bytes=...` ——
  投递放置计数。`total` 是该事件覆盖的值数，`direct` / `stack` / `frame` 是各放置的数量，`*_bytes` 是该放置
  承载的类型的字节和（`work/gates/check-placement-reach.py` 解析这些形状，并断言每个放置仍被命中）。
  无 emitted reader 的有运行期位 `@yield` 仍计入 `resume-value-placement` 的 `direct`（空 reader 集跨不过
  挂起），但不占槽、不发 load 或指针材料；`ResumeArg = void` 不进入该事件。
  调用结果的 `direct` 只计 caller-result 委托（写 caller 隐藏结果位置，0 槽 0 load 0 store）；
  `stack` 是共享 entry-zone alloca 中的站点数，`frame` 是 `locals` 槽；`alloca`
  （0/1）、`alloca_bytes`、`alloca_align` 描述那一个物理共享槽，与逐站点字节和
  `stack_bytes` 区分。无 reader 站点仍计入 `stack`/`frame`。`ret-location-placement` 记一个
  zfn 自己的 `ret_ptr` 结果位置：`direct` 是直接重定向到 caller 隐藏结果位置（0 槽 0 copy），
  `frame` 是 `frame.locals` 的 `ret_frame_slot` 槽加终态 `ret_load` 复制；没有 runtime-bit
  `ret_ptr` 的体不进入该事件。`block-param-placement` 的分母覆盖 `BlockParams` 物化的全部有
  运行期位标签：源容器 join、合成 loop-switch head 与 stack 参数 merge；后两者没有源读者，
  必为 `direct`，不产生 `block-param-load` 或帧槽。
- `live-across-suspend: func=... kind=... use_inst=... anchor=...` —— 跨挂起点存活计数（`work/gates/check-live-across-suspend-reach.py`；
  `frame-bytes.py` 也读它）。名字说的是**性质**：一个值要活到挂起点之后（`live across a
  suspend point`，与寄存器分配里的 `live across a call` 同构），而 `kind` 说的是**哪个放置路径在问**
  （`z_value`＝一条 z 指令的产出，即调用结果或 `@yield` resume 值／`block_param`／`register_value`／`alloc`）。
  它不是 `FrameSlotSource` 的镜面：调用结果与 resume 值共用 `z_value`，因为它们共用同一句 segment
  查询，而它们在帧里落两个不同的来源。本 pass 只有两个挂起原语 `@yield` 与 `zcall`，所以 `suspend`
  就是准确的词，也与 `z-spec.md` §3.1 “跨挂起存活”那句同源。这行只在**发射序看不出的那一种**上打：
  读在挂起之前写下、而环回把它带到挂起之后再跑一次。其余跨挂起由位置本身就能读出，不必再记一行；
  锚点根本到不了的读（cleanup 体由 cancel arm 进入）也不打这一行——它需要帧槽的理由不同
  （它在 cancel drive 里跑，而不是被环回带过挂起），不在这条计数里。
  判定用的是同一张图（`SuspensionGraph`），提升理由因此只有一个 `crosses_suspend`——理由名说判据，
  事件说形态，`grep live-across-suspend` 与 `grep crosses_suspend` 各查各的。
- `alloc-promotion: func=... inst=... reason=...`（首行主理由）与 `alloc-promotion: func=... inst=... also_reason=...`（后续次理由行）/
  `alloc-placement: func=... total=... stack=... frame=...` —— 提升与按需放置两种分析要 grep 的分类行
  （机制判据与实测读数见 `docs/z-spec.md` §3.1、`docs/maintenance.md` §1.2.7 与 `docs/perf-baseline.md`，
  其中帧字节那行是唯一有自己工具的）。`reason=` 就是判断"某个保守选择是真缺口还是冗余"时用的
  分类，所以这些名字是分析的一部分，不是装饰。`reason=` 的取值只有 `crosses_suspend`／
  `address_escape`，主理由按严重度 `address_escape` > `crosses_suspend` 选取；其余已触发的
  后续行仍用 `alloc-promotion` 事件与同一格式（`inst` 相同，字段为 `also_reason`）。`log-schema` 的
  `PROMOTION_REASONS` 断言源码 enum、`.note` 生产者与
  词表相等。alloc 或使用不在发射序里不是 reason：那是 body 收集与走查不一致的内部不变量，
  `abortCompilation` 报 ICE。
- `alloc-state-join: func=... inst=... existing=... incoming=...` —— 同一条值在两条路径上带来不同
  `PointerFlow.State`、且显式 `PointerFlow.joinState` 无法表示合并（cell 与任何非 cell、或两个不同 cell
  状态）时的记录：值可能两种形状都成立，局部必须进帧，放置理由仍是 `address_escape`，而事件
  点名实际原因，使真实发布与合并回退在转录里可区分。`existing`/`incoming` 是 `PointerFlow.State`
  的成员名。
- `alloc-escape: func=... inst=... use_inst=... tag=... state=...` —— 一条 use 把某个 `.alloc` 的地址送出
  闭包时逐条记录（`tag` 是那条 use 的 AIR tag，`state` 是判定时 tracked 值的 `PointerFlow.State`）。
  `alloc-promotion` 的首行 `reason=` 与后续行 `also_reason=` 给出主次理由关系，这一个给归因：同一个
  `address_escape` 可能来自普通 call、`ret`、loop-switch、原子操作的值位置或 `try_ptr`，修法各不相同，
  看 tag 就知道是哪一类。同一 alloc 的每个逃逸 use 各一行；不合并成计数，因为“哪条 use”正是
  要查的东西。

### 细节追踪

- `walk-unmodeled: use_inst=...` / `rewrite-unmodeled: func=... context=... use_inst=...` / `spill-rewrite: func=... use_inst=...` ——
  走查、改写、落槽各步骤的旁注；它们不带 `failure:` 事件头，不是另一个 failure。

<!-- log-schema-table: end -->

## 没有夹具的守卫：不可达与内部态

`tests-reject/` 是拒绝的 specification，但有四类守卫不在语料里，入口理由要写下来，否则下一轮盘点会
把它们当成漏钉：

- **库契约**（`std.co` 缺失、`std.co.Task`／`DriveStatus`／`spawn_alloc` 找不到、DriveStatus 变体
  不是 `(yielded, done)`、root source file 缺失、`@Task()` 建不出来）。这些说的是"发行版里的 std 被换掉
  了"，本 fork 的完整发行版里写不出来；要钉得让 reject 矩阵能换掉 `std` 模块，而那属于 run 脚本的
  能力，不是守卫的问题。
- **前端先行拦下、fork 的副本永远轮不到**：`{s}return type '{f}' not allowed`（opaque 返回类型由上游
  `opaque return type … not allowed` 先拒）。留着是照抄上游的检查形状，没有活夹具。
- **前端已经造好、pass 只是读回来**：`spawnRefusal` 的 31 处无尺寸调用（29 个不同 origin）、`decodeDrive` 的 3 个、
  `decodeCallee` 的 2 个（`callee-analysis`／`callee-ies-unresolved`）、`decodeAir` /
  `decodeAirFmt` 的 40 种字面 origin（其中 `body-walk-` 那一个前缀按 3 种容器 × 2 个后缀再拼出 6
  个，所以运行期是 45 个 token）。它们读的是 Sema 自己几十行前刚发射的东西（`z_call`／inner `.call`／
  隐藏实参、`spawn_alloc` 的四参调用、drive 的 status 类型）或 pass 自己派生的 plan／体树表。
  Sema 先 `checkZCallArity`／`checkCallArgumentCount`／`isZFn` 检查才发射，所以前端能拒的形状在
  前面就拒了（`rej-spawn-not-zfn`、`rej-spawn-args-not-tuple`、`rej-resume-task-operand` 等 20 余条）；
  剩下三个曾经像形状的构造（`switch` 操作数是 zcall 结果、`if` 条件是 zcall 结果、零宽操作数带 case item），
  前两个由 `tests/zcall-result-{cond,switch-operand}.zig` 证明走查拿到的是寄存器值而不是 call site，
  第三个要 `hasRuntimeBits == false` 且 `singleValueRef == null` 还要有 case item，而这样的类型没有可写的
  item（Sema 拒掉任何 coerce 不进操作数类型的 item）——**三选一都不可达**，所以整族进 `.decode`。
- **pass 内部不变量**（`abortCompilation` 的 90 余条报文、`zfn callee must be …` 这类防御态、`BodyTree.Audit`
  的七个 `air_table_*` 表检查加 `yield_table` 平铺计数）。用户写什么都造不出来；它们由 `alwaysAssert`／`abortCompilation` 的常开断言守着，
  不靠语料。`BodyTree.Audit` 这八个**各有自己的 token**
  （`body-tree-air-table-{block,cond,try,try-ptr,inline,cleanup,switch}`、`body-tree-yield-table`），报文与 `internal.check` 同一套
  措辞（`internal compiler error` ＋ "compiler bug, not a problem with the program" ＋ 点名 token 的 note），
  所以万一它真的触发，读到的人看到的是 bug 声明而不是"这个 zfn 形状不支持"。

语料覆盖的另一半在注解：`tests-reject/` 的 `// error:` 与 `// note:` 都由
`check-reject-annotations.py` 逐条对账（note 是诊断的第二句话，同样算契约），所以 note 被删掉或改写
也会亮红。这条门只认**带 `path:line:col:` 前缀**的日志行，所以被回显的源码片段（列首的
`// error:` 注解本身）不会冒充一条诊断。

**note 的一个固定用途是补位置**：拒绝点在 A、要改的东西在 B 时，报文点名 B 的名字，note 用
`<名字> declared here` 指到 B 的声明（`ZContext.Result`／`ResumeArg` 是这一族的用例：拒绝发生在
zfn、`@spawn` 或 `@task()`，而类型写在 context 里）。没有这条 note，用户会去改报错位置所在的那个 zfn。

不保留：排查时临时加的探针。探针回答了它的问题之后，结论进 `docs/`、探针删掉；值得留的东西就并进
上面那张表，同时把契约（形状与消费者）写下来。

## 返回约定

- `bool`：true = 收了/降了；false = 普通谓词的“不”或 append 前的无原因判定。嵌套步骤的拒绝不用
  布尔侧信道报告，也不塞进返回值：调用点 `return sink.fail(failure)` 同时交出原因与 tag；
  不变量破坏用 `abortCompilation`，不要用 false。
- `?T`：真正的可选查找；null = “没有这个对象”，**永远不携带失败**。当前的例子是
  `resolveTerminalHook`（没有 hook）与 `callResultLocation`（没有投递目标）；真正的 absence 不要为了
  统一改写成 `Failure` 承载的类型。
- `FailureChannel.Error!T`（= `Zcu.SemaError || error{ZLoweringFail}`）：pass 内部可失败步骤的唯一形状。
  拒绝返回 `error.ZLoweringFail`，原因由 `sink.fail` 记在该 body 的 `FailureSink.first`；
  `OutOfMemory`／`AnalysisFail` 原样传播，边界 `absorb` 收下 tag。`Failure` 已经区分 `shape`／`internal`，
  tag 不再承载类别。
- `Zcu.SemaError!T` / `!?T`：对外的可失败（＋可选）；错误是 `OutOfMemory` 或已经记录诊断的
  `AnalysisFail`，绝不是形状不匹配（形状走 `error.ZLoweringFail`，且 `ZLoweringFail` 不在
  `Zcu.SemaError` 里，所以漏出边界是编译错误）。这里的 `?T` 仍按上一条解释。
  操作数走查的 `ok = false` 只回答程序形状；四条 visit 返回 `SemaError!VisitResult`，caller 先 `try`
  后判 `ok`。没有能驱动走查的 Sema 级夹具来测 `failing_allocator` 路径，OOM 通道由类型系统与
  调用顺序保证。
- `!bool`：可失败谓词。
- `void` / `!void`：过程（不可失败/可失败）。
- `abortCompilation`：`noreturn`，不是返回值，也不是可恢复的 error；只用于编译器自己的不变量。
- `*Of` 识别器：把挂起点结构快照下来，或返回 null；调查期间不改写 AIR（改写只发生在装配阶段）。
