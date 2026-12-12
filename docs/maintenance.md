# z-dialect fork 维护事项

> **地位**：本 fork 值得长期保留的维护事项。每条回答“改这里时必须同时改什么、查什么”，
> 不记录过程、读数与待办——那些归 git、`perf-baseline.md` 与 `open-issues.md`。
> 语义权威是 `z-spec.md`，“不做”的方向与重开判据在 `closed-issues.md`，纪律与命名在
> `conventions.md`。源码注释必须自足，不能把规则指向本档（`check-source-doc-refs.py` 守）。
>
> **收录判据**：跨轮仍需遵守，且只靠源码注释不足以让维护者找全的变更面。每条按
> “触发条件 → 必须同步的表／注释／门／测试 → 验证方式”组织；一次性的修复、已关闭的判词、
> 读数、旧水线与待办不进来。
>
> **当前条目**：§1 lowering pass 扩展契约。其它维护面按同一格式追加同级章节。上游拉取见
> `port-checklist.md`，相对上游的差异见 `fork-divergence.md`；本档不复制它们。

## 1. lowering pass 扩展契约

> 本契约回答“新增或修改 lowering 时必须同步哪些表、注释、门和测试”，不改语言语义，
> 也不复制判词。

### 1.0 源码布局

`src/z_lowering.zig` 是唯一门面，只重导 `lowerFnBody`；实现全部位于 `src/z_lowering/`。
门面加内部目录算一个 pass：源码读取门通过 `lowering_sources` 把两者合并索引，
`import-boundaries` 禁止外部直接 import 内部文件。

内部文件按职责落位：`FailureChannel.zig`（失败通道、日志与断言基础层）、`AirView.zig`（raw AIR/extra 视图：tag/data、header/bounds、body 读取）、`InstView.zig`（typed AIR 视图：`Data`/`Payload`（Data + fixed extra + trailing Ref/mask + body index + switch case 窗口；消费入口 `payloadAs`，`Payload` 的 variant 名与 `InstSchema.PayloadForm` 同枚举）、typed windows（`Window.get` 的借用切片与文件根 `windowAt`）、switch 校验、`childBodies`/`zCallCleanup` 软解码、`switchFold`、`fieldPtrOf` 与用于漏参考审计的 `PayloadLocation`/`forEachExtraOperandRef`）、`InstSchema.zig`（tag → Data/Payload 形式的唯一表；`InstView` 消费）、`AirWriter.zig`（AIR 原地写与 body 追加的唯一归口）、`InstWriter.zig`（先读旧载荷再重写：`setTag`/`setData`、inline body、cond/switch arm、`z_call` cleanup；`InstLoc` 的写回委托它）、`TypeFacts.zig`（共享类型事实与类型派生值）、
`Operands.zig`（操作数与载荷窗口走查）、`BodyTree.zig`（body 树与 body 读取）、
`InstTable.zig`（dense 指令索引表）、`UsersIndex.zig`（def→users 反向边与游标）、
`TagSets.zig`（tag 分类）、`FlatPlan.zig`（标签与续点）、`LoweredTry.zig`（try 替身的类型、表与生产者）、`FrameSignature.zig`（spawn 展开后的重建证明）、`SpillRecord.zig`（spill 数据记录，不含分析）、
`SpillAnalysis.zig`（spill 集合判据，不含放置）、`EmissionOrder.zig`、`SuspensionGraph.zig`、
`FrameLayout.zig`、`SlotLayout.zig`、`SlotLoads.zig`、`CallSite.zig`、`Delivery.zig`（投递 place 代数）、`PlanTables.zig`（计划表与 store 投递准入）、`PlanSession.zig`、
`AllocStorage.zig`、`PlacementAudit.zig`、`SpliceTables.zig`、`BodyPrologue.zig`、`Emitter.zig`、
`OriginMarks.zig`（发射位置的归属标记）、`EmittedBody.zig`、`AirChecks.zig`、`TaskHead.zig`（task ABI 与尺寸测量）、`BodyPipeline.zig`、`Pass.zig`、`Diagnostics.zig`、
`TaskDrive.zig`、`TaskSpawn.zig`、`InstLoc.zig`（构建计划与发射）。
新增实现文件沿用 `docs/conventions.md` §7 的命名规则，并让门面可达。以 struct 为主角的文件把文件根当作该类型：
顶层写 `const Foo = @This();`（不写 `pub`），字段与 decl 直接写在文件根，`InstView.zig`／`SlotLayout.zig` 即此形状。
以纯过程集合为主角的文件不套 `pub const ... = struct`：文件根就是 namespace，import 方用文件 stem 作模块名，
再写 `Module.member`，`FailureChannel.zig`／`AirView.zig`／`Operands.zig`／`Pass.zig` 都是这个形状。判据是文件的主角，
不是一份文件清单；新增文件还要在门面 `test` 块里加一行 `@import`，否则它的 inline test 不进 `test-unit`
（`test-registration` 门守这条），而源码读取门按目录自动发现整个集合，不需要另行登记。

依赖方向是契约：`SlotLoads.zig` 依赖 `EmissionOrder.zig`／`SuspensionGraph.zig`／`SpliceTables.zig`／`PlanTables.zig`，由 `BodyPrologue.zig` 调用；`FailureChannel.zig` 是叶（只依赖上游），`InstSchema.zig` 是叶（`Air.zig` + `TagSets.zig`），`AirView.zig` 只依赖 `FailureChannel.zig` 及上游，`InstView.zig` 依赖 `AirView.zig`、`InstSchema.zig`、`TypeFacts.zig` 与 `FailureChannel.zig`；`TagSets.zig`、
`SpillRecord.zig`、`InstTable.zig`、`UsersIndex.zig`、`SpliceTables.zig` 也是叶（后三者只向 `FailureChannel.zig` 取断言原语），它们不依赖任何 body／plan 模块。
`Operands.zig` 只向 `AirView.zig`／`InstView.zig`／`InstSchema.zig`／`InstTable.zig`／`TagSets.zig`／`FailureChannel.zig` 取依赖，
`BodyTree.zig` 只向 `AirView.zig`／`InstView.zig`／`FailureChannel.zig`／`InstTable.zig` 取依赖；`EmissionOrder.zig` 拥有 `users` 索引的**实例**并负责建表，
因此它向 `Operands.zig` 取依赖来填表，类型则直接来自 `UsersIndex.zig`；`SpillAnalysis.zig` 只向 `AirView.zig`／
`EmissionOrder.zig`／`FailureChannel.zig`／`SuspensionGraph.zig`／`TagSets.zig`／`SpillRecord.zig`／`UsersIndex.zig` 取依赖。
`InstTable.zig` 的实例由拥有发射序的上层建表（`EmissionOrder.zig` 的三张表、`BodyTree.zig` 的 `body_of`），
读侧是 `SuspensionGraph.zig`（`pos_of` 的节点位置）、`EmittedBody.zig`（提交门的定义可见性）、`Operands.zig`
（`DefinitionVisibility`）与 `SlotLoads.zig`；读侧只查不建表，所以不因这一步获得 body／plan 层的任何依赖。
新增模块不得让 `FailureChannel.zig` 反向 import pass 模块，也不得把 body／操作数读取塞回更低的层。

读/写 × raw/typed 的四模块目标边界（`AirView`/`AirWriter`/`InstView`/`InstWriter` 的职责、API
归属、使用时机与依赖方向）见 `docs/discussions/2026-12-03-air-inst-view-schema.md` §3.6。`InstWriter.zig`
依赖 `InstView`（旧载荷解码）、`AirWriter`（预留/追加/原地写）、`InstSchema`（Data 成员校验）与
`FailureChannel`；`AirWriter` 仍不 import `InstView`/`InstSchema`，`AirView` 不 import 其余三个。
`SpliceTables.zig` 是叶模块（`std`／`Air.zig`，断言原语取 `FailureChannel.zig`）：两张表的写侧（`LoadsBefore.add` 追加、`StoreByDef.set` 拒绝同一 def 的第二个 store）、查询（`get`）与释放（`deinit` 连同内层 list）归类型所有；`BodyEmission` 持有，prologue 写入，emitter 逐条铺下，`Emitter.assertSplicesLaid` 用登记总数对账已铺下的条数。
`Delivery.zig` 与 `PlanTables.zig` 单向分层：`PlanTables` 拥有投递表、目标类型与 store 准入，
`Delivery` 只把目的地编译成可重放的 place 步骤（`DeliveryPlace`／`DeliveryRoot`／`DeliveryStep`）。
`PlanTables → Delivery` 是唯一方向，pass 内没有文件环；改 place 代数时读 `Delivery`，改准入时读
`PlanTables`。`FrameSignature.zig` 处在装配层：它向 `SlotLayout` 只取四个 off-frame 集合，向
`TaskSpawn` 只问 `isExpansionInst`，`SlotLayout` 不再向上 import 装配层。`AirSnapshot` 随事务留在
`BodyPipeline`，`AirChecks` 只做提交前自检。取消守卫的尾形判定随 `collectCallTails` 留在
`PlanTables`：`CallTailShape` 与两条判定只读已落定的投递表和 body 序列，不属于投递准入面。

### 1.1 总则：新形状必须同时被三处看见

pass 的每个新 AIR tag、挂起点或容器，都要回答三个问题。少答一个就会留下静默缺口：

1. **走查看见了吗？** `EmissionOrder` 的成员链（`first_of` / `next_in_body` / `body_of_node`）与
   `order` 记录发射序；没被记录的指令没有节点，`classifyCrossing` 只能回答 `.unknown`。
2. **图看见了吗？** `SuspensionGraph.build` 的边规则决定哪些挂起点能截断一个 segment。漏一条边，
   前向/反向 sweep 都会少走一条路径，错误方向是“看起来同 segment，实际跨挂起”。
3. **放置分类看见了吗？** `AllocStorage.Flow.classify` 给一个地址 use 一个 `AllocStorage.UseRole`：
   access、borrow、observe、carrier_field、silent、derive 或 escape。`else => escape` 只保证“看见了但读不懂”的 use 安全；如果 `UsersIndex`、
   专用扫描或图根本没看见这个 use，fallback 不会触发，结果是真实的漏提。

三处的查表 miss 都是内部不变量（`abortCompilation`／`alwaysAssert`），没有“缺了就往安全方向倒”
的默认答案：缺一条边或漏一个节点会把真实的跨挂起读答成同 segment，而静默跳过只把这个错误留在
后面。安全方向只留给“真存在两种合法结局”的判断（如 `classify` 的 `else => escape`、
`bodyContainerContinuation` 之外的 `.unknown`）。

`EmissionOrder` 与 emitter 的下降面必须一致：`EmissionOrder` 多走一个 tag 会造出 emitter 不发的节点，
少走一个 tag 会让 emitter 发出的指令没有节点。`check-body-container-lockstep.py`、`check-walk-lockstep.py`
与 `check-air-data-lockstep.py` 分别从容器枚举、schema 的 form 表与上游 liveness、AIR 载荷行与
上游文档三个方向守这条一致性。
运行期还有第四道：`EmittedBody.assertGraphEdges` 在提交门前把派生边集与发射体实际做的转移按 run 对拍
（每个 position 的归属来自 emitter 的 origin mark），不一致即 `abortCompilation`。静态门回答“臂与 tag 集合
是否一致”，这道断言回答“臂连到的后继是否与 emitter 真发出的一致”——两者都缺一不可，因为前者对
“集合不变、目标连错”完全无感。它开在所有构建模式上（`debugAssert` 不承担这里的判据）。

这道断言成立的前提有两条，都不是“门已经保证”而是它自己的判据：

- **图必须建模语义性省略，并与 emitter 共用同一份判定。** 零宽 switch 的 fold 是 case 列表的省略：操作数
  无运行期位、只有一个可能值时，第一条带 item／range 的 case 就是全部执行路径。emitter 只发一条分支；
  图若仍按 case 列表派生每条 prong 与 else 的边，就描述了没有 drive 会走的控制流，而关安全检查时 Sema
  的穷尽 switch 用的是**空 else 体**（`wantSafety()` 为假时 `else_body = &.{}`），`bodyContainerEntry` 把空体
  拼成 fall-through，那条派生边会落到可达的 join 上，“目标不可达即豁免”因此失去落点。判定只有
  `InstView.switchFold` 一处，`Emitter.emitSwitch` 与 `SuspensionGraph` 的 switch 臂同读。
- **豁免按“进入”判断，按压缩后的落点判断会漏。** 图故意没有 cancel 边，清理体的入口由发射出的 cancel
  guard 分支进入；`EmittedBody.cancelArmEnters` 因此问的是“这条转移是否进入 cleanup 子树”（从目标 body
  沿 owner 链找 cleanup 祖先，再从源 body 的祖先链确认源在子树外），而不是目标的 body kind。清理体
  首成员若是 emitter 不发 run 的容器（包住 labeled switch 的 `block`），`entryNode` 会沿标签链走进它的
  子 body；剥离调试信息后 `Sema.zirDbgStmt` 一条 `dbg_stmt` 都不发（`-fstrip`，`-OReleaseSmall` 默认
  带），原本挡住压缩的 mark 消失，这个形状只在剥离构建里到达断言。

这两类形状都只在矩阵不构建的模式里出现，门 `release-lowering` 是它们的自动面：
用两种模式各编一遍钉住的形状，见 `work/gates/check-release-lowering.sh`。

### 1.2 按变更面

#### 1.2.1 新增 caller suspend point

挂起点是“这次 drive 在这里切开，resume 从 pc dispatch 重入”的指令，不是普通控制流。

必须同步：

- `TagSets.suspend_point`：挂起点的**唯一**集合。plan 用它决定谁拿续点标签、`EmissionOrder` 用它决定谁进
  自己的挂起点表、图用它给边，三处都不再各自枚举 `z_yield` / `z_call`。新原语先加进这一组
  （`assertSubset(&suspend_point, &non_register)` 会要求它同时被登记为非寄存器值）。
- `FlatPlan.build`：把指令加入 `plan.suspend_points`，分配 `plan.continuation_label_of` 与
  `plan.suspend_ordinal_of`，并生成与计划同寿命的 `plan.missed_refs`；重建时替身表留在 session 内，
  `build` 从 `plan.lowered_try_of` 接管，调用方不再搬表。
  `PlanSession.checkPlan` 核对三张表的计数与每个续点标签，并把 `label_count` 与已发标签对账。
- `EmissionOrder.recordBody`：把 body 的成员按发射序记入 `order`，挂起点同时记入 `suspend_points`；
  续点标签从 `plan.continuation_label_of` 取。
- `work/gates/check-suspension-graph-arms.py` 从这份源码表读出挂起集合（不再自己写一份字面量），
  所以"图少一条跨挂起边"这件事由集合本身而不是由门的常量决定。
- `SuspensionGraph`：`resume_of`、`suspend_bit`、`suspend_nodes` 与 `classifyCrossing` 的“定义自己那次挂起
  不算”都依赖这两个表；新挂起点必须能被 `availabilityPoint` 找到续点。
- emitter：挂起点必须切在同一个位置，并让 done 路继续走到下一个成员；续点必须成为 dispatch 表的一项。
- 测试：至少一条“读写在挂起之前、回边把它带到挂起之后”的 `live-across-suspend` 形状，以及一条
  “挂起之后才定义、挂起之前读不到”的负例。只有普通直线形状的用例证明不了这份契约。
  图的四条边界另有 `SuspendCrossingFixture` 的单测直接钉住（不可达读、witness 位置、续点上的定义、
  回卷剪枝）；新挂起点若改变其中一条，同一批改动里更新那份夹具。

不要只加 `suspend_points.append`：`continuation_label_of` 缺失时 `checkPlan` 会拒绝整个 body，而不是只丢一个续点。

#### 1.2.2 新增 container 或 control-flow tag

容器拥有子 body 与 join；控制流 tag 决定边。两者都会改变发射序图。

必须同步：

- `TagSets.body_container`、`InstView.childBodies` 的成员链、`emitBody` 的 `emitChild` / `emitSwitch` 臂三处同时登记；
  `check-body-container-lockstep.py` 把“三个枚举必须同集合”做成门。
- `InstLoc.locateNextExpansionRec` / `locateInstRec` 也必须到达同一组 body-hosting tag：
  `(TagSets.body_container - {try, try_cold, try_ptr, try_ptr_cold}) ∪ {z_call}`。`try` body 不由
  InstLoc 定位/写回（`writeBodyAt`/`bodyContaining` 对 `.try_body` 直接 abort），cleanup body
  由 `z_call` 站点承载；同一门把这两条 if/else 链与 `singleBodyWindow` 的 switch 一起对表。
- `EmissionOrder`：`recordMember` 的链要跨过子 body，`body_of_node` 记录 stand-in 节点所属的 body，
  `stand_in_body_of` 给按指令查询的同一答案；`recordBody` 必须下降到 emitter 会下降的每一个子体。
- `SuspensionGraph.build`：为 tag 写后继边（body 首位、`join_label_of`、`repeat` 回边、`switch_dispatch`
  回 head 等）。没有边的 tag 会静默终止路径，而不是报错。`check-suspension-graph-arms.py` 从上游
  `Air/Liveness.zig` 的 `analyzeInst` 臂派生控制流集合（container/branch/terminator 三类 helper）：
  未知 helper 直接红，派生 body container 集必须等于 `TagSets.body_container`，图的臂必须恰好是
  （container − lowered try）+ branch + terminator + 两个挂起点，且每个 tag 只能被一条臂回答。
- 新增携带 Ref 操作数的 tag 时再看两张角色表：`AllocStorage.useRole` 与 `Flow.classify`。两表都不
  命中的 tag 落到 `useRole` 的 `else => .escape`：局部进帧，只是多费帧字节。`check-role-coverage.py`
  把“上游 tag 集里两表都不命名”的差额与 `role-coverage-allowlist.txt` 双向对账（走查按 schema form
  解码全部 tag，所以参考集就是上游 tag 集），新 tag 必须被分类或带理由进 allowlist；基线只缩不增。
- `check-tag-placement.py` 与 `TagSets.non_register`：emitter 不当作寄存器值的 tag 必须有专属臂或进入
  拒降名单；`TagSets` 里两条 debug 臂的镜像表必须与对应集合相等，否则编译期钉子会被静默拆掉；
  `check-terminator-arms.py` 管 no-return 臂是否补了 follower label。12 个 consult 里只有平坦主 body
  能携带的六个（`z_br`/`z_cond_br`/`z_switch_br`/`ret`/`trap`/`unreach`）真正决定继续或停；另六个
  （`cond_br`/`switch_br`/`loop_switch_br`/`loop`/`ret_safe`/`ret_load`）是 source control 或 lowered
  body 不携带的出口，调用是惰性的。判据是 `Air.getMainBody()` 的 body 身份，不是 `is_zfn`：`Air.Legalize`
  在 pass 之后可能追加嵌套 source body（`expand_*` feature），那些 body 走上游 return 规则。
- emitter 的 origin mark：新臂只要 append 一个**转移**（`z_br`/`z_cond_br`/`z_switch_br`）就必须让那个位置
  归属到写出它的 AIR 指令。成员循环与 `emitTryArm` 的 stand-in 各自开 run；body 标签与 join 标签是
  framing（`markFraming`），因为它们的前驱是“哪条臂跳进来”加 drive 的 dispatch，不是发射在它们前面的那条
  run。归属错了不会静默：`assertGraphEdges` 会把那条转移配到错的派生边上而 ICE。
- `Emitter.finish` 是发射入口：`emitBody(0, null)` 与 `emitExitTail()` 的顺序由它绑定，调用方不再分两步。
  新增发射面 tag/边形状时同步 `tag-placement`/`body-containers` 与语料；`emitBody` fallback 里的重复
  `AirView.tagOf` 是 `check-tag-placement.py` 的文本锚点，不当冗余删。
- 测试：容器形状至少一条值断言 + 一条放置/计数钉；如果新 tag 只改变控制流，还要一条能区分
  “边接上了”与“边漏了”的 `local-*` 或 `live-across-suspend` 用例。

**cleanup 不是 container，但也是 body。** `BodyKind.cleanup_body` 的 owner 是拥有它的 `z_call`，成员范围是
`Air.ZCall.cleanup_{off,len}` 里的一对原位词：`Air.setZCallCleanupRange` 是唯一写入原语，两个写入点是 Sema
的 `attachZCallCleanup`（首次登记，由 `expandZCall` 从站点 payload 的范围转入）与 `writeCleanupBody`（展开后重指）；body 句柄统一经 `cleanupBodyOf` 现读，
而三个以 main body 为根的扫描器（`assertBodyShape`／`locateNextExpansionRec`／`locateInstRec`）各自
有一条 `.z_call` 臂直接读这对词。
它从站点的 cancel arm 进入，不从普通控制流进入，所以：`BodyTree.scanBodies` 在入口 body 走完之后才登记它
（`cleanup_sites`）；`buildEmissionAnalysis` 对每个 `.cleanup_body` 单独起走。新增任何“从 main body 递归”的扫描器都必须
补上同样的臂，而 `InstView.childBodies`／`isBodyContainer` 不收 `.z_call`：它不是值容器，只是 body 的宿主；pass 侧的 typed 软解码入口是 `InstView.zCallCleanup`。

#### 1.2.3 新增 z 原语或隐藏操作数

pass 看到的 AIR 操作数必须覆盖该原语的全部真实操作数；`UsersIndex` 只走它认识的载荷。

必须同步：

- `UsersIndex` / 操作数走查：新原语的隐藏操作数要么进入 `UsersIndex`，要么有专用扫描并在函数
  注释里写明为什么索引看不见它。前例是 `Air.ZSpawn` 的首驱 `.call`：它**是** body member（`expandSpawnOne`
  用 `locateBody` 要求 `alloc < first call < z instruction`），所以实参走普通 users 边；
  `EmissionOrder.SpawnFirstCalls` 只负责把该 `.call` 认成首驱，使实参按 borrow 而不是普通调用实参处理。
- 放置消费者优先读索引：`SlotLayout.Placement.zInstResultStaysInSegment` 与 `SlotLayout.Placement.valueContainerStaysInSegment` 的读侧用
  `emission_order.users.cursor`，容器投递侧用 `EmissionOrder.branches_of`（`EmissionOrder.record` 填）；
  call-result 的投递策略（`collectCallResults`）同样读这个索引。不要在发射序之前按定义扫 body；
  确有需要的消费者必须在函数注释里写明为什么索引看不见它。
- **读取点晚于定义点的隐藏操作数**：两个事实不同——一条指令读某个操作数，与它在**哪一点**读。
  `UsersIndex` 只回答前者，并且把读记在指令自己的发射位置上；pass 若在更晚的位置才真正读它
  （例如 `Emitter.callResultLocation` 在 call site 的 continuation label **之后**读一个 store 的目的指针），
  索引与放置判据都会按较早的位置回答，于是跨挂起判据答 `.none`、定义也不被 spill。
  这类形状要么改成在指令自己的位置读（delivery 在 continuation 上重新取目的地址），
  要么在 admit 时加一条可判定的前置条件并在注释里写明（`compileStoreDestination`）。
  现在候选答案按“地址在投放点怎么取得”分三支：
  * `.operand`：帧提升的 `alloc` 走“序言已经替我做了”这一支——`rewriteStorage` 把每条使用改到
    入口区派生的 slot 指针，而那指针支配每条 continuation，所以 store 自己的操作数就是本 drive 的地址；
  * `.rederived`：其余能重新派生的 place 走“投放点重发”这一支。准入的 `compileDeliveryPlace` 把它
    编成一张步骤列表（根 + `field_ptr`／`bitcast`／`slice_elem_ptr` 步骤），emitter 的
    `replayDeliveryPlace` 在 label 之后逐条 append。根只有四种，都是本 drive 已经命名的存储：
    `constant_or_abi_arg`（链接期常量地址或 zfn 隐藏 ABI `.arg`）、`local`（帧提升的局部槽）、
    `param`（形参帧槽）、`nav`（`runtime_nav_ptr`）。`threadlocal` 只能这样救：它是 place，地址在施加写的那次 drive 里
    派生（spec §6.9 第 9 条），所以重发的 `runtime_nav_ptr` 才指向执行本 drive 的那条线程。用户
    自己存下的 TLS 指针值不受这条判据影响：那是**值**，求值点就在那里。
  * 底部是 load 的 place 不重发：`load` 是值，不是 place，重放会命名首驱算出的结果，所以整条
    place 退回 caller-side slot；`a[i]` 这类元素视图同样只在索引是 comptime 常量时准入
    （运行期索引是首驱算出的值），底部是 call 结果或运行期算术的 place 同此。
    语料里的负向形状是 `tests/zcall-store-delivery-derived-param-field.zig`、
    `...-derived-index.zig`、`...-derived-index-runtime.zig` 与 `...-rewritten-cell.zig`。
    元素视图的索引判据目前没有语料钉：写目的地的 slice 值都是 Sema 为它物化的 cell 的 `load`，
    先被上一条拒绝，只有“slice 值本身是根”的形状才走得到它。该步骤按前端演化保留（换
    AstGen/Sema 后物化行为可能变化），判据本身仍是 fail-closed。
  步骤在**准入时**编好（`PlanTables.delivery_steps`），发射只按列表 append、不再解码一遍 AIR：
  `rewriteStorage` 会把用户形参的 `.arg` 改到帧槽 load、把提升局部的 `alloc` 改到 slot 指针，
  后者两种拼法都仍是可重发的 place，前者不是（load 是值），所以第二次走查会撞上准入从未准入的拼法。
  `StoreDestinationOrigin` 只记“谁派生它”（`.undecided`／`.operand`／`.rederived`），place 本身在
  准入时就被编成步骤列表，所以不存在两套各自回答的约定。
  **不要**靠发射后验证器兜底：`.arg` 在 emitted body 里“可见”但 backend 给出的值是 `undef`，
  可见性不是携带值。
  **前置条件要落在“问得出口”的地方**：判据若依赖一个更晚才填的表，就把它绑进一个只在那个
  表可用之后才能调用的决定入口（`PlanTables.settleStoreDeliveries`，内部构造私有 `StoreDeliveryAdmission`），
  而不是把顺序写成注释后再直接读表，也不是把相位检查留给调用点。
  直接读表的写法在顺序被无意改早时**不会失败**：它读到空表、给每个站点答 `null`（方向安全），
  于是丢掉的只是那条优化，而下游没有任何东西能把它和“规则真的拒了这一形状”区分开。准入前的
  `StoreDestinationOrigin.undecided` 就是这个教训的另一个面：记录形状时还没有答案，它就不写一个看似
  有效的默认值，emitter 遇到它按相位错 `abortCompilation`，而不是把挂起前的那条操作数交给 callee。
  **覆盖边界**：`compileStoreDestination` 的 step range 不变量与 `collectCallResults` 的 reader 计数
  没有文件级单测，牙齿在 `zcall-store-delivery-*` 语料与 `zcall-frame-transfer`／`zcall-pc-store`／
  `zcall-tail-cancel` 门。新增 store delivery 形状时先让相应语料红，再补判据恢复；只加单测不会碰到准入。
- `Air.Call` / `Air.ZSpawn` 等载荷布局：与 `check-air-data-lockstep.py`、`check-walk-lockstep.py`
  的窗口/行表同批更新；新引用字段必须能被 walker 读到，否则 `AllocStorage.Flow` 会把它当未知。
  新增 tag 或改变 tag 的 `Data` 成员时同步 `InstSchema.rows`：`air-data` 门对账 `Air.zig`
  文档、`InstSchema` 的 Data 表与 walker 的 form 解码（每个 reflect 臂读的成员必须就是 form 的
  名字），`walk` 门再把 schema 的 form 与上游 liveness 逐 tag 对账，并覆盖固定 extra、
  trailing Ref/mask、简单 body index 与 switch case 窗口的 `PayloadForm` 行同
  walker/`InstView.childBodies`/`InstView.payload` 的关系。Air.zig 没有文档的 tag 若其成员比整个
  payload 窄（`no_op`/`un_op`/`ty`/`repeat`），`InstSchema` 的行尾必须带 `// writer:` 引用：
  这时行是窗口宽度的唯一声明，`air-data` 在缺引用时变红；有文档的行不允许再带引用。
  `walk` 门另有一条空槽例外：上游 liveness 不读成员、writer 又把它写成 `.none` 的 tag
  （`wasm_memory_size` 与三个 work-group builtin）列在 `LIVENESS_SILENT`，门从
  `Sema.zig` 读 writer 证明槽为空；writer 开始填这个槽时门变红。
- 前端到 pass 的链：`AstGen` / `Zir` / `Sema` / `Air` / `Air/print` / `Air/types_resolved` 的新增面
  与 `check-zir-data-lockstep.py`、`check-air-data-lockstep.py` 同步；这是完整新增原语时的上游层清单，
  pass 侧只负责消费。
- `TaskSpawn.isExpansionInst`：这张闭集白名单是 `FrameSignature.assertMatches` 的证明——展开捕捉之后的
  范围里只允许这些 tag。新增展开会 append 的 tag 时先让 frame signature 用例红，再补白名单恢复；
  没有专门门读这张表，红例就是检查。`expandSpawnOne` 的注释写的是 `Expansion.count` 的契约
  （plan rebuild trigger），不是“AIR 一定增长”的代理量。
- 测试：一条把地址放进新操作数的负例（必须进帧），一条同一操作数不跨挂起的正例（留栈）。
  只有“能编译”的用例证明不了扫描面。

#### 1.2.4 新增 access / observe / carrier_field / derive AIR tag

`AllocStorage.useRole` 的判决表是分类的第一权威；`AllocStorage.Flow.classify` 的逐 tag 表只补
`null`（判决依赖状态的 tag），其 `else` 是 ICE。新增 tag 时先把它放进表里
（`access`／`borrow`／`observe`／`carrier_field`／`silent`／`escape`／`null`），再决定它是否需要
逐 tag 的细节：

必须同步：

- `AllocStorage.useRole`：明确该 tag 的角色。**指针形式与值形式分开**：比如 `is_null_ptr` 读操作数指向的
  tag，是 access；`is_null` 读寄存器里的值，是 observe。把两者混在一张表里是漏提升的
  经典来源（`alloc-storage-reach` 的语料可能被兄弟 payload-pointer 指令掩盖，所以行为钉不一定
  能发现）。
- **观察类的三种拼写要齐全**：`cmp_*` 的严格与 `_optimized` 是**不同的 AIR tag**
  （`Air.Inst.Tag.fromCmpOp` 按 float mode 选，与操作数类型无关），标量与向量也是不同的 tag
  （`cmp_vector`／`cmp_vector_optimized`），四种组合都落在 `observe`。漏一种就会被 `else`
  归为 `escape`：程序仍然正确（fail-closed 进帧），但 `alloc-promotion: reason=` 会把一次跨段
  观察错记成逃逸，污染 `frame-bytes.py` 的理由分布。
- **`observe`、`carrier_field` 与 `silent` 三者不要合并**：`observe` 读的是地址**值**（比较、
  指针值形式谓词、`@prefetch`），`carrier_field` 读的是承载地址的聚合里**另一个字段**
  （`slice_len` 的 len、`get_union_tag` 的 tag），两者都不触碰地址命名的存储、但都读到了声明段
  产生的那份值，所以都过跨挂起判据；`silent` 是发射器根本不落指令的记录（`emits_nothing`
  调试记录），没有任何读取点。三条合并成一条“ignore”会让“挂起后 `p == &x`”这类合法程序静默
  留栈或报 `emit-verify-dominance` ICE；把 `carrier_field` 并进 `observe` 则会让规则声称读了
  地址的位，而它读的是长度或 tag。
- `AllocStorage.useRole` 是唯一的判决表：一次 use 只有一个 `AllocStorage.UseRole` 成员，不是一组可以
  互相矛盾的 bool。它返回 `?AllocStorage.UseRole`，`null` 恰好表示"判决取决于被跟踪值的状态"，
  由 `AllocStorage.Flow.classify` 的逐 tag 表回答（状态、目标操作数与状态相关的 escape）。逐 tag
  表对同一个需要状态的 tag 没有答案（缺 arm）会 abort，不是回退成 escape；两张表的 tag 集合由
  `role-coverage` 门直接对账，不能只靠运行期 ICE 发现缺臂。
- **call 族的判决属于 site 而不属于 tag**：普通调用逃逸，`@spawn` 首驱只同步借用（`borrow`）。表里
  四个 `.call*` tag 一律 `.escape`（只有 tag 时唯一安全的答案），`Flow.classify` 在查表**之前**用
  `EmissionOrder.SpawnFirstCalls` 把首驱判成 `.borrow`。`assertAllocPlacements` 因此在最终体上只读
  表就能拒整个 call 族：展开已把所有首驱换成擦除入口调用，留在体里的 call 都是普通调用。这条
  成立性由单测 `the call family is an escape in the table and a borrow only at a spawn's first drive`
  钉住（整族必须是 `.escape`，状态相关的 tag 必须是 `null`）。
- `AllocStorage.State` 的合并：显式 `AllocStorage.joinState`；cell 与任何非 cell 是冲突，冲突记
  `address_escape` 并用 `alloc-state-join` 事件点名。新状态若有“任意字段”语义，必须吸收其它
  状态而不是随机取一个。
- 正反钉：一条同 segment 用例保持栈籍，一条跨挂起用例进帧；`check-alloc-storage-reach.py` 的精确计数
  随改动更新。只加分类、不加正反钉，等于没有证明方向。`observe` 与 `carrier_field` 两侧的形状在
  `alloc-observe-cross-suspend`（跨段观察进帧 + 同段对照留栈），其中切片长度与 union tag 两条
  覆盖 `carrier_field` 的跨段一侧。
- **门槛顺序**：新增 tag 先让 `role-coverage` 红（未分类），再补两表与正反钉恢复；门绿而语料红是
  两表对上了但方向错了，不能靠改语料收口。
- 如果 tag 的载荷字段超出 `Operands.walk` 已知的窗口，先更新 `InstSchema.rows`（walker 按 form
  读，不另加 tag arm）与 `check-air-data-lockstep.py`；
  漏参考审计的 extra 扫描只对 `InstView` 标为 operand 的 payload form 做类型化解码；无标签块的
  `data = undefined` 预留槽位不能进入 `Data` 联合体读取。
  否则 `classify` 看到的是别的字节。tag 的 `Data` 成员变化时同步 `InstSchema.rows`；固定
  extra 记录、trailing Ref/mask、简单 body index 或 switch case 窗口变化时同时同步该行的
  `payload` 形式（`walk` 门对账 walker/`InstView.childBodies`/`InstView.payload`）；
  `useRole`／`Flow.classify` 的逐 tag 表仍按语义角色维护，不由 schema 替代。

#### 1.2.5 改 carrier / cell

`AllocStorage.State` 的 carrier 是一位状态，不是字段位图；cell 只跟直接 `alloc` 的一层内容。

必须同步：

- 保持 carrier 的**安全方向**：读不懂时按 carrier 已发布处理，宁可进帧。
- 若扩成字段位图，未知字段、动态字段与超宽字段必须饱和到“整值逃逸”，不能只标记已知位。
- cell 只跟“存进直接 `alloc`、再从同一 cell 读回”这一层；`memcpy` / `memmove`、二级 cell、
  把 cell 地址再发布出去，保持 `escape`。
- 测试：`alloc-derived-address-cross-segment` 的两个 cell 形状是正控；新增 cell 形状必须同时有
  “同 segment 留栈”和“跨 segment 进帧”两侧。

#### 1.2.6 改 integer roundtrip

整数往返只在直接 `bitcast` 形状上可追。检查构建里 `@ptrFromInt` 的对齐检查是 `bit_and`，
所以：

- 改动这条路径后，先看当前构建下 `@ptrFromInt` 是否多出 `bit_and`；
- 不要断言 Debug 与 ReleaseFast 的放置结果一致——检查构建可能把直接往返变成“丢了来源”的整数运算；
- 需要固定行为时，用 `check-alloc-storage-reach.py` 的计数钉，不要用跨模式逐字节比较。

#### 1.2.7 改 reason / log

`AllocStorage.PromotionReason` 有两条：`crosses_suspend`、`address_escape`，两者都只由 `Flow`
的用户走查产生。主理由按严重度选取：`address_escape` > `crosses_suspend`，其余已触发的理由进
`alloc-promotion-also`。漏参考与读不懂的操作数不是 reason：
`buildUsersIndex` 在放置前就拒绝整个 body（`emit-verify-missed-ref` / `operand-walk`）。
`alloc` 或它的使用不在发射序里也不是 reason：那是 body 收集与走查不一致的内部不变量，
`abortCompilation` 报 ICE。理由与词表由 `log-schema` 的 `PROMOTION_REASONS` 锁定：enum 成员、
每个成员至少一处 `.note` 生产者与词表三者相等。

必须同步：

- 新 reason 不得为了日志方便而增加；先证明现有两条无法表达，再改 `log-schema`、门与所有读日志的工具。
- `store-of-alloc` 的 `context` 是闭集（`StoreContext`）；spawn 参数槽不是其中一员：它的存入值是
  参数元组的 `struct_field_val`，不是 `alloc` 本身，检查没有可报的地址。加新 context 前先确认插入点
  存的是不是 `alloc` 本身（`logAllocStore` 只认直接 operand）。
- `alloc-promotion:` / `alloc-promotion-also:` 的字段与 `alloc-placement` 计数同批改；
  `live-across-suspend: kind=...` 仍只记“发射序看不出的那一种”（`classifyCrossing` 的
  `.back_edge` 且 `reachable`；锚点根本到不了的读不进这一行）。`kind=z_value` 指一条 z 指令
  的产出（调用结果或 `@yield` resume 值）；`z_inst` 只指 `Air.Inst.Index` 的局部量
  （`conventions.md` §8.1）。
- 改事件名或字段前先改 gate 与解析器，再改代码；否则门会以“解析不到”而不是“行为变了”报红。
- 新 helper 若自己的 `fmt` 写成 `log.debug("<event>: {s} " ++ fmt, ...)`，把 helper 名加进
  `check-log-schema.py` 的 `FMT_HELPERS`；第一个字面量就是字段格式时同时加进 `FMT_FIRST_HELPERS`，
  否则门读不到它的 call-site 字段。
- `log-schema` 也反向检查：`EVENTS`／`FIELD_KEYS` 的每个名字都必须仍有生产者，
  `failure-handling.md` 的「诊断」段必须与 `EVENTS` 相等。删事件／字段时同批删词表与文档行；确需
  保留的空名字要在门里写带理由的例外，而不是让它静默留在词表里。


#### 1.2.8 改形参 load 插入

有槽形参的 load 不是帧版式的一部分：它由 `BodyPrologue.rewriteStorage` 按 reader 的执行位置插入。
形参是 `SlotLoads.insertSlotLoads` 的第一个来源：引擎只读 `SlotReadSpec`（`def`／`ty`／`ptr`／
`write`／`availability`／`unshared`）与 reader 集，不按来源分支。`write = .before_body` 表示槽在首驱
之前已由调用者写好；`availability = .{ .at_entry = true, .at_cleanup = .unconditional }` 表示每个
drive 的 entry 都持有该值、cleanup body 也可以直接读。帧槽来源走 `groupReaders`，形参走同一份
`groupByBody`／`preheaderFor`。改这条规则时同步：

- `SuspensionGraph.hasCycleWithinDrive`：`is_yield` 由 `SuspensionGraph.build` 按 tag 填；新增
  caller suspend point 时确认它的 tag 是否切出边（`@yield` 切、`zcall` 留）。
- `SuspensionGraph.driveRootsAtOrBefore`：`is_continuation` 与反向 `pred` 边由 builder 维护；新增
  挂起点时续点必须进 `resume_of`，否则根集合会漏一个 drive 入口。它回答“每个能到达该节点的 drive
  入口都站在它之前吗”：多个根只要都符合即可，`zcall` 续点同时从发起它的 entry 可达，按根数判定会
  把这种环全部挡掉。`preheaderAdmissible` 是它唯一的调用点（`preheaderFor` 的每个组员都经它）：
  preheader 的充要条件是“每个能到达容器的 drive 入口都在它之前”，不是“只有一个根”。
  `preheaderAdmissible` 在同一处回答第二问（`anchorReachesInSegment`），并在进查询之前豁免头
  reader（`user == container`）：头的读是 head label 之前的初始 store，dispatch 跳到 head label
  不重跑该 store，臂内的续点也不重执行 head，所以 preheader load 在每条读参数的路径上都已执行。
- `EmissionOrder.cleanupOwner`／`EmissionOrder.cleanupSite`：前者沿 body-tree 属主链找到
  `.cleanup_body` 并返回 cleanup body id，两条插入路径都按 body id 分组 reader；后者返回该 body
  克隆自的那个 `z_call` 站点（`BodyInfo.owner`），是“写点支配 owning zcall site”这条窄证明的
  被支配端。cleanup 只由 cancel arm 进入一次，不查 owning zcall site 的环频率，也不因 cleanup
  内部循环退回序言。**只有 entry load 可以复用**：它在 entry dispatch 之前，每个 drive 都执行；
  body／preheader load 都站在某个 drive root 之后，从 continuation 进入的 drive 可能没执行它，
  所以 cleanup 组不能复用它。没有 entry load 时，来源自己的 `availability.at_cleanup` 决定能否
  在首成员发一条 load（`CleanupProof`：`unconditional` 是形参，`write_dominates_site` 是单写点
  来源，`deliveries_outside_cleanup` 是 `value_container` 的多投递槽，`none` 保持 body 内分组）。
- `SlotLoads.readerRepeatsWithinDrive`：引擎对**组的 anchor** 提问，不对每个 reader 提问。anchor
  在环外的组已经每 drive 至多执行一次，它覆盖的环内 reader 不需要 preheader；只有 anchor 自己在环内
  的组才有频率可换。`cycleContainer` 取最外层 `.loop`／`.loop_switch_br`。cleanup 域、缺 body、
  属主链断/环都是内部不变量（`abortCompilation`），不是可回退的答案。
- 插入规则（`SlotLoads.insertSlotLoads`）：
  1. `partitionReaders` 按 `cleanupOwner` 把 reader 分成普通组与每个 cleanup body；
  2. 普通 reader 按发射序排序后走 `groupByBody`（`anchorDominatesReader` + `anchorReachesInSegment`；
     同一 body 是最早 reader 的特例，祖先 body 的 anchor 覆盖子 body）；
  3. 对每个 anchor 在环内的组调 `preheaderFor(group, write)`：`chosen` 把锚点换成容器；
     `refused` 且 `availability.at_entry` 时把组员并入一条 **entry** load（原组标记 `absorbed`，
     不再铺自己的 load），并把其余所有普通组（包括已经取到容器 preheader 的）一并并入：entry
     load 在 entry dispatch 之前、每个 drive 都执行，`at_entry` 的证明就是“读到它的 reader 都
     已经在槽里看到本 drive 的值”，再铺一条只会读同一个值两次；`ineligible` 或来源没有 entry
     可用时保留 body anchor。回退的理由由 `refused` 带回，`param-load.reason` 打印它
     （`root-not-before` / `anchor-crosses-suspend`）；
  4. `mergeForwardGroups` 按**最终**锚点再收口一次：每个非 absorbed 组，若某个更早锚点的组
     （锚点在发射序中更前）能覆盖它的全部组员（`anchorDominatesReader` + `anchorReachesInSegment`），
     就把它并入最近的这类锚点。只允许前向合并（目标锚点必须更早），所以一条 load 不会从“每 drive
     一次”变成“每轮一次”；重复直到没有组移动，这样链上的中间锚点收进来的组员能跟着它的锚点继续
     前移。只在指令锚点之间做：entry 组自己吸收普通组；cleanup 组在这一步之后才加入（step 6），
     不参与前向合并；
  5. `mergeBranchGroups`／`mergeDeliveryGroups` 把合成锚点能覆盖的组并成一条：前者是组员所在
     条件臂那个 `cond_br`，后者是来源写点（挂起点）恢复到的指令。两者都只在“换掉至少两条 load
     且某条路径能读到其中两个组的读者”（`groupsReadTwice`）时成立；条件臂本身见 §1.2.9；
  6. 每个 cleanup body：有 entry 组则并入；否则 `appendCleanupGroup` 先按来源的 `CleanupProof`
     决定 body 能否读 entry（`unconditional` 形参、`write_dominates_site` 写点支配 owning
     zcall site、`deliveries_outside_cleanup` 投递都在 cleanup 外）。能读 entry 时再问收益：
     body 内 `groupByBody` 只得到一个组且没有 reader 落在 cleanup 内的环里，就把 load 挂在该组
     锚点（读者或 `body_first`），因为 cancel arm 只进入 body 一次、无环时该锚点至多执行一次，
     与 entry 同次数而 live range 更短，读者在条件臂内时还能整条跳过；否则（两个臂、臂 + join
     等需要多个锚点，或 reader 在环里）才在首成员发一条 cleanup entry load。证明不成立时按
     cleanup 域内的 `groupByBody` 各一条；
  7. `installGroupedLoads` 每非 absorbed 组一条 load：entry 组 append 到 `emitted_body`（在 field
     pointer 之后、dispatch 之前），`cleanup_entry` 与指令 anchor 走 `loads_before.add`；
     `firstGroup` 把 entry 排在所有指令之前，事件报它。
  形参没有 def store，`preheaderFor` 的 `write` 守卫（`before_body`）直接通过。图节点、属主链、
  首成员缺失一律 abort。
- `SlotLoads.isEmittedRead` 跳过的 `emitsNothing`／`store_filled` 是“不是 reader”，不是回退；但
  `store_filled` 只说明那条 store 不发射，**不**说明它不读操作数——它的目的指针仍是一条真实
  的 use，`callResultLocation` 的 admit 条件就是要覆盖这一点（见 §1.2.3）：`.operand` 臂靠 entry 重定向或
  链接期常量，`.param` 臂在续点重读 param 槽。所以被准入的 store 不再是 reader 时，它的目的
  指针**不靠**本节的插入。
- **投放点的重发不是第五种插入**：`Emitter.replayDeliveryPlace` 在 continuation 上重发
  `compileDeliveryPlace` 编好的步骤（根 + `field_ptr`／`bitcast`／`slice_elem_ptr`）。形参根先查
  `PlanTables.param_entry_load`：该参数已有 entry load 时直接使用它，否则自己发 `field_ptr` + `load`
  （与本节共用 `emitParamFieldPtr`／`appendParamLoad` 这一份类型推导）。只有 entry load 可以复用：
  它在 entry dispatch 之前、每个 drive 都执行；body／preheader load 站在某个 drive root 之后，
  从 continuation 进入的 drive 可能没执行。这些指令都不登记
  进 `loads_before`、不进入插入决策、也不被 all-uses sweep 看见。它们的存在由
  `StoreDestinationOrigin.rederived` 决定：改插入规则时不要顺手指望它们会跟随，改
  `DeliveryStep` 或发射那一半时也不要忘了准入是另一半。钉子：
  `tests/zcall-store-delivery-param-target.zig` 与 `...-param-target-loop.zig`（`param` 根，`direct=1`），
  `tests/zfn-param-entry-load-delivery.zig`（同一参数已有 entry load，交付复用，IR 只允许一条参数 load），
  `...-derived-param-cast.zig`（`param` 根 + `bitcast` 步骤，`direct=1`），
  `...-derived-field.zig`（`local` 根 + 投影，`direct=1`），`...-global-field.zig`（`constant_or_abi_arg` 根，
  前端把 `&g.field` 折成 interned 常量，`direct=1`），`...-threadlocal-target.zig`（`nav` 根，
  `direct=1`）与 `...-threadlocal-field.zig`（`nav` 根 + 投影，`direct=1`），
  `...-derived-param-field.zig` 与 `...-derived-index.zig`（底部是 `load` 的 place，退回 slot，
  `direct=0`），反向对照 `...-rewritten-cell.zig`（同样底部是 `load`，`direct=0`）。
- `rewriteStorage` 的序言 all-uses sweep（`redirectUses`）只能在**全部**插入之后跑：它收的是
  users index 没报出来的引用，放在中间会把 cleanup 组／容器 preheader 的 reader 先改到 entry load，
  后续 `redirectRead` 找不到引用（它已用 `alwaysAssert` 要求确实替换一个），load 变死而事件仍报
  未发生的插入。新增一种插入时，它的重定向必须排在这条 sweep 之前。没有 entry load 时
  `auditUses` 只做同一趟检查。
- 两张 splice 表的写侧与覆盖：`SpliceTables.LoadsBefore.add` 只追加（一个锚点可挂多条 load）；
  `StoreByDef.set` 拒绝同一 def 的第二个 store（`alwaysAssert`）。新增登记点必须同时给出 emitter
  落点，因为 `Emitter.assertSplicesLaid` 在 walk 结束时要求每张表的登记总数等于已铺下条数；
  `emitTryArm` 另断言 try flag 不跨挂起——它的唯一读者是紧邻分支，而载荷之外的 stand-in 没有
   store 查询点。
- 测试：`work/gates/check-param-load.py` 的 shapes 覆盖 body（`late`／`reader`／
  `one-body`）、entry 回退（`entry-anchor`，`reason` 必须是两问之一的否）、容器 preheader
  （`preheader`／`preheader-continuation`，每个参数一条且同一容器）、anchor-keyed 分组
  （`body-before-loop`：`n` 的环条件读走 preheader，`k` 的环前读一条服务环内 reader，环内不再加
  load）、二次收口（`two-loops`：两个无条件顺序循环各读一次，每个参数只剩一条 preheader load 且
  被两条读共同使用；`branch-two-loops`：第一个环在带花括号的条件臂里，前向合并拒绝后由
  `mergeBranchGroups` 把两组并到分支前的一条 load，两个环 reader 仍共用它）、switch head
  （`switch-preheader`／`switch-head-preheader`，后者还要求 head 的 store 消费该
  load）与 cleanup（`cleanup-entry`：环里的 reader 保留 entry；`cleanup-entry-reuse`：复用形状
  要求整参数只剩一条 Entry load（普通组也并入该 load），cancel target 内没有第二条 load、也没有
  cleanup 行；`cleanup-body`：单锚点覆盖的 body 把 load 挂在读者，cleanup 行的
  `anchor_kind` 必须是 `def_reader`／`body_first`，IR 里每个参数在 cancel 区恰好一条；
  `cleanup-two-reads` 还要求这条 load 有两条 use；`cleanup-arm` 要求条件 reader 的 load 不在
  cleanup 首指令所在块，而在条件臂里）。每个 pin 的每条 load 都必须被读；
  普通来源的 cleanup entry 落点由 `register-value-load` 门的 `cleanup_arms` 与 `call-result-load`
  门的 `cleanup_arms`／`cleanup_loop` 钉住（`CleanupProof.write_dominates_site` 的正例两侧）；
  `value_container` 的 cleanup 落点由 `value-container-load` 门的 `cleanup_entry`／`cleanup_refused`
  按 cancel target 块钉住（`deliveries_outside_cleanup` 的正例与 cleanup 内投递的反例）。
  参数槽必须只读。判据本身由 `zfn-param-loop-after-zcall`（形参 `param-load.anchor` 与同一环
  `call-result-load.anchor` 是同一个 id）与 `zfn-param-loop-switch-zcall`（head 形状报
  `anchor_kind=cycle_container reason=admissible`，IR 里 switch 消费的是 head 槽的 load）钉住。非头
  reader 的 root 判据仍由 `register-value-load` 门的
  `zfn-register-value-load-root-in-loop` 钉住。牙齿 `sweep.sh` 的 `param_load_pair`
  （改日志让 `param-load.anchor` 与 call result 的 anchor 分开）、`param_load_reason`
  （把 head 的 `reason=admissible` 换成 `root-not-before`）、`param_load_two_loops`
  （把 `two-loops` 的 `loads=1` 改成 `loads=2`，收口判据必须在计数行上变红）与
  `param_load_two_loops_branch`（把 `branch-two-loops` 的 `anchor_kind=branch` 换成
  `cycle_container`，属主链上溯判据必须在 event 上变红）与 `param_load_cleanup_body`
  （把 cleanup 行的 `anchor_kind=def_reader` 换成 `cleanup_entry`，收益判据必须在 body 行上变红）。
- 日志：`param-load: func=... def=... body_id=... anchor=... anchor_kind=... readers=... loads=... [reason=...]`
  每个有 reader 的形参按 `(def, body)` 一行，`anchor` 是这条 load 的落点（`entry` 时是 def 本身，
  `cleanup_entry` 时是 cleanup body 首成员），`anchor_kind` 是闭集 `def_reader`／`body_first`／
  `cycle_container`／`entry`／`cleanup_entry`／`branch`，`readers` 含 cleanup reader，`loads` 是该形参真正
  铺下的条数（有 entry load 时普通组全部并入，所以通常是 1）；`reason` 只在首条 load 是
  `entry`（两问之一的否）或 `cycle_container`（`admissible`）时出现。cleanup body 真的铺下自己的
  load 时再出一条行，`body_id` 是该 cleanup body、`anchor_kind` 是它真实的落点（`cleanup_entry`
  或 body 锚点的 `def_reader`／`body_first`），复用 entry load 的组没有这一行；普通行的
  `body_id` 是形参自己的 body（0），读日志的工具按这个区分两类行。原有的独立
  `param-cleanup-load` 已并入本事件；改字段先改 `log-schema` 与读它的工具。
  `BodyTree.loop_depth`/`enclosing_loop` 已退役，不要按旧词法环写规则。

#### 1.2.9 改帧槽 load 插入

跨挂起值的帧槽 load 不归帧版式管，它按 **reader 的执行位置**分组：一个 anchor 覆盖它支配的 reader
（同一 body 的最早 reader 是基本情形；`block`/`inline` body 的 reader 在块内没有先于它的、回到
该容器的 branch 时也覆盖父 body；祖先 body 的 reader 覆盖其子 body 的 reader），drive 内重复且共享环容器的组改用容器
preheader，证明不出来的组退回每 reader 一条。改动范围是 `FrameSlotSource.register_value`（`BodyPrologue.emitSpills`）、
`resume_value`（`BodyPrologue.serveGroupedYieldReads` 与 `serveDirectYieldReads`）与 `call_result`
（`BodyPrologue.serveCallResultReads`）；`value_container` 走同一套分组，写模型是投递集合，
`.stack` 与 `.frame` 两个挡位共用判据（见下）；`alloc` 的用户 load 另走一条窄的 store-load 转发（见下）。
改这条规则时同步：

- `SuspensionGraph.anchorReachesInSegment`：单向判据（`classifyReadToRead(pos_of, anchor, reader)
  .crossing == .none`），回答“锚点到组员之间有没有挂起点”。**不要**用对称的 `isSameSegment` 替代：
  它答的是“两条读能不能同段”，第二个方向对“load 压在锚点上”这件事没有意义。`unknown` 与
  “锚点到不了 reader”都算跨挂起（各付一条 load）。单测钉方向、挂起点上的 reader 与不可达 reader。
- `SlotLoads.groupReaders`：先按 cleanup 域拆分（`partitionReaders`），再按 `pos_of` 排序（`UsersIndex` 给的是指令序，不是发射序），对每个
  reader 选**最近的、能覆盖它的已有组**：`anchorDominatesReader(anchor, reader)` 为真（同 body 按发射
  序；block/inline body 的锚点须先于所有回到该容器的 branch；祖先 body 的锚点天然在子 body 之前；
  两个 sibling 子 body 的锚点须在无分支的 block 链上），再要求
  `anchorReachesInSegment(anchor, reader)`（`.direct` 用 `...Delivered` 减掉交付自己的挂起）。
  覆盖不到才开新组。跨 body 的支配证明由 `anchorDominatesReader` 给出，细节在它的注释。
- `SlotLoads.appendCleanupGroup`／`cleanupEntryAdmissible`：cleanup body 的 reader 不能与域外
  reader 共组（cancel arm 是独立 drive），所以每个 body 单独回答。证明是来源给的 `CleanupProof`：
  `unconditional`（形参：槽在首驱前已写好）或 `write_dominates_site`（单写点来源：写点支配 body
  克隆自的那个 `z_call` 站点，`EmissionOrder.cleanupSite` 给出它）。后者的位置守卫先比发射序
  （`anchorDominatesReader` 断言顺序而不是回答它），再问支配；证明在普通 body tree 里做，所以写点在
  另一个 cleanup body 里会因 `sameCleanupDomain` 失败，写点在站点之后会因位置守卫失败。
  证明成立只说明槽在 body 首成员处已持有本 drive 的值，不说明 entry 是收益最好的落点。收益判据：
  cleanup 每 task 至多进入一次、body 内没有挂起点，所以无环时 `groupByBody` 若只得到一个锚点，该
  锚点至多每次 cancel 执行一次，与 entry 同动态次数而 live range 更短，且 reader 在条件臂内时整条
  load 可以跳过；这种情况把 load 挂在该组锚点，只报一条 body 行。需要多个锚点时（两个 `if` 臂、
  臂 + join 等）一条 entry load 比每路径两条少，reader 落在 cleanup 自己的环里时 entry 又比每轮
  一条少，这两种情况才保留首成员的一条 `cleanup_entry`。证明不成立时退回 cleanup 域内的
  `groupByBody`（同 body 的 reader 仍共享，跨臂不共享）。
  拒绝形状（写点在未取的臂内、写点在站点之后）对这两个来源不可构造：defer 只能命名作用域内、
  词法上已在它之前的指令，闭包值经 block 结果逃逸时写点是支配站点的 block 指令，resume value
  的 cleanup reader 又因 zfn 不能混用 `zcall` 与 `@yield` 而不能构造（`tests-reject/rej-mix-yield-zcall.zig`）。
  两侧钉子：entry 侧是 `cancel-cleanup-spill-arm-reads`（两臂共一条 entry load，`readers=4 loads=3`）与
  `cancel-cleanup-call-result-arm-reads`／`cancel-cleanup-call-result-inner-loop`；
  `value_container` 的 entry 侧是 `cancel-cleanup-value-container-two-reads`（两臂共一条 entry load），
  反例是 `cancel-cleanup-value-container-inner-delivery`（cleanup 内投递，body 分组）。body 锚点侧：
  `zfn-param-cleanup-outside`（单读，`def_reader`）、`zfn-param-cleanup-two-reads`（同 block 两读共享
  `body_first`）、`zfn-param-cleanup-two-params`（每参数各挂自己的读者）、
  `zfn-param-cleanup-conditional`（条件臂内，跳过的臂不读）；环内 reader 的反例仍是
  `zfn-param-cleanup-inner-loop`（`cleanup_entry`）。牙齿 `register_value_load_cleanup`／
  `call_result_load_cleanup` 把 entry load 移回读者位置，门必须报 `not at the cleanup entry`；
  `param_load_cleanup_body` 把 body 行改成 `cleanup_entry`，门必须报 `not the covering body anchor`。
- `SlotLoads.mergeForwardGroups`：`preheaderFor` 把锚点换成容器之后，按**最终**锚点再收口一次。
  两个无条件顺序循环、同一值各读一次，在 `groupByBody` 看来是两个组（第一个环的体 reader 不支配
  第二个环的 reader），移到容器 preheader 之后第一个容器就支配了第二个组的 reader：不回头合并就
  是每个环一条 load。合并判据是把 `groupByBody` 的询价原样用到整组上（`anchorCoversGroup`：先比
  发射序，再 `anchorDominatesReader` + `anchorReachesInSegment`），并只允许并入**更早锚点**的组：
  往后移会让一条每 drive 一次的 load 变成每轮一次，而 preheader 的全部理由就是反方向。目标取最近的
  此类锚点，并重复到不动（链上中间锚点收进来的组员能跟着继续前移）。目标并不限于**创建更早**的组：
  组按 reader 位置创建，preheader 会把后建组的锚点移到更早的位置，所以搜索覆盖所有其他组，只由
  “锚点更早”这一条判据过滤。只处理指令锚点：entry 组自己
  吸收普通组，cleanup 组只能复用 entry load。第一个环在条件里（不支配第二个环）时 `anchorDominatesReader`
  拒绕，前向合并留两条——但 `mergeBranchGroups` 随后会把两组并到条件分支前的同一条 load，见下条与
  `zfn-param-two-loops-skippable`。
- `SlotLoads.mergeBranchGroups`／`mergeDeliveryGroups`：两个**合成**锚点，都只按名字取、不搜索。
  `mergeBranchGroups` 从某个组的锚点出发，沿 `EmissionOrder.parentBody` 上溯整条属主链，每经过一个
  `then_body`／`else_body` 就问一次它的属主 `cond_br`（内层先试）；`block`／`loop`／case body 不是
  条件体，但要**穿过它们继续上溯**：带花括号的 `if` 臂在 AIR 里是 `block` 容器，环体又在 `loop` 之下，
  停在第一个非条件体上会让这两种形状永远找不到分支（`zfn-param-two-loops-skippable` 与
  `zfn-call-result-load-two-loops-skippable` 钉住两个来源的同一形状）。上溯到 cleanup body 为止：
  cancel arm 是独立域，cleanup 外的条件分支不能覆盖 cleanup 内的 reader。`mergeDeliveryGroups` 的候选是
  `SuspensionGraph.resumeOf(site)` 给出的恢复指令（站点必须是 `TagSets.isSuspendPoint`，且
  `EmissionOrder.instAt` 落回同一个发射序；resume value 的 `@yield` 也走这里，`@yield` 后接 `switch`
  的 pin 报 `delivery`）。判据仍是 `groupByBody` 对 reader 问的那两条：`anchorCoversGroup`
  （先比发射序，再 `anchorDominatesReader` + `anchorReachesInSegment`）对每个被并组员成立，外加
  候选早于每个被并组的锚点（否则是把 load 往后移）、写点支配候选（`writeReaches`：load 在候选处读槽，
  写点不在候选之前就会读到未写的槽；多投递容器的写模型走 `valueContainerReaches`，不套单写点）、
  以及交付点特有的“站点支配恢复点”（`fallOffBody` 让块末尾的挂起点落到 join 或环头，那条路不经过
  站点）。`anchorReachesInSegment` 同时是 drive-root 证明：续点
  站在候选与组员之间就意味着有一个挂起点在候选到组员的路径上，查询会拒。
  **两条都要求“某条路径读到两个组的读者”**（`groupsReadTwice`，同组的两条读者只算一条 load）。
  没有这一条，两臂互斥的形状也满足支配证明：每次进 `if` 本来就只执行一条 load，合并后仍是 1 条，
  只赔 live range（`closed-issues.md` 的兄弟臂判词）。有了它，分支形状才是有读者的路径上 2→1、
  其余路径不变；交付点形状（block 的 `break` 绕过块内 reader、`@yield` 后接 `switch` 的 case reader
  与 join reader）同理。
  成本边界：从臂里提前退出、或两个环都不执行的路径仍要执行这一条（有界的一次），与 preheader 在
  环体不执行时的取舍同类。**这不是指令级支配分析**：候选由 body tree／`resume_of` 指名，问题仍由
  现有的 body 级查询回答，`closed-issues.md` 拒绝的“为所有指令建 dominator 树”没有做，也不需要。
- `SlotLoads.preheaderFor`：这几条证明同时在手才允许把组锚点换成容器——每个组员
  `hasCycleWithinDrive`（清理体先按 `cleanupOwner` 排除，`cycleContainer` 会拒绝该链）、所有组员
  `cycleContainer` 相同（最外层环）、写点在容器指令之前（`SlotWrite.at` 的 node <
  `container_node`；`before_body` 直接通过；多投递容器的 `valueContainerReaches` 要求容器支配
  容器指令、投递都在它之前且锚点不在容器 body 内，容器体内的 def 因此被拒）、
  `driveRootsAtOrBefore(entry_root, container_node)`（每个能到达容器的 drive 入口都站在容器之前），
  以及 `anchorReachesInSegment(container, member)` 对每个非容器自身组员成立。
  `loop_switch_br` 自己是容器时该组员跳过这两条查询：head 也是它自己的 reader（`switch (n)` 在
  initial store 处读 `n`），而 head label 由 `emitSwitch` 在 `loads_before` 的 load **之后**发出，
  dispatch 跳到 label 不重跑 initial store、也不重跑 preheader load；臂内的续点同样不重执行 head，
  所以 preheader load 在每条读该值的路径上都已执行。非头 reader 的 root 判据仍由
  `zfn-register-value-load-root-in-loop` 钉住。
- `SlotLoads.installGroupedLoads`：所有分组来源共用这一份发射——每个非 absorbed 组一条
  `appendLoad`，`entry` 组 append 到 `emitted_body`（在 field pointer 之后、dispatch 之前），
  `cleanup_entry` 组挂到首成员，指令 anchor 走 `loads_before.add`，再对全组 `redirectRead`；返回
  `LoadSummary` 供调用方打印自己的计数行（事件名的字面量必须留在 `log` 调用处，
  `check-log-schema.py` 只认字面格式串）。`redirectRead` 内置“必须替换到引用”的
  `alwaysAssert`，所以 load 不可能没使用者；`assertSplicesLaid` 仍对“登记的总数 == 铺下的条数”兜底。
- reader 过滤只有一份：`SlotLoads.isEmittedRead`（`emitsNothing`、`store_filled`、容器投递的
  `br`）。两条插入路径都走它；新增一种“不是 reader”的形状时改这里，不要在两处各写一遍。
- `resume_value` 的 `yield_frame` 半边与 register value 共用引擎，未共享的锚点报 `continuation`
  （槽的唯一写点是 yield 续点）。与 save 同段、且在 yield 之后发射的 reader 不铺槽 load：
  `BodyPrologue.serveGroupedYieldReads` 把它们记进 `PlanTables.yield_save_readers`，
  `Emitter.emitYieldResumeSave` 发出 payload load 后把它们指过去；只有跨下一个挂起点的 reader 才进
  槽分组。事件 `readers` 数全部 reader，`loads` 只数槽 load。
- `resume_value` 的 `yield_direct` 半边与 `yield_frame` 共用同一套分组
  （`BodyPrologue.serveDirectYieldReads` → `groupReaders`）：存储是 driver 每次 dispatch 重写的
  payload，`zInstResultStaysInSegment` 保证每个 reader 都在 driver 为它写的那一段里，所以 load 可以
  站在 reader 旁的任意支配点——覆盖该 reader 的最早 anchor（`body_first`，同 body 以及被它支配的
  block/父体 reader 都算）、drive 内重复的组取环容器 preheader（`cycle_container`）、没有覆盖锚点时每
  reader 一条（`def_reader`）。
  `write = .at(inst)` 的位置是 `@yield`：yield 结束循环体时容器指令早于 yield，preheader 因此被拒
  （payload 每次 dispatch 重写，环外的 load 会读到上一次的值），这一形状的 per-reader 是强制的。单独的段入口
  锚点（原 `segmentEntryServing`）已退役：同 body 的最早 reader 是更晚的共同支配点（静态相同、动态
  只减不增、live range 更短）；没有已有支配 reader 的兄弟 body 之间没有可省的**合成**共同支配点
  （`closed-issues.md` 的兄弟臂判词），有则沿用它的 load。
- `call_result`（`BodyPrologue.serveCallResultReads`）是第三个存储，三挡位共用一套读回分组。前提是
  交付契约：callee 在 `ret` 处通过调用时传入的结果指针（`Emitter.callResultLocation`）落值，而这次
  写发生在 caller 恢复续点**之前**，caller 体里对该存储没有 store。于是——`.stack`
  （`layout.call_result_stack`，读全在同段）与 `.frame`（`call_result` 帧槽，读跨挂起）都走
  `groupReaders(.{ .at = z_inst })`，与落槽的 register value 同一套分组与 preheader 证明
  （覆盖 reader 的最早 anchor、环容器 preheader、没有覆盖锚点时每 reader 一条；`.frame` 的未共享锚点报
  `continuation`，`.stack` 报 `def_reader`）；`.direct`（`loop_switch_delivery`，loop-switch 槽）：
  **在 body 内共享**——该槽同时是环的操作数槽，`switch_dispatch` 在重入时把下一个操作数写进去，所以
  load 不能提到环前；但同一 body 的成员按发射序执行，重入从 head 重新进入 case body 时先重跑最早的
  reader 及其 load，再到后面的 reader。分组因此是 `groupByBody(..., delivered_by = z_inst)`：交付
  调用自己的挂起不算分离（`SuspensionGraph.anchorReachesInSegmentDelivered` 把它的 bit 从 `cut_rows`
  交集里减掉），别的挂起点仍会分开两组；跨 body 的 reader 只在支配证明成立时共享（同一个 case 内的
  block/父体），不能被支配的仍各留一条。`ret`／`value_container`／`store`
  三个直投形状不进这里：它们没有我们铺的 load（`PlanTables.CallResultTarget`），容器的读者归
  `serveValueContainerReads`。
- `value_container`（`BodyPrologue.serveValueContainerReads` → `SlotLoads.serveSlotReads`）：
  容器的槽不是单写点——每个投递 `br` 都写它，直接投递进容器的调用结果由 callee 写——所以单写点的
  `writeReaches` 不适用。写模型是 `SlotWrite.deliveries`（容器 + 投递表），证明由
  `valueContainerReaches` 给出：类型化容器的每条离开 body 的路径都经过一个投递（Sema 拒绝
  `incompatible types: 'T' and 'void'` 的 fall-through 结果），所以“容器跑过”就是“某个投递写过槽”。
  判据三条：容器与全部投递都在锚点之前（load 与 reader 之间没有后一次投递）、容器支配锚点、锚点不在
  容器自己的 body 里（在容器体内时容器已跑但还没有投递）。投递表是过近似（`br` 的操作数由 call／yield
  交付时，store 在 callee／driver 那边），所以位置测试只会多拒绝、不会读到旧值。
  因此 `serveSlotReads` 直接把 reader 交给共享的 `groupReaders`（不再有单独的窄规则），锚点集合是：
  同 body／跨单入口 body 的 `groupByBody` 锚点（`body_first`／`def_reader`）、drive 内重复组的环容器
  preheader（`cycle_container`）、条件两臂与 join 共享的 `cond_br`（`branch`），以及 cleanup 域内的
  `appendCleanupGroup`。分支锚点仍要求 `groupsReadTwice`：互斥两臂、join 不读的形状保持两臂各一条。
  拒绝形状：容器定义在环体内（投递在 preheader 之后，`valueContainerReaches` 的位置测试失败，组留在
  环体内 `body_first`）；容器定义在条件臂内（容器不支配分支，分支合并拒绝）；cleanup 体内有投递时
  `deliveries_outside_cleanup` 拒绝，退回 cleanup 域内的 `groupByBody`（同 body 的 reader 仍可共享，
  跨臂各留一条）。cleanup body 没有挂起点、每 task 至多进入一次，这部分判据不变。
  挡位只决定槽在哪，判据与 load 落点两者共用：同段的槽是 entry-zone alloca（`.stack`），跨挂起的槽
  是帧字段（`.frame`）。容器读回 load 报 `value-container-load`（`def`／`anchor`／`anchor_kind`／
  `readers`／`loads`，`.stack` 与 `.frame` 两挡共用），`work/gates/check-value-container-load.py`
  拿事件计数、`anchor_kind` 与按挡位读到的 alloca／帧字段 load 对账，并与
  `value-container-placement` 的 `stack`／`frame` 计数一起钉住；cleanup 正例/反例按 cancel guard 的
  target 块定位。
  钉子：`zfn-value-container-two-reads`（同 body 共享）、`zfn-value-container-frame-two-reads`（跨挂起
  同 body）、新 `zfn-value-container-loop`（投递在环前、reader 在环内与环后，`cycle_container`，
  `readers=3 loads=1`）、`zfn-value-container-branch` 与 `zfn-value-container-branch-frame`（两臂 +
  join，`branch`，`3/1`，后者 `.frame` 挡）、反例 `zfn-value-container-loop-inner`（投递在环内，
  仍是环体内 `body_first`，`2/1`）与 `zfn-value-container-sibling-arms`（互斥两臂无 join reader，
  仍 `2/2`、`def_reader`）；cleanup 两侧是 `cancel-cleanup-value-container-two-reads` 与
  `cancel-cleanup-value-container-inner-delivery`。门在 `case-names.txt` 里多两条牙齿
  （`value_container_load_preheader`／`value_container_load_branch_refusal`），把事件里的
  `anchor_kind` 改错必须变红。
- `alloc` 的用户 load（`BodyPrologue.forwardAllocLoads`，在 `rewriteStorage` 把 alloc 的 uses
  改到帧槽之前运行）：用户的 load 不是 pass 铺的读回，组表不适用，窄规则只做同段内的 store-load
  转发或 preheader 提升。准入同时要求：
  - alloc 的每个 use 都是直接的 `load` 或 `store`／`store_safe`（`dbg_var_ptr`／`dbg_var_val`／
    `dbg_arg_inline` 不发射，忽略；派生指针、切片、指针比较等任一 use 让整个 alloc 退回）；
  - 恰好一条 store、至少两条 load；store 支配首 load，首 load 支配每条后 load，且 store→首、
    首→后都过 `SuspensionGraph.anchorReachesInSegment`（`.stack` 与 `.frame` 共用这一判据）。
    首 load 不必与 store 同 body：store 在一个祖先 body、`anchorDominatesReader` 能证明它支配
    单入口子体（带花括号的 `if` 臂、`block` 子体）时也成立，存活 load 留在首 load 的位置；
  - store 与最后一条 load 之间只允许目标不是该 alloc 的 store（地址从未逃逸，别的 alloc／帧字段
    不能命名它）；call、inline asm、z 驱动原语、`memset`／`memcpy`／原子写等未建模写一律拒绝。
  转发成立时把后 load 的每个 use 改到首 load，并把 key（被丢的 load）→首 load 记进
  `PlanTables.alloc_forwarded_loads`；`Emitter.emitBody` 的 `.load` 臂跳过被丢的 load，但仍为
  未被丢的 spill def 铺 `store_by_def`。被 spill 的 load 不转发：它的 `store_by_def` store 会命名
  一个不再发射的指令。`.frame` 档的正例通常要求某个 access 跨挂起，而同段条件会拒绝，因此现行
  pin 是 `.stack`；证据不足一律退回 per-load。
- `alloc` 的 preheader 提升（`BodyPrologue.allocPreheaderShape`）：循环体不是单入口，
  `anchorDominatesReader` 无法让循环外的 store 支配循环内的首 load，因此这条形状先问 preheader。
  准入要求所有 load 共享同一个 `cycleContainer`、每个 load `hasCycleWithinDrive`（环内有挂起点
  时 drive 可从环内续点进入并跳过 preheader）、所有到达容器的 drive root 在容器处或更早
  （`driveRootsAtOrBefore`）、store 支配容器且与容器同段、容器到每条 load 同段，并复用上面的
  区间写检查。通过后把**存活的首 load 本身**登记进 `LoadsBefore`（容器指令之前发射），再把它的
  节点加入 `alloc_forwarded_loads`（原地跳过）；后 load 的 use 改到首 load，同样记入
  `alloc_forwarded_loads`。首 load 保留发射节点，`EmittedBody.assertAllocPlacements` 才能对
  `.stack` 的地址问同段问题；pass 新插入的无节点 load 不能命名栈局部（该断言只允许它作为
  地址值的 store 源）。一次循环入口一条 load 取代每次迭代每个 reader 一条。
  store 在环体内（节点晚于容器）时提升被拒，存活 load 留在环体；区间内出现 call／未建模写时
  转发与提升都拒绝。
- `alloc` 的测试与门：`tests/alloc-two-reads-same-segment.zig`（同 body）的 local alloca 由两条
  load 降为一条，load 结果服务两个 reader；`tests/alloc-two-reads-child-block.zig`（store 在
  `block` 子体外、两读在子体内）同样一条；`tests/alloc-two-reads-store-before-loop.zig`（store 在
  环前、两读在环内两次）把存活 load 移到 preheader；反例 `alloc-two-reads-store-between.zig`
  （第二条 store 夹在两读之间）、`alloc-two-reads-call-between.zig` 与
  `alloc-two-reads-loop-call.zig`（普通 call 夹在两读之间）、`alloc-two-reads-store-in-loop.zig`
  （store 在环体内）必须保留保守形状。`work/gates/check-alloc-load.py`（门 `alloc-load`）读七例
  的 pre-opt IR 与 `alloc-load` 事件，按 store 计数定位被测局部，断言正例报
  `readers=2 loads=1`、反例没有事件（或保留两条 load），preheader 例的 load 块必须是回边目标、
  环内 store 例的 load 块必须不是回边目标，并确认每例 `alloc-placement` 的
  `(total, stack, frame)` 仍是表里的值。
- 日志：`register-value-load` 逐寄存器值 def 一行（`def`/`anchor`/`anchor_kind`/`readers`/`loads`），
  只在至少一条 load 时打印；`resume-value-load` 同形，逐 `@yield` 一行，frame 与 direct 两种放置
  共用这个事件（同一个 `@yield` 只出现在其中一行）；`call-result-load` 同形，服务 `call_result`
  的读回，三个挡位都报。`anchor_kind` 是闭集
  `def_reader`／`continuation`／`body_first`／`cycle_container`／`cleanup_entry`／`branch`／`delivery`，
  一个 def 的 load 分处多个锚点时报最早的
  那条（所以 `continuation` 也可能带着 `readers > loads` 的行：那是该 def 的第二个组共享了）。发射条件改了就同时改 `check-log-schema.py` 与
  `failure-handling.md` 的清单。
- 测试与门：`work/gates/check-value-container-load.py`（门 `value-container-load`）读四个 case：
  `tests/zfn-value-container-two-reads.zig`（同段，所有投递在同一 body 的 join 之前）的容器 alloca
  与 `tests/zfn-value-container-frame-two-reads.zig`（投递在 `@yield` 之前、两个 reader 在恢复之后）
  的容器帧字段，各要求“两个投递的槽只有一条 load、load 的结果有两个 use”；cleanup 正例
  `cancel-cleanup-value-container-two-reads` 要求 cancel target 块只有一条 load 服务两臂，反例
  `cancel-cleanup-value-container-inner-delivery` 要求 cleanup 内定义的容器没有 entry load、两臂
  各一条；四个 case 同时要求 `value-container-placement` 的 `stack`／`frame` 计数不变。回退到
  per-reader 时运行结果仍正确，只有 IR 会红。
  `work/gates/check-register-value-load.py`（门 `register-value-load`）读 9 个
  pin 的 pre-opt IR 与 `register-value-load` 计数行，断言“每条 frame-slot load 都被读”“IR 的静态
  load 数 == 计数行”“组锚点在 def 之后”以及每个 pin 的 `(readers, loads, anchor_kind)` 与落点
  （reader／preheader／cleanup entry／branch：后者要求 load 站在条件分支自己的块里，读者分处该分支
  两块）；`tests/zfn-register-value-load-*` 是正反成对的语料（同段、夹 `@yield`、
  夹 `zcall`、两 `if` 臂、循环内、容器内 def，以及 `zfn-register-value-load-root-in-loop`：
  loop-switch 另一个 case 的 `zcall` 续点经 dispatch 回到 head，root 判据独自拒绝 preheader，load
  留在 reader）。“def 在容器内、user 在容器外”对寄存器值构造不出来（操作数只能引用更早的指令、
  body 指令连续、作用域不离开 body），位置判据因此没有自己的红例；同侧由“容器内 def 的 load 留在
  容器内”那条 pin 钉住。
- `work/gates/check-resume-value-load.py`（门 `resume-value-load`）读 7 个 pin 的 pre-opt IR
  与 `resume-value-load` 计数行，两种放置共用这个事件：4 个 direct pin（同 body 两读
  `body_first`、兄弟臂各一条 `def_reader` 且分处两个 block、单 reader 在 `if` 臂内
  `def_reader`、环内单 reader `cycle_container` 且 load 的 block 是 preheader）与 3 个 frame pin（同
  body、夹 `@yield`、环 preheader；未共享锚点报 `continuation`）。夹 `@yield` 的 frame pin 是
  `readers=2 loads=1`：第一个 reader 在 save 段内，直接用 save 的 payload load；第二个 reader 跨下一个
  yield，保留槽 load。direct 半边按“task 参数 → `.resuming` union 字段 0”的 GEP 链定位 payload
  指针；frame 半边按“存一次、读至少一次”的帧字段定位槽（程序计数器按身份排除）。两半都断言 IR 的
  load 数 == 计数行、每条 load 都被读、`anchor > def`、`anchor_kind` 与落点形状。七个 pin 是
  `tests/zfn-resume-value-load-{direct-same-segment,direct-if-arms,direct-one-reader,direct-loop,frame-body-first,frame-yield-between,frame-loop-body}.zig`。
- `work/gates/check-call-result-load.py`（门 `call-result-load`）读 15 个 pin 的 pre-opt IR 与
  `call-result-load` 计数行：结果指针按“child 调用的实参里，被 caller load 的那一个”定位，**按指针命
  名的存储比较**而不是 LLVM IR 的 SSA 名（帧槽地址在每次 drive 里重派生，callee 拿到的是新 GEP，读者用的是
  prologue 那条），断言 IR 里通过它的 load 数 == 计数行、每条 load 都被读、每条 reader 都铺在 load
  之后、`anchor_kind` 与 `(readers, loads)` 对得上。pin 还按形状断言落点：单 reader 的 pin 要 load 落在
  **分支之后的 block 内**（与它的读者同块），环 pin 要 load 的 block 是**preheader**（它以 `br label`
  进环、且后面的 block 有回边），兄弟臂 pin 要两条 load 分处两个 block，环内续点 pin 要每条 load 落在
  **包含其读者的最内层回边区间**里（环内 `zcall` 的续点是容器内的根，preheader 必须被拒）；dispatch
  pin 的 loop-switch 槽还被 switch head 自己读（操作数），门把“消费者只有 switch 指令”的那条 load 从
  call-result load 计数里排除，`shared_slot` 形状再断言共享的那条被两个 reader 读；labeled-block 的
  正例要求 block reader 的 load 同时服务父 body，反例要求两条 load 分处两个 block（`split_body`），
  parent-arm／parent-loop 要求祖先 reader 的 load 服务子 body 的 reader；`branch` 形状
  （`two-loops-skippable`）要求 load 不在 preheader 上、站在 `br i1` 所在 block、读者分处它打开的两个
  环；`delivery` 形状（`labeled-block-break`）要求 load 不在 preheader 上、被两个 block 读、且从
  自己的 block 能达到它们。十五个 pin 是
  `tests/zfn-call-result-load-{same-segment,if-arms,frame,one-reader,loop,loop-resume,dispatch,labeled-block,labeled-block-break,parent-arm,parent-loop,two-loops,two-loops-skippable}.zig`
  与两个 `cancel-cleanup-call-result-*`。

### 1.3 旧名遇到即改

旧设计稿里的名字已随实现退役；按旧名写同步点会指向不存在的代码。活文档、源码注释与新写内容
只用现行实名，遇到旧名就地改成对应的现行机制，过程查 git log。现行判据见 §1.2 各节与源码注释；
这里不再维护退役名对照表（`conventions.md` §8.7）。

### 1.4 收口清单

按改动面选最小充分集，不把“跑过全量”当进度条：

- **只改文档或注释**：`glossary`、`spec-refs`、`source-doc-refs` 全绿。
- **改 lowering pass（`src/z_lowering.zig` + `src/z_lowering/`）**：`./work/run-unit.sh`，再按关键词跑受影响的 `run-tests` 子集；
  主题收口时跑一次全量 `run-tests`、`run-reject`、`gates`。
- **改放置判据或帧版式**：全量 `run-tests` + `run-reject` + `run-unit` + `gates`；收口前补
  ReleaseSafe / ReleaseFast，并逐项对照 `alloc-placement`、`register-value-placement`、
  `locals-placement`、`frame-bytes` 的读数。
- **改 reason / 日志字段**：先跑 `log-schema` 与读该日志的门，再跑行为矩阵。
- **报告水线**：写明模式、指纹与计数；未跑的模式不隐含通过。

### 1.5 门与钉子地图

`work/gates.sh` 默认全量是收口判据；`--quick` 只跑低成本源码形状档，成员由 `--list --quick`
给出。核心 lowering、上游合并、gate 自身或 profile 成员变更时，收口必须跑默认全量。

| 漂移面 | 门 / 钉子 |
|---|---|
| 容器枚举三处不同步 | `check-body-container-lockstep.py` |
| 操作数走查与上游 AIR 载荷不一致 | `check-walk-lockstep.py`、`check-air-data-lockstep.py`（`InstSchema.rows` vs `Air.zig` 文档；schema 的 `DataForm` vs 上游 liveness、`PayloadForm` vs walker 的 form 臂与 `InstView.childBodies`/`InstView.payload`；`LIVENESS_SILENT` 从 `Sema.zig` 读 writer 的空槽） |
| 消费者绕过载荷视图自解码 | `check-air-data-lockstep.py` 的 `payload_readers`（schema 建模的记录只经 `InstView.payloadAs` 读取；未建模记录的 raw 读同样是红；`air_extra` 的词表只在拥有它的层被取——视图、`AirWriter`、rollback 与 `AirChecks.checkLowered` 的 `main_block` 头（两向对账：停止取表即红），直接 `len` 读不触及词故豁免，别名在“取表”处就红；保留位原地写经 `AirWriter.setExtraWord`）、`data_readers`（`Data` 列只在 `InstView`/`AirWriter`/`Operands`/`BodyPipeline` 四层被取）、`writer_ownership`（storage 原语只在 `AirWriter`/`InstWriter`，预留位回填按函数钉在 `TaskSpawn.expandSpawnOne`）、`module_dependencies`（四模块 import 方向双向对账）、`switch_readers`（switch 只经 `payloadAs(.pl_op_switch)` 解码，重写走 `AirWriter.appendSwitchPayload`，不再有 `unwrapSwitch` 例外）、`append_inst_literals`（直接 `appendInst` 的字面 tag 与 Data 成员必须与 schema 行一致） |
| emitter 把不认识的 tag 当叶子透传 | `check-tag-placement.py`、`check-terminator-arms.py` |
| 新挂起点/边漏接 | `alloc-storage-reach`、`live-across-suspend-reach` 的精确计数；`alloc-*` 钉子 |
| 地址分类方向写反 | `check-alloc-storage-reach.py` 的正反例与 `address_escape` 断言 |
| reason / 日志字段漂移 | `log-schema`、`check-live-across-suspend-reach.py` |
| 源码注释引用文档 | `check-source-doc-refs.py` |
| release 下 UB 的两种拼法（`unreachable`／`.?`） | `check-optional-unwraps.py`（门 `unwrap`）：整份 pass 源码，注释与字面量先抹空，`test` 声明按源码索引的 span 豁免；新站点固定用 `FailureChannel.requirePresent` 或 `abortCompilation` |
| 形参 load 落点漂移 | `param-load`（含 `cleanup_entry` 行）、`SuspensionGraph` 环/drive 根单测 |
| 直投 store 的目的地准入与投放点取值漂移 | `check-placement-reach.py` 的十六例精确计数（十三例 `zcall-store-delivery-*` 逻辑形状 + 三例线程投递），含写两次与运行期索引两例反向对照；`StoreDestinationOrigin.undecided` 残留由 emitter 的 `abortCompilation` 闸住 |
| 帧槽 load 的分组与锚点漂移 | `register-value-load` 门（`check-register-value-load.py`，九个 pin 的 `(readers, loads, anchor_kind)` 与 IR 静态 load 数，含 `branch` 锚点的落点）＋ `tests/zfn-register-value-load-*`；`SlotLoads.groupByBody`／`EmissionOrder.anchorDominatesReader` 与 `SuspensionGraph.anchorReachesInSegment` 单测 |
| resume value 的 load 落点漂移 | `resume-value-load` 门（`check-resume-value-load.py`：七个 pin，direct 4 ＋ frame 3；IR load 数、读者归属、每个 pin 的 `anchor_kind` 与落点形状）＋ `tests/zfn-resume-value-load-*`；`BodyPrologue.serveGroupedYieldReads`／`serveDirectYieldReads` → `groupReaders`／`preheaderFor` 的判据 |
| call result 的读回 load 落点漂移 | `call-result-load` 门（`check-call-result-load.py`：十五个 pin 的 IR load 数、读者归属与 `(readers, loads, anchor_kind)`，另按形状钉 preheader／兄弟臂／单 reader／dispatch 共享／block 与父体的覆盖与拒绝／恢复点（`delivery`）的共享；结果指针按存储而非 LLVM IR 的 SSA 名匹配）＋ `tests/zfn-call-result-load-*`；`BodyPrologue.serveCallResultReads` 的三挡位分支与 `SlotLoads.groupReaders`／`SlotLoads.groupByBody`／`EmissionOrder.anchorDominatesReader`／`SlotLoads.preheaderFor` 的判据 |
| 容器／`alloc` 的读回 load 落点漂移 | `value-container-load` 门读自身事件与两挡 IR；`alloc-load` 门读 `alloc-load` 与七例 IR（同 body、子体、环 preheader、环内 store、两处 call 反例）；两者与 `value-container-placement`／`alloc-placement` 成对 |

## 2. 改调试记录

> 触发条件：动 zfn 的参数/局部调试信息、`dbg_param_ptr`、`airDbgVarPtr`／`airDbgVarVal`、
> `lowerDebugType` 的 zfn 分支，或调试门 `check-zfn-debug-info.py`。

### 2.1 硬约束

- **只加元数据**：不新增帧 slot、栈 alloca、load、store 或运行时指令；`-fstrip` 与
  `ReleaseSmall` 构建必须与加这套信息之前的 AIR／LLVM IR／机器码逐字节一致。改调试记录时先用
  改前/改后编译器各编一次 `-fstrip`，比较 pre-opt IR、`.text` 与 `.eh_frame`；任何差异先归因到
  具体记录/指针，不能改基线。
- **单一开关**：是否生成记录只看 `mod.strip`；Debug／ReleaseSafe／ReleaseFast 是正例，
  ReleaseSmall 与 `-fstrip` 是负例。`Config.resolve` 的 `root_error_tracing` 在 strip 时为 false，
  所以比较 strip 与非 strip 的 `.text` 时必须同时加 `-fno-error-tracing`，否则差异来自上游的
  trace 策略，不是调试信息。
- **home 规则**：`var` 用已有栈 alloca 或帧槽；`const` 按常量 → load 的存储 → spill slot →
  同段已发射 def 顺序选；无 home 丢弃并计数。记录不参与放置（`TagSets.isDebugRecord`），槽与
  load 的读者集合不能因记录改变。
- **帧槽 home 提升**：帧槽上的 `var`／有存储的 `const` 记录在 prologue 复用同一条 AIR 记录
  （原位置进 `debug_dropped`）。resume 从 continuation 进入，声明处的 location range 不覆盖第二次
  drive；栈 alloca home 仍留在声明处。
- **zfn 值记录不走 Debug alloca**：`airDbgVarVal` 对 `is_zfn` 一律 `dbg.value`；否则 Debug
  构建会给值建 `alloca`＋`store`，直接违反上面的存储约束。

### 2.2 DWARF 形状

- 用户参数：lowering 追加 `dbg_param_ptr`，backend 用 `debugParameter`＋
  `dbg.value(slot pointer, DW_OP_deref)`。LLVM 会丢弃非 alloca 地址上的 formal `dbg.declare`；
  `DW_OP_deref` 让 gdb 读槽里的值。`arg_no` 按记录顺序从 1 递增。
- `lowerDebugType` 的 zfn 分支把**源码用户参数**放进 `DISubroutineType`，hidden 三参不作为源码
  参数；否则 formal `arg` 与机器实参错位，LLVM 会丢掉用户参数。
- hidden `z_task`／`z_frame`／`z_result` 是具名 local（`arg` 为 0），不是 formal parameter。
  `z_task` 的 debug 类型由 hidden task 的 ABI 参数位置识别并修正为真实 `*Task`（不能按名字判断，
  否则组后缀名会退回 `*anyopaque`）；`z_frame` 用 `p (*z_frame)`／`p z_frame[0]` 按 slot 位置
  读字段。
- hidden 名字冲突：以本 pass 实际发射的 source debug 记录为集合，对实际发射的 hidden 子集
  （`z_task`／`z_frame` 必有，`z_result` 仅有返回位时）检查；任一冲突则给**整个子集**同时加
  `_` 后缀，直到全部空闲。用户记录被 drop、内联参数、cleanup 克隆都不参与，因为它们没有
  DWARF 记录。用户自己的 `z_task` 等保留原名。
- `z_task` 若在源码里从未被使用，LLVM 可能不给这个未使用实参保留 location，`p z_task` 报
  `No symbol`；这是边界，不为了它新增 slot 或真实 use。写了 `@task()` 的 zfn 正常。
- 内联参数 `dbg_arg_inline` 仍丢；cleanup 克隆记录丢弃；词法作用域扁平化，不承诺 block 级
  生命周期。

### 2.3 同步面

| 位置 | 同步内容 |
|---|---|
| `src/Air.zig` | 新 tag；`typeOfIndex`／`mustLower` 的分组 |
| `src/z_lowering/InstSchema.zig` | 新 tag 的 `.pl_op` 行 |
| `src/z_lowering/TagSets.zig` | `count`；`debug_record`／`emitted_debug_record`／`emits_nothing`／`reads_nothing`／`non_register`；镜像表与 comptime 审计 |
| `src/z_lowering/PlanTables.zig` | `param_field_ptr`、`spill_slot_ptr`、`debug_dropped` 的 deinit 与填充 |
| `src/z_lowering/BodyPrologue.zig` | `emitDebugInfo`、home 选择、提升、drop 计数 |
| `src/z_lowering/BodyPipeline.zig` | `mod.strip` 下不调用 `emitDebugInfo` |
| `src/z_lowering/Emitter.zig` | debug 记录的保留/丢弃臂 |
| `src/z_lowering/AllocStorage.zig` | 新记录保持 `silent` |
| `src/codegen/llvm.zig` | `airDbgParamPtr`、`airDbgVarVal` 的 `is_zfn` 分支、`lowerDebugType` 的 zfn 参数表、task 类型 |
| `src/Air/*`、`src/arch/*`、`src/codegen/{c,spirv}`、`aarch64/Select.zig` | 新 tag 的穷举 switch |
| `work/gates/check-tag-placement.py` | `emitted_debug_arm` 镜像 |
| `work/gates/check-zfn-debug-info.py` | 三种正例与两种负例；参数/local/hidden、组后缀与 `z_task` 类型的断言 |
| `work/probe-zfn-debug.sh` | gdb 端到端名字与值 |
| `tests/zfn-debug-vars.zig` | 参数、`var`、`const`、`@task()`、跨 yield 与普通函数对照 |
| `tests/zfn-debug-shadow.zig` | 用户 `z_task` 冲突时整组 hidden 后缀与运行时值 |

### 2.4 验证

`./work/build.sh`；`./work/run-tests.sh`（全量）、`run-reject`、`run-unit`；`gates.sh` 的 `zfn-debug-info`
门（默认全量成员；单跑用 `python3 work/gates/check-zfn-debug-info.py`）；`./work/probe-zfn-debug.sh`
（需要 gdb）。放置门
（`param-load`、`register-value-load`、`call-result-load`、`resume-value-load`、
`value-container-load`、`alloc-load`）的读数必须不变；`zig fmt --check` 与 `work-tree` 干净。
