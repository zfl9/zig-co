# 命名规范

本档规定标识符、声明、日志词汇与 z 方言专名的命名规则。术语定义与代码锚点见 `docs/glossary.md`；代码结构规则见 `docs/code-rules.md`。

## 1. 总则

名字是读者理解接口的主要依据：仅凭名字就应能选对类型、选对分支，并知道失败走哪条路径。根据名字得出错误结论属于缺陷。反方向的两个错误同样需要避免：为了整齐给无歧义的名字添加限定词，或为了简短压缩读者必须解码的词。

三条原则：

1. **名实一致**：名字表达实际类型、角色与失败通道。
2. **一个概念一个词**：同一个词不表示两个概念，同一个概念使用同一种拼法。
3. **限定词只用于消除歧义**：结构名已限定角色时不重复（`TaskAbi.Head.result_ty` 不写成 `task_result_ty`）；同一作用域存在两个角色时才添加（`callee_result_ty`、`resolved`）。

## 2. 概念用词

定义见 `docs/glossary.md`；本节规定实现中的统一用词。

| 概念 | 用词 | 说明 |
|---|---|---|
| 识别期记录 | `site` | 运行期挂起位置使用 `suspend point`、`suspend_ordinal`、`resume` |
| 块参数 | `block_param`、`BlockParams`、`z_label(T)`、`z_br(label, arg)` | 覆盖 label 定义与分支实参 |
| z 方言 AIR 指令 | `z instruction`；局部量 `z_inst` | |
| 未展开 z 指令 | 集合 `frontend z tag`；实例 `unlowered z instruction` | `inserted` 指 pass 插入的 z tag，不归入未展开族 |
| `.alloc` 指令 | `alloc` | 帧内局部存储组使用 `locals` |
| `alloc` 局部提升进帧 | `promotion` | 与值级 `spill` 区分 |
| 跨挂起值经帧槽保存 | `spill` | 表示值与帧槽的关系，不属于 `placement` 档位 |
| 寄存器值放置 | `register-value-placement:`；档位 `direct`／`frame` | 档位名即放置位置 |
| 帧内局部存储组 | `locals` | 包含 `alloc_stack` 对应的项目，不另设 `spills` 组 |
| 帧槽来源 | `FrameSlotSource` | `loop_switch` 是 block parameter 的 kind，不是帧槽来源 |
| 函数输入参数 | `input: XxxInput`；字段名描述输入 | 类型与参数均用单数，`input` 不用复数或带前缀别名 |
| 失败账本引用 | 局部量／参数 `sink`；字段 `failure_sink`；写入者 `FailureSink.fail` | 局部量与字段不同名，避免遮蔽 |
| 帧内存储槽 | `slot` | 输出参数使用 `out` |
| 值放置 | `placement`（`direct`／`stack`／`frame`） | `location` 只表示解析后的地址 |
| 返回位置 | `ValueRequests.RetLocation`／`ret_location`；`ret_frame_slot`、`ret_frame_slot_ptr`、`FrameSlotSource.ret_slot` | 与 `result_ptr` 及 `callResultLocation` 分工清楚 |
| 容器名称 | `body_container` 与 `cycleContainer`／`cycle_container` 各带限定词 | 跨作用域不使用裸 `container` |
| 帧槽读者 | `reader`；日志 `readers` | 表示消费槽值的指令 |
| 读回指令 | `load`；日志 `loads` | `read` 作为动作，`loads` 与 `uses` 只指 load 指令；不产生 load 的读取不称为 load |
| 执行段 | `segment` | 不以挂起点计数派生段号 |
| 跨挂起关系 | `SuspendCrossing`；同段关系 `isSameSegment` | 名称直接描述分类结果 |
| lowering 事务根 | `Session` | |
| 规划层状态 | `Plan` | |
| 标签与 continuation 表 | `LabelTables` | |
| 存储查询视图 | `Storage` | 该对象在调用处不写作 `layout` |
| 跨阶段调用策略 | `CallSites` | |
| 值放置请求与判决 | `ValueRequests` | |
| spawn 追加栈分配 | `SpawnAllocs` | 单独持有，不并入 `ValueRequests`、`Plan` 或 `Storage` |
| 发射态 | `FlatBody` | |
| 发射序及坐标表 | `EmissionOrder` | |
| 子调用一侧 | `child`（子帧与 `frame.child` 槽）、`callee`（被调函数） | 两者不混用；不称子任务 |
| 调度实体 | `task`（整块分配）；`@Task()` 只指 head 类型 | 不把整块称为 `Task`，不称子任务 |
| 返回类型与结果位置 | `user_ret`／`result_ty`；`callee_result_ty`；`CallSite.frame_ty`／`SpawnSite.frame_ty` | 不使用单字母 `R` |
| 调用侧实参与 callee 侧形参 | 调用侧 `user_args`；callee 侧 `user_param_insts` | `user_args` 只指调用侧实参记录 |
| 未提交输出体 | `emitted_body` | |
| 提交后 AIR | `lowered_air` | |

`Air.hasZTag`（任意 z tag）、`Air.isZFrontendTag`（frontend 发出）、`Air.isZInsertedTag`（pass 插入）与 `needsExpansionTag`（待展开族）各回答一个问题，不合并。跨结构复用概念时保持同名：`user_args` 是调用侧实参记录，callee 的 `.arg` 序列叫 `user_param_insts`；`UserArg.param_ty`／`CallArg.param_ty` 是 callee 声明类型，`CallArg.ref` 是发射时从 live AIR 取得的值引用。只有角色确实不同才使用不同名称。

**同一个量只有一个名字**：同一值不得有两种拼法；save/restore 使用 `prev_<field>`（如 `prev_z_defer_depth`）；token 局部量按关键字命名（如 `zcall_token`）。

## 3. 名实一致

按类型、动作与角色三类事实核对：

- **类型**：`_ty` 表示 `Type`，`_ty_ref` 表示承载类型的 `Ref`，`_ref` 表示值 `Ref`，`_inst` 表示 `Air.Inst.Index`，`_pos` 表示列表位置，`_count` 表示计数，`_len` 表示长度。索引槽使用表示索引的后缀；过去分词形态（如 `z_ctx_validated`）表示布尔，索引槽不使用该形态。布尔使用 `is_` 或 `_failed` 形式。
- **动作**：`find*` 只查找，`locate*` 返回 `InstLoc`（body 加位置），`emit*` 追加 AIR，`expand*` 将 z 指令展开为普通 AIR，`rewrite*`／`redirect*` 原地修改操作数；`arm` 只用于 CFG 分支臂（`emitCondBrArm`／`emitTryArm`），控制流路径的注释使用 `path`。定位族服务任意 AIR 指令（spawn 的 alloc、inner `.call`、用户实参也通过 `locateBody`），因此 `InstLoc`／`locateBody`／`spliceAtLoc` 不带 z 前缀；只有确实只接收 z 指令的参数与局部量才使用 `z_inst`。动词必须与动作一致，避免读者在错误位置查找实现。
- **角色**：名词与代码中的实际角色一致。判断方法是将名字读回代码：仅凭名字能否选对字段、类型与分支。

新代码遵守以下规则：

| 规则 | 正确形式 |
|---|---|
| 后缀反映实际量 | 位置用 `_pos`，序号或偏移用 `_idx`，计数或长度用 `_count`／`_len`，类型用 `_ty`，类型 Ref 用 `_ty_ref` |
| 用对象与动作直接命名 | 例如 `frame_ptr_inst`；不使用 `casted` 等隐喻或形容词代替对象 |
| 谓词表达真假问题 | 前缀用 `is*`、`has*`、`needs*`，`Is` 只位于词首 |

## 4. 后缀速查

| 后缀 | 含义 | 示例 |
|---|---|---|
| `_ty` | `Type` | `frame_ty`、`declared_ty` |
| `_ty_ref` | 承载类型的 `Air.Inst.Ref` | `ptr_ty_ref` |
| `_ref` | 值 `Air.Inst.Ref` | `task_ref`、`null_opt_anyopaque_ref` |
| `_inst` | `Air.Inst.Index`（指令值） | `pc_ptr_inst`、`store_target_inst` |
| `_idx` | 偏移、序号、InternPool 索引或循环下标 | `case_idx`、`inst_idx`、`param_idx` |
| `_label` | 标签号 | `then_label`、`continuation_label` |
| `_slot` | 单个帧或存储槽（layout 单元） | `child_slot`、`param_slot`、`appendLocalSlot` |
| `_stack` | 放置的栈档（集合），或映射到入口区 alloca 的指令 | `alloc_stack`、`call_result_stack` |
| `_frame_requests` / `_frame_slots` | 放置的帧档请求列表，或对应的帧槽映射（值为槽号） | `alloc_frame_requests`/`alloc_frame_slots`、`call_result_frame_requests`/`call_result_frame_slots`、`resume_value_frame_requests`/`resume_value_frame_slots` |
| `_direct` | 放置的就地档（集合）；值不占存储，读者就地读取产生它的指令 | `resume_value_direct` |
| `_pos` | 指令列表中的位置 | `first_call_pos`、`slot_pos` |
| `_loc` | 指令位置记录（`InstLoc`：body 与位置） | `inst_loc`、`spawn_inst_loc` |
| `_body` | body 种类或编号 | `then_body`、`body_id` |
| `_count` / `_len` | 计数 / 长度 | `param_slot_count`、`args_len` |
| `_of` | 以容器键（指令、body id、node id）查值的表或数组；`_of` 前是被查出的值 | `pos_of`、`body_of_node`、`first_of`、`lowered_try_of`、`branches_of`、`suspend_ordinal_of` |

`_inst` 与 `_idx` 按语义区分：指令值使用 `_inst`，偏移、序号与池索引使用 `_idx`（上游同构：`block_inst` 对 `field_idx`）。上游已有的 `*_index` 拼法（`func_index`、`interned_index`）保持原样，它们是上游 API 的名称。标签号使用 `_label`；`_id` 只用于真正的主体标识（`body_id`、`tid`）。后缀用于区分相近概念，不作固定格式要求：声明处已写清楚类型、上下文不存在同类词竞争时不必强加（`const store_target: Air.Inst.Ref` 写作 `store_target`）。`_loc` 表示位置记录，单个位置使用 `_pos`。

`_ty` 是字段与局部量的后缀；函数名返回 `Type` 时写全 `Type`（`driveStatusType`、`pcSlotType`），不缩写成 `Ty`：函数名没有声明类型作为补充，缩写只能靠读者解码。

## 5. 动词与失败通道

| 动词 | 语义 | 失败通道 |
|---|---|---|
| `alwaysAssert` | always-on 布尔不变量断言 | 经 `abortCompilation` |
| `require*` | 值位置必有值的解包（目前为 `requirePresent`，查表想必命中的 optional） | 缺失经 `abortCompilation`；它是 `.?` 的唯一替代，本 pass 禁用 `.?` |
| `assert*` | 高层具名断言，用户形状无法使其为假 | panic，经 `abortCompilation` |
| `check*` | 判定 | 返回 bool 或原因；检查自身拥有已分类失败时 `return sink.fail(failure)`（产出 `error.ZLoweringFail`），由调用方传播或回滚 |
| `fail*` | 已知失败点的 fail-fast（写诊断或返回错误） | 返回错误或诊断，终止继续执行 |
| `failIf*` | 条件型失败，条件由函数自己检查 | 返回错误或诊断 |
| `report*` | 只输出诊断或统计 | 不修改状态 |
| `note*` | 将一次观察记入分析状态（判定表或理由表） | 不写用户可见诊断、不修改 AIR、无返回值 |
| `place<值>` | 决定并记录一个值的放置 | 不写诊断；放置决定进入 owner 表 |
| `settle*` | 在发射表就绪后一次定稿 owner 的放置或策略表（`ValueRequests.settle`、`CallSites.settle`） | 不写用户诊断；判决进入 owner 表；失败只传播分析错误或 OOM |
| `serve<reader>Reads` | 将每个 reader 接到应读取的值上：插入 load，或对 zero-width 值指向类型唯一值 | 不写诊断；`insertSlotLoads` 是共享插入，不产生 load 的回退也使用该动词 |
| `log*` | 只写一行调试 transcript（`log.debug`） | 不修改状态；用户可见诊断与度量报告使用 `report*`。可原样返回它记录的值（如 `AirChecks.logViolation`），让调用点在一行内完成日志与结论，不得用返回值计算新结论 |
| 失败助手（`Failure.decodeAir` 等） | 记录失败原点并返回 `Failure` | 返回值；日志与原因同源。助手清单、分类与 origin 规则见 `docs/failure-handling.md`。`Failure` 命名空间下的声明在期望类型为 `Failure` 的位置使用 decl literal（`sink.fail(.decodeAir(...))`，见 §12）；`spawnRefusal` 将 `Failure` 交给 `sink.fail` 并返回 tag |

`report*` 与 `log*` 的区分依据是读者：`report*` 产出人或工具作为证据读取的内容（诊断 note、gate 与仪器解析的度量行、统计报告）；`log*` 只写调试 transcript（如 `air-check`），删除它不影响任何消费者。`note*` 改变后续决策：观察进入判定状态，但不产出诊断，也不修改 AIR。

失败通道、fail-fast 原语、构建模式与返回类型约定的完整规则见 `docs/failure-handling.md`。命名上的补充规则：

- `verify*` 不引入新名称：后置验证若 panic 使用 `assert*`，若返回判定使用 `check*`。
- `fail*` 用于函数已确定要失败的站点，原因由该函数写出；`failIf*` 表示条件由函数内部检查。调用点已判定 z 指令未降时使用 `failZUnlowered`。
- `assert*` 不用于用户可触发的拒绝；合法程序不得以编译器 panic 结束。

## 6. 谓词

`is*`、`has*`、`needs*`、`wants*` 直接回答真假问题（`TaskSpawn.isExpansionInst`、`hasChild`、`paramNeedsSlot`、`needsExpansionTag`）。不使用名词短语（如 `containerTag`），不把 `Is` 放在词中间（如 `fieldIsNamedContainer`）。

允许主语加命题的名称（`staysOnStack`、`readsStayInSegment`、`sameBody`），也允许明确的比较或查询名（`fits`、`contains`、`typeMentions`）。无需为统一给每个返回 bool 的函数添加 `is`：`isSameBody` 与 `isFits` 比原名更难读。判据是读名字即可知道真假问题是什么。

## 7. 缩写

- **直接使用**：上游已有的 `ty`、`ref`、`idx`、`inst`、`ptr`、`len`、`off`，以及领域词 `ABI`、`AIR`、`ZIR`、`IES`、`LLVM`、`OOM`、`IR`、`PC`。
- **写全称**：`CFG`、`BB`、`TCB`（control flow graph、basic block、context type），避免读者为省下的字母额外解码。
- **不自造**：不造双字母前缀（如 `sa_*` 表示 `spawn_alloc`），不把核心概念压成单字母（如 `l` 表示 liveness）；不使用 `R` 表示返回类型；spec 中的数据流记号 `S`/`R` 是唯一定义过的例外。
- **领域缩写**：`segment` 写全词，不新造 `seg`；代码中没有线性段号与 `seg_of`。`arity` 只保留为代码规则名（`checkZCallArity`），注释与用户报文使用 `argument count` / `parameter count`；测试文件名沿用既有的连字符 token（`arg-count`、`arg-type`、`arg-missing`），不写 `arity`，也不把 `arg-*` 展开为 `argument-*`。
- 判据是读者是否需要额外解码，与字数无关：`result_ty` 不需要改成 `task_result_ty`，`nested` 也不需要缩成 `nst`。

## 8. 显式命名与文档同步

1. **禁止新造代号**：不引入 `item N`、`G1`、`D3`、`T5`、`slice ③`、`L2d`、`S1`、`R7` 等字母加序号标签，也不为同一字母添加新含义。
2. **用症状和机理命名**：写“cancel 回卷跳过用户 defer”、“增加两个惰性 ZIR tag 触发命名空间扫描崩溃”、“统一发射器的跨挂起 spill 路由”，不写 `G6`、`item 18`、`L2b`。标识由症状、机理与用例文件名组成。
3. **交叉引用使用节名**：确需回指既有条目时先写实名，必要时在括号中给出节名；台账编号不使用。
4. 上述规则同样适用于文件名、提交信息、分支名与对话。
5. **讨论档与代码同批更新**：`docs/discussions/**` 随源码与机制变更同步更新术语、路径与代码引用；旧名称不作为证据保留（过程归 git，以改名为主题的审查档除外）。测量值保留各自的基线日期，不用今天的数据重写旧测量值。通用同步规则见 `docs/writing.md` §5。
6. **不维护旧代号解码表**：旧代号的含义查 `git log`，讨论档与现行文档统一使用实名。
7. **提交前自检**：提交前对自己新写的文本执行
   ```bash
   grep -nE '\b(item [0-9]+|[A-Z][0-9][a-z]?)\b|\[[A-Za-z][0-9][A-Za-z0-9]*[ :]|坑 ?[0-9]+|pit ?[0-9]+' <files>
   ```
   命中即改为实名。方括号模式覆盖测试头部的 `[b1 …]`、`[G6 …]` 等标注代号（首字母小写也匹配），要求代号后跟空格或冒号；`u8`、`i32`、`[u8; 4]` 等真实标识符和上游 asm 字符串不匹配。该自检只检查自己新写的行。
8. **使用中文表达，避免英文行话与生造混合词**：“对照自检（新旧两套实现各答一遍并逐项比对）”、“基线快照”、“跑套件的脚本”；不使用 `oracle`、`golden`、`harness`，也不使用“中文 + 英文行话”的混合词。例外是术语表收录的项目自有术语保留英文原形（pass、spill、z instruction）。提交前执行 `grep -niE '\b(oracle|golden|harness)\b' <files>`。
9. **禁止事故编号**：不写 `坑 14`、`pit 14`、`bug #7` 等编号；按症状与机理引用事故，使读者无需查询外部计数器。

## 9. 常见误读模式

命名审查中出现过的误读来源如下。新名称提交前逐条核对；没有具体误读时保持原名。

| 模式 | 判据与做法 |
|---|---|
| 失败原因借用成功谓词 | 失败名称直接描述失败：`block_overflow`、`nest_too_deep`。成功谓词只做 guard；属于自检的失败放入自检族（`BodyTree.Audit`），不放在形状原因中。 |
| 同一概念多种拼法 | 先列概念表，再确定一个词。只有角色不同时才分层（调用侧 `user_args` 对 callee 侧 `user_param_insts`），并在声明处写明。 |
| 动词只描述动作，不说明通道 | 按失败通道选择动词（§5）；`verify*` 不引入新名称。 |
| 按读者可见面选择命名依据 | 失败助手按返回的 `Failure` 类命名（`Failure.decodeAir` 对应 `internal.decode.air`）；拥有独立日志事件且只有一个 writer 的助手按事件命名（`spawnRefusal` 对应 `spawn-refusal: <origin>`）。`spawnRefusal` 同时处理 `shape.spawn`（`frame_too_large`／`alignment_too_large`）与 `internal.decode.spawn`：前者的分类条件是 head 字段装不下，两者属于同一个 class switch，因此不按 payload 拆分；出现非 head-field 上限的第二种 shape 原因时才按类拆分。 |
| 后缀或角色不副实 | 名字中的类型与角色必须能从代码读回：`pc_load_inst`、`TaskSpawn.isExpansionInst`、`container_inst`。`_inst`、`_idx`、`_pos`、`_count`、`_len` 只在表达对应量时使用。 |
| 角色名借用实现阶段 | 按角色命名：定位使用 `InstLoc`/`locateBody`，投递使用 `call_result_delegated`/`CallSites.isCallResultOnStack`；`pseudo` 与 `unlowered` 只描述未展开状态。 |
| 一个谓词覆盖多个 z tag 问题 | 分开 `Air.hasZTag`（任意 z tag）、`Air.isZFrontendTag`（frontend 发出）、`Air.isZInsertedTag`（pass 插入）；搜索待展开族使用 `needsExpansionTag`。 |
| 局部量沿用旧词 | 局部量同样遵守“一个概念一个词”；改名要覆盖声明、字段、循环变量、错误串与注释，上游字段名保持原样。 |
| 工具或测试名描述旧实现或 setup | 工具名写检查的属性，测试名写验证的断言。改名与断言不符时先改名称，不修改断言来迎合名称。 |
| 边界词滞后于代码 | 代码、日志 key、gate/工具、测试名、现行文档与 `docs/discussions/**` 同批更新。 |
| 同一个词跨层复用 | 同层一个词一个概念；跨层同名只在所有者或阶段已限定、且两边注释互相指认时使用。`call site`、`spawn site`、`suspend point` 分开。 |

**改名的证明责任**：每次改名都要回答“读者当前会误读成什么，改名后误读为什么消失”。无法回答时保留原名，最多补充 glossary 或注释。

## 10. 避免过度修正

命名审查也会出现为统一而改掉有用术语的情况。以下边界必须保留：

- **领域词不等于行话**：`decode`、`site`、`spawn`、`drive`、`segment`，以及编译器规则名里的 `arity`，先查 glossary 与上游用法；能给出定义就保留，不仅因为“更直白”而全量替换。
- **上下文已限定角色时不加限定词**：`TaskAbi.Head.result_ty` 不写成 `task_result_ty`；`Key.TypeTuple.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 的所有者已说明角色，不合并成一套新词。
- **家族规则可以是有意的例外**：`FrameLayout` 的 append 单位是 slot，因此 `appendPcSlot`、`appendParamSlot`、`appendLocalSlot`、`appendChildSlot` 整族带 `Slot`，用于消除“append 的是 slot 还是 frame/body”的角色歧义。除此之外仍按“限定词只用于消除歧义”处理，不机械扩散。
- **公开名称与上游名称不内改**：公开 z 语法、`std.co` ABI、上游已有标识符以及 ZIR/AIR tag 的拼法，不因内部风格偏好改变；`zcall` 与 `z_call` 是分层示例。
- **名称分工以 `README.md` 为准**：`README.md` 的命名契约按职责列出 `zig-co`、`std.co`、`+co`、`task`、`z` 前缀、`async`、`ztask`、`zio`，公开名称不内改规则适用其中。
- **测试名按断言修改**：`arity` 从测试名与注释退场（文件名使用既有的 `arg-count` token，用户报文使用 `argument count`），不意味着可以把 `rej-spawn-arity` 机械改为 `...arg-count`。测试名必须描述断言；断言与名称冲突时先停下判断。
- **测量值不随改名重写**：讨论档中的测量值保留各自测得的基线；改名只改变名称、路径与机制描述，不把旧测量值替换成今天复测的数字（需要复测时整段替换并标明新基线）。以改名为主题的审查档可以保留 old→new 映射，`--verify-sweep` 用精确文件前缀 `--except`，不整目录豁免。

## 11. 命名审查流程

1. **列概念**：先写“概念 → 现有拼法 → 声明、字段、局部量、日志 key、文件名”的表格，不先打开编辑器替换。
2. **分角色**：判断每个候选属于 key、输入、输出、局部量、日志还是用户文本；不同角色允许分层，但必须写清。
3. **定映射**：每个 old→new 写明消除的误读；保留项也写明理由（§10）。
4. **同批修改边界**：源码标识符、日志 key、gate/工具、测试名、现行文档与讨论档同批修改；需要修改 `failure:`/`spawn-refusal:`、`emit-verify-*`、counts 正则时先改 gate 或工具。
5. **用工具证明**：批量标识符改名使用 `work/rename-identifiers.py`，完成后运行 `--verify-sweep`。收口验证按 `docs/workflow.md` §1 执行，其中纯标识符改名的验证例外同样适用。
6. **读 diff 反查**：逐 hunk 确认没有改动上游词、公开 ABI、测量值或无歧义的名称；不确定项留在审查档，不混入同一批提交。

## 12. Decl literal（声明字面量）

**定义**：decl literal 是 Zig 按期望类型解析命名空间的写法。期望类型为具名容器类型 `T`（struct、union、enum）时，`.name` 引用 `T` 命名空间中的声明 `T.name`，`.name(args...)` 调用 `T.name(args...)`，结果类型仍由期望类型 `T` 决定。它省略已由类型确定的作用域前缀，不改变声明的可见性、所有权或运行期行为。

与相近写法的区别：

- enum literal `.member` 从期望类型的成员集合取值；decl literal 将同一套“期望类型提供命名空间”的规则扩展到类型的声明命名空间（函数、常量等）。枚举成员本身也是声明，因此 `.member` 与 `.fn_name(...)` 遵循同一条解析规则。
- 匿名复合字面量 `.{ .field = ... }` 由字段名构造值，不查找声明，不属于 decl literal。
- 没有期望类型的上下文无法解析 `.name`，需要写完整 `T.name`。

规则：

1. **构造器与归属明确的 helper 放入返回类型的命名空间**：返回具名类型 `T` 的构造函数和分类 helper（例如产生 `Failure` 的函数）声明在 `T` 内；调用点在期望类型为 `T` 的位置写 `.name(args...)`，不写成文件级自由函数并重复类型名或命名空间已表达的限定词（如 `Failure` 词根）。例如 `sink.fail(...)` 的形参类型是 `Failure`：

   ```zig
   pub const Failure = union(enum) {
       // ...
       pub fn decodeAir(comptime origin: []const u8) Failure { ... }
   };

   return sink.fail(.decodeAir("body-walk-br-join"));
   ```

   调用点不写 `Failure.decodeAir(...)`，因为期望类型已经给出 `Failure` 命名空间，声明名也不需要 `Failure` 词根。

2. **命名空间承担类型名，声明名只表达动作或分类**：`T.name` 中的 `name` 不重复 `T` 或其词根；不同参数形态保留实际的区分后缀（如 `decodeAir` 与 `decodeAirFmt`），不为了缩短名称牺牲可读性。
3. **只在期望类型明确时使用 `.name`**：调用点必须能从函数参数、返回类型、显式局部量标注或 `@as` 唯一读出期望类型；契约处的显式类型标注保留（如 `const failure: Failure = .decodeAir("...");`）。期望类型不存在或不明显时写 `T.name(...)`；`anytype` 参数、无标注的 `const x = ...`、需要将函数声明作为值转交的位置不提供期望类型，不得通过删除标注或放宽参数类型强推 decl literal。
4. **只收归属该类型的声明**：判据是声明负责构造、分类或操作该类型；不把无关工具函数放入 `T` 仅为缩短调用。跨文件调用要求 `T.name` 为 `pub`（仅通过类型推断消费、无需外部显式命名时不新增 `pub`，见 `docs/code-rules.md` §12）；decl literal 不扩大可见性，也不绕过 `pub` 要求（`pub-visibility` gate 把 `.name(...)` 调用视为对应 `T.name` 的使用）。
5. **可读性优先**：省略前缀后，读者必须能就近看出 `.name` 属于哪个类型；期望类型只能靠远处控制流或调用链推断时写完整 `T.name(...)`。不为使 decl literal 成立把明确的类型契约改为 `anytype`，也不借它隐藏跨模块归属。

判据：调用点只读“期望类型 + `.name(args...)`”即可唯一确定被调声明，且声明名不重复类型名或词根。两个条件都满足时使用；否则保留显式 `T.name` 或在声明处说明归属。

## 13. 深层类型路径的本地别名

类型路径层级过深且在同一文件反复出现时，在文件头或使用处附近建立私有类型别名，避免函数签名与实现被长限定链淹没：

```zig
const LoweredAirViolation = Failure.Internal.Check.LoweredAirViolation;
```

- 判据是**可读性与重复次数**：路径跨越三个及以上层段（如 `Failure.Internal.Check.LoweredAirViolation`）或在同一文件多次出现时使用本地别名；单次出现或短路径（如 `ValueRequests.RetLocation`）保持完整限定。
- 别名只服务本文件，默认不写 `pub`；仅当跨文件契约要求外部显式命名时公开（见 `docs/code-rules.md` §12）。别名使用路径末段的完整语义名称，不做进一步缩写；出现同名冲突时保留完整路径或添加实际区分词。
- 别名右侧保留完整路径作为唯一来源，读者可直接回到定义；不用别名隐藏跨模块归属或制造第二个概念名。

## 14. z 方言专名

- **`z` 是方言限定词**，挂在被限定的名词上，动词保持在最前：`getZContract`、`recordZUserRetType`、`recordZCallEdge`、`noteZYield`、`expandZCall`、`TaskAbi.publishedType`、`is_zfn`、lowering pass。
- 无动词的纯名词短语可以直接以 `z<名词>` 开头：`zCallExpr`、`zReservedFieldName`、`ZSpawn`、`z_label_blocks`。
- **是否带标记取决于主语是否为方言概念**：主题是 z 构造的带标记（`writeZSpawn`、`cloneZDefers`、`airZCondBr`、`zAbiHiddenStart`），与 z 语义无关的通用 helper 不带（`wantSafetyByMode`、`fgIsUnused`、`currentBlockTerminated`）。上游文件中的 fork 构造天然带 `z`（`zCallExpr`、`ZFnScope`），因此 `grep -E '\bz[A-Z]'` 仍是侵入面清单。
- **tag handler 采用上游 1:1 拼法**：`zir<Tag>`、`air<Tag>`、`write<Tag>`，`Z` 只出现在 tag 名词的位置（`zirZYield`、`airZCondBr`、`writeZSpawn`）。非 tag handler 的 helper 不套用这套拼法，以免读者与工具误以为存在同名 tag。tag 名中的 `ty`（`z_task_ty`）让对应的 handler 保留 `Ty` 拼法（`zirZTaskTy`），不受 §4 函数名写全 `Type` 的规则约束：1:1 拼法优先，保留 handler 名称即保留“有同名 tag”的线索。
- **源级与 tag 分层**：关键字为 `zfn`、`zcall`、`zfor`；AST/ZIR/AIR tag 使用 `z_*` 下划线形式（`.z_yield`、`.z_call`）。只有 tag 及其数据字段使用 `z_call_*`（`z_call_count`、`z_call_inst`），源级调用图使用 `zcall_edges`。
- **tag 声明按作用域分组**：`z_spawn`、`z_resume`、`z_cancel`（`Air.isZAnyBodyTag`，适用于任意 body）与 `z_yield`、`z_call`、`z_field_call`、`z_task`（`Air.isZFnOnlyTag`，仅限 zfn body）各成一组，组间顺序不承载语义（`Air.Inst.Tag` 当前声明序为 zfn-only 组在前）；ZIR 辅助类型随后（`z_task_ty`、`z_resume_arg_ty`、`z_ctx_init_args_ty`）；pass 生成的 `z_label`、`z_br`、`z_cond_br`、`z_switch_br` 最后（`Air.isZInsertedTag`）。新 tag 放入所属组内部，不插入其他组中间；按 payload 或打印器分组的 switch 臂保持组内顺序。
- **常量跨文件单源**：`z_hidden_param_count` 定义在生产者 `AstGen.zig`（`pub`），其他文件从 `std.zig.AstGen` 读取，不复制同名字面量；`Type.isZFn`／`FuncType.is_zfn` 是唯一判别位，不另建旁表。
