# 扁平 zfn CFG 块参数：AIR 形状、放置管线与实施计划

> 记录日期：2026-12-18。性质：设计讨论稿，供拍板与实施参考，**不作判据**。
> 语义权威是 `docs/z-spec.md`；当前待办见 `docs/open-issues.md`；维护面契约见
> `docs/maintenance.md`；失败与日志见 `docs/failure-handling.md`；命名与纪律见
> `docs/conventions.md`。本文的基础对象是 `docs/discussions/2026-12-17-flat-cfg-emitter.md`
> 描述的扁平标签 CFG，以及 `docs/open-issues.md` 中的“扁平 zfn CFG 块参数”条目。

> 记录的方案已由用户于 2026-12-18 确认四项基础决策：`z_label(T)` 自身定义块参数、`z_br` 改为
> `pl_op` 携带分支实参、独立 `block-param-*` 放置账目、显式 fallthrough 契约作为前置提交；
> 术语统一为 block param / branch arg；其余细节仍可在实施中复核，见 §9。

## 1. 结论与建议

基础方案采用**分支实参形态的块参数**。核心指导方针是：

> `z_label(T)` / `z_br(target, value)` 就是源 `.block(T)` / `.br(target, value)` 在 flat CFG
> （zfn lowered body）上的 **1:1 拼写**。类型 `T`、分支实参、块参数值定义、def-use、void/零宽
> 处理、有运行期位时的 `phi` 语义，以及 lowering 的核心心智模型，都与普通 fn 的结构化 CFG
> `.block`/`.br` 相同；主要区别只是 `z_` 版本服务于扁平 CFG：`.block` 的内联子 body 展开为
> 线性成员并由 `z_label` 标记块入口，`.br` 的 `block_inst` 变为 `z_br` payload 的 label id。

- `z_label(T)` 自身定义该基本块的块参数值 ref，并原样保留源 `.block(T)` 的类型 `T`
  （包括 `void` 与零宽类型；与 Zig 函数显式声明 `void` 返回类型、Sema 内联时把函数体
  变成 `.block(T)` + `.br`/`.ret -> .br` 的模型一致）。`z_br(target_label, arg)` 始终携带
  一个类型与目标 `T` 精确相等的分支实参（`void` 写 `.void_value`，零宽写该类型的唯一值）。
  LLVM 后端只为有运行期位或 `fn` 表示的 `T` 在块首建 `phi`；`void`/零宽不建 `phi`。
  基础实现只扩展 `z_br`；`z_cond_br`、`z_switch_br`、`repeat` 和 source `.loop` header
  保持无分支实参（控制分裂）。
- `value_container`（`value_container_stack`/`value_container_frame`、`br` 上的 store、
  读者旁的 load、专用放置与分析、`value-container-*` 事件）整体退役。块参数值就是
  `z_label(T)` 定义的值；跨挂起时它不是另造容器槽，而是按普通值进入现有
  `SpillAnalysis`/`SlotLoads` 路径（定义点存帧，读者按需 load）。
- 基础落地后，两个独立消费者分别提交：`stack params merge_label` 与 `loop-switch head`。
  两者都只使用同一套 `z_label(T)`/`z_br(label, branch_arg)` 能力，不把通用多参数分支一起泛化。

建议的决策（理由见后文）：

| 决策点 | 建议 | 主要理由 |
|---|---|---|
| 块参数定义形态 | `z_label(T)` 自身定义块参数值 | 少一条 tag、少一层生命周期与放置身份；LLVM 侧天然对应块首 `phi` |
| `z_br` 载荷 | Data 改为 `pl_op`，`operand` 放分支实参，payload 仍只放 `id` | 复用现有 `pl_op` 操作数走查；不在 extra 里再造一个不透明 Ref 位置 |
| 放置账 | 新增独立的 `block-param-placement`／`block-param-load` 与 `FrameSlotSource.block_param`，替换 `value-container-*` | 保留块参数值的可观测口径；不把 label/phi 混进 `register-value-placement` 的分母 |
| label 定义物化时机 | 在 lowering 变异阶段预建 `z_label(T)` 并重指容器读者，纳入发射序与挂起图 | spill/dominance/load 分组在发射前即可按真实 join 位置工作 |
| 依赖顺序 | 先落显式 fallthrough 契约，再落基础块参数 | `z_label(T)` 的每条 `z_br` 入边必须显式带类型匹配的分支实参，不接受隐式直落 |

## 2. 语义模型、术语与范围

### 2.1 术语与命名

把基本块看成接收参数的最小执行单元（与 Cranelift 的 block parameter 同源；MLIR/Swift SIL
也把块入口值称为 block argument）：统一采用**块参数（block param）**表示形参侧、
**分支实参（branch arg）**表示分支边上的实参；文档、注释、日志事件与测试名用这两个词
区分块入口定义与分支边上的值：

| 概念 | 推荐用词 | 英文 | AIR / 代码中的名字 | 说明 |
|---|---|---|---|---|
| 基本块入口接收的值 | 块参数 | block param | `block_param`、`BlockParams`、`FrameSlotSource.block_param` | 每个基本块一个块参数；源 `.block(T)` 的结果值映射到这里 |
| 块参数的定义 | 块参数定义 `z_label(T)` | block param definition | `z_label` 指令的 index | 该指令同时是块入口 label（按 payload id）与块参数定义（按 index） |
| 该定义的值引用 | 块参数值 | block param value | `Air.Inst.Ref` → `z_label` index | 读者引用的就是它；LLVM 侧由块首 `phi` 实现 |
| 分支边上传入的值 | 分支实参 | branch arg / edge arg | `z_br` 的 `pl_op.operand` | 分支点上的使用；即前驱块对目标块参数的实参 |
| 控制流目标 | 标签 / label id | label / label id | `Air.ZLabel.id`（`payload.id`） | 不是值；只用于 `z_br`/`z_cond_br`/`z_switch_br` 寻址 |
| 源结构化 AIR 的值 | 源 `.block` 的结果值 | source block result | 源 `.block`/`.br` | 仅用于描述 Sema 结构化 AIR；lowering 后成为块参数值 |
| LLVM 表示 | `phi` | LLVM phi node | `WipPhi` | 是块参数值的后端实现，不在 LLVM 层混叫 block param |

因此：`z_label(T)` 定义的是**块参数**；`z_br(label, value)` 的 `value` 是**分支实参**；
读者引用的值叫**块参数值**。事件与来源名沿用 `block-param` / `block_param` 拼写。

### 2.2 语义模型与范围

Sema 给 zfn 的仍是结构化 AIR。运行期产生值的 `if`/`switch`/`while`/`for` 最终都归约为
“外层 `.block(T)` 包住控制分裂，各路径用 `.br(outer_block, value)` 交付值”。因此 lowering
需要表达的只是结构化 `.block`/`.br` 在扁平 CFG 上的 1:1 拼写映射：

- `.block(T)` / `.dbg_inline_block(T)` 的合并点为 `z_label(T)`，`T` 原样保留（含 void/零宽）；
- `break :b value` 的 `.br(b, value)` 变成 `z_br(join_label, value)`，其中 `value` 是分支实参且始终存在
  （void 为 `.void_value`，零宽为唯一值常量）；
- `.loop` 的源结果值同样通过外层 `.block` 的 break 值交付；`.repeat` 仍只是无值回边，
  循环携带变量继续由源码 `.alloc`/`load`/`store` 表示；
- `cond_br`/`switch_br`/`try` 自身仍是控制分裂，不参与值传递；它们的 arm 入口 label 保持 void；
- source `br` 的目标容器无论 T 是 void、零宽还是有运行期位，都映射为 `z_label(T)` + 带类型匹配
  分支实参的 `z_br`，不做 T 规范化或零宽单值替换。

这不是 Sema 的结构化 AIR 改写，也不把循环变量 SSA 化。Sema 已经发出的合并语义原样表达，
`alloc` 放置、结果位置（`RetLocation`）、call-result 槽与跨挂起 spill 规则都不变。

明确不在基础方案内：

- `z_cond_br`/`z_switch_br` 的通用多参数分支形态与臂入口块参数；
- 带参 `repeat`、source `.loop`/`.repeat` 的 loop header 参数、loop-carried SSA；
- 把 `alloc` 局部提升成块参数；
- 通用多参数 label（一个 label 多个块参数）；当前所有实际消费者都只需单块参数；
- `stack params merge_label` 与 `loop-switch head` 的删除工作（列为独立后续提交）。

## 3. AIR 表示

### 3.1 `z_label(T)`

现有 `z_label` 使用 `ty_pl`：`ty` 恒为 `.void_type`，`payload` 指向 `Air.ZLabel{ id: u32 }`。
改为：

- `ty_pl.ty` 原样存放源 `.block(T)` 的类型 `T`（包括 `void` 与零宽类型，不把零宽改写为
  `.void_type`）；`payload` 仍是 `Air.ZLabel{ id }`。
- `z_label(T)` 自身定义块参数值 ref：读者直接引用 label 指令的 index，
  **该 `Air.Inst.Index`（经 `Air.Inst.Ref` 的指令位编码）就是块参数的 AIR 值定义点**；
  `Air.typeOfIndex(.z_label)` 返回 `ty_pl.ty.toType()`，不再是硬编码 `.void`。
  注意两套身份不要混淆：`payload.id` 是分支目标 label id（`z_br`/`z_cond_br`/
  `z_switch_br` 引用它），而指令 index 是值的 `Ref` 目标；两者在一条 `z_label(T)` 上
  共存，但作用域不同。
- 因此不需要独立的 `z_block_param(T)`：`z_label(T)` 一条指令同时承担“基本块入口/
  分支目标（按 id）”与“块参数定义（按 index）”两个角色。将来若支持一个 label
  多个块参数，才需要为每个块参数增加独立的值定义（或序列化的 block-param 记录），
  当前单块参数不需要。
- `T` 保留原样：`void` 是显式类型（与 fn 的 `void` 返回一致），零宽类型（如 `Empty`）也保留
  其类型；LLVM 后端只在 `T.isFnOrHasRuntimeBitsIgnoreComptime(zcu)` 为真时在块首建 `phi`，
  `void`/零宽 label 不建 `phi`；若存在引用零宽 label 的读者，其值按现有零宽值/唯一值
  路径解析，不做 `z_label` 的 T 规范化。`noreturn` 结果没有 break/可读结果值，
  不物化块参数；若 Sema 发出 `.block(noreturn)`，其 join 沿用既有无结果 join 处理。
- 块参数值不经过任何容器槽，不引入 `z_block_param` 指令；label 的类型/块参数定义只由这一条
  AIR 指令承担。

需要同步的语义/读取点：

- `Air.typeOfIndex` 的 `.z_label` 分支返回载荷类型；
- `Air/types_resolved.zig` 检查 `.z_label` 的 `ty` 是合法类型引用；
- `Air/print.zig` 同时打印 `id` 与类型（`z_br` 改到 `pl_op` 后不能复用旧的 `ty_pl` 打印路径）；
- `Operands.DefinitionVisibility.contains` 删除当前 `def_tag == .z_label` 的特例：`z_label(T)`
  定义在块首且与普通定义一样可支配同块后续读者；void/零宽 label 若被引用也按类型规则处理；
- `Air.isZInsertedTag` / `hasZTag` 不变；非 LLVM 后端与 `Air.Liveness` 仍将 z tag 视为
  `unreachable` / fail-loud；
- `TagSets` 中 `isRegisterValue(.z_label)` 目前按补集为 true，但值是否属于普通寄存器值
  需要按 §4.3 的独立账目处理，不能仅靠这个补集决定事件口径。

### 3.2 `z_br(label, value)`

建议把 `z_br` 的 Data 成员从 `ty_pl` 改为 `pl_op`：

- `pl_op.operand` 总是存放分支实参，其类型必须与目标 label 声明的 `T` 精确相等：
  `T=void` 时写 `Air.Inst.Ref.void_value`；零宽类型 `T` 时写该类型的唯一值常量
  （如 `<Empty, .{}>`）；有运行期位/fn 的 `T` 时写同类型的常量或指令 ref。
- `pl_op.payload` 指向原有的 `Air.ZBr{ id: u32 }`（`ZLabel` 的别名）。
- schema 行改为 `data_form = .pl_op`、`payload_form = .pl_op_z_br`；旧的
  `ty_pl_z_br` 形式退役。
- `z_cond_br`/`z_switch_br` 是控制分裂，不带分支实参；基础范围内它们的目标必须是精确
  `T=void` label（按精确类型判断，不是 `!hasRuntimeBitsSema`：`Empty` 等零宽类型也算非 void，
  必须走 `z_br` 带分支实参，不能被 `z_cond_br`/`z_switch_br` 指向）。

统一心智模型：每条 CFG 边都按目标 label 的类型 `T` 传递一个分支实参；`z_br` 显式携带
`operand`，而 `z_cond_br`/`z_switch_br`（以及 entry dispatch 等合成控制边）视为隐式传递
`.void_value`，所以它们的目标必须精确 `T=void`。因此只有 `z_br` 能指向非 void 的 `z_label(T)`，
非 void label 的每条入边都必须来自携带同类型实参的 `z_br`；`repeat` 在 source AIR 中最终也
降为带 `.void_value` 的 `z_br(loop_header, ...)`，loop header 保持 `T=void`。
- `Air.typeOfIndex(.z_br)` 仍是 `noreturn`；`types_resolved` 增加对 `pl_op.operand`
  的引用检查。

选择 `pl_op` 而非在 `ty_pl` 的 extra 记录里再加一个 Ref 词，是因为现有 `Operands` 的
`pl_op` 分支已经按 Ref 走查，`InstSchema`/`InstView` 也不需要为“Data 里没有但 extra 里有”
写专用字段；代价是 `z_br` 的 `DataForm` 变化会触发 `check-air-data-lockstep.py`、
`InstSchema` 行与 `Air.zig` 文档同步。若希望保持 `ty_pl` 不变，备选是把 `Air.ZBr`
扩成 `{ id, value_ref }` 并在 walker 的 `.ty_pl_z_br` 分支显式访问 trailing Ref；两种
语义等价，但前者的走查面更统一。

### 3.3 块参数的 def-use、支配与放置身份

`z_label(T)` 是普通值定义：

- 定义点是 `z_label(T)` 本身（执行到该块入口时产生块参数值）；`z_br` 的 `operand` 是**分支点上的使用**，
  不是 label 处的使用。`UsersIndex`/`checkVisibility` 因此按源块分支点检查分支实参的 def-use；
  LLVM 层的 `phi` incoming 也按源块边收集。
- 同一 block 内 label 之后的读者可见；跨 block 读者要求 label 所在块支配读者。
- 跨挂起判定以 label 节点为块参数定义点、读者为使用点：body 内部挂起发生在 join 之前，不应把
  块参数值误判为跨挂起；join 之后到读者之间的挂起才需要帧槽。这一点要求发射序与挂起图
  真正把 join label 作为节点记录（见 §4.2），不能用容器指令头部的位置代替。
- `T` 是 by-ref 聚合时，LLVM 侧沿用 `lowerBlock` 的规则把 phi 类型取 `.ptr`，各 incoming
  value 是同一指针类型；AIR 层仍以 `T` 精确类型比较，不做值 phi。
- **两条独立的活跃区间不要合并**：分支实参 `v` 的活跃区间是 `D(v) -> uses(v)`，其中控制流
  分支 `br`/`z_br` 是 `v` 的一个使用点（分支点）；`z_label(T)` 定义的块参数值 `P` 的活跃区间是
  `D(P)=z_label -> readers(P)`，分支实参只是定义 `P` 的输入，不是对 `P` 的使用。两者共用同一
  套 `SpillAnalysis`/`SuspensionGraph`/`SlotLoads` 机制，但判决互相独立：`v` 可能因分支前
  挂起而需要 spill，`P` 可能在后继读者同段时不 spill；反之亦然。预发射分析阶段看到的是
  源 `br` 作为 `v` 的使用，发射后的 `z_br` 只是同一分支点的降级结果（其操作数已由重指或
  读者 load 给出）；`z_label` 是预物化的真实定义，所以块参数值走同一份分析中的独立
  block-param 记录。

### 3.4 顺序、预扫校验与旧形状兼容性

- **AIR 指令 index 不是执行顺序**；扁平体的执行顺序由 `Air.getMainBody()` 的成员顺序（以及
  lowering 的发射顺序）决定。`z_br` 按 `payload.id` 找目标，因此前向边（`z_br` 在目标
  `z_label` 之前发射）和后向边/回边（`z_br` 在目标 `z_label` 之后发射）都合法；目标 label
  的指令 index 与 `z_br` 的 index 大小没有依赖关系。
- **label 先发射、回到它的 `z_br` 后发射同样合法**：label 就是循环头/块入口的 `z_label(T)`，
  它在发射序中先定义块参数值，循环体后部的 `z_br(label, value)` 只是稍后补一条回边；
  LLVM 侧靠预扫入边数预留 `phi`，回边 incoming 在分支降级时登记，函数末尾统一
  `WipPhi.finish`。对块参数值而言，定义点始终是 `z_label(T)` 节点；`z_br` 到 `z_label` 是一条
  同步控制流边，边上不可能有挂起点（挂起只能是 `z_yield`/`z_call` 指令），所以
  `SpillAnalysis` 按 label 到读者之间是否跨挂起判断，不按某个前驱块或分支实参的发射先后
  判断（分支实参自身的 def-before-use/跨挂起仍单独按分支点上的使用来判定）。
- **仍受线性 def-before-use 约束的是分支实参本身**：`z_br` 的 value 是分支点上的使用，必须
  在分支所在块支配它或在同块更早定义；`z_label(T)` 定义的块参数值只能在 label 之后（或被 label
  支配的块）被读。当前基础范围不引入 loop-carried 参数，因此不存在“回边引用尚未定义的
  块参数值”的 AIR 前向引用；`phi` 的 late finish 只解决 LLVM 层回边 incoming 晚收集，不改变
  AIR 的值使用顺序。
- **按函数形参式语法检查分支实参**：每个 `z_label(T)` 声明一个类型 `T`（类似形参表）；
  指向它的每一条 `z_br` 入边都必须提供一个类型与 `T` 精确相等的 operand，不能省略
  （`void` 即 `.void_value`，零宽即其唯一值常量）；`z_cond_br`/`z_switch_br` 在基础范围内
  只能指向 `T=void` label 且不携带分支实参；任何直落/隐式 fallthrough 都不能作为 label
  入边。完整校验在 lowering 的 AIR/发射体校验层完成（见 §6），LLVM 后端仍会预扫所有
  `z_label(T)` 与 `z_br` 做防御性核对，并按需要建 phi 的 label 的入边数预留槽位；两者都
  拒绝缺边、多边、类型不匹配与分支实参缺失。
- **旧形状兼容**：void label 与直接跳转保持可用：`z_label` 的 `ty_pl.ty = .void_type` 时不建
  `phi`，`z_br` 对它的边操作数仍为 `.void_value`，LLVM 侧仍是一条普通 `br label %ZLabel`。
  零宽结果类型（如 `Empty`）也原样保留在 `z_label(Empty)`/`z_br(Empty 值)`，只是不建 phi、
  不占放置账；`z_cond_br`/`z_switch_br` 目标仍为 void label，现有 void label 行为不变。

## 4. Lowering 管线方案

### 4.1 预物化 join 定义（`BlockParams`）

当前管线在 `Session.runPipeline` 中的关键顺序是：
`Plan.build` → `CallSites.build` → `ValueRequests.build` → `LoweredTry.lower` →
`Plan.prepareEmission`（发射序、图、spill 分析）→ `ParamFact` → owner settlement
（`ValueRequests.settle` → `CallSites.settle`）→
`Storage.build`（纯布局槽分配）→ publish/expand（可能 rebuild）→ prologue → emitter → verify。

建议在 `LoweredTry.lower` 之后、`prepareEmission` 开头执行块参数物化阶段
（可新增 `BlockParams.zig`，作为 session 持有的记录表）：

1. 遍历 body tree 中的 `.block`、`.loop`、`.dbg_inline_block` 容器（与旧
   `value-container` 收集同一集合）。对源结果类型不是 `noreturn` 的容器：
   - 追加一条 `z_label` AIR 指令，`ty = 容器源结果类型`（原样保留，含 `void`/零宽），
     `id = plan.label_tables.join_label_of[container]`；
   - 记录 `container -> label_inst` 映射；
   - 用 `Operands.walk` 的 `.replace` 把所有把容器
     当作值操作的 Ref 改成 `label_inst.toRef()`（`CallSite` 不缓存实参 ref，发射时从 live
     inner `.call` 读取）。`br.block_inst` 等结构目标字段不改；
     调试记录中的值引用一并重指，但需检查记录位置是否支配 label（见 §4.5）。
   `noreturn` 容器没有 break/结果读者，沿用既有无结果 join 处理，不物化块参数；
   零宽/void 容器仍然保留 `z_label(T)`，不再建立单独的零宽容器列表或做 T 规范化。
2. 该阶段是第一次增长的一部分，仍然在 snapshot 事务内；失败可整体回滚。`CallSites.build` 与
   `ValueRequests.build`
   在它之前运行并保存站点元数据（参数类型/传递档位/帧类型/结果类型）；实参 ref 与 callee ref
   由 `CallSite.loadLiveOperands` 在发射站点时从 live inner `.call` 读取，因此 AIR 改写后不需要
   跨表重指。`Session.runPipeline` 的 first-growth 相位注释/断言描述 `LoweredTry` 与
   `BlockParams.materialize`。
3. spawn 展开会重建 `Plan`（`LabelTables` 的 join 标签可能重编号，虽然通常稳定）。
   block-param 表要像 `lowered_try_of` 一样跨 rebuild 保留；在 `Plan.build`（含 rebuild）
   完成 `LabelTables.build` 后、进入 `EmissionOrder.build` 前，由 `Plan.prepareEmission` 开头
   物化缺失标签并刷新预建 `z_label` 的 `id` 载荷（用 `AirWriter`/`InstWriter` 的原地写入口）。不要依赖
   “重建后 label 编号绝不变”这个未证明前提。
4. `BlockParams` 是发射序、挂起图、`PointerFlow`、`Storage`/序言/审计共同需要的读表；
   把它挂在 session 上并传给相关构建函数，避免各模块各自扫描 AIR 找 label。

选择预建真实 AIR 指令而不是继续用容器指令或发射期临时 label，理由是：

- spill 分析、序言重写与 `EmissionOrder.users` 都需要在发射前看到真实定义与使用者；
- 用容器指令充当块参数 ref 会让定义位置落在 child body 之前，跨挂起判断、支配关系与
  def-before-use 都会错；
- 发射期临时 label 无法在 prologue 之前把读者重指到 spill load 或建立 `store_by_def`。

### 4.2 `EmissionOrder` 与 `SuspensionGraph`：把 join 变成节点

旧模型中容器指令是个节点，`bodyContainerContinuation` 返回容器后面的下一个 parent
成员；容器结果的 `br` 投递由 `value-container` 专门分析。块参数需要把预建 `z_label`
记录为**parent body 在 child body 之后的成员节点**：

- `EmissionOrder.recordBody` 记录 `.block`/`.loop`/`.dbg_inline_block` 时仍先记录容器节点并
  下降 child body；child body 记录完后，若该容器有预建 join label，则把 label 作为
  parent body 的成员节点记录在“child 之后、下一个 parent 成员之前”。`next_in_body` 链为
  `container -> join_label -> next parent member`；join 节点的 `body_of_node` 是 parent body，
  并登记到 `stand_in_body_of`（或等价的非成员成员映射）供 `bodyOfInst` 查询。
- 由于 `bodyContainerContinuation` 沿 `next_in_body` 读容器后继，所有源 `br` 的边、child
  body 的 fall-off、以及 `fallOffBody` 都会自然落到 join 节点；join 节点再按普通
  `fallThrough` 落到下一条 parent 指令。
- `SuspensionGraph` 的默认 else 分支已经对 `z_label` 产生 `fallThrough` 后继；join 节点
  无需特殊边。`bodyContainerContinuation`/`fallOffBody`/`bodyContainerEntry` 复用新的链即可。
  注意：`SuspensionGraph.build` 的容器分支仍从 container 走到 child entry；join 只在
  child 的出口与 `br` 目标处出现。若 child body 空/直落而没有显式 `z_br` 带正确分支实参，
  图会给出 fallthrough 到 join 的路径，校验必须把这一路径拒绝（见 §6）。
- `EmittedBody.assertGraphEdges` / `OriginMarks`：join label 只是块边界，不是转移指令；
  emitter 在 `emitChild` 末尾以 framing 位置铺下该 label 与其 spill store。边检查要把
  join 节点视作可压缩的“无转移节点”（与当前容器节点的压缩规则同类），并保证图上的
  `br -> join -> next` 与发射体 `z_br` 落到 label 再直落 next 的转移一致。需要新增/调整
  `EmittedBody` 的压缩与边见证逻辑，不能只靠旧容器的边压缩假设。
- `SpillAnalysis` 候选集合新增“有运行期位的 `z_label` 定义”。其 `users` 已因读者重指而
  指向 label；跨挂起查询从 join 节点出发到 reader，得到正确的“join 之后是否跨挂起”。

### 4.3 放置账目与帧来源

建议保留“块参数”的独立可观测身份，不把它混入普通寄存器值：

- `SpillAnalysis.analyze` 按 tag 将候选分为两类：`.z_label` 且 `T` 有运行期位的块参数定义，
  其余 `TagSets.isRegisterValue` 为普通寄存器值；两类共用同一 crossing 判据与
  `SpillRecord.defs`/`ty_of`（供 `emitSpills` 统一回填），但**分篮统计**：
  `register_count`/`register_bytes` 只计普通寄存器值，块参数的总数/字节单独记录（如
  `SpillRecord` 的 `block_param_count`/`block_param_bytes` 或由 `BlockParams` 派生）。
  `PlacementAudit.Placements.PlacementCounts.registerValue` 的 `spill.defs` 字节遍历/分母必须只统计普通类，
  `blockArg` 也只统计块参数类，避免同一个 spilled def 落入两个事件。
- `FrameSlotSource` 用 `block_param` 替换退役的 `value_container`。
  `SpillAnalysis` 在 `SpillRecord.defs` 的每个 `Def` 中记录 `block_param`/`register_value` 来源，
  `Storage.build` 的 spill 布局段只遍历 `SpillRecord.frameRequests()` 的请求（`block_param` 走 `appendLocalSlot(..., .block_param)`，
  其余走 `.register_value`），`FrameLayout.local_sources` 与两个事件的 `frame` 计数分别对账。
- `PlacementAudit` 用 `block-param-placement: func=... total=... direct=... frame=...
  direct_bytes=... frame_bytes=...` 替换 `value-container-placement`。体含挂起点时，`total` 取物化 `BlockParams` 中
  类型有运行期位的 `z_label` 数（无挂起点体与 `register-value-placement` 一样不计数），`frame` 取 `FrameSlotSource.block_param` 槽数，`direct` 为
  余数；`bytes` 由各块参数类型计算。`direct` 表示块参数值直接作为 SSA/phi 使用、没有槽；
  `frame` 表示跨挂起后由 spill 放入帧槽；没有 `stack` 成员（不再有 entry-zone 容器 alloca）。
  零宽/void 块参数不进此账；
- `locals-placement` 的聚合等式、`FrameSlotCounts`、日志 schema 与
  `check-placement-reach.py` 同步替换该成员；
- 溢出的块参数读者继续走 `SlotLoads` 分组；`emitSpills` 按 def tag 选择 `block-param-load`
  （块参数）或 `register-value-load`（普通值），两者字段同形；`SuspensionGraph` 的
  `live-across-suspend` kind 也要用 `.block_param` 替换 `.value_container`，并同步
  `check-live-across-suspend-reach.py` 的 kind 集合。`SlotLoads`/`InstView.isEmittedRead`
  的旧容器投递豁免要按新语义审计：`z_br` 的 operand 是对块参数值的正常读取，不能把
  `z_br` 整体排除；旧 `br.block_inst == def` 豁免只作用于源结构目标，不适用于 label index。

备选方案是把 `z_label(T)` 直接算作 `register-value`：代码量少，但 `SpillAnalysis` 的总分母会
把每个 `z_label(T)` 的 label/phi 都算作一条寄存器值定义，现有 `register-value-placement`
的精确 pin 会被大量改写，且无法从事件区分“普通指令值”和“合并点 phi”。本设计不建议这样
做；若你希望先最小化事件面，也可以接受把它并入 `register-value`，但要在验收前确认
`placement-reach` 与 `register-value-load` 的计数口径。

### 4.4 Prologue 与 Emitter

Prologue：

- 删除旧 `value_containers` / `value_container_frame`、`Storage.value_container_stack`
  / `placeValueContainers`、`Placement.valueContainer` / `valueContainerStaysInSegment`、
  `BodyPrologue.serveValueContainerReads` / `valueContainerSlotPtr` /
  `collectValueContainerWrites`、`SlotLoads` 的 `SlotWrite.deliveries` /
  `ValueContainerDeliveries` / `serveSlotReads`（及其 value-container 读取证明），以及
  `FrameSignature` 中相应的 off-frame 白名单；
- `z_label(T)` 定义的块参数值若跨挂起由现有 `emitSpills` 生成 `store_by_def[label_inst]` 与
  读者 load；按 §4.3 的块参数来源分支写 `block-param-load` 日志；零宽/void 块参数无运行期位，
  不进入 SpillAnalysis/槽/load；`serveZeroWidthReads` 仍只服务 `z_yield`/`z_call` 的零宽结果；
- `rewriteStorage`/`emitSpills`/`emitDebugInfo` 看到的读者已改成 label ref，需保证 debug
  record 的 `homeValueRecord` 能识别物化 `z_label(T)` 是普通可命名值指令（`isEmittedValue` 目前
  走 `TagSets.isRegisterValue`，需显式纳入或调整判定）。

Emitter：

- `emitChild` 处理容器 join 时，不再 `appendZLabel` 造新 label，而是把预建的 `z_label(T)` 指令
  （含 void/零宽/有运行期位）铺在 child body 之后；若 `store_by_def` 有该 def 的 store，紧跟
  label 铺下并计入 `stores_laid`。其他 body/continuation/loop header/void join 仍用现有
  `emitLabel` 造 void label。`AirWriter.appendZLabel(id, ty)` 与 `appendZBr(id, arg)` 均改为
  必带类型/分支实参（合成 void label/跳转写 `.void_type`/`.void_value`），所有调用点同步；
  `AirWriter`/`Emitter` 不再保留“无 operand 的 z_br”写法。
- `emitBr`：目标容器有预建 join 时，直接 `appendZBr(join_id, br_data.operand)`（源 `.br` 总是
  带 operand，void 为 `.void_value`、零宽为唯一值常量），不再取容器槽、不再 store。
- `emitBody` 的 child body 末尾 fallthrough 分支：普通 void join 按显式契约补
  `z_br(join, .void_value)`；零宽 join 补带唯一值常量的 `z_br`；有运行期位 join 的 fallthrough
  不可补值，应作为内部错误/拒绝。
- 基础实现中 `emitChildCall` 与 `emitSwitch` 仍走原有 `params_slot_alloc`/loop-switch
  槽逻辑；它们等后续消费者提交再切到块参数（见 §10）。但 emitter 新增的 `z_label(T)` 创建
  能力（可传类型创建 label 并返回其 ref）要为这两个后续消费者留好 API；合成 merge/loop
  head 的块参数不跨挂起，发射时直接创建即可，不必进入 `BlockParams` 预物化表。
- `emitExitTail` 的 done/yield label 保持 void；显式 fallthrough 契约（先决项）负责在进入
  这些 label 前留下显式 terminator。

### 4.5 `PointerFlow` 与调试记录

- `PointerFlow.Flow.classify` 对源 `.br` 的处理当前把操作数状态 `derive` 到
  `branch.block_inst`（容器）。读者被重指到预建 label 后，必须把 derive 目标改为该容器对应
  的 `block_param` label 指令（通过 `BlockParams` 映射）；否则地址经由块参数值传递后会从指针流
  丢失，跨挂起访问可能被误判为同段而留在栈上。`br` 仍把容器作为结构目标，不改源 AIR 的
  `br.block_inst`。
- `z_br` 本身只在 lowering 的发射阶段生成，位于 `PointerFlow` 分析之后；静态
  `role-coverage` 对它的处理可继续把它当作 pass 自产 tag，或若门要求显式角色则按 `br`
  的派生语义给出（但不得误把源地址当 escape）。
- debug 记录若引用原容器结果值，重指到 label 后其位置必须支配且在 label 之后（或同段）；
  `emitDebugInfo` 的 `homeValueRecord`/`isEmittedValue` 应把物化 `z_label(T)` 视为可命名值，
  否则会静默丢掉记录。若某记录位于容器体内部、早于 join 而引用该值（源码作用域上不应
  存在），重指后校验应报错而不是留下悬空引用。

### 4.6 退役清单

随基础块参数一起删除/改名的现行对象：

- 旧 `value_containers`、`value_container_frame`、相关 clear/collect 文档与字段；
- `Storage.value_container_stack`、`Placement.valueContainer`、
  `valueContainerStaysInSegment`、`placeValueContainers`；
- `BodyPrologue.serveValueContainerReads`、`valueContainerSlotPtr`、
  `collectValueContainerWrites`、`PlacementAudit.valueContainer`、
  `FrameLayout.FrameSlotSource.value_container`（换为 `block_param`）及测试夹具中的来源；
- `SlotLoads.ValueContainerDeliveries`、`SlotWrite.deliveries`、`serveSlotReads`、
  `valueContainerReaches`、`ReadSource.single` 的 `value_container` 来源；
- `SuspensionGraph.LiveAcrossSuspendKind.value_container`；
- `Emitter.valueContainerPtr` 与 `emitBr` 的容器 store 分支；
- `work/gates/check-value-container-load.py`、`check-placement-reach.py` 的容器段、
  `check-log-schema.py` 的 `value-container-*` 条目、`work/gates/sweep/cases_ir_pins.py`
  中的 value-container 牙齿与 `case-names.txt` 对应项；
- 活跃文档：`docs/maintenance.md`、`docs/glossary.md`、`docs/failure-handling.md`、
  `docs/perf-baseline.md` 中的 value-container 机制/计数说明。

## 5. LLVM 后端方案

### 5.1 标签预扫与 `phi` 预留

`z_label(T)` 可能在后向边到达前就已打开块，所以不能在 `airZLabel` 处才数前驱。
在 `FuncGen` 的 zfn 初始化/预扫阶段扫描 flat main body，建立每个 label id 的：

- 声明的 AIR 类型 `T`，以及 `has_value = T.isFnOrHasRuntimeBitsIgnoreComptime(zcu)`
  （与 `lowerBlock`/`airBr` 同一谓词；只有 `has_value` 的 label 需要 LLVM `phi`）；
- 进入 `has_value` label 的 `z_br` 入边静态计数；`has_value=false` 的
  void/零宽 label 不建 phi，仍沿用动态 `incoming` 记账。

基础范围内所有 label 只由 `z_br` 或 `z_cond_br`/`z_switch_br` 进入；
`z_cond_br`/`z_switch_br` 目标必须精确为 `T=void` label（预扫/防御检查拒绝零宽、`noreturn`、
有运行期位的非 void 目标；这不是 `has_value=false` 的等价条件）。
因此每个 `has_value` label 的 `incoming` 就是指向它的 `z_br` 静态条数；每条 `z_br` 恰好生成一条
LLVM `br`（同一 LLVM 基本块不会发两个 terminator）。若未来把带参边扩展到 `z_cond_br`/
`z_switch_br`，必须把 switch 降级拆分出的 range/间接边计入，不能直接复用这个简单计数。

`getZLabelBlock(id)` 首次创建 LLVM 块时，对 `has_value` label 用预扫得到的 `incoming` 创建块
（`wip.block(incoming, "ZLabel")`）；非 `has_value` label 保持现有动态 `incoming += 1` 记账。
`airZLabel` 遇到 `has_value` label 时：

1. 取当前块（已按预扫 `incoming > 0` 建好）；
2. 在 cursor 处创建 `WipPhi` 并保存待完成记录（**先于任何块首 marker**）；
3. 再发 cold assume / coverage point 等 marker，保证 LLVM 块首是 `phi`。

`airZLabel` 遇到非 `has_value` label（void/零宽）时只切换 cursor 并照常发 marker，不建 phi。

`airZBr`：

- 对 `has_value` 目标：`resolveInst` 解析 `pl_op.operand`（常量 ref 或指令均已解析；by-ref 聚合
  resolve 为指针）；记录 `(当前 LLVM 块, resolved value)` 到该 label 的 pending incoming 列表；
  调用 `wip.br(bb)`（`branches` 自增，不再对该 label 额外 `incoming += 1`）。
- 对非 `has_value` 目标（void/零宽）：不解析分支实参，仍要求 AIR 层面已校验其类型恰为目标
  `T`（void 为 `.void_value`，零宽为其唯一值常量/ref）；`incoming += 1` 后 `wip.br(bb)`。

### 5.2 延迟完成

`WipFunction.phi`/`WipPhi.finish` 已经支持“先占位、后回填”：`phiTag` 按
`cursor.block.incoming` 预留 `incoming*2` 个 extra 词并记录 `Instruction.Phi` 偏移，
`finish` 通过 `extraDataTrail` 在预留位置写入 values/blocks；`WipFunction.finish` 用同一个
`block.incoming` 解码并断言 `incoming == branches`。因此 `FuncGen` 只需：

- 在 `FuncGen` 中保存每个 `has_value` label 的 `WipPhi` 与 pending `(value, block)` 列表；
- 在 `genBody` 完成、调用 `fg.wip.finish()` **之前**，统一对每个 `has_value` label 调
  `WipPhi.finish(vals, blocks, &fg.wip)`，并断言 incoming 数与预扫计数相同；
- 保留 `WipFunction.finish` 的 `incoming == branches` 断言作为最终防空（失败是 lowering
  契约破裂，沿用 `std.debug.panic` 的 z contract violation 风格或转为显式检查）。

无需修改 `lib/std/zig/llvm/Builder.zig`；如果后续发现预留 extra 的偏移在更多 append 后
需要封装，可以在 Builder 增加显式 `phiReserve/phiFinish` API，但当前 `phi` + 延迟
`finish` 已具备语义。

### 5.3 类型与 marker 规则

- LLVM phi 类型沿用 `lowerBlock`：`has_value` label 的 `inst_ty` 为 `@"fn"` 或
  `isByRef(inst_ty, zcu)` 时取 `.ptr`，否则取 `o.lowerType(pt, inst_ty)`；`finish` 前检查每个
  incoming value 类型与 phi 类型一致（`WipPhi.finish` 自身也有断言）。
- void/零宽 label 的 `has_value` 为假，不建 phi、不建 pending 表；无 incoming 的源 `.block`
  物化 label 必须在校验阶段被拒绝，不能到后端触发 `phiTag` 的 `assert(incoming > 0)`。
- `cold_z_labels`/`coverage_z_labels` 的消费保持在 `airZLabel`，但必须在创建 phi 之后；
  marker 的 per-occurrence 目标唯一性约束不变。
- `has_value` label 定义的块参数值在 `FuncGen.resolveInst` 缓存/映射中表现为该标签块首 phi 的
  `Value`；非 `has_value`（零宽/void）label 不写该表，若零宽读者引用 label index，
  `resolveInst` 走现有 one-possible-value 路径返回常量；`z_br` 的分支实参在 branch 点求值，
  回边也不要求 AIR 前向引用。
- `airZCondBr`/`airZSwitchBr` 的目标必须精确为 `T=void` label；若目标是零宽（如 `Empty`）、
  `noreturn` 或有运行期位类型，按 lowering contract violation 响亮报错（不能按 `!has_value` 放行）。

## 6. 校验、拒绝与错误归属

AIR 层先校验，LLVM verifier 只作最后防线：

1. **label 唯一性与目标存在**：沿用 `EmittedBody.scanBlocks` 的重复 id 拒绝与
   `appendBranchTarget` 的缺目标拒绝；新增检查 dbg/ref 引用的 label 在函数内可达/存在。
2. **分支实参与目标类型一致**：遍历发射体建立 `label id -> z_label` 映射，检查每条 `z_br`：
   - 目标存在且是 `z_label`；
   - `typeOf(operand) == typeOfIndex(target)` 精确相等；`T=void` 时只接受 `.void_value`，
     零宽 `T` 时接受该类型的唯一值常量/ref，有运行期位/fn 的 `T` 时接受同类型常量或指令 ref；
   - 所有 `z_br` 都统一携带 operand，不存在“无参 z_br”形态；
   - `z_cond_br`/`z_switch_br` 的 target 在基础范围内必须精确为 `T=void` label（零宽/`noreturn`/
     有运行期位均拒绝），且它们不携带分支实参；
   - 拒绝重复的 `z_br` 边来自同一基本块 / 无标签的直落边（结合显式 fallthrough 契约）。
3. **无非法 fallthrough**：每个非首指令前的 label 前驱必须是显式 terminator；任何 label
   不允许由隐式直落进入（校验器在 scanBlocks 后检查前一条是否为 terminator / 是否
   是受支持的 branch）；`EmittedBody.collectBodyTargets` 的 `fallthrough_block` 分支按
   fallthrough 契约退役/改为拒绝，不再把直落当作入边。
4. **物化源块的 `z_label(T)` 有入边**：除 `noreturn` 容器外，源 `.block` 物化出的
   `z_label(T)` 至少有一条 `z_br` 入边；无前驱拒绝。Sema 探针（2026-12-18，raw AIR 在
   lowering 前）确认：`const x: void = b: { break :b {}; };` 的 `.block` 被 Sema 完全消掉；
   零宽结果（如 `Empty`）保留 `.block(Empty)`，其 `.br` 带 `<Empty, .{}>` 常量，
   物化为 `z_label(Empty)` + `z_br(label, <Empty,.{}>)`，保留 T 而不规范化；
   `unreachable` 或 comptime-false break 的值块折叠为 void/常量/无 block，没有观察结果类型有
   运行期位的 `.block` 无 incoming 的形状。校验器保留“物化 `z_label` 无入边拒绝”作为防御。
5. **分支实参支配 branch 点**：用 `EmittedBody.checkVisibility`/dominator 互问检查 `z_br`
   operand 的定义在 branch 所在块支配或在同块更早；分支实参不是 label 处的使用。
6. **错误归属**：label/边形状来自 pass 自己的 lowering，不是用户可改的形状时按
   `internal.check.emitted_body`（可带回的 `check*` 失败）报告；若 pass 物化阶段发现
   Sema 给的结构化 AIR 自身不满足（例如值容器无 break 边），按既有 decode/check 分桶
   选择 `internal.decode.air` 或 `internal.check`，并补单测固定。LLVM 后端的防御断言
   只用于“lowering 已违约仍到达后端”的不可带回路径，沿用现有 z contract violation 风格。

建议为校验器增加合成 AIR/发射体单测（不必全部依赖源码构造），覆盖：缺目标、重复 label、
void label 收到非 `.void_value`、零宽 label 收到错误类型常量、运行期位 label 缺少 operand、
类型不匹配、无入边、fallthrough 进入 label、`z_cond_br`/`z_switch_br` 指向非 void label、
operand 不支配 branch。源码层同时保留现有的正向/反向集成用例。

## 7. 实施顺序、验证与同步面

建议分可独立提交的步骤落地，每步都可构建并跑定向集：

1. **显式 fallthrough 契约（先决项）**：按 `docs/open-issues.md` 的独立条目把 Emitter
   的隐式 `airZLabel` 补边改成显式 `z_br`，断言 label 前必须是 terminator；退役
   `collectBodyTargets` 的 fallthrough 分支。它先落地后，块参数的入边集合才是完整的显式
   分支集合。此步不改源 block 的结果语义，现有完整矩阵应保持绿。
2. **AIR schema 与 LLVM 后端支持（可先不启用值）**：实现 `z_label(ty)`、
   `z_br` 的 `pl_op` 值操作数、类型/打印/schema/走查/校验骨架；LLVM `FuncGen` 预扫、
   `WipPhi` 延迟完成、`phi` 前 marker 顺序；先让所有现有 void label / void `z_br` 继续通过
   完整 `run-tests`/`run-reject`/`run-unit`/`gates`，并加合成单测覆盖延迟 phi 与回边 shape。
3. **lowering 基础块参数**：`BlockParams` 物化与重指、发射序/图 join 节点、
   `SpillAnalysis`/`SlotLoads`/`Storage`/`PlacementAudit` 的 block-param 账目、
   `PointerFlow` `.br` 目标映射、`Emitter.emitChild/emitBr`、移除 `value_container` 路径；
   同步事件、门、语料与文档。
4. **独立消费者**：`stack params merge_label` 与 `loop-switch head` 分别提交，只使用本节
   能力；不把它们的删除项混入基础提交。

建议验收用例与钉例：

- `zfn-value-container-*` 改名为块参数用例并保留值断言，覆盖：
  - 同段两读：IR 中 join 为 LLVM `phi`，没有容器 alloca/容器 store/容器 load；
    `block-param-placement total=1 direct=1 frame=0`，无 `block-param-load`；
  - 跨 `@yield`/zcall 的读：label 后出现帧槽 spill store，读者按 `SlotLoads` 分组 load，
    `frame=1`，`block-param-load` 计数与 IR 对账；
  - 两臂 `if`/switch break、循环外 break、嵌套 block、`dbg_inline_block`、零宽块参数；
  - by-ref 聚合块参数：LLVM 为指针 `phi`，incoming 全部同指针类型；
  - 多个 `zcall` 结果汇入同一块参数、指针经块参数值跨挂起（延伸
    `tests/alloc-br-block-result.zig` 与 `tests/block-multi-zcall-result.zig`）；
  - cleanup reader 经块参数跨挂起（延伸 `cancel-cleanup-value-container-*`）；
  - 零宽/void 块参数保留原类型 `T`（零宽 `z_br` 带唯一值实参、void 带 `.void_value`），
    LLVM 不建 phi/槽；零宽读者若存在由 one-possible-value 路径解析；并补
    `const x: void = b: { break :b {}; };`（Sema 消块）与 `Empty` 零宽块（Sema 保留并带常量）
    两种探针转正或单测固定。
- 校验单测覆盖 §6 的非法形状；`EmittedBody`/`AirChecks`/`Operands`/`EmissionOrder`/
  `SuspensionGraph` 新增纯逻辑单测固定 join 节点位置、分支实参计数与同 block label 可见性。
- LLVM 回边 phi：基础源码形状可能不直接产生回边的块参数（循环携带不在范围），用合成的
  flat AIR/发射体单测或后续 loop-switch 消费者 pin 住“backedge 晚于 label 仍完成 `phi`”
  与 `marker` 顺序；不要只测前向边。
- 模式：Debug 全量；目标块参数用例补一次 `-OReleaseFast`/`-OReleaseSmall` 定向验证
  （by-ref、跨挂起 spill、指针流）。

建议同步门与新增/修改文件（实现会话按此验收）：

- `Air.zig`（`z_label` 类型返回、`z_br` 文档）、`Air/types_resolved.zig`、`Air/print.zig`；
  `InstSchema.zig`（`pl_op_z_br`）、`InstView.zig`、`Operands.zig`、`AirWriter.zig`、
  `InstWriter.zig`（原地刷新 label id 与类型载荷）、`TagSets.zig`（block-param 分类）、
  `AirChecks.zig`；
- 新增 `BlockParams.zig`（物化、container→label 映射、label id 同步）并登记到
  `src/z_lowering.zig` test 块与 `docs/maintenance.md` §1.0；
- `EmissionOrder.zig`、`SuspensionGraph.zig`、`SpillAnalysis.zig`、`SpillRecord.zig`、
  `Storage.zig`、`SlotLoads.zig`、`FrameLayout.zig`、`PlacementAudit.zig`、
  `CallSites.zig`、`ValueRequests.zig`、`Plan.zig`、`Session.zig`、`BodyPrologue.zig`、
  `Emitter.zig`、`EmittedBody.zig`、`PointerFlow.zig`、`FrameSignature.zig`；
- `src/codegen/llvm.zig`（预扫、`has_value`/phi/marker 顺序）；
- 门/脚本：`check-air-data-lockstep.py`、`check-walk-lockstep.py`、
  `check-tag-placement.py`、`check-suspension-graph-arms.py`、`check-role-coverage.py`
  与 `role-coverage-allowlist.txt`、`check-log-schema.py`、`check-placement-reach.py`、
  `check-live-across-suspend-reach.py`、`check-register-value-load.py`、以
  `check-block-param-load.py` 替换 `check-value-container-load.py`、`work/gates/sweep/`
  牙齿与 `case-names.txt`、`work/gates.sh`；
- 活跃文档：`docs/maintenance.md`、`docs/glossary.md`、`docs/failure-handling.md`、
  `docs/perf-baseline.md`、`docs/z-spec.md` 中涉及 z_label/z_br 工程表示与日志的段落；
- `tests-probe`/`tests-reject` 不需要新增用户可见拒绝（这是编译器内部表示能力，不改变
  语言语义），但内部校验单测要覆盖非法 AIR/发射形状。

## 8. 取舍与未采用方向

- **`z_label(T)` 自身定义 vs 独立 `z_block_param(T)`**：前者少一条指令/tag 和一对
  生命周期，label 就是 LLVM 基本块与 `phi` 的同一入口；后者让 `z_label` 保持纯标记、
  值定义更接近普通指令，但每个 `z_label(T)` join 多一条指令，发射器必须维持“label 与
  block_param 相邻/顺序固定”的新不变量，marker/phi 顺序还要额外看后一条指令，且放置分类
  仍需给 `z_block_param` 单独身份。当前范围只有单块参数，选前者；若将来要支持一个 label
  多个块参数，独立 `z_block_param` 序列更自然，届时可重开。
- **`z_br` 的 `pl_op` vs `ty_pl` 加 extra Ref**：前者复用现有 `operand` 走查与
  `pl_op` schema 形态，后者避免改 DataForm/文档但要在 extra 增加 Ref 位置并扩展
  `ty_pl_z_br` 的扫描与 lockstep 约定。推荐前者；若希望减少 schema/文档改动，后者是
  等价的备选，但同样必须让 `Operands.walk` 看见分支实参。
- **预物化 label + 重指读者 vs 继续用容器指令作为值定义 ref**：后者不用重写读者，
  但容器指令在发射体里不存在、位置在 child body 之前，无法作为真实 def 参与
  dominance/spill/`UsersIndex`，只能继续为容器写专门分析；这与“块参数是普通值 ref”
  的目标相反。预物化多一次重指与 rebuild label id 同步，换来实现统一且可测量。
- **独立 block-param 事件/来源 vs 并入 register-value**：独立账目保留旧
  `value-container-placement` 的观测能力，且不改变 `register-value-placement` 语义；
  代价是新增事件、帧来源和若干门的同步。并入 register-value 改动更少，但事件分母被
  phi/label 稀释，且所有既有精确 pin 都会被无关改写；建议独立，必要时可作为后续简化。
- **保留 `value_container` 一小段时间双轨**：可以在 schema/后端先落、lowering 后落时
  暂时保留旧路径，但基础功能一开就必须让 `br` 只能选一种块参数交付方式，避免同一容器同时走
  槽和块参数导致双重写/读。建议在基础提交中一次性退役旧路径，不在主干长期双轨。
- **成本预期**：同段 merge 从 entry-zone alloca + store + load 变为无 AIR 槽、LLVM 侧
  一个 `phi`；跨挂起 merge 从容器帧槽（每次投递 store + 读者 load）变为 label 定义处
  一次 spill store + 读者分组 load，动态次数与旧 `frame` 容器路径相当或更少（省掉
  entry-zone alloca / 投递侧多次 store）。LLVM Release 优化器可能把部分小 phi 槽进一步
  消除，但 Debug/ReleaseSmall 的 pre-opt IR 仍应看到显式的 label 定义与 spill store。
- **风险**：新增 AIR 定义形态会牵动 `TagSets`/`InstSchema`/`Operands`/`EmittedBody`/
  `PointerFlow`/`PlacementAudit`/日志门与 sweep 牙齿；join 节点加入 `EmissionOrder` 与
  `SuspensionGraph` 后，`assertGraphEdges` 的边压缩与 `OriginMarks` 是最容易漏的耦合点；
  spawn 重建时 label id 同步与 spill 槽号稳定性必须用 `FrameSignature` 与定向用例兜住；
  debug record 重指与 `homeValueRecord` 的 label 识别需专门回归。

## 9. 需要重点过目的问题（含我的意见）

以下四项已由用户于 2026-12-18 确认，作为实施依据：

1. **采用 `z_label(T)` 自身定义块参数，不新增 `z_block_param(T)`。**（已确认）
   块参数的 AIR 值定义点就是 `z_label` 指令的 index；`payload.id` 仍只是分支目标 id。
2. **`z_br` 改为 `pl_op` 携带分支实参。**（已确认）
3. **块参数独立记账：`block-param-placement`/`block-param-load` + `FrameSlotSource.block_param`，不并入 `register-value`。**（已确认）
4. **先落显式 fallthrough 契约作为前置提交。**（已确认）

以下细节建议在实施前/实施中确认：

5. **预物化 label 后，源 AIR 中容器的值读者全部重指到 label（包含 debug record）；`CallSite`
   不保存实参 ref 或 `callee_ref` 副本，emitter 发射站点时从 live AIR 读取，所以没有副本重指面。**
   我的意见：按此实现，并把 `BlockParams` 做成 session 持久表、每次 `LabelTables.build` 后同步
   label id；spawn 展开后 label 编号刷新与 `PointerFlow` `.br` 的 derive 第二目标一体处理。
6. **无入边的物化 `z_label(T)`/无读者 unreachable 形状如何处理？（已用探针确认）**
   探针结论（2026-12-18，raw AIR）：`const x: void = b: { break :b {}; };` 的 `.block` 被 Sema
   消掉；零宽 `Empty` 块保留 `.block(Empty)` 且 `.br` 带唯一值常量，物化为
   `z_label(Empty)` + 带常量实参的 `z_br`（T 原样保留，不规范化）；
   `unreachable`/comptime-false break 的值块折叠为 void/常量/无 block，没有运行期位块无
   incoming 的形状。我的意见：物化阶段对除 `noreturn` 外的源容器 1:1 创建 `z_label(T)` 并重指
   读者；校验器保留“物化 `z_label` 无入边拒绝”作为防御，LLVM 只为 `has_value` label 建 phi。
7. **是否同意 `block-param-placement` 用 `direct` 而不是沿用 `stack` 作为无槽档名？**
   我的意见：用 `direct`。块参数无槽时就是块参数值直接给读者（与 call-result 委托/
   register-value 的 direct 同义），旧容器的 `stack` 是 entry-zone 槽，已不存在。
8. **LLVM 后端 `phi` 延迟完成是否接受不修改 `Builder.zig`、直接复用
   `WipPhi.finish`？**
   我的意见：接受；它已经预留 extra 位置，延迟写入安全。若实现中发现 `WipFunction.finish`
   的 `incoming == branches` 需要更明确的 lowering 契约报错，可在 `FuncGen` 层补检查，
   把 Builder API 变更留作最后手段。

## 10. 后续独立消费者要点

- **stack params merge_label**：`FlatBody.zcall_stack_params_alloc` 保存共享 `StackParams` alloca（由 `BodyPrologue.emitEntryStorage` 发射）；
  `params_slot_alloc` 与其 alloca 已删除。`emitChildCall` 的非空 stack tuple
  setup 路径改为创建带 `?*const anyopaque` 类型的 merge `z_label`，setup `z_br(merge,
  tuple_opt)`，resume 路径 `z_br(merge, null_opt_const_anyopaque_ref)`，merge label 定义的块参数值
  直接作为 call 的 `params_arg`；两条 store 与 merge 处 load 删除。空 tuple 路径不变。
  需要同步 `CallSites.stackParamsSummary`、`BodyPrologue.emitEntryStorage`、`FrameSignature` 的 off-frame 检查、
  `param-stack`/placement 门与 stack-param 讨论档。
- **loop-switch head**：`emitSwitch` 的 loop-switch head 由 `z_label(T)` 定义块参数，
  初入边用带分支实参的 `z_br(head, initial_operand)`（在显式 fallthrough 契约下不能直落），
  `emitSwitchDispatch` 用 `z_br(head, next_operand)`；删除 `loop_switch_stack` 的 head
  store/load 与 dispatch store，head 的块参数值直接作为 `z_switch_br` 的操作数。零宽/
  折叠 switch 不建参数不建槽；source `operand_alloc` 仍保留；同步 `loop-switch-*` 事件、
  placement 门与语料。该形状天然提供后向边回到 `z_label(T)` 的 LLVM phi 验证面。

## 11. 显式 fallthrough 契约落地记录与待确认项

> 状态：先决项已落地并纳入当前实现；基础块参数（`z_label(T)`/`z_br(label, arg)` 与
> `value_container` 退役）仍待用户授权后开工。本节记录已落地的不变量、实施中的取舍与需要
> 用户过目的点；完整的语义方案仍以 §1–§10 与 `docs/z-spec.md` 为准。

### 11.1 当前不变量

- **发射器每个 label 前必须是显式 terminator。** `Emitter.emitLabel` 在追加 `z_label` 前断言上一条
  已发指令满足 `TagSets.isFlatTerminator`（flat body 允许的六种：`z_br`/`z_cond_br`/`z_switch_br`/
  `ret`/`trap`/`unreach`；源码返回的 `ret_safe`/`ret_load` 已由 `emitRet` 改写成显式 `z_br(done_label)`，
  若残留则由 `checkExitPair` 以 `exit_pair` 拒绝，不进入 flat terminator 集合）；
  原先隐式落入的六处直落点都补了显式 `z_br`：
  1. `emitChild` 进入 `.block`/`.loop`/`.dbg_inline_block` 子体入口；
  2. `emitSwitch` 的 loop-switch `head_label` 首次进入（有/无 slot 两条路径）；
  3. `emitChildCall` 无 stack params 的 setup -> `continuation_label`；
  4. `emitChildCall` 有 stack params 的 resume 路径 `null_store` -> `merge_label`；
  5. `emitTryArm` 的 `try_join` -> `cont` 相邻 label；
  6. `emitBody` 的子体/主 body 末尾 -> join 或 `done_label`（主 body 无 join 时也显式进入 done）。
- **提交门形状检查。** `EmittedBody.assertFlatBlockShape` 在 `EmittedBody.check` 里检查每个 flat block
  以 terminator 结束、块内 terminator 之后没有下一条指令（因此不允许相邻 label）；违规是 pass 自身
  不变量破裂，走 `abortCompilation`，不新增 `Failure.EmittedBodyViolation` token。`collectBodyTargets`
  删除 `fallthrough_block` 参数，块跑完没有 terminator 时直接 ICE；`checkVisibility` 与
  `assertGraphEdges` 的块边只来自显式转移。
- **后端断言。** `airZLabel` 不再在未终止块上补 `incoming += 1` 与 `br`，改为要求当前 LLVM 块已
  terminated，否则 panic 报 z lowering 契约破裂；所有 label 入边计数都只来自显式的
  `z_br`/`z_cond_br`/`z_switch_br`。
- **`genBody` 的续行规则。** 退役 `hasZLabelFollower` 及其 follower panic；12 个 no-return 臂改为
  `if (self.isFlatMainBody(body)) continue; return;`（`isFlatMainBody` 的定义同时检查 `is_zfn` 与
  `Air.getMainBody()` 的 body 身份），最后 terminator 之后循环正常退出时显式 `return`（原先函数尾部
  `unreachable` 只对普通函数成立）。`is_zfn` 与主 body 身份两个条件都不能省：普通函数的主 body 不是
  pass 的平坦布局，`Air.Legalize` 追加的嵌套 body 有 `is_zfn` 但不是主 body。
  `check-terminator-arms.py` 同步新调用形状，并拒绝旧函数名残留。

### 11.2 取舍与实现理由

- **容器入口分支归属容器节点。** 这里的“origin”是 Emitter 给每条已发 AIR 指令记的发射归属
  （`OriginMarks` 的 mark）：成员循环 `mark(inst)` 之后发出的指令都归属该 AIR 指令，标签/退出尾等
  合成位置用 `markFraming()`（无 origin）。`assertGraphEdges` 用它把发射体的真实转移配到
  `SuspensionGraph` 派生的边。以 parent body 中的 `.block` 为例，源图节点与边是
  `前一条 parent 成员 -> container(.block) -> child 首成员`：容器指令本身不复制进 flat body，
  以前没有显式指令，靠旧 fallthrough 扫描把 parent 直接连到 child，容器节点是“无 run、被压缩穿过”
  的透明节点。现在改发显式 `z_br(child_entry)`；如果把它记成 framing（无 origin），边检查会在
  `sourceNode == none` 处跳过它，而 `collectTargets` 仍要求 `parent -> child` 的见证，于是没有转移
  能证明这条边。把这条 `z_br` 留在当前容器的 `mark(inst)` 下（不插 `markFraming`），容器节点就有一条
  真实 run：块内先见证 `前一条 parent 成员 -> container`，终止 `z_br` 再见证 `container -> child
  首成员`，与图的两条边一一对应。收益是边检查仍坚持“图边必须由真实发射转移见证”；代价是
  `.block`/`.loop`/`.dbg_inline_block` 从无 run 变为有 run，`EmittedBody` 的压缩注释与
  `maintenance.md` 已同步。降低后的 try 容器仍无 run（它没有自己的 AIR 发射指令，边由 flag/payload
  替身节点承载）。
- **`try_join` -> `cont` 保留空 join label。** 补 `z_br(cont)` 而不删除 `try_join`：`try_join` 是源
  `try` 容器的计划 join，try body 的 break/fall-off 目标由它命名；删除需要改 plan 与图，收益只是省一个
  空块，留待块参数消费者若有实际形状需要再评估。
- **分支实参与零宽值推迟到基础块参数提交。** 当前 `z_br` 的 schema 仍是 `ty_pl` + 空操作数，六处
  显式分支都只写 `z_br(id)` 的 void 形式；基础块参数提交把 `z_label(T)`/`z_br(label, arg)` 改成
  `pl_op` 携带分支实参时，这些直落点必须按目标容器结果类型 `T` 传 `.void_value`（void）或唯一值常量
  （零宽），这在本次没有提前改 schema，以免在同一提交里混入两套形状。
- **`emitBody` 的末尾默认目标。** `emitBody(body_id != 0)` 仍以下一成员/调用者的 join 为目标，
  `emitBody(0)` 与 join 为 null 的 arm 统一显式 `z_br(done_label)`；这样退出尾部之前的最后一块总是
  已终止，`emitExitTail` 不需要再判断是否直落。

### 11.3 需要用户过目的点

1. **形状违规的失败通道**：`assertFlatBlockShape` 与 `emitLabel` 断言保持 `abortCompilation`（编译器
   内部不变量），不新增可回滚的 `emittedBody` violation/token。若希望这类形状也能以带 token 的
   `Failure` 回报并回滚，需要新增 violation 成员并同步 `failure-handling.md` 与 schema 门。
2. **容器入口归因**：接受 `.block`/`.loop`/`.dbg_inline_block` 在边检查中由“无 run 的压缩节点”变为
   “有入口 `z_br` run 的节点”吗？这保持图边与发射转移一一对应；替代方案是在 `assertGraphEdges`
   为无 run 容器的子体入口写专用见证，复杂且放松“用真实转移证明图边”的判据。
3. **零宽/void 分支实参的下一步衔接**：本次六处显式直落全部是当前 void `z_br(id)`。下一步改
   `z_label(T)`/`z_br(label, arg)` 时，我建议按方案同步把 `emitChild`/`emitBody` 的 join 目标类型
   接入分支实参（void 写 `.void_value`，零宽写唯一值常量），不在中间保留第二套无操作数写法；请确认
   这一步与基础块参数一起落。
4. **`genBody` 的续行谓词**：已按用户意见把 `is_zfn` 守卫收进 `isFlatMainBody(body)`，12 处调用
   与循环尾的正常返回都只问这一个谓词；门计数与文档同步。

### 11.4 验证读数（2026-12-19）

指纹 `4498fab1f9d9c1a626fe96ed031138c5334ae836f0e2242b9c8748ccb1a46982`：Debug 全量
`run-tests.sh` **862/862 PASS**、`run-reject.sh` **150/150 REJECT**、`run-unit.sh` **158/158 PASS**、
`gates.sh` **pass=65 red=0 skip=0**。Release 定向（`-OReleaseFast`/`-OReleaseSmall`）本轮未重跑，
不隐含通过。

## 12. 步骤 2 落地记录：AIR schema 与 LLVM 后端（2026-12-19）

> 状态：按 §7 步骤 2 落地了 `z_label(T)`/`z_br(label, branch arg)` 的 AIR 表示、schema/走查/打印、
> 提交门防御检查与 LLVM 预扫/延迟 phi 支持；当前发射器仍只发 void label 与 `.void_value`
> 分支，步骤 3 的 `BlockParams` 预物化与 `value_container` 退役尚未开始。以下记录实现取舍与
> 需要用户过目的点。

### 12.1 已落地形状

- **`z_label(T)`**：`ty_pl.ty` 存 `T`（当前发射器传 `.void_type`），`Air.typeOfIndex(.z_label)` 返回
  `ty_pl.ty.toType()`；`types_resolved` 检查类型 ref，`print` 打印类型 + id；`Operands` 的
  `DefinitionVisibility` 不再把同块较早 `z_label` 视为不可见值定义（它现在是普通块参数值定义）。
- **`z_br(label, arg)`**：schema 改为 `data_form = .pl_op`、`payload_form = .pl_op_z_br`；旧
  `ty_pl_z_br` payload form 退役。`pl_op.operand` 是分支实参，`pl_op.payload` 仍解码为
  `Air.ZBr{ id }`；`print` 打印 operand + id；`types_resolved` 与 `Operands` 走查 operand。
  `AirWriter.appendZLabel(label, ty)` 与 `appendZBr(label, operand)` 均无旧无参写法，现有六处
  显式直落点及 exit tail 调用同步传 `.void_type`/`.void_value`。
- **提交门防御**：`EmittedBody.checkFlatBranchArgs` 在 `assertFlatBlockShape` 后检查每条
  `z_br` 目标存在、分支实参类型与 `z_label(T)` 精确相等（void 只接受 `.void_value`），并检查
  `z_cond_br`/`z_switch_br` 的目标都是精确 void label。违规仍按内部形状不变量走
  `abortCompilation`，不新增 `Failure.EmittedBodyViolation` token；`InstSchema` 的
  `.pl_op_z_br` 同步进 `check-air-data-lockstep.py`。
- **LLVM 后端**：`FuncGen` 在 `is_zfn` 时于 `genBody` 前预扫 flat main body，建立
  `z_label_info: label id -> { T, has_value = T.isFnOrHasRuntimeBitsIgnoreComptime, incoming }`；
  值为 `z_br` 入边计数，同时防御性拒绝重复/缺失 label、`z_br` 类型不匹配、控制分裂指向非精确
  void label。`getZLabelBlock` 对 `has_value` label 以预扫 `incoming` 建块；`airZLabel` 在切换
  cursor 后、cold/coverage marker 前创建并记录 `WipPhi`，把 phi 值登记到 `func_inst_table`；
  `airZBr` 对 `has_value` 目标在分支点 `resolveInst(operand)` 并收集 `(value, predecessor block)`，
  不重复 `incoming += 1`；`finishZLabelPhis` 在 `wip.finish()` 前统一 `WipPhi.finish`。未改动
  `Builder.zig`，沿用其已预留的 phi extra 位置与 `incoming == branches` 断言。
- **控制边防御**：`airZCondBr`/`airZSwitchBr` 通过 `getZControlLabelBlock` 取目标，若目标为
  value-carrying/非精确 void label 则 panic；void/零宽 label 仍不建 phi，沿用原有动态 incoming
  记账。

### 12.2 实施取舍与待过目点

1. **`z_br` 的 payload form 直接改名 `.pl_op_z_br`**：没有保留 `.ty_pl_z_br` 兼容别名，避免两套
   schema/解码路径；所有现有调用者立即切到 `pl_op` + `.void_value`。若希望保留旧枚举名作为
   过渡别名，会增加 gate/走查的重复分支，不建议。
2. **校验通道继续用 `abortCompilation`**：分支实参类型/目标缺失/控制目标非 void 都是本 pass
   自己发射体的不变量破裂，沿用 §11.3 的确认（不新增可回滚 `Failure` token）。后续步骤 3
   如需把“无前驱的物化 join label”做成可回滚拒绝，需要在 `Failure`/schema 门中另立条目，当前
   不在步骤 2 里新增。
3. **步骤 2 暂不检查“每个物化 `z_label(T)` 至少一条入边”**：现有发射器所有 label 均有显式
   前驱，但 `noreturn`/void 旧形状与后续预物化 join 的边界要在步骤 3 与 `BlockParams` 一起钉住；
   若现在把所有 label 的无入边都升级为硬 abort，可能把合法的空 join/exit tail 形状提前拒掉。
   步骤 3 应在 `BlockParams` 记录“属于哪个源容器”后只对物化 join 强制有入边（或确认所有 label
   均适用）。
4. **延迟 phi 尚无源码层端到端用例**：步骤 2 的发射器仍只产生 void label，`has_value` 分支
   只能由步骤 3 的块参数生产者首先触发；因此本轮 862/150/158/65 只验证 void label 路径与
   AIR/schema/走查/打印/防御检查。步骤 3 必须补：前向边 + 后向边/loop 回边的非 void `z_label(T)`、
   零宽（不建 phi）、by-ref（指针 phi）、跨挂起 spill 的 IR 与 displacement/load 断言；若希望
   在步骤 3 前先单独要一个合成后端单测，可另行批准（当前未在 `Builder.zig`/测试 harness 中
   增加 LLVM 级单测）。
5. **`z_label(T)` 定义可见性**：按“块参数定义在 label 处、读者在 label 之后”删除同块 label
   不可见特例；因此同块 `z_label` 后读者现在按普通前序定义可见，跨块仍要求支配。若将来要禁止
   同块 label 前读者，应在 AIR 校验层单独拒绝而不是复用 `DefinitionVisibility` 的旧特例。

### 12.3 验证读数（2026-12-19）

指纹 `967c218c8941a092f561b7581e350916885010c08c1b3188e6ea1357051d561a`：Debug 全量
`run-tests.sh` **862/862 PASS**、`run-reject.sh` **150/150 REJECT**、`run-unit.sh` **158/158 PASS**、
`gates.sh` **pass=65 red=0 skip=0**。Release 定向（`-OReleaseFast`/`-OReleaseSmall`）本轮未重跑，
不隐含通过。步骤 3 落地后补测的块参数端到端矩阵另记。

## 13. 步骤 3 落地记录：`BlockParams` 物化与 `value_container` 退役（2026-12-19）

> 状态：按 §7 步骤 3 落地了 `BlockParams` 预物化与重指、join 节点进入发射序/挂起图、
> block-param 独立放置/load 账目、`value_container` 整体退役、LLVM 无改动复用步骤 2 的预扫/延迟
> phi、测试与门从 value-container 更名改写。剩余独立消费者（stack params merge_label、loop-switch
> head）未动。以下记录实施取舍、验证读数与需要用户过目的点。

### 13.1 已落地形状

- **`BlockParams.zig`**：`Plan` 持有 `BlockParams` 表，跨越 spawn rebuild 保留；`Plan.prepareEmission`
  在开头调用 `materialize`（初始构建传入 `CallSites.stackParamMergeSites()`，rebuild 传 `null`）：对 `.block`/`.loop`/
  `.dbg_inline_block` 中结果类型不是 `noreturn` 的容器追加 `z_label(T)`（`ty` 原样保留，含 void/
  零宽），`id = plan.label_tables.join_label_of[container]`；`Operands.walk(.replace)` 把容器值读者重指到 label，
  结构字段 `br.block_inst` 不改；`CallSite` 不缓存实参 ref/`callee_ref`，emitter 发射站点时
  经 `loadLiveOperands` 从 live inner `.call` 读取。rebuild 时 `Plan.prepareEmission` 再物化新容器（spawn 状态分支的
  void `.block`）并从新 plan 刷新全部 label id（`InstWriter.setZLabelId`）；`label_by_id` 映射随
  刷新重建，供 Emitter 与 fallthrough 查类型。
- **发射序与挂起图**：`EmissionOrder.recordBody` 在 `.block`/`.dbg_inline_block`/`.loop` 子体记录后
  把物化 label 记为 parent body 的下一成员（`container -> join -> next`），并把 label 登记到
  `stand_in_body_of` 使 `bodyOfInst` 回答 parent body；`SuspensionGraph` 不需新增 arm，label 走默认
  fallthrough，容器→child→join 的边自然成立。无结果的 noreturn 容器（`.loop`、`.block(noreturn)`）
  不物化、也不发射 synthetic join label；`Emitter.emitBody` 在它们后直接 return，避免把 runtime join
  当成可直落目标（修正了 catch/zfor 中嵌套 noreturn block 作为 last member 的形状）。
- **Emitter**：物化 label 通过 `emitMaterializedLabel` 以自身 origin mark 铺下（join 是真实图节点），
  随后铺 `emitSpills` 登记的 store；`emitBr` 直接 `appendZBr(join_id, br_data.operand)`；
  `emitBody` fallthrough 用 `BlockParams.fallthroughArg`：合成/void label 写 `.void_value`，零宽 label
  写 `TypeFacts.singleValueRef` 的唯一值常量，runtime-bit label 的隐式直落作为内部形状违约
  `abortCompilation`。零宽/void `z_label` 读者不重写，LLVM 后端沿用 `Air.value` 的 one-possible-value
  路径解析。
- **放置与账目**：`SpillRecord` 保留 `defs`（全部 spill，槽号顺序）并增加 `register_defs`/
  `block_param_defs`、`block_param_count/bytes`；`SpillAnalysis` 把有运行期位的 `z_label` 计入独立
  block-param 分母，并把 spill 的 label 同时追加到两列表；`SpillRecord.defs` 的每项是带 `DefSource` 的 `Def`。`Storage.build` 的 spill 布局段按请求选择 `FrameSlotSource.block_param` 或 `.register_value`。`PlacementAudit.Placements.PlacementCounts.blockParam` 报
  `block-param-placement: func= total= direct= frame= direct_bytes= frame_bytes=`（无 stack），
  `registerValue` 只统计 `register_defs`。`BodyPrologue.emitSpills` 对 block_param 用
  `LiveAcrossSuspendKind.block_param` 并报 `block-param-load`（字段与 register-value-load 相同）。
  `EmissionOrder`/`Storage`/`SlotLoads`/`BodyPrologue`/`Storage` 的 `value_container*` 专用表、
  投递模型、`serveSlotReads`、`serveValueContainerReads` 与 `SlotWrite.deliveries` 全部删除；
  `FrameSlotSource.value_container` 改为 `block_param`；`InstLoc` 的 body-host 辅助函数更名为
  `singleBodyHost`/`writeSingleBody`，避免残留值容器命名。
- **PointerFlow**：`.br` 的 derive 目标从容器指令改为 `BlockParams.labelOfContainer(container)`；
  `z_br` 是 lowering 发射产物，不在分析输入；源 `.br` 仍分类为 derive 而不是 escape。
- **校验**：`EmittedBody.checkFlatBranchArgs` 检查物化 label 在发射体存在且有至少一条入边（除
  `noreturn` 外不物化）；分支实参精确类型与控制分支精确 void 检查沿用步骤 2。`assertAppendedStackUse`
  放行 pass 追加的 `z_br` 的 branch operand（源 `.br` 节点已按 derive 跟踪），其余 appended tag 仍
  只允许 store 的地址值形态。容器 `noreturn` 跳过 synthetic join，其 child 以终止符收尾。
- **FrameSignature**：spawn 展开后 rebuild 可能追加 new expansion void block 的物化 label；只放行
  `BlockParams.isLabel` 且类型无运行期位的 appended label，有运行期位则 abort（frame 未为该槽预留）。
- **测试与门**：`tests/zfn-value-container-*`/`cancel-cleanup-value-container-*`/`value-container-placement`
  更名为 block-param 名称并改写注释；新增 `tests/zfn-block-param-loop-carried.zig` 以命中
  `live-across-suspend kind=block_param`；`check-value-container-load.py` 替换为
  `check-block-param-load.py`（九例：事件 total/direct/frame/bytes 与 IR 的 phi、spill store、slot load
  数与每个 load 的读者数），`work/gates.sh` 门名改为 `block-param-load`；`check-placement-reach.py`
  改读 `block-param-placement`（direct/frame 两档）；`check-live-across-suspend-reach.py` kind 改为
  `block_param` 并加入新 pin；`check-log-schema.py` 事件表替换；`cases_ir_pins.py` 六颗牙齿改为
  block-param 的 phi/帧槽 load/锚点/cleanup 变体。

### 13.2 实施取舍与需用户过目的点

1. **物化时机与 rebuild 新增容器**：首次物化放在 `LoweredTry.lower` 后（按 §4.1），由
   `Plan.prepareEmission` 开头调用（初始传 `CallSites.stackParamMergeSites()`，rebuild 传 `null`）；
   `Plan.build` 保持纯扫描；rebuild 时 `Plan.prepareEmission`
   物化 expansion 新增的 void `.block` 并刷新全部 id。`FrameSignature` 单独放行无运行期位的新
   label；若将来 expansion 新增有运行期位的容器，会由该检查 abort。请确认接受此边界，或以
   `TaskSpawn` 显式生成其块参数材料替代。
2. **noreturn 容器跳过 synthetic join label**：在实现中，catch/zfor 的 cond_br arm 常以
   `.block(noreturn)` 作为 last member；旧 emitter 依赖 synthetic join + 隐式 void fallthrough 终止
   死块。块参数化后 runtime join 不能收 `.void_value`，因此改为 noreturn 容器不发射 join label、
   `emitBody` 在该成员后直接 return。该选择删除了不可达的 synthetic label 块，但意味着
   `plan.label_tables.join_label_of` 中 noreturn 容器的 label id 不再出现在 flat body；请过目是否接受（当前
   测试与 `checkFlatBranchArgs` 均只要求物化 label 有入边）。
3. **`assertAppendedStackUse` 的 `z_br` 例外**：pass 追加的 `z_br` 可携带栈局部地址作为 branch
   argument（`alloc-br-block-result` 等）；源 `.br` 已在 `PointerFlow` 的 derive 闭包中分类，而
   `z_br` 只是同一控制边的最终拼写，不读内存。这是对“所有 appended 指令只允许 store 地址值”判据的
   一个新例外；若希望更严格，可在图中给追加 `z_br` 也建节点/校验，但会增加 OriginMarks 与批处理
   成本。请确认接受。
4. **零宽/void 块参数读者不重写**：依赖 LLVM 后端 `resolveInst` 走 `Air.value(...).onePossibleValue`
   返回唯一值；AIR 层只保证 branch arg 类型精确相等、label 无 phi。已有的 `zst-block-value` 等
   零宽用例和全部 863 tests 通过。若希望 AIR 层显式把读者重指唯一值常量（像 zcall zero-width
   那样），需要新增 block-param zero-width 服务阶段并会改变 AIR/IR 形状；当前按设计 §4.4
   “`serveZeroWidthReads` 只服务 z_yield/z_call”保留后端解析。
5. **独立 block-param 账目与命名**：保留 `block-param-placement`/`block-param-load` 与
   `FrameSlotSource.block_param`，不并入 register-value；`PlacementAudit` 聚合仍为七类事件，顺序
   保持 `block-param` 在原 `value-container` 位置。测试/门全部更名，但 docs 历史讨论（如
   `perf-baseline.md`）保留旧事件名作为历史读数；活跃文档已改为 block-param。请确认无需保留
   `value-container-*` 旧门别名。
6. **未新增后向边合成单测**：基础源码形状不产生指向 value-carrying block label 的回边（loop
   backedge 目标是 void loop head）；步骤 2 的 LLVM 预扫/延迟 phi 仍未由合成 AIR 单测直接覆盖，
   新 `zfn-block-param-loop-carried` 只覆盖 block-param 跨挂起 spill 与 `live-across-suspend
   kind=block_param`。按讨论 §7 的后续消费者（loop-switch head）会天然产生回边；请在 loop-switch
   head 提交补该端到端 pin，或在此之前单独要求合成 AIR/backend 单测。
7. **测试计数变化**：新增 `tests/zfn-block-param-loop-carried.zig`；tests 从 862 增至 863；unit
   测试恢复为 158（曾删除的 Storage 旧 value-container 单测不再存在，新增 BlockParams 空表单测）；
   gates 总数保持 65（`value-container-load` 更名 `block-param-load`）。

### 13.3 验证读数（2026-12-19）

指纹 `682292d9f8112baf31368e27ad4c39892062ccd7a2d692ef7659b38b80a4c154`：Debug 全量 `run-tests.sh` **863/863 PASS**、`run-reject.sh` **150/150 REJECT**、
`run-unit.sh` **158/158 PASS**、`gates.sh` **pass=65 red=0 skip=0**。Release 定向
（`-OReleaseFast`/`-OReleaseSmall`）：块参数/指针流定向 14 例（`block-param-placement`、`zfn-block-param-*`、`cancel-cleanup-block-param-*`、`alloc-br-block-result`、`zfor-pointer-operand-cross-suspend`）**各 14/14 PASS**。
逐项日志：build `work/log/build-1219-032538.log`；tests `run-tests-1219-033356`；reject `run-reject-1219-033435`；
unit `run-unit-1219-033456`；gates `run-gates-1219-033540`；ReleaseFast `run-tests-1219-033717`；
ReleaseSmall `run-tests-1219-033731`。

## 14. 独立消费者一落地：stack params merge_label 改为块参数（2026-12-19）

> 后续调整见 §17：merge label 已登记进统一 `BlockParams` 并计入 `block-param-placement`；本节保留
> 当日实现记录与读数。
>
> 状态：按 §10 把 `zcall` 非空 stack params 的 merge 指针槽改为 merge `z_label(?*const
> anyopaque)` 块参数；共享 `StackParams` 存储保留，空 tuple 路径不变。以下记录实施取舍与验证读数。

### 14.1 已落地形状

- `FlatBody.zcall_stack_params_alloc` 保存共享 `StackParams` alloca（`BodyPrologue.emitEntryStorage` 在存在至少一个非空 stack tuple 站点时分配共享字节数组存储；size 与 alignment 由 `CallSites.stackParamsSummary` 独立取最大值）；不再分配 `params_slot_alloc`。
- `Emitter` 新增 `emitBlockParamLabel(id, ty)`：验证前一条为 terminator 后追加 `z_label(ty)` 并返回其
  指令 index 的 value ref。`emitChildCall` 的非空 stack tuple 站点：
  - setup 写 tuple 字段后以 `z_br(merge, tuple_opt)` 结束，分支实参是 `?*const anyopaque` 的
    optional 包装值；
  - resume 续体路径以 `z_br(merge, null_opt_const_anyopaque_ref)` 汇入同一 merge；
  - merge 处 `emitBlockParamLabel(merge, opt_const_anyopaque_ty_ref)` 直接给出 call 的第四实参，
    只发唯一一条 `.call`；
  - 空 tuple 站点不建 merge label，第四实参保持 typed null；原 null store/load 与指针槽 alloca 全部删除。
- merge label 在 `z_call` 站点的 origin run 内发射，不在 `BlockParams` 预物化表中（不跨挂起、不在
  AIR 分析输入里）；LLVM 后端预扫建立 `z_label_info`，在 merge 块首直接生成 `phi ptr`，setup 与
  resume 分支分别登记 tuple 指针与 null 两条 incoming，无需 `SpillAnalysis`/`Storage` 槽账目。
- `work/gates/check-param-stack.py` 更新：预优化与优化 IR 均断言没有 `alloca ptr`、非空站点第四实参
  是带 null incoming 的 `phi ptr`、每个站点单 call、共享 `[24 x i8] align 16` 存储仍在、空 tuple
  仍传 typed null 且零存储；spawn 的 per-site tuple alloca 断言不变。相关测试注释同步。

### 14.2 实施取舍与待过目点

1. **synthetic merge block param 不进 `BlockParams` 表**：它只在发射期存在，不需要预物化或跨挂起
   spill，因此不进入 `block-param-placement`/`block-param-load` 分母；由现有 `z_label(T)`/`z_br`
   通用能力直接发射，验证归 `EmittedBody.checkFlatBranchArgs` 与 LLVM 预扫。确认接受它作为普通
   合成块参数而不新增 placement 事件行。
2. **共享 `StackParams` 存储仍保留**：所有非空 zcall 站点共用最大 size/align 的 entry-zone
   storage alloca 写入 tuple 字段；块参数只承担 merge 指针选择，不消除 tuple 字段存储。因该存储
   仍需跨 tuple 字段写读，保留原最大 size/align 独立取最大规则。
3. **resume 路径仍写 typed null**：`z_br(merge, null_opt_const_anyopaque_ref)` 仍向 merge 传 null，
   使 `phi ptr` 在 resume drive 取 null；与设计“resume 第四实参恒为 null”一致。调用点仍只发一条
   `.call`，没有拆回两份 call。
4. **优化面 `phi ptr` 保留**：`zstack-param-opt` 的 `keep_leaf` 在 `-OReleaseFast`/`-OReleaseSmall`
   下仍保留 `phi ptr [ tuple, entry/resume ]`，`inline_leaf` 只内联一份；不再有指针槽可被 mem2reg
   折叠，因此门改为直接钉 phi 与无 `alloca ptr`。

### 14.3 验证读数（2026-12-19）

指纹 `1138d696f41af86678ba52610fcddc55016463e5de3c8b31fb8e3f33e9733d78`：`./work/build.sh` BUILD OK；
`./work/run-tests.sh zstack-param` **4/4 PASS**；`./work/gates.sh` **pass=65 red=0 skip=0**（全量门，
含更新后的 `param-stack`）。本轮未重跑全量 `run-tests`/`run-reject`/`run-unit` 与 Release 定向；
最终含 loop-switch 消费者的收口读数见 §15.3。

## 15. 独立消费者二落地：loop-switch head 改为块参数（2026-12-19）

> 后续调整见 §16：`loop-switch-placement` 独立事件已删除，loop-switch head 并入
> `BlockParams` 与 `block-param-placement`；本节保留当日落地形状与读数。
>
> 状态：按 §10 把非零宽 `loop_switch_br` 的 dispatch key 改成 head `z_label(T)` 块参数，初入与
> `switch_dispatch` 回边都携带分支实参，head 块参数值直接作为 `z_switch_br` 的操作数；删除
> `Storage.loop_switch_stack`、`placeLoopSwitchOperands` 及 head/dispatch store/load。零宽/折叠
> switch 保持 void head 与无参数路径；source `operand_alloc` 保留。以下记录实施取舍、过目点与读数。

### 15.1 已落地形状

- `Emitter.emitSwitch` 对 `loop_switch_br`：操作数类型有运行期位时，发出
  `z_br(head_label, initial_operand)`，紧接着以 `emitBlockParamLabel(head_label, T)` 发出
  `z_label(T)` 并用返回的块参数值 ref 替换 `switch_operand` 交给 `z_switch_br`；操作数零宽/折叠时
  仍发 `z_br(head_label, .void_value)` + void `z_label`，不建块参数。
- `Emitter.emitSwitchDispatch`：运行期位操作数直接发 `z_br(head_label, br.operand)`；零宽操作数
  发 `z_br(head_label, .void_value)`；不再写 `loop_switch_stack`、不产生 load 或 store。仍拒绝未
  被 reader 重写处理的 call-result operand。
- `Storage` 删除 `loop_switch_stack`、`loop_switch_operand_count/bytes` 与
  `placeLoopSwitchOperands`；`Storage.build` 少一个分配阶段。`PlacementAudit.loopSwitch` 改为
  直接从 `Session` 收集的 `.loop_switch_br` 列表计算非零宽操作数与字节数，`loop-switch-placement`
  事件改为 `total/direct/frame/direct_bytes/frame_bytes`：全部操作数走 `direct` 块参数，
  `frame`/`frame_bytes` 恒 0。
- 测试 `tests/loop-switch-stack-placement.zig` 更名为 `tests/loop-switch-head-placement.zig`，注释改写为
  head 块参数跨挂起回边语义；`check-placement-reach.py` 更新事件形状并新增 pre-opt IR 检查：
  `loop-switch-head-placement.machine` 无 `alloca`，switch 的操作数是带多条 incoming 的块参数 `phi`。
  `check-param-load.py` 的 `switch-head-preheader` 检查改为确认参数 load 经 head `phi` 进入
  `switch`；`check-call-result-load.py` 允许回边 load 的值出现在文本序更早的 head `phi` incoming
  中（它是前驱 branch 处的消费，不是发射在 load 前的 reader）。
- `check-live-across-suspend-reach.py`、`check-placement-reach.py` 的 case 名同步；`docs/z-spec.md`、
  `docs/maintenance.md`、`docs/failure-handling.md`、`docs/glossary.md`、`docs/conventions.md`、
  `docs/open-issues.md` 与 placement/architecture 讨论档同步删除 loop-switch 槽表述。

### 15.2 实施取舍与待过目点

1. **保留独立 `loop-switch-placement` 事件并改用 `direct/frame`**：没有把 synthetic head 块参数并入
   `block-param-placement`（后者分母仍是 `BlockParams` 物化的源容器 label），也没有删除该事件；
   `total` 保持原口径（非零宽操作数，零宽/折叠不计数），`direct` 为全部，`frame` 为 0。这样既保留
   “操作数不落帧/不建槽”的可观测计数，也避免给 `BlockParams` 预物化表新增合成 label 记录。若希望
   删除该事件，需要同步 log schema、placement 门与 z-spec 描述。
2. **零宽/折叠 head 保持 void label 而非零宽块参数**：运行期位判定使用 `operand_ty.hasRuntimeBitsSema`；
   零宽/折叠 switch 不建 `z_label(T)` 块参数，初入与 dispatch 都只发 `.void_value` 的 `z_br`，与
   `switchFold` 单值折叠路径一致。若未来要统一为零宽块参数，需要让折叠路径与 head 参数类型同步，
   会扩大 AIR/LLVM phi 形状。
3. **合成 head 不进入 `BlockParams` 预物化表**：它在 `emitSwitch` 内直接以当前 switch 源指令的
   origin run 发出，和 stack merge label 同理，不参与 `SpillAnalysis`、不建帧槽、不单独占
   `block-param-*` 事件；其 `z_br` 实参类型与 `z_label` 类型由 `EmittedBody.checkFlatBranchArgs`
   与 LLVM 预扫防御检查。
4. **源操作数/回边的 spill 语义仍按源 AIR 使用点**：`loop_switch_br` 的初入操作数与
   `switch_dispatch` 的下一操作数是各自指令处的源使用；dispatch 的 call-result operand 仍由
   `serveCallResultReads` 重指到其结果槽 load，交 `z_br(head, value)` 作为回边分支实参。LLVM 侧
   backedge incoming 在 `z_br` 降级时收集，函数末尾 `finishZLabelPhis` 补全 head phi；这给出了
   `z_label(T)` 的真实后向边端到端验证面（`loop-switch-head-placement` / `zfn-call-result-load-dispatch`）。
5. **门对“文本序早于 load 的 phi incoming”的修正**：`zfn-call-result-load-dispatch` 的 dispatch
   load 是前驱块末端的消费，其值在 LLVM IR 中以 head `phi` 的 incoming 出现（文本上可能在 load
   所在块之前）。`check-call-result-load.py` 现在识别 phi incoming+predecessor block，而不把这种
   IR 文本顺序误判为“reader 铺在 load 之前”；同理 `check-param-load.py` 识别 switch head phi
   消费。请确认接受这两个 gate 的判定扩展。

### 15.3 验证读数（2026-12-19）

指纹 `a85f7a79bcebc6479f1600e278146ffc198d0688ea829e7730fa5c47b1d7eef3`：`./work/build.sh` BUILD OK；
Debug 全量 `run-tests.sh` **863/863 PASS**、`run-reject.sh` **150/150 REJECT**、`run-unit.sh` **158/158 PASS**、
`gates.sh` **pass=65 red=0 skip=0**。Release 定向：`-OReleaseFast` 与 `-OReleaseSmall` 各对
`block-param`、`zstack-param`、`loop-switch`、`switch-continue`、`zfn-call-result-load-dispatch`、
`zfn-param-loop-switch`、`zfn-param-switch-dispatch-after-yield` 共 **46/46 PASS**（`ZIG_CO_NO_BATCH=1`）。
逐项日志：build `work/log/build-1219-072914.log`；tests `run-tests-1219-073725`；reject
`run-reject-1219-073808`；unit `run-unit-1219-073833`；gates `run-gates-1219-073916`；
ReleaseFast `run-tests-1219-074052`；ReleaseSmall `run-tests-1219-074133`。

## 16. 后续调整：loop-switch head 并入 block-param 家族（2026-12-19）

> 后续调整见 §17：合成 head 的 label id 改由 `BlockParams` 统一分配并刷新，stack merge 也并入
> 同一表与分母；本节保留当日实现记录与读数。
>
> 状态：按用户要求删除独立 `loop-switch-placement` 事件；非零宽 loop-switch head 的
> `z_label(T)` 与源容器 join 一样登记进 `BlockParams` 表并计入 `block-param-placement`。AIR/LLVM
> 程序语义不变，head 没有源读者，必为 `direct`（非 crossing），不产生帧槽或 load 行。

### 16.1 已落地形状

- `BlockParams` 条目区分为 `container` 与 `loop_switch` 两类：`materialize` 扫描 body tree 时，对
  操作数类型有运行期位的 `.loop_switch_br` 追加一条 `z_label(T)`（`T` = 该 switch 的 condition
  类型，原样保留），记录到 `label_of_loop_switch`，不重指任何源 AIR 引用（源 operand/condition
  使用与 capture 用的 `operand_alloc` 保持语义）；label id 在 `Emitter.emitSwitch` 发射时分配并由
  `InstWriter.setZLabelId` 写入。零宽/折叠 switch 不建条目，仍用 emitter 当场发出的 void label。
- `Emitter.emitSwitch` 从 `BlockParams.labelOfLoopSwitch(inst)` 取预物化 label 指令，在初入
  `z_br(head, operand)` 之后铺下并以其 value ref 驱动 `z_switch_br`；`emitSwitchDispatch` 不变，
  仍直接带下一操作数跳回 head。零宽路径保持原样。
- `SpillAnalysis.analyze` 在统计 emission order 里的容器 `z_label` 之外，加上 `BlockParams` 中
  loop-switch head label 的运行期位数量/字节到 `SpillRecord.block_param_count/bytes`；Loop-switch
  head 在 emission order 中没有源读者，不进入 spill 集合、不产生帧槽或 `block-param-load`。
- `PlacementAudit` 删除 `loopSwitch` 辅助函数与 `loop-switch-placement` 事件，`report` 的 locals
  聚合从七个逐类事件变为六个；`Session` 删除只为旧事件服务的 `loop_switch_insts` 收集与
  `Session` 不再携带 loop-switch 列表。
- 门/脚本/文档同步：`check-log-schema.py` 删除 `loop-switch-placement`；
  `check-placement-reach.py` 删除独立 loop-switch line/字段解析，把 `loop-switch-head-placement`
  并入 `block-param-placement` 精确 pin（`total=1 direct=1 frame=0 direct_bytes=4 frame_bytes=0`），
  保留 pre-opt IR 的 head phi/无 alloca 检查；`docs/failure-handling.md`、`docs/z-spec.md`、
  `docs/glossary.md`、`docs/conventions.md`、`docs/maintenance.md`、`work/README.md` 与 placement
  讨论档同步；新增 `tests/zfn-loop-switch-capture.zig` 钉住带 union payload capture 的 loop switch。

### 16.2 为什么不改变语义，为什么必为 direct

- **AIR 语义不变**：预物化只把 emitter 原本当场 `appendZLabel` 的同一类 `z_label(T)` 提前到
  AIR 表并登记进 `BlockParams`；发射体仍在 switch 的初入分支之后同一位置铺下它，分支目标、类型、
  分支实参和 `z_switch_br` 形状不变。没有新增指令种类、状态或帧槽，也没有重指源操作数。
- **必为 direct**：loop-switch head 块参数定义点是 head `z_label(T)`，它唯一的源级读者是紧随
  其后的 `z_switch_br`（同一基本块，中间没有也不可能有挂起点）；`z_br` 的初始/回边实参是分支点
  输入，不是 head 值的使用。定义与读之间不跨挂起，故 `SpillAnalysis` 永不为其建帧槽，
  `block-param-placement` 只会计入 `direct`，`block-param-load` 不会出现。初入/回边的下一操作数
  仍是源值在分支点上的使用，其自身跨挂起由原 source spill/call-result 路径独立决定。

### 16.3 关于 `source operand_alloc` 与零宽/折叠操作数（回答与核对）

- **`operand_alloc` 是 Sema 生成的，不是 lowering 的旧 `loop_switch_stack`**：只有运行时
  `loop_switch_br` 且 `any_non_inline_capture` 为真（存在非 `_`/非 inline 的 prong capture）时，
  `Sema.zirSwitchBlock` 才建 `operand_alloc` 存当前完整 switch 操作数（by-val 时存 operand
  value，`switch_block_ref` 时存 pointer），每个 prong capture 从它 load；`switch_dispatch` 前的
  Sema 块也写它。没有 capture 时 Sema 不建这个 alloc（现有大多数 loop-switch 用例都没有）。
- **带 capture 时 flat body 仍真正使用它，不能直接删除**：例如 union capture 的源 AIR
  `loop_switch_br` operand 只是 enum tag，head block parameter 目前也只携带该 condition/tag；
  prong capture 需要完整 union payload，仍通过 `load(operand_alloc)` + `struct_field_val` 取得，
  continue 通过 `store(operand_alloc, new_union)` 更新。要删除它必须把 head 参数改为携带完整
  operand（或增加第二块参数）并在 head 派生 tag、重指所有 capture load；这超出单 condition
  head-param 设计，保留为后续扩展。新增 `zfn-loop-switch-capture` 语料固定该形状。
- **零宽/折叠操作数**：Sema 的源 AIR 仍是结构化 `loop_switch_br`/`switch_br`（不是 `.block/.br`），
  operand 是 switch condition 值；对 `void`/`u0`/单变体 enum 等单值类型，`switchCond` 直接返回
  类型唯一值常量（如 `<One,.only>`），cases 与 else 内联在 switch payload，`switch_dispatch` 也带
  同一常量；prong capture 若有则仍经 `operand_alloc`。普通函数上游后端 `lowerSwitchDispatch` 用
  `air.value(cond_ref)` 识别 comptime-known operand 直接 `br` 目标 case，但 jump-table 预建的
  `buildSwitchDispatch` 对零宽 enum case items 调 `lowerValue` 会触发已知上游 open issue；本仓
  zfn lowering 的 `InstView.switchFold` 在 AIR 层按类型唯一值选择 case（`.case_idx`）或拒绝
  无值 case（`.refuse_valueless`），因此 zfn 不把零宽/折叠 switch 发成 `z_switch_br`。
- **为什么 lowering 用 void head 而不是零宽 `z_label(T)`**：源 AIR 并非拿不到类型信息；
  `switchFold` 已能取得 operand 类型与唯一值。这是 lowering 的取舍：折叠后没有任何 `z_switch_br`
  会消费零宽块参数，也不存在需要 payload 的零宽捕获；建 `z_label(T)` 只会多一个无 LLVM phi 的
  定义和常量分支实参。保持 void head + `.void_value` 让零宽/折叠路径与普通控制边同形；若未来要
  统一，需同步让 `switchFold` 与 zero-width `emitSwitchDispatch` 使用 `TypeFacts.singleValueRef`
  作为分支实参。

### 16.4 验证读数（2026-12-19）

指纹 `24869f75bab32131aa26317f565ada190b6a503edeb37ad1a823df1d5ce1d6eb`：`./work/build.sh` BUILD OK（`work/log/build-1219-111552.log`）；
Debug 全量 `run-tests.sh` **865/865 PASS**（`run-tests-1219-114828`；此前 `run-tests-1219-112708` 为 864 例，新增 `zfn-loop-switch-break-value` 后为 865 例，`zfn-loop-switch-capture` 亦在其中）、
`run-reject.sh` **150/150 REJECT**（`run-reject-1219-112750`）、`run-unit.sh` **158/158 PASS**（`run-unit-1219-112805`）、
`gates.sh` **pass=65 red=0 skip=0**（`run-gates-1219-113101`）。Release 定向：`-OReleaseFast` 与
`-OReleaseSmall` 各 **47/47 PASS**（`run-tests-1219-113228`、`run-tests-1219-113313`），覆盖
`block-param`、`zstack-param`、`loop-switch`（含新 capture 用例）、`switch-continue`、
`zfn-call-result-load-dispatch`、`zfn-param-loop-switch`、`zfn-param-switch-dispatch-after-yield`
（`ZIG_CO_NO_BATCH=1`）。未跑全量 Release 矩阵。

### 16.5 两层 label 与 `continue`/`break` 的形态核对，以及合并评估

**嵌套形状**：带结果的 labeled loop switch 在 flattened AIR 里有**两个 block parameter label**：

- 外层是源 switch 表达式值的 `.block(T)` 物化 join `z_label(T)`（类型为 switch 表达式结果类型）；
  `break :sw value` lowering 为 `z_br(outer_join, value)`，从 loop-switch 退出并汇入外层 join；
- 内层是 `loop_switch_br` head 的 `z_label(C)`（`C` 为 switch operand 的 condition 类型）；
  初入边与 `continue :sw next` 分别 lowering 为 `z_br(head, init_operand)` 与
  `z_br(head, next)`，后者即继续下一轮 dispatch。

核对用例（`zfn machine(init: State) u32`，`const out = sw: switch (init) { .a => continue :sw .b,
.b => break :sw 7, .done => break :sw 9 }; @yield(); return out;`）的 lowered AIR 片段：

```text
%49 = z_br(<State, .b>, id=12)       // continue :sw .b -> 内层 head label id=12
%51 = z_br(<u32, 7>, id=1)           // break :sw 7    -> 外层 block join id=1
%53 = z_br(<u32, 9>, id=1)           // break :sw 9    -> 外层 block join id=1
%23 = z_label(State, id=12)          // 内层 loop-switch head block param
%47 = z_switch_br(%23, ...)
%22 = z_label(u32, id=1)             // 外层 switch 结果 block param
```

该形状现由语料 `tests/zfn-loop-switch-break-value.zig` 固定（`continue :sw .b` 后
`break :sw 7`、直接 `break :sw 9` 三条路径均有运行断言；`zfn-loop-switch-capture` 另固定带 union
payload capture 的 loop-switch）。对应 LLVM IR：内层 head 块是 `phi i2 [ %initial, %preheader ], [ 1, %case_a ]` 的 switch 操作数
（`continue :sw .b` 以常量 1 回边进入）；外层 join 块是 `phi i32 [ 7, %case_b ], [ 9, %case_done ]`
的结果值；本 probe 中 `out` 在 `@yield()` 后读，所以外层 join 值随后按通用 `SpillAnalysis` 在
label 处 store 到帧槽（若结果不跨挂起则保持 direct SSA）。因此两个 label 的语义与用户所述一致：
`continue :sw next` 给内层 head label 分支实参，`break :sw value` 给外层 block join 分支实参。

**合并入 block-param 家族的评估**：总体更好。原先 loop-switch head 是“也是块参数但独立记账”的
特例：`PlacementAudit.loopSwitch` + 独立 `loop-switch-placement` 事件、`Session`
`loop_switch_insts` 集合、独立日志 schema/门解析，且 head label 在发射期临时生成；它不进入
`BlockParams`，导致同一个块参数概念分散在两条账目和两套文档里。现在：

- 代码更少、概念更一致：一个 `BlockParams` 账本、一个 `block-param-placement`/`block-param-load`
  家族、一个 placement 门路径；删除 `loopSwitch` 函数、`loop_switch_insts` 收集与一个日志事件。
- 行为/性能不变：不改变 flat AIR 的控制边、类型、分支实参或 LLVM IR，不新增帧槽；`direct` 由
  “label 后紧跟唯一 `z_switch_br`”构造性保证。
- 代价很小且局部化：`BlockParams` 多一个 `EntryKind` 分支与 loop-switch head 映射；容器 label id
  由 plan 刷新、loop-switch label id 由 emitter 在发射点写入（两阶段 id 约定要读注释）；为覆盖不在
  emission order 中的 head label，`SpillAnalysis` 多传一个 `BlockParams` 指针并显式累加其分母。
  日志消费者不能再读 `loop-switch-placement`（门/文档已同步，历史 `perf-baseline` 读数保留原事件名）。
  综合看，维护性和一致性明显优于原先独立事件，没有增加语义风险。

## 17. stack params merge 并入统一 `BlockParams` 模型（2026-12-19）

> 状态：按用户要求把 stack 参数 zcall 站点的 merge `z_label(?*const anyopaque)` 也登记进
> `BlockParams`，与源容器 join、loop-switch head 使用同一套物化、id 分配/刷新、发射与
> `block-param-placement` 分母；帧放置与 lowered AIR/LLVM IR 形状不变，merge 仍为 direct
> 块参数、不占槽。§14.2 的“不进入 BlockParams 分母”和 §16.2 的两阶段 id 例外由本节取代。

### 17.1 已落地形状

- **统一表与三类来源**：`BlockParams` 的 `EntryKind` 为 `container`（源 `.block`/`.dbg_inline_block`
  join）、`loop_switch`（runtime-bit `loop_switch_br` head）、`call_merge`（非空 stack tuple 的
  `z_call` merge）；每条记录 `{owner, label, kind}`。`owner` 原称 `container`（歧义覆盖 loop-switch
  owner），改为 `owner` 后所有调用方用 `labelOf(owner)`；移除 `label_of_container` /
  `label_of_loop_switch` 两张平行映射和 `container_of_label` 的未用 owner 值，改为 `label_of_owner` +
  `kind_of_label` + 完整 `label_by_id`。
- **物化与 id 归属**：`Plan.prepareEmission` 开头调用 `materialize`（在 `LoweredTry.lower` 后）扫描 body tree 物化源容器 join 与
  runtime-bit loop-switch head，并按 `CallSites.stack_param_merge_sites`（`collectStackParamMergeSites` 按 body 成员
  顺序记录的非空 stack tuple 站点）物化 merge label；merge label 类型由
  `ZFnAbi.hiddenParamType(.params)` 给出。`BlockParams` 是全部物化 label 的唯一 id 拥有者：
  源 join id 取 rebuilt `LabelTables.join_label_of`，合成 head/merge id 从
  `LabelTables.localLabelStart()`（`label_count + 3`）顺序分配；`refreshLabelIds` 每次物化/rebuild
  重写所有 label id、重建 `label_by_id` 并发布 `firstFreeLabel` 给 `Emitter.next_label`。AIR 中不再
  存在临时 `id = 0` 的合成 label，也不再由 `Emitter` 调用 `InstWriter.setZLabelId`。
- **发射与校验**：`Emitter.emitMaterializedLabel` 统一铺下三类物化 label；只有源容器 join
  （`isJoinLabel`，即 `EmissionOrder` 成员节点）打开独立 origin run，合成 head/merge 留在所属
  站点 run 内。`Emitter.emitSwitch` 从 `BlockParams.labelOf` 取 head label 与 id（只有零宽
  void head 仍由 emitter 现场分配）；`Emitter.emitChildCall` 从 `BlockParams.labelOf` 取 merge
  label 与 id，在 resume 分支后铺下并把 label value ref 直接作为 call 第四参；
  `emitBlockParamLabel` 删除。`BodyExit` 拆成 `done` / `block_param` / `void_label` / `terminal`，
  fallthrough 只在 `block_param` 目标查 `BlockParams`，未知 id 直接 ICE；runtime-bit 目标返回
  `null`，空体（`-OReleaseFast` 下穷尽 switch 的空 else 臂）以 `unreach` 收尾，非空体直落仍
  报内部不变量违约；`SuspensionGraph.bodyContainerEntry` 同步把落到 runtime-bit `z_label` 的
  空子体视为 terminal，避免图凭空派生一条不可兑现的直落边；未知物化 label 的
  `Emitter.emitChild` 回退分支删除。`checkFlatBranchArgs`
  除存在性与入边外，还要求每个表项的指令 index 就是 body 中该 id 的 `z_label` 指令本身。
- **账目**：`SpillAnalysis` 在含挂起点的体上以 `BlockParams` 全部有运行期位表项作为 `block-param-placement`
  分母，无挂起点体与 `register-value-placement` 同步早退为零；不再分扫 emission order + loop-switch 表；只有 emission order 中的源容器 label 会进入
  跨挂起 spill 集合，合成 head/merge 恒为 `direct`、无 `block-param-load`、无帧槽。`CallSites`
  记录 `stack_param_merge_sites`；`Plan.prepareEmission` 首次物化传入该列表，rebuild 传 `null` 并保留已有 call_merge 条目。
- **命名/文档/门**：`TagSets.block_param_container` 收窄为 `block`/`dbg_inline_block`（`.loop`
  恒 `noreturn` 永不物化 join，测试与术语同步）；清理 value-container / loop-switch slot 残留
  注释与 placement 文档；`check-param-stack.py` 增加无帧槽的 merge `block-param-placement`
  精确计数（非空站点每例 2 direct × 8B，空 tuple 无表项）并断言无 `block-param-load`；
  `check-placement-reach.py` 的 `block-param-placement` 精确 pin 纳入 zcall 的 8B merge（direct
  由 1/4B 变为 2/12B）；`check-release-lowering.sh` 增加 `zfn-loop-switch-break-value` 钉住
  safety-off 空 else 臂的 `unreach` 收尾。新增 `tests/zfn-block-param-unified.zig` 在同一函数
  内组合源 join 跨挂起、loop-switch head 与两个 stack merge；BlockParams 单测覆盖三类表项混合
  id 分配与 rebuild 重编号，删除依赖 Sema 内部调用的 fallthrough 单测（该调用会拉入
  translate-c 单元测试链接面）。


### 17.2 验证读数（2026-12-19）

指纹 `32fe269986f0e60a0cf2e262b7ee53a7b726d301ccc555b3b163ef03f6ed314f`：`./work/build.sh`
BUILD OK（`work/log/build-1219-175138.log`）；Debug 全量 `run-tests.sh` **867/867 PASS**
（`run-tests-1219-180255`）、`run-reject.sh` **150/150 REJECT**（`run-reject-1219-180325`）、
`run-unit.sh` **160/160 PASS**（`run-unit-1219-180210`）、`gates.sh` **pass=65 red=0 skip=0**
（`run-gates-1219-180341`）。Release 定向（`ZIG_CO_NO_BATCH=1`）：`-OReleaseFast` **31/31 PASS**
（`run-tests-1219-180106`）、`-OReleaseSmall` **31/31 PASS**（`run-tests-1219-180152`），覆盖
`zstack-param`、`block-param`、`loop-switch` 与新增 `zfn-block-param-unified`。
