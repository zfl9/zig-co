# 代码结构纪律

本档规定模块边界、文件与接口组织、owner API、所有权、借用与生命周期、失败与发布顺序、分类与分派，
以及编译器源码不变式。

## 1. 总则

本 fork 对上游 `zig 0.15.2` 保持最小侵入。
协程 lowering 逻辑收敛在 lowering pass（`src/z_lowering.zig` 与 `src/z_lowering/`），
其他层只保留最小必要改动与 gate。这样 `git diff --stat` 可以按层重放，便于把 fork 移植到新版上游。

## 2. 模块边界与文件组织

### 2.1 模块 facade 与内部目录

Zig 的 `pub` 只控制一个文件模块的导出面，没有包级私有。本仓新增模块沿用社区惯例：
`foo.zig` 是唯一公共入口，`foo/*.zig` 是其内部实现。外部只 import `foo.zig`；
内部文件之间可以互相 `pub`，facade 本身只导出真正对外的符号。

`import-boundaries` gate 守护该边界。它从上游基线推导本仓新增的 facade，
从 AST 桥的 `call` 事实读取 `@import` 实参，检查外部是否直接 import 内部文件，
以及每个内部文件是否能从 facade 到达。上游已有的嵌套 facade 保持原样；新增模块不增加例外。

### 2.2 文件与类型组织

- 文件名表达导出面，使用导出类型或 namespace 的名称，不含序号或层名。
  文件以 struct 或大驼峰 namespace 为主角时，文件名与类型名逐字相同（含大小写）。示例：
  `src/Air/Liveness.zig`、`src/Compilation/Config.zig`、`src/Zcu/PerThread.zig`。
- 文件以该类型为顶层：用 `const Foo = @This();` 自引用，字段与声明直接写在顶层，
  省去 `pub const Foo = struct { ... };` 包装。import 方写 `const Foo = @import("Foo.zig");`，
  不取同名成员。该自引用是文件内部名称，不写 `pub`：外部 `@import("Foo.zig")` 已经取得同一类型，
  `pub` 只会多出同名导出。它在 AST 桥中是文件根声明（不作为容器）；
  `pub-visibility` gate 按根声明 span 单独检查。
- 文件根声明按以下顺序排列：最前是 import 块与由 import 派生的 const 别名块；
  随后是 `const T = @This();` 及其字段块（文件存在自引用时）；最后是其他声明。
  纯 namespace 文件没有自引用与字段块。字段类型与字段索引常量放在字段块之后，
  不夹在自引用与字段块之间，也不位于自引用之前。`zig-tidy.py` 为自引用与字段块之间补空行，
  并在 `--check` 中检查上述顺序：命名容器按全部直接声明（成员、直接方法、嵌套容器）检查，
  夹在自引用与字段块之间的声明也会报告。它只报告错误并退出，不自动重排，位置由人工决定。
- 同名类型紧跟 import 与别名，位于其他声明之前。文件头的类型块只保留跨函数共享的词汇；
  只服务一个函数及其私有 helper 的支持类型放在该函数上方，避免被推到文件远处。只被另一个文件调用、
  又不操作本文件主题类型、也不属于本文件主题命名空间的自由函数属于放错位置：应移到调用方，
  或成为主题类型的命名构造器、主题命名空间的入口（如 `CallSites.childSlotSummary`、
  `PlacementAudit.report`）。
- fork 新增或改写的文件在类型位置直接写 `@This()`；`Self` 别名只保留于上游文件。
  嵌套类型需要外层类型时，将 helper 收回外层容器或使用显式类型名。
- 纯过程集合也使用 PascalCase 命名，文件本身就是该 namespace：`FailureChannel.zig`、`AirView.zig`、
  `TaskDrive.zig`、`Session.zig` 直接写顶层函数，省去 `pub const TaskDrive = struct { ... };` 包装。
  `const TaskDrive = @This();` 只用于以 struct 为主角的文件；纯 namespace 不需要自引用。
- union 与 enum 不能成为 `.zig` 顶层类型，因为文件顶层天然是匿名 struct。
  这种文件保留 `pub const Foo = ...;` 包装，或将其收入某个 struct namespace，
  不为同名强行改造类型形式。只服务一个 owner 的小类型留在 owner 文件内，成为 `Owner.Child`；
  被多个文件独立引用的类型才单独成文件。

## 3. Import 与调用风格

**import 风格**：模块一律作为 namespace 导入，写成 `const AirView = @import("./AirView.zig");`，
调用点写 `AirView.tagOf(...)`、`Operands.find(...)`，使 owner 在阅读处可见。只有名称本身足够自明、
namespace 仅为噪音的原语可以保留直接 alias：`abortCompilation`、`alwaysAssert`、`log`。
大写类型与类型构造器可以保留 `const BodyRef = AirView.BodyRef;`、
`const FailureSink = FailureChannel.FailureSink;`；其余 `const tagOf = ...`、
`const airViewOf = ...` 一类函数别名不使用。

**receiver 方法调用**：函数声明在类型 `T` 的命名空间内，且第一个参数是 `T`、
`*T` 或 `*const T`（操作该实例的 receiver）时，调用点写 `value.method(...)` 或 `ptr.method(...)`，
不写 `T.method(value, ...)`。Zig 的点号调用只是把首参移到点号左侧，声明仍是普通函数，
例如 `fn liveAcrossSuspend(graph: *SuspensionGraph, ...)`、`fn build(plan: *Plan, ...)`；
receiver 参数名不要求叫 `self`。

对称关系或比较 helper 保持 namespace 调用：
`InstLoc.sameBody(a, b)` 不存在“操作 a”的非对称 receiver 语义，
写成 `a.sameBody(b)` 会让第二个参数退居次席。静态入口与输入结构同样写成 `Type.eql(a, b, zcu)`、
`PointerFlow.analyze(input)`、`EmittedBody.check(options)`、`Storage.build(input)`。
模块级自由函数（如 `Operands.find(walker, ...)`）的 owner 为 `Operands` 模块，首参类型不作为 owner；
要改为方法时必须先修改声明归属。该规则适用于 fork 新增或改写的 lowering 源码；
上游已有文件保持原写法。

## 4. 输入结构体与失败账本参数

**结构体封装输入参数**：函数需要多个相关参数、参数列表过长，
或存在多个同类型参数而按位置传参容易错位时（类型匹配使编译器放行，错误到运行期才暴露），
把输入收进专用结构体，声明为 `input: XxxInput`。类型名使用单数 `XxxInput`，
参数与局部量使用单数 `input`；字段使用描述性名词，调用点使用带字段名的结构体字面量。
函数只有一个自然输入或参数列表本身无歧义时保留普通参数，不强制套用包装结构体。示例：
`Storage.build(input: BuildInput)`、`PointerFlow.Flow.init(input: FlowInput)`、
`PointerFlow.analyze(input: FlowInput)`、`FrameSignature.assertMatches(input: MatchInput)`、
`TaskDrive.decodeDriveInput(...) -> DriveInput`。

**失败账本参数排在最后**：函数接收 `*FailureChannel.FailureSink` 时，将其作为参数列表最后一个参数，
业务输入与输出在前（如 `LoweredTry.lower(sema, body_tree, lowered_try_of, failure_sink)`、
`TaskSpawn.expand(pt, sema, out, sink)`）。这样插入或重排业务参数不会把账本指针夹在中间，
调用点也能一致地把它理解为“本次调用的错误出口”。
结构体中的账本指针字段以及 `FailureSink.fail`/`absorb` 的 receiver `self` 不适用此规则。

## 5. Owner API 与接口归属

owner 是持有可变状态、容器或表、阶段结果或内存所有权，并维护其不变量的对象，
例如 `Session` 的各域子对象、`Plan` 的规划子 owner，以及 `FrameLayout`、`FlatBody`、`SpillRecord`、
`ParamFact`、`CallSites`、`ValueRequests`。字段能否直接访问按字段本身与调用方式判断，
不按字段数量或点号数量机械判断；也不要求每个字段配 getter/setter。

### 5.1 owner 字段访问

1. **公开字段与直接访问**：字段作为 owner 的公开 API 面，有两种形态：
   可直接消费的最终数据或数据记录字段，以及独立子 owner 或对象引用。调用方取得后者后，
   只继续调用该子对象自己的 API，不需要了解 owner 的内部表示或组合其他状态。这类字段直接读写，
   不生成只执行 `return self.x`／`self.x = v` 的形式化访问器。组合根字段（`session.plan`、
   `plan.body_tree`、`plan.spill_record`、
   `session.flat_body`）与纯数据记录字段（`CallSite.frame_ty`、`FrameAccess.frame_ptr_inst`、
   `ResultPointer.insts`、`ParamFact.entries`）属于此类。
   视图 facade（如 `Storage`）只将查询方法作为公开 API，
   其内部借用的 owner 指针不作为可直接取用的字段。字段公开不意味着任意用法都可以直接读取：
   调用方需要查询字段内部、对多个字段派生或组合，或执行带时序、容量、所有权约束的动作时，
   应调用 owner 的方法。
2. **由使用方判定是否提供 API**：直接字段访问只适用于调用方不需要了解 owner 内部布局也能写对的场景：
   读取最终数据值，或将子对象、只读数据记录交给下一步 API。调用方需要知道容器键类型、
   空值或越界约定、并行列关系、写入时机或生命周期，或者需要对字段做二次查询、转换、派生、校验、
   合并、失效处理时，该能力属于 owner。owner 应提供直接表达调用意图和最终结果的方法：
   查询返回最终值、`bool`、`?T` 或只读切片；动作负责不变量和失败路径。
   内部容器或中间状态不作为跨模块接口。同一字段路径或推导在第二个调用点出现时，收归 owner。
   接口示例：`CallSites.siteOf`/`hasSite`、`Storage.callResultFrameSlot`、`SpillRecord.putSlot`、
   `FrameLayout.appendLocalSlot`、`LabelTables.continuationLabel`；
   跨文件直接操作 `spill_record.defs`、`flat_body.alloc_forwarded_loads`、
   `label_tables.join_label_of` 属于缺口。
3. **叶子 owner 内部状态不配形式化访问器**：owner 自己持有的容器（list、map、索引表）、阶段结果、
   跨阶段写入的内部槽或句柄，以及带跨字段不变量、容量、所有权或借用约定的字段，
   其他文件只能通过 owner 方法访问。
   不要为它们生成只做 `return self.x`／`self.x = v` 的逐字段 getter/setter，
   因为这类方法既不隐藏内部表示，也不表达操作语义。方法按调用者的能力命名（`bodyCount`、
   `nextInBody`、`markAllocLoadForwarded`、`addDefinition`、`putSlot` 等），在 owner 内完成遍历、
   不变量、容量、所有权与失败处理。稳定且可直接消费的数据面按第 1 条作为公开 API。
4. **对象图深度有限**：`Session`/`Plan` 这类组合容器只承载一层子 owner，
   最多两层对象引用（如 `session -> plan -> body_tree`），字段导航止于子对象。
   读取子对象自身的字段可以直读；继续向下读取叶子 owner 的内部容器或状态字段属于
   第 2、3 条的能力访问。需要三层以上 owner 字段链或穿透多个内部结构时，
   通常说明对象图分层过深或缺少 owner API：将能力放回对应 owner 或调整所有权，
   不新增转发 getter 隐藏深度。本条层数只统计对象或数据字段嵌套，不限制调用方法或读取方法返回值。
5. **API 归真正拥有状态的叶子 owner**：跨文件消费者需要的能力加在持有该状态的 owner 上，
   不在父对象（`Session`/`Plan`）转发子 owner 已有能力；
   父对象只保留自身拥有的跨 owner 组合动作或对账入口（如 `CallSites.childSlotSummary`、
   `PlacementAudit.report`）。只有另一个文件确实需要显式调用或命名的方法才写 `pub`；
   仅在本文件使用的 helper 与辅助函数保持普通 `fn`，不为测试或布局方便添加 `pub` helper。
   调用方已持有目标 owner 时直接调用该 owner 的接口；
   只有不持有该 owner 或问题跨多个 owner 需要合成时，才走 `Storage` 的最终存储事实查询；
   同一文件不混用两种入口。
6. **短访问器允许 `pub inline fn`**：单字段读写、返回切片、布尔或指针的简单 getter、
   简单 setter 或纯转发可以写成 `pub inline fn`。这是可选形式。
   不为了风格批量将现有普通 getter 转成 `inline`；包含循环、解码、分配、失败处理、
   遍历或多个状态判断的方法保持普通 `pub fn` 或 `fn`。

### 5.2 接口归口与链式访问

调用点使用接口，不负责补全目标模块的内部形状。出现以下任一形态时，判定为接口缺口，
必须将能力收进拥有该状态或事实的模块：

1. **穿透容器状态**：
   经另一个模块或类型的字段操作其内部容器来回答语义问题（`owner.map.get`/`contains`/`put`，
   在 `owner.list.items` 上查询、追加或判断；集合、索引表、阶段状态表同理）。
   拥有者提供具名查询或动作接口（如 `CallSites.siteOf`/`hasSite`、`Storage.callResultFrameSlot`、
   `LabelTables.continuationLabel`），调用点不需要知道键类型、空值约定、成员存在性或写入时机。
   遍历本身就是能力时（按发射序遍历、整表对账、批量登记），由拥有者在内部完成，
   或提供明确的只读迭代入口；底层容器形态不作为跨模块接口。
2. **转换链**：同一个表达式或动作连续完成两步以上派生或转换（索引 → 类型 → intern → 引用；
   解码结果 → 字段 → 类型转换；构造 → 转换 → 消费），而中间值没有独立语义。
   掌握第一步事实的模块提供返回最终消费值的 helper（如 `TypeFacts.naturalPtrRef`/`ptrTypeRef`/`nullValueRef`、
   `AirView.typeOfIndex`）；调用点不重复 `.toIntern()`/`.toType()`/`internedToRef(...)`、
   空值回退或边界包装。上游已有的直接入口（如 `pt.intRef`）优先复用。
3. **暴露临时视图或句柄**：查询需要从 live 表建立视图、偏移句柄或解码对象时，
   构造器留在拥有该表的模块内，公开面只提供“构造 + 查询”的一步包装（`AirView` 的 `airOf` 私有，
   外部只调用 `tagOf`/`typeOf`/`typeOfIndex`/`valueOf`/`mustLower` 等）。
   外部不先取得视图或句柄再链式调用其方法，也不接收跨增长使用的裸切片或中间对象。返回值承载借用时，
   由类型或句柄写明生命周期约束。

**判定顺序**以“调用点是否被迫知道只有拥有者才知道的事实”为准：

1. 中间步骤是否暴露内部表示（容器布局、键类型、空值或越界约定、阶段状态、
   借用生命周期）或两步以上转换的中间类型。任一为是即属拥有者接口缺口：
   补接口并删除消费端的穿透写法。
2. 同一字段路径或转换序列在第二个调用点出现时，必须收进拥有者并由所有调用点共用；
   不靠复制局部别名扩散。
3. 中间步骤可由拥有者直接命名并保证不变量时，接口返回消费者实际使用的最终形态（`bool`、`?T`、
   最终引用或句柄、只读切片），不返回内部表、中间类型或未决 optional 让消费者二次组合。
4. 不为缩短调用点在消费者侧增加无所有权的转发包装。不因工具看不见某形状而改变真实契约要求的导出面、
   字段可见性或控制流来绕行（工具盲区的处理见 §12）。修改接口的同一提交更新所有调用点、
   检查该形状的 gate 与相关文档。

以下形态不属于接口缺口：

- 直接读取纯数据记录字段或上下文、身份字段（`CallSite.frame_ty`、`FrameAccess.frame_ptr_inst`、
  `SpillRecord.Def.def`、`param_insts.task`、`pt.zcu`、`sema.gpa`）：字段本身是值数据，
  不发生容器查询、派生或生命周期中转。
- 组合根或父对象读取直接子 owner 的对象字段并交给该子 owner 的方法（`session.plan`、
  `plan.body_tree`、`plan.spill_record`、`session.flat_body`）：这是对象图导航。
  子 owner 的内部状态仍按 owner 规则经其 API 访问，不作为共享数据契约。
- typed 解码层按公开契约返回记录后的单次字段读取（`InstView.dataAs(...).field`），
  以及拥有者自身文件内对自身字段的读写。
- 作为算法参数整体传递的只读索引表（如 `&emission_order.pos_of`）：整表交给分析函数属于合法用法；
  按 key 查询、遍历或修改内部表不合法，出现后仍按 owner API 收口。
- 仅为缩短本文件内重复路径、不存在跨所有权边界的局部别名。
- 子 owner 通过公开 API 返回的只读切片或句柄：借用约束由该接口声明，
  调用点取得返回值后不获得直写 owner 内部字段的许可。

## 6. 类型转换与补丁规范

**禁止魔术值与补丁式修复**：修复问题以根除成因为准，保持架构正确、整洁，
并考虑移植到新版 zig 的难度。不引入魔术值或临时补丁。逻辑收敛到 lowering pass 内部，AstGen、ZIR、
Sema、AIR、CodeGen 只做最小必要改动。

**禁用 `@constCast` 与契约式回收**：fork 新增或改写的代码禁止 `@constCast`；
`@fieldParentPtr` 与 `@ptrCast` 也不得用于丢弃 `const`。
`const` 限定是编译器无法在 cast 处验证的承诺，绕过它会把 bug 变成未定义行为。
唯一允许的是契约式回收：值确实属于某个可变外层对象，
这一成员关系是执行 cast 的 API 的文档化前提（C `container_of` 的形态）。这种 cast 只出现一处，
doc comment 写明前提以及什么使该值可变。参考实现 `Task.from_ctx`：
入参必须是 live task 的 `ctx` 字段，该 head 由 `@spawn` 分配。
其他位置一律使用 `*const` 参数与 `*const` 结果。字段偏移在 comptime 已知且可能非零，
使用 `@alignCast(@fieldParentPtr(...))`；
`@alignCast(@ptrCast(...))` 会把指针指向错误字节却仍通过编译。上游已有文件保持原写法。

**禁链式枚举强转**：不直接写 `@enumFromInt(@intFromEnum(x))`。
单独的 `@intFromEnum` 或 `@enumFromInt` 只说明读值或构造的一侧；
串联两者会把一个 enum 的数值直接当作另一个 enum（或同一 enum 的另一值）的构造参数，
类型系统不检查源与目标是否属于同一域。`InternPool.Index`、`InternPool.Nav.Index`、`Air.Inst.Ref`、
`Zir.Inst.Index` 等即使都写成 `enum(u32)`，索引的也是不同的表：某个数值可能恰好等于另一表的条目，
而 `get`/`put` 不检查来源，结果是静默错误答案或覆盖。
同域转换优先使用类型自己的 helper（如 `toOptional()`）；确需同域原始运算（前驱、位运算、
payload 解码）时，把它收进具名 helper，helper 注释写明不变量，并在该行写 `// enum-cast: <原因>`；
调用点不写链式强转。gate `enum-casts` 扫描相对 `.git-upstream` 基线新增的 fork 行，未标注即失败；
上游已有的强转不受本规则约束。

## 7. 分类与分派

本节适用于回答“这个值属于哪一类、应走哪条路径”的代码，且类别来自编译期可知、
成员集合不随运行期增长的封闭定义域。单个条件判断与开放集合的成员查询不适用。

**首选穷尽 switch**：定义域是 enum、`union(enum)` 或由 enum 成员构成的集合时，
默认写成列出全部成员的 `switch`。谓词让每个成员出现在 `true` 或 `false` 的某个臂里（可分组）。
比较链 `x == .a or x == .b or ...` 与“先列子集数组再 `contains`”都缺少完整性检查，
新增成员会静默进入 `false` 或 `else`。穷尽 `switch` 把“新增成员后必须重新决策”变成编译错误，
并把每个成员的理由放在对应臂上（同组成员共用一个带注释的臂）。示例：
`BodyKind.isColdLabelTarget` 按全部 `BodyKind` 分支，新增 body kind 会在这里编译失败。
子集很大或由数据推导而逐项臂不可维护时，使用下方的退化形式，并通过审计保证完整性。

**`else` 的准入规则**：本节只约束 `switch` 的 `else` 臂，不约束 `if`/`while` 的 `else`。
`else` 放弃该 `switch` 对未列出成员的完整性检查；能否使用由定义域与剩余集合的语义决定，
不由剩余成员当前的数量决定。

1. **必须逐成员列全**：条件类型是本仓定义的 `enum`、`union(enum)` 或其他带标签联合，
   成员全集由类型声明完整给出时（如 `BodyKind`、`RetLocation`、`LoadAnchorKind`、`State`、
   `CondBrHint`），必须列出全部成员。同处理的成员可以合并到一个臂，但必须逐个写出成员名，
   并在臂上写理由。剩余成员即使当前全是 `false`、`return`、`{}`、`null` 或 `abortCompilation`，
   也逐项列出。`else` 会跳过新增成员的编译检查；
   `else => abortCompilation` 还会把编译期错误降为运行期崩溃，两者都禁止。
   谓词也必须让每个成员出现在 `true` 或 `false` 的臂中（可分组）。
   上游定义的闭集 enum 或 union 在本处做完整分派时同样列全；
   只有第 2 条的外部大表子集查询可以使用 `else`。
2. **允许 `else` 的情况**：条件类型由外部定义或由外部事实推导，
   成员集合可达数百且不是本文件的逐项决策对象，例如 `Air.Inst.Tag`、`Zir.Inst.Tag`、
   `std.zig.Ast.Node.Tag`、`Token.Tag`、`InternPool.Key`、`ZigTypeTag`、`@typeInfo` 的 tag union，
   以及 `anyerror`、推断错误集、整数、字符串、位集合等开放域；该 switch 只做子集查询或扫描，
   未列出的所有成员确实共享同一条语义（如“所有非目标 tag 忽略、返回 `false` 或 `null`”、
   “其余错误原样传播”、“其余全部 fail-closed 为 `.escape`”）。使用 `else` 时同时满足：
   - **剩余集合本身是一条规则**：不得把某个合法特例藏进 `else`；
     `else` 也不得把非法或未知输入接到有效动作（反例：`else => .loop_body`、
     `else => setBlockBody`）。
   - **注释写明剩余集合与理由**：紧邻 `switch` 或函数 doc 说明未列出的成员是什么、为什么共享该处理、
     失败方向为何安全；剩余集合中存在不能共享该处理的成员时必须单列。
   - **新增成员有覆盖保证或失败方向安全**：优先把成员关系收敛到具名谓词或静态表
     （见“退化形式：单点收纳”），并用现有覆盖 gate、计数断言或全集单测保证新成员会触发失败。
     纯 fail-closed 的剩余规则（如未分类 tag 归 `.escape`）可以保留；
     把未知 tag 当作安全或有效默认值的 fail-open `else` 不允许。
3. **错误 switch**：条件类型是封闭错误集时按第 1 条逐项列出；是开放错误集（`anyerror`、推断错误集、
   `catch |err| switch`）时可以使用 `else => |err| return err` 一类剩余转发臂，
   但仍须保证剩余错误只有“原样传播或失败”这一种处理。
4. **`inline else`**：`inline else => |x|` 是编译器对全部剩余成员的穷尽捕获，不是静默默认臂。
   处理只由捕获到的成员按同一规则决定时（如 `@sizeOf(@FieldType(...))`）可以使用，不需要逐项列出；
   需要逐成员不同处理时仍按第 1 条列全。
5. **禁止的 `else`**：第 1 条闭集上的 `else`；逐成员决策或谓词上的 `else`；
   把未知或非法成员默认成有效行为的 `else`（fail-open）；未写明剩余集合与理由的 `else`；
   只能靠“以后新增成员大概也适用”成立的 `else`。`src/z_lowering` 禁用 `unreachable`；
   其他 fork 代码也不得用它掩盖本应逐项列出的成员。

**退化形式：单点收纳**：定义域不是 enum（整数、位集合、字符串、外部 tag 表、多维组合），
或成员集由外部事实推导（上游枚举、ABI 或 tag 表、探测结果），逐项列举不可维护时，
穷尽 `switch` 无法提供完整性检查。此时将成员关系收敛到一个具名谓词或静态表（数组、
`std.StaticBitSet`、查找表），所有调用点只通过该来源回答成员关系。调用点可以取反使用同一谓词，
但不得为同一分类另维护一份“非 X”列表或第二个反向谓词。

**单点的义务**：定义与理由放在同一处：表或谓词旁写清集合边界、
排除项与来源（手写快照只能作为对账用的派生记录，不替代推导）。尽可能补回可检查性：
enum 定义域优先让完整性成为编译期检查（按成员全集逐项分类，
或用覆盖全集的 `comptime` 断言确认分类）；子集表至少检查成员唯一且都属于定义域。无法编译期检查时，
用遍历定义域全集的单测确认每个成员的期望分类。定义域无法编译期枚举（如任意字符串）时，
使用代表性边界用例加来源对账。

**不适用**：单个布尔条件、真正的数值区间或前缀判断、集合内容在运行时确定且编译期不可枚举的查询。
判据是成员关系是否只有一个所有者，以及新增成员是否会让该所有者显式重新决策；
只有两个分支的互斥判断直接写成普通条件即可。

## 8. 重入调用与互斥锁

`Zcu.comp.mutex` 保护 Zcu 的跨函数表，`pt.ensureFuncBodyUpToDate` 会重入 Sema。
调用方必须在不持锁状态下进入它，它返回时也不持锁。持锁调用方若还要调用它，必须在调用前解锁，
调用后无条件重新加锁，再检查结果。

```zig
zcu.comp.mutex.lock();
defer zcu.comp.mutex.unlock();
// 持锁读取第一张表 ...
zcu.comp.mutex.unlock();
const ensure_result = pt.ensureFuncBodyUpToDate(callee);
zcu.comp.mutex.lock();
ensure_result catch |err| switch (err) {
    error.AnalysisFail => return err,
    error.OutOfMemory => return error.OutOfMemory,
};
// 继续在锁下读取或发布表
```

- 先把调用结果存入局部变量，再重新加锁，最后统一处理错误。
  重新加锁不能只放在 `catch` 或某条成功路径中，也不能让 `try` 在未重新加锁时提前返回。
  `defer unlock` 覆盖所有出口，因此每条出口都必须处于持锁状态。
- 只需要在重入调用之后读表的调用方不提前持锁（如 `CallSite.decode`）：直接调用，
  再在读取表的短临界区内 `lock`/`defer unlock`。先持锁读取、
  再解锁调用的模式只用于首次查找确实需要锁的路径（如 `TaskSpawn.resolveRootRegistration`）。
- 重入调用前取得的表切片或 `AirView` 不得跨调用继续使用，与 §11 的借用纪律同源；
  重新加锁后必须重新查表取切片。

## 9. 可失败初始化与清理注册顺序

**适用形态**：声明或字段的初始化表达式嵌入 `try` 时按本节判断；
不限于 `const x = try f();` 这种初始化表达式本身是 `try` 的形式。`.{ ... }`、`T{ ... }`、
`[_]T{ ... }`、函数调用实参、`@as`、算术或分支等任意复合表达式内部出现 `try` 都算，只有一个也算。
例如 `const x = .{ .a = try alloc(), .b = try alloc() };` 中第二个 `try` 失败时，
第一个资源尚未注册清理。单个 `try` 同样纳入，因为同一初始化表达式里很容易继续添加第二个 `try`：
一旦前面字段已经取得资源，后一个 `try` 失败时初始化尚未完成，
声明后的 `defer`/`errdefer` 都尚未注册，资源会泄漏。

**所有权判定**：命中上述形态后，按求值顺序判断是否存在所有权风险：

- 在某个 `try` 之前，是否已经取得需要清理的所有权资源（`alloc`/`dupe` 的结果、文件或句柄、
  需要 `deinit`/`close` 的值等）。
- 若没有所有权资源（字段都是 interned index/ref、arena 内指针、纯值、参数 tuple 等），当前不会泄漏，
  可以保留；下次新增字段或 `try` 时需重新判断。
- 若前面已经取得资源、后面还有可能失败的求值，而清理尚未注册，则必须改写。
  `defer` 在正常和错误返回时执行，但它与 `errdefer` 一样只在注册之后生效；
  字面量内部的错误发生在声明完成之前，两者都无法保护。

**清理注册顺序**：先建立处于合法空状态的变量并立即注册清理，再用独立语句逐个执行 `try`：

```zig
var x: X = .{};
errdefer x.deinit(gpa); // 局部作用域清理用 defer，失败回滚用 errdefer，提前注册相同
x.left = try gpa.alloc(...);
x.right = try gpa.alloc(...);
```

- 默认状态必须能被 `deinit` 安全处理（空切片、`.empty` 等）；清理注册紧随声明之后，
  位于任何 `try` 或资源获取之前。
- 多个独立资源逐项处理：每次 `try` 成功后立即为该资源注册清理，再执行下一次可能失败的获取。
- 仅持有无所有权值（interned index/ref、纯值、arena 内指针、
  参数 tuple）的复合表达式可以继续按字面量初始化；判据是所有权。
- 初始化完成后的多步骤构建、所有权转移或容器发布，按 §10 的顺序排布。

## 10. 失败点前置与发布顺序

清理作用域（函数体、循环迭代、事务步骤）内可能有多个可失败操作，
局部 `errdefer` 或外层事务只按错误退出时的实际状态清理。
所有权转移或状态发布发生在更晚的失败点之前时，后一个失败会触发以旧状态为前提的清理：
已交给容器的资源被局部 `errdefer` 再次释放（悬垂或重复释放）、多个容器只发布一部分、
旧值丢失或已对外可见状态无法撤销。失败不限于 `OutOfMemory`：解码、校验、
`sink.fail`/拒绝返回以及任何以错误离开作用域的操作都是失败点。

把作用域看作状态机。每个失败点之后，状态要么保持或回滚到操作前的稳定态，
要么进入完全由清理契约覆盖的中间态；不得停在“新值已发布、旧清理仍生效”或“一半发布、
一半未发布”的状态。把全部失败点前置到发布之前，使最后一个失败点到正常退出之间不存在错误出口。

**定义**：

- **失败点（failure point）**：当前作用域内可能以错误退出的调用或分支，包括 `try` 传播的错误、
  `return error`、转为 `sink.fail` 的拒绝路径，以及可能失败的重入或锁操作。
- **发布（publication）**：使新状态对清理路径、拥有者或外部变得可观察的写入，
  包括将资源所有权交给容器或另一个 owner（`map.put`、`list.append`、切片登记）、
  提交字段或替换/销毁旧值、登记全局表、索引或缓存、设置完成标记、写日志或输出。
- **提交点（commit point）**：当前作用域内最后一个失败点。提交点之后直到正常离开该作用域，
  不得再出现可失败步骤。
- **事务私有暂存（transaction-private staging）**：只由当前事务及其子 owner 持有、
  尚未交给其他 owner 或阶段、也未对外可见的状态。任一条目失败时，
  已写入的全部条目与半填容器由 owner `deinit` 或外层事务回滚统一释放或清空，无需逐条补偿；
  条目内部不含另由局部 `errdefer` 或其他 owner 负责的资源。对这类状态的逐项写入不构成发布。

**规则（先失败、后发布）**：以下规则约束发布；事务私有暂存按本节边界处理。

1. 进入作用域后的所有校验、解码、构造、分配、容量预留与其他可失败操作，都在任何发布之前完成。
   失败时状态必须仍处于前一稳定态，或完全由已注册清理覆盖的中间态。
2. 所有失败点通过后，使用不可失败原语按固定顺序集中发布：先 `ensureUnusedCapacity`，
   再 `putAssumeCapacity`/`putAssumeCapacityNoClobber`/`appendAssumeCapacity`，或使用普通赋值、
   swap。提交之后不得再 `try`，也不得调用可能失败的 helper。
3. 若某个操作本身既可失败又完成所有权转移或发布，
   它必须成为提交点（该清理作用域内最后一个可失败步骤），或者在此之前为该发布登记显式补偿回滚。
   不得在它之后再执行可失败步骤，否则仍生效的局部 `errdefer` 会按旧状态清理已发布的值。
   `errdefer` 绑定到声明所在词法块，块内任意后续错误退出都会触发它；
   单独套一层块只在该块内不再有后续失败点时有效。
4. 所有权不变量：每个可能的错误出口都必须满足“每个资源恰好有一个仍对其负责的 owner”。
   资源进入容器后，原局部清理必须随作用域正常结束解除或显式转交；
   不让容器拥有值而局部 `errdefer` 仍可在后续失败时释放它，
   也不在局部仍拥有资源时让容器留下指向它的条目。
5. 观测性副作用（日志、指标、对外输出、全局或索引表登记、完成标志等）放在所有可失败步骤之后，
   因为它们通常无法通过 `errdefer` 撤销。若外层事务（如 `AirSnapshot`）覆盖某类写入，
   仍需保证该写入在事务回滚范围内，且清理按发布后的状态执行。

**边界：事务私有暂存不属于发布**：判据是错误退出时清理路径、
其他 owner 或阶段以及外部实际看到的状态；
代码是否采用两阶段写法或某次写入后是否还有 `try` 不影响判定。
符合定义的写入可以在循环内逐项 `try append`/`try put`/`try appendLocalSlot`，
并在之后继续执行其他可失败步骤；不需要为了形式改造成两阶段，
也不需要为此新增整批 `ensureUnusedCapacity`。容量预留只看后续接口或借用规则的契约：
只有后续消费方确实要求不可失败写入时才在前一阶段预留（例如已借出的 `air_extra` 切片须先整体预留，
或 `Session.publish` 要一次提交两张 Zcu 表）；
写入本身是当前阶段的 `try append`/`try put` 时无需提前整批预留。出错时由所有者 `deinit` 释放半填表，
由外层事务回滚恢复 AIR 并撤销发布（如 `Session.deinit` 加 `Session.rollback`）。
上述回滚成立的前提是外层事务确实覆盖该 owner 与该表，且失败路径必然执行 `deinit` 或回滚；
失败后所有者仍存活并会被复用，或已写入内容会被下一阶段读取时，不适用该边界。

以下情况仍构成发布，必须按规则 1–5 前置失败点或登记补偿回滚：

- 资源已交给比当前作用域存活更久的 owner 或容器，而局部 `errdefer` 仍会释放它，
  或清理逻辑仍按旧状态运行；
- 多个配套表或字段中任一写入已对外可见、被其他阶段读取，或失败后所有者仍存活且不会整组丢弃；
- 覆盖或销毁旧值、登记全局或跨函数表、写日志、指标或对外输出等无法由该作用域清理撤销的副作用；
- 清理本身不能安全释放半填状态（例如容器已接管指针，局部清理仍会释放同一资源）。

**典型陷阱**：

- **所有权转移后仍有失败点**：`try map.put(gpa, key, value);` 成功后 `value` 归 map 所有，
  但同一带 `errdefer value.deinit(gpa)` 的作用域又执行 `try list.append(gpa, key);`；
  后者失败时局部 `errdefer` 释放 map 中的值，map 留下悬垂记录并在最终清理时再次释放。
- **多容器或多字段只发布一半**：向主表 `put` 成功后，向索引表 `append` 或写下一个字段时失败，
  主表已有记录而索引或配套字段没有。
- **先销毁或覆盖旧值再执行可失败步骤**：`old.deinit(); self.current = try build();`，
  或先覆盖 owner 字段再执行后续可失败登记；失败后旧值丢失，或新值被局部清理与 owner 清理双重释放。
- **先标记或输出后验证**：先设置 `published` 标记、写日志或输出、
  登记全局表或追加对调用方可见的结果，再执行可能拒绝的校验或分配；拒绝路径无法撤销这些副作用。
- **批量循环中逐项转移后在同一个清理作用域内继续失败**：前一项所有权已移入容器，
  局部 `errdefer` 仍在后续失败时生效；或前一项未转移而外层容器清理不知道它。
- **只按 OOM 检查失败路径**：拒绝或校验失败同样触发 `errdefer`；
  任何错误出口都要按发布后的实际状态检查所有权。

**发布顺序示例**：

```zig
// 1. 准备与预留：所有可失败步骤；局部资源仍由 errdefer 保护，目标容器尚未改动
var record = try decodeRecord(...);
errdefer record.deinit(gpa);
if (needs_index) try index.ensureUnusedCapacity(gpa, 1);
try table.ensureUnusedCapacity(gpa, 1);

// 2. 提交：全部不可失败；所有权在 put 时交给容器，随后作用域正常结束
table.putAssumeCapacityNoClobber(key, record);
if (needs_index) index.appendAssumeCapacity(key);
```

无法预留或拆出不可失败接口时，让可失败的发布调用成为该 `errdefer` 作用域的最后一步并立即正常离开，
由负责清理已发布容器的外层 owner 承担后续可失败步骤；或者在发布前登记精确的补偿回滚，
使失败时先撤销发布再释放局部资源，且两者不重复清理同一资源。

## 11. `air_extra` 借用纪律

`Sema.air_extra` 是 lowering 既读又增的单条数组，Zig 没有借用检查。
在数组增长前取得的切片在增长后指向已释放内存，Release 下不检查，会静默留下残值。
本 pass 边读 AIR 表边修改它，表增长时会重新分配，因此 append 前借出的体切片同样悬垂。

**写法**：

- body 一律经 `BodyRef`（偏移句柄，`get()` 每次从 live 表重算基址）或 `BodyCursor`（循环形态，
  `next()` 每步重算）持有；不得把体切片绑过可能 append 的代码。句柄活过回滚时，
  `abortCompilation("stale body handle")` 在所有构建模式下都会触发。
  从走查交出体的 helper 返回 `BodyRef`，不返回 `[]const Air.Inst.Index`。
- 写出 `air_extra` 时先计算容量，一次性 `ensureUnusedCapacity`，再借用，全程使用 `Assume*`；
  此后不再出现可增长的 `addExtra`/`append`。
- 所在函数可能 append 时，
  指令表通过 `AirView.tagOf`/`tagNameOf`/`typeOf`/`typeOfIndex`/`valueOf`/`mustLower`/`InstView.dataAs`
  每次现读，不绑定 `.items(.tag)` 或 `.items(.data)` 切片。`addExtra` 搬移 `air_extra`，
  `writer.` 追加搬移 `air_instructions`（通常同时搬移 `air_extra`）。两个切片原语（`Air.getMainBody`、
  `BodyRef.get`）只许立即使用。
- **跨调用不借**：`sema.resolveValue`、
  `pt.ensureFuncBodyUpToDate`（及经它到达的 `PerThread.analyzeFnBodyInner`）会重入 Sema；
  切片或 `AirView` 不得跨过这类调用。需要重入后读取时先保存偏移值，重入后再取表；`CallSite.decode`、
  `TaskSpawn.SpawnSite.decode` 是这种形态的实例。

**gate**：`work/gates/check-borrow-lifetimes.py`（gate `borrows`）的具名规则都是强制检查。
`slice_return` 要求切片返回函数的每个 `return` 都经 source-ast 证明为所属容器或文件根类型自身拥有的 `.items` getter；
`wrapper_slice` 拒绝把借用包在别名或结构体字段中；其余规则拒绝未证明返回与 append 后的旧视图。
修改体遍历后重跑 lowering pass 与 gate。

## 12. 外围派生记录与工具边界

日志 schema、gate 与工具脚本、取证与改名脚本、诊断文本、测试注释、
文档与讨论档都是代码的消费者或派生记录，不构成代码的设计约束。更准确的命名、
更统一的表示或更清晰的结构要求这些外围同步修改时，同步修改就是该次改动的完成条件。

- **同批同步**：日志事件名与字段名、`work/gates/check-log-schema.py` 的 allowlist、
  `docs/failure-handling.md` 的日志表，以及引用该符号的脚本、探针、测试与文档，
  必须与源码标识符在同一批改完。不得先改代码而让外围保留旧名，也不得保留旧日志键以避免修改 schema；
  旧名留在工具或文档中会形成看似有效、实际已不匹配的锚点，读者或脚本执行时才会发现失效。
- **改名验证**：改名的完成证明是双向的：源码内使用 `work/rename-identifiers.py`，
  全仓使用 `--verify-sweep` 证明旧名不再出现在受控文件；确有例外（改名审查档、
  第三方摘录）时用精确 `--except` 点名，不整目录豁免。
  `docs/naming.md` §11 第 4 步是命名审查中的具体流程。
- **工具失败先判真伪，再判归属**：gate、lint、审查脚本失败时，
  先回答“这段代码在编译期或运行期错在哪”。若存在真实错误，修改代码；若无法指出错误，
  只是工具的分析能力到不了那里，则属于**工具盲区**，修改工具。判据是失败所描述的对象：
  描述代码必须守住的不变量（`work-tree` 的收纳、日志 schema、`air_extra` 借用、schema 锁步）时遵守；
  描述工具自身视野（接收者类型推断不出、类型逃逸路径未跟踪）时补充工具。补充视野（多解析一种类型、
  多跟一条逃逸路径、多认一个调用形状）比为代码增加绕行成本更低，且一次修改对后续所有代码生效；
  绕行只作用于当前一处，并会随下次重命名或重构再次暴露。成本按同类形状还会出现几次评估。
- **禁止让代码形状迁就工具**：因为 gate 看不见某处调用而删除真实契约需要的 `pub`、修改导出面、
  拆分函数、改名或改变控制流形状，会把工具盲区变成代码的事实标准。确需临时绕行时，同时满足两项：
  在代码处注明“绕因是该工具的盲区”，并在 `docs/open-issues.md` 开条目说明盲区、修法与验收用例；
  缺少任一项按违反本规则处理。
- **可见性由真实外部命名需求决定**：声明只在另一个文件的源码必须显式命名它时才加 `pub`：
  另一个文件调用或读取它的名称，或公开签名、字段等跨文件契约要求调用方写出其类型名。
  这个真实使用点是 `pub-visibility` 的证据，声明必须有 `pub`。外部调用点通过类型推断、
  字段访问或方法调用即可消费返回值、无需写出声明或类型名称时，声明保持文件私有；
  返回私有类型并由调用方以推断类型持有是正常形状，不要求为了写出类型名而补 `pub`。
  不得为了给 `pub-visibility` 制造引用证据而在调用方补写显式类型标注
  （例如把 `const x = owner.make()` 写成
  `const x: Owner.PrivateType = owner.make()`）：
  推断类型足够说明没有外部命名需求，正确修复是去掉声明的 `pub` 并保留推断。
  gate 无法解析推断路径时按工具盲区处理，不通过加 `pub`、补类型标注或改变调用形状迁就工具。

**真正的约束**：上游 ABI、`docs/z-spec.md` 的语义与公开的扩展语法是契约，不属于外围；
它们变化时走各自的决策与兼容流程。本节约束派生记录跟随代码，不反向约束代码，
也不约束遵守 spec 与上游接口。

## 13. Zig 源码约定

- 修改上游文件时，每处新增代码的首行写 `// z-dialect:` 或 `/// z-dialect:` 段注，说明职责、
  时序与 guard 原因；无注释的新分支视为未完成。该标签只用于上游文件中的新增块；注释正文、
  打印文本与消息文本不重复该词；fork 自有文件不加标签。
- 新增 `AIR` tag 是 `z_lowering.zig` 的输入契约，其他层只做防御性透传；
  控制流展开留在 lowering pass（Sema 只做发射层合成）。
- **编译期剔除，不删除上游文件**：删除上游文件会产生 git diff 噪音并增加上游 rebase 冲突。
  统一方式是在 `dev.Env` 增加环境分支，配合 `Feature` 开关、分发点 `dev.check`（编译期失活）、
  `Config` 静默强制与 CLI 忽略对应 `-fno-*`。
- **Zig 语法要点**：块体 `for` 后不使用分号；`zcall`/`zfn`/`zfor` 是关键字，
  作为枚举成员或标识符时必须写成 `@"zcall"`/`@"zfn"`/`@"zfor"`；tag 名 `z_call` 不是关键字，
  `.z_call` 可以直接写。Ref 编码中 bit31 为 1 表示指令号，先按算术解码。
- **格式化**：一律使用仓库根的 `./zig fmt`（符号链接到 stage3）。
  系统 `zig`（stock 0.15.2）不识别 `zcall`/`zfn`/`zfor` 关键字，
  可能把 `@"zcall"`/`@"zfn"`/`@"zfor"` 的引号当作冗余删除，导致 fork 无法解析。
  `zig fmt` 只在同一编译器内幂等：fork 与 stock 的输出不同，stock 的输出不能通过编译；
  验证 fork 源码时不使用系统 `zig`。

## 14. ZIR 载荷锁步不变式

`lib/std/zig/Zir.zig` 的 `Inst.Data` 是无标签联合，Debug 下带有隐式安全标签；该标签不写入磁盘，
ZIR 缓存回读时由 `src/Zcu.zig` 的 `loadZirCacheBody` 使用 `Inst.Tag.data_tags[tag]` 重建。
Zig 的隐式标签按联合字段位置取值，因此 `Data` 的字段表与 `Data.FieldEnum` 成员表必须同序同数。
上游没有写下或检查这条约定；本仓用 gate 与运行期自检保证。
字段偏移与宽度可用 `work/instruments/zir-union-layout.zig` 实测。

修改 `Zir.Inst.Data` 时：

1. 新 ZIR tag 优先映射到已存在的 `FieldEnum` 成员。
2. 确需新增载荷时，`Data` 与 `FieldEnum` 必须按相同序号、相同位置添加，并一律追加到末尾，
   不插入中部。
3. 修改后运行 `work/gates/check-zir-data-lockstep.py`（已接入 `work/gates.sh`），
   并编译一次编译器源码；`Zir.zig` 中的 `comptime` 断言会在编译期拦下失步。
4. 布局前提由 `src/Zcu.zig` 的 `assertSafetyTagLayout` 在运行期自检。
