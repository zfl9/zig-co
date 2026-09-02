# 决策：推翻 M1 双参数化 —— z_fn 参数回归 ABI + 按需 spill（方向 B）

> 日期：2026-09-02 深夜 · 分支 `z-architecture-lazy-frame`
> 状态：**方向 B 已定 + 6.1（类型化 ABI）/ 6.3（allocator 独立）已定案**；
> 6.2（参数 spill 槽序）待细化。实施前需先讨论 6.2 并定 @spawn ZIR 形态。
> 关联：`docs/discussions/2026-08-25-m1-frame-task-rework.md`（被推翻的 M1）、
> `docs/discussions/2026-09-02-astgen-zfn-hidden-params.md`（AstGen 隐式参数后移）、
> `docs/discussions/2026-09-02-zig-0101-async-deepdive.md`（0.10.1 参照）。

## 0. 决策一句话

**z_fn 的用户参数从"M1 的 store 进 frame.params 槽（不进 ABI）"改为"正常参与
ABI 与泛型实例化（Zig 原生函数模型），仅对真正跨挂起存活的参数按需 spill
进帧（与 locals 同一 spill 机制）"。** frame.params 字段随之可删除——由
locals（含参数 spill 槽）覆盖。AstGen 隐式参数注入（4344-4362）一并后移
（见 astgen-hidden-params.md）。

## 1. 动机（用户原话要点）

1. **params 与 locals 本质无区别**——都可视作 locals，共同参与 spill 机制。
   有些参数可能并未真正跨越暂停点（只在 first yield 之前用一下），
   **目前无脑 store 到 frame.params 槽纯属浪费**。
2. **成熟 async/协程实现均如此处理参数**（Rust async / C++20 coroutine /
   其他编译器）：参数先按普通调用约定处理，挂起时把**仍存活**的量 spill
   进协程帧。
3. **frame.params 可能完全不需要**——直接由 frame.locals 覆盖（参数 spill
   槽 = locals 前缀）。
4. 代码干净化：消除全部 `-2`/`[2..]`/`j % len` 硬编码与 hack（泛型实例化
   comptime_args 错位、探测/正式两趟的 hidden 偏移、zReloadUserParams 的
   占位 undef 等），回归 Zig 原生"参数即参数"模型，方便 port 新版本 zig。

## 2. M1 回顾（被推翻的决策）

M1 定案（2026-08-25，m1-frame-task-rework.md）：
- actor ABI = `fn(task: *@Task(), frame: *Frame(f)) u8`——**无用户参数 ABI**
- 用户参数在调用点（@spawn/@resume/z_call）store 进 `frame.params.p{i}`，
  actor 体内引用参数 = 使用点从槽 load（zReloadUserParams 机制）
- AstGen 给每个 z_fn 注入 2 个无名 `*anyopaque` 隐式参数（ZIR 实体），
  Sema 用 hidden=2 偏移处理

M1 的**原始动机**（从其文档追溯）：
- 保证跨挂起参数存活（参数值在重放路径可用）——用"全部进帧槽"一刀切
- `@Task(f) → *@Task()` 前缀退化时 ABI 只含 task/frame（用户类型参数不进
  函数类型，帧类型自包含）

**M1 的问题（本次决策依据）**：
- 一刀切全 store：不跨挂起的参数也白存（浪费 + 每调用一次 memcpy）
- 与 Zig 原生函数模型分叉：泛型实例化（comptime_args 按 param_types.len）、
  参数类型推导、调用约定全部要特殊偏移适配 → `-2`/`[2..]`/`j % len` 层层
  hack（R5g/V82 3b 补丁叠补丁）
- 前端泄漏：AstGen 必须注入隐式参数实体（Sema ABI 知识进 AstGen）

## 3. 目标形态（方向 B，待细化）

```zig
// 目标：z_fn 与普通 fn 同构——ZIR 参数 = 用户参数（无隐式注入）；
// InternPool fn type 参数 = [task, frame, 用户参数...]？
// 或 [用户参数...] + task/frame 独立通道？——开放（§6.1）
z_fn worker(a: u32, b: []const u8) u32 { ... }
```

- **ZIR 层**：z_fn 的 fn_type/fn_decl 参数列表 = 纯用户参数（AstGen 无注入）
- **参数进入方式**：按普通函数分析（block.params = 用户参数）
- **task/frame 的获得**：由 Sema 在分析 z_fn 时合成（形态开放 §6.1——
  方案 1 讨论过 `.arg 0/.arg 1`（若 ABI 含 task/frame）或独立字段）
- **跨挂起存活判定**：探测趟已有的跨段检测（zCheckCrossSegmentUse /
  z_alloc_seq）扩展覆盖参数——只把"真跨挂起被读"的参数 spill 进帧
- **帧布局**：locals 段含参数 spill 槽（参数优先序？还是与 locals 统一
  交错序？——开放 §6.2）；`frame.params` 删除
- **泛型**：comptime_args 长度 = 用户参数数（含 comptime），无取模、
  无 hidden 偏移——回归 getFuncInstance 原生不变量（可去 getFuncInstanceZFn
  特化或减薄）
- **调用点**：@spawn/@resume/z_call 按普通调用传参（实参 → ABI 参数），
  帧只在参数跨挂起时由 prologue/重入段 spill

## 4. 参照：0.10.1 / 成熟实现

0.10.1 stage1 async（deepdive §4 帧排布）：
- async fn 帧 fields 含 `@arg0..@argN` + `@local0..@localM`——参数与 locals
  同帧
- 但 0.10.1 是"调用者建帧、async 调用不走普通 ABI"模型（awaiter 结构），
  参数直接从调用方写入帧——与我们的 task/frame 双 ABI 参数模型不同，
  不能直接照搬（我们保留普通调用约定，@spawn 返回 task 句柄）
- 溢出判定：`mark_suspension_point(scope)` + `scope_needs_spill`——只 spill
  跨挂起 scope 的量（参数同样按此判定，非一刀切）

Rust async / C++ coroutine：参数进入状态机（帧）仅在需要跨挂起时；
语言实现把"参数 + 局部"统一按 liveness/spill 处理。

## 5. 影响面（初步清单，实施前需逐项核实）

| 区域 | 现状 | 后移/方向 B 后 |
|---|---|---|
| AstGen 4344-4362 | 注入 2 隐式 *anyopaque param | 删除（z_fn 仅 is_z_fn 标志） |
| ZIR fn_type/fn_decl | 参数 = 2 隐式 + N 用户 | 参数 = N 用户 |
| InternPool fn type | param_types = [*anyopaque, *anyopaque]（M1） | 含用户参数（形态 §6.1） |
| block.params | 前 2 = task/frame（.param 指令填） | = 用户参数 |
| funcCommon 14426+ | z_hidden_params=2 偏移；effective_param_tys 截断 | 删偏移；正常构造 |
| PerThread 预填 2924-3045 | z_fn_hidden=2；用户参数 undef 占位 | 正常 arg 发射 + 参数 spill 判定 |
| zSpawnInstantiateGenericZFn 10838+ | param_insts[2..]、comptime_args[j%len]、user_params-2 | 回归原生（无偏移） |
| zReloadUserParams | 从 frame.params 槽重载用户参数 | 删除/并入 locals 重载 |
| zirZSpawn/zirZCall/zirZResume | 参数 store frame.params + 重放 load | 普通实参传递 + spill |
| 帧类型 params 字段 | frame.params.p{i} | 删除（locals 覆盖） |
| z_fn_user_param_tys / z_fn_local_tys | 分离两表 | 合并/简化 |
| 泛型实例化 | getFuncInstanceZFn 特化（去 assert） | 回归 getFuncInstance 或减薄 |
| CodeGen/ABI | actor fn(task, frame) u8 | 含用户参数（cc 待定） |
| ZIR 哈希/cache | 参数列表变化 | 一次性 cache 失效（已接受） |

## 6. 开放问题（实施前需讨论）

### 6.1 task/frame 在目标模型中的形态
- (a) 继续作 ABI 参数但类型化：fn type = [*@Task(), *Frame(f), user...]——
  调用点（spawn/resume/z_call）ABI 不动，只把 ZIR 实体注入改为 Sema 类型化
  合成。改动面最小、风险最低。
- (b) 完全脱离参数列表：task/frame 作为独立通道（类似 0.10.1 的帧指针
  非参数模型）——调用约定大改，@resume 直入段的取参机制重设计
- **已定：选 (a)**（用户拍板）——添加类型信息有用，*anyopaque 类型擦除
  指针不安全。

**可行性核查（2026-09-02 夜，已确认无类型环）**：
- 当前类型图：Frame(f) = {index, params, locals, children, result} 不引用
  fn type；Task(f) = {header, root_frame: Frame(f)}；Task() = {header}；
  fn type = {*anyopaque, *anyopaque}→u8 不引用 Task/Frame（M1 用
  *anyopaque 正是因为避免引用）。
- 方向 B 类型化后：fn type → *@Task()（→ TaskHeader，无环）✓；
  fn type → *Frame(f)（→ 用户参数类型/locals/children/result，无 fn type
  回边；自递归 z_fn 已禁用）✓。
- **唯一障碍是合成时序**：funcCommon 当前 fn type 先建（14590）、帧/task
  类型后建（14650+）。类型化要求 *@Task()/*Frame(f) 先于 fn type 可得——
  需调时序（Frame 不依赖 fn type，可提前合成；或帧类型继续懒建 + fn type
  引用处懒解析）。实施时细究（与 C1 lazy shell 的交互）。

### 6.2 参数 spill 槽序与 locals 的关系
- 参数 spill 槽 = locals 前缀（参数先于局部声明）？
- 还是与 locals 统一按分析序交错？
- 参数 spill 判定与 locals spill 判定同一套（zCheckCrossSegmentUse 扩展）？
- 帧 `result`/`index`/`children` 之外，params 字段删除后 extern struct 布局
  的稳定性（探测/正式两趟槽序一致）

### 6.3 @spawn 的 allocator 形态（用户指出，已定）
现状：@spawn 现形态 `.call(z_spawn_kw)` args_body = [allocator, 用户实参...]
——allocator 混在参数列表导致 args_len-1 等偏移、泛型实例化 args_body[j]
与 param_insts 对齐依赖 allocator_end 顶替用户0 起点的脆弱巧合。

**已定：allocator 做成真正独立的 builtin 参数**（不复用 .call args 容器）
——用户定性混入 @call 路径纯属"偷懒"，不干净。用户签名
`@spawn(allocator, f, args)` 是否保留待定（若 allocator 独立成 builtin
操作数，则用户签名/语法可能也要调整——见下）。

**allocator 必须保留的理由（用户澄清内存模型）**：
- 异步 task 必须堆分配（root 帧生命周期脱离调用栈）——allocator 必需
- task 内部 z_call 寄生在 caller_frame.children.c{i} 槽（同一 task 内存块内）
- **整个异步 task 只需一次内存分配**，内部 z_call 全部"内联"进 task 内存块
  （children 槽），缓存友好

**ZIR 形态候选**（实施时细化）：
- @spawn 不用 .call(z_spawn_kw) 容器，改专用 extended 指令/独立操作数：
  allocator 为第一操作数（独立字段），args 为独立参数表（长度 = 用户数，
  无 allocator 混入）→ 消除全部 -1/顶替偏移
- 用户签名 `@spawn(allocator, f, .{args})` 可保留（语法不变，仅 ZIR 内
  部干净），也可改 @spawn(f, .{args}, allocator) 等——倾向保留现签名，
  减少用户代码 churn（待定，可与 AstGen 清理一并评估）

### 6.4 与 AstGen 隐式参数后移的关系
方向 B 天然包含后移（ZIR 无隐式实体 = 后移完成）。但后移本身（方案 1：
Sema 合成 .arg 0/1）在"保留 M1"下也成立——**方向 B 是后移的超集**。
已定 6.1（类型化 ABI 参数）+ 6.3（allocator 独立）后，实施顺序明确：
一并实施（避免两轮 ZIR 哈希变动）。

### 6.5 帧模型文档更新
`docs/sessions/2026-09-02-frame-model-final.md` 的 Frame 模型
{index, params(user), locals, children, result} 需更新（params 字段删除，
参数 spill 并入 locals）。

## 7. 结论

- 方向 B 已定（用户拍板）：参数回归 ABI + 按需 spill，frame.params 删除。
- 实施前先讨论 §6（尤其 6.1 task/frame 形态、6.3 @spawn allocator）。
- 本文档为决策锚点；讨论定稿后更新为本决策的实施细则。
