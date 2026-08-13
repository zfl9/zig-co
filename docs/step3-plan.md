# 步骤 3 计划：Sema 层（z_fn 标记 → 帧类型 → z_yield 真实现）

> 状态：设计定案，等待步骤 2 构建验证完成后开工。

## 3.1 z_fn 标记链（已完成编码，随步骤 2 构建）

| 层 | 改动 |
|---|---|
| Parse | `parseFnProto` 接受 `keyword_z_fn`（fn_token 存 z_fn token） |
| Ast | `Full.FnProto.Components.fn_token` 直接存 z_fn token（**零结构改动**） |
| Zir | `FuncFancy.Bits` 加 `is_z_fn: bool`（u32 布局不变，u23→u22 pad） |
| AstGen | `fnProtoExprInner`/`fnDeclInner` 的 addFunc 按 `tokenTag(fn_token) == .keyword_z_fn` 传标记 |

**Sema 读取点**：`zirFuncFancy`/`analyzeFnBody` 处读 `bits.is_z_fn`，设置 `sema.func_is_z_fn`。

## 3.2 帧类型构建（@Frame）

**位置**：analyzeFnBody 完成时（Zcu/PerThread.zig analyzeFnBodyInner 中 sema.analyzeFnBody 返回后），
仿 resolved_error_set 的注册机制。

**合成 struct**（InternPool 类型）：

```zig
@Frame(f) = struct {
    index: u32,                    // 2k = 在挂起点 k 恢复；全1 = 完成
    canceled: bool,
    event: Event,                  // 编译器内建 union(enum){ none, canceled }（二期扩事件源）
    params: struct { ... },        // 参数槽（参数提升）
    locals: struct { ... },        // 跨挂起局部变量（一期：全量 spill）
    children: union { ... },       // z_call 点（单 union 全聚合，零分析）
    result: 返回类型,              // 用户返回值槽
};
```

**依赖顺序**：parent 的 z_call 点需要 child 的 @Frame(child)——child 函数体分析完成时注册其帧类型，
parent 分析时查表（递归依赖自然满足，z_call 目标 comptime 可解）。

## 3.3 z_yield 真实现（zirSuspendBlock 替换 failWithUseOfAsync）

**AIR 生成**（普通指令 + 新标记）：
- 新 AIR 指令 `.suspend_point`（携带挂起点编号；pass 消除，后端零感知）
- z_yield 处生成：`store self.index = 2k` + `ret yield 信号`（actor 返回值）
- 恢复点：函数入口 `switch_br(self.index)` 分发（pass 生成）

**actor 形态**：`fn(self: *Frame) YieldSignal`（编译器内部；YieldSignal = enum{ yield, done }）

**用户 return**（zirRetNode/analyzeRet 特殊化）：`store self.result = 值` + `ret done`

## 3.4 z_call / z_spawn（zirCall 的 modifier 分流）

- `.z_call_kw`：callee 必须 comptime 可解且是已注册 z_fn → 生成：
  参数提升入子帧 params 槽（求值一次）→ `call 子.actor(&子帧)` →
  `switch_br(actor 返回值)`：done → 读子帧.result 继续；yield → store 父.index + ret yield（级联）
  → 级联取消检查（父.canceled → 完成路径）
- `.z_spawn_kw`：构造根帧值（参数提升）+ 启动到首个挂起点，结果 = 帧值（拷贝语义，纯值安全）

## 3.5 AIR pass（新文件 src/Air/ZLower.zig，analyzeFnBodyInner 后注册）

1. 扫描 `.suspend_point` → 段切分
2. 段块化：每段包 block（显式 body = 指令索引列表，**无需物理重排**）
3. 入口分发器：`switch_br(self.index)`（else → 段 0）
4. `.suspend_point` 展开：`store index` + `ret yield`
5. 指令索引 remap（新指令插入 → 全量重映射）

## 3.6 帧方法注入（done/resume/cancel/is_canceled/destroy）

@Frame 类型携带编译器生成的方法 decl；一期先做 done()/resume(ev)/cancel()/is_canceled()。

## 3.7 风险与坑（预判）

1. `ret` 在函数体中部出现（z_yield 处）——AIR 允许，但 Liveness/Verify 可能断言（需验证）
2. actor 返回类型与用户返回类型分离——analyzeRet 的类型检查要分通道
3. switch_br 的 else 语义（index=0 首入）
4. 帧类型递归（children 含 @Frame(child)，child 的 locals 含……无递归——只有子帧值嵌套）
5. 错误返回路径（errdefer 与 z_yield 交互）——一期：z_yield 与 errdefer 互斥检查？

## 3.8 挂点定位（2026-08-14 凌晨实测）

| 挂点 | 位置 | 说明 |
|---|---|---|
| `zirSuspendBlock` | `src/Sema.zig:5829` | 现状：failWithUseOfAsync。已改为区分 z_yield（空 body）与骨架 suspend（非空 body），z_yield 报 "frame machinery not implemented yet"（块 A ✓） |
| `analyzeRet` | `src/Sema.zig:18722`（zirRetNode → analyzeRet） | 用户 return 特殊化点：store self.result + ret done |
| `zirFuncFancy` | `src/Sema.zig:25363` | FuncFancy.Bits 读取点（is_z_fn 已就位，此处读入） |
| `analyzeFunc` | `src/Sema.zig:9190` | 函数分析入口（actor 签名变换点） |
| pass 注册 | `src/Zcu/PerThread.zig:2786`（analyzeFnBodyInner） | sema.analyzeFnBody 返回后跑 ZLower pass |
| 帧方法注入 | 帧类型合成时 | done/resume/cancel/is_canceled/destroy 作为 @Frame 的 decl |

## 3.9 帧类型 InternPool 构建（下一步开工点）

1. **YieldSignal**：内建 `enum { yield, done }`（actor 返回类型，InternPool enum 构建）
2. **Event**：内建 `union(enum) { none, canceled }`（帧.event 字段类型）
3. **@Frame(f)**：合成 struct（index/canceled/event/params/locals/children/result），
   在 analyzeFnBody 前基于签名构建（self 参数类型 = *@Frame(f) 需要先建帧类型）
4. **注册表**：Zcu 或 PerThread 加 `frame_ty_by_func: AutoHashMap(InternPool.Index, InternPool.Index)`
   （z_call 查 child 帧类型用）

**构建顺序**：YieldSignal/Event 内建类型 → 帧类型合成（先最小：index+event+result+params）→
analyzeFunc 变换（self 参数 + 返回类型）→ zirSuspendBlock/analyzeRet 真实现 → pass → 方法注入。

## 3.10 InternPool 帧类型合成（2026-08-14 凌晨实测结论）

**入口**：`InternPool.getStructType(gpa, tid, StructTypeInit, replace_existing)`（src/InternPool.zig:8874），
返回 `WipNamespaceType.Result`；reified key 需要 `zir_index: TrackedInst.Index` + `type_hash: u64`。

**字段/方法添加**：`WipNamespaceType`（src/InternPool.zig:8805）——addFieldName（3722）等底层 API；
方法 decl 需要合成 ZIR decl 指令（`declaration` 指令 + body）——这是方法注入的主要成本。

**实测结论**：合成带命名空间（字段+方法）的 struct 类型是底层 API（LoadedStructType/local extra），
直接合成成本高。**建议绕行方案**：

1. **帧类型 = 匿名/简化 struct**：一期只合成字段（index/event/result/params），**不做方法注入**——
   帧操作（done/resume/cancel）用编译器 builtin（`@zResume(&root)` 等，BuiltinFn.zig 注册）先跑通
   语义，方法形态二期再注入（方法 = decl 合成，可复用 ztask 的 Task 方法映射）。
   **注：语法层 root.resume() 已支持——方法查找失败会报 "no member named resume"，
   二期加 decl 后自然接通。**
2. **帧类型注册**：Zcu/PerThread 加 `frame_ty_by_func: AutoHashMap(func → frame_ty)`，
   analyzeFnBody 前按签名合成（self 参数类型需要 *Frame，先合成后变换）。
3. **actor 变换**：analyzeFunc（src/Sema.zig:9190）处——z_fn 的 func 类型替换为
   `fn(self: *Frame) YieldSignal`，参数列表插入 self；`sema.fn_ret_ty` 保持用户类型（return 检查用）。

**风险**：analyzeFunc 变换影响泛型实例化/inline 调用路径（函数类型在 InternPool 的缓存），
需要逐个验证；建议先用非泛型 z_fn 验证全链路，再放开泛型。

## 3.11 重大简化：无 pass 方案（2026-08-14 凌晨发现）

**AIR block 的 body 是显式指令索引列表（`Block.body_len` + trailing 索引数组），物理顺序任意，
block 指令可先占位后填 body！** 因此**不需要独立 lowering pass**——Sema 分析时直接生成
挂起语义：

```
// 函数入口（分析 body 前，预扫描 ZIR 得到挂起点数 N）：
//   1. 占位发出 block_0..block_N（空 body）
//   2. 生成 switch_br(self.index) { 0 → br block_0, 2 → br block_1, ... }
//      （prong body = [br block_k]，block_k 已占位 ✓）
// 函数体分析（线性）：
//   段 0 代码...
//   z_yield: 记录段 0 指令范围 → setBlockBody(block_0) → store self.index=2 → ret .yield
//   段 1 代码...
//   z_yield: setBlockBody(block_1) → store self.index=4 → ret .yield
//   ...
//   函数尾: setBlockBody(block_N) → ret .done
// 用户 return: store self.result → ret .done
```

**要点**：
- 段间无数据引用（局部变量全帧化）→ 物理顺序任意合法（SSA 定义先于使用仍满足：段 k 指令
  物理在段 k+1 前）
- ret 出现在函数体中部：AIR 合法（后端生成 LLVM IR 后 unreachable 代码由 LLVM 处理）
- 预扫描 ZIR 函数体统计 suspend_block 数量（`fn_info.body` 深度遍历，注意嵌套 block）
- Sema 状态：`z_fn_state = { frame_ptr, blocks[], cur_seg_start, suspend_count }`（Sema struct 加字段）

**待解**：函数类型变换（加 self 参数 `fn(self: *Frame) u8`）仍不可避免——
`func.ty` 在 InternPool 缓存，影响调用方（z_spawn）与泛型实例化；建议先验证
非泛型 z_fn + 直接 z_spawn 调用路径。

**收益**：省掉 pass 的全部工作（指令重排/remap/验证器交互），Sema 单点实现。

## 3.12 函数类型变换：候选方案（2026-08-14 凌晨分析）

**核心难点**：actor 需要 self 参数（帧指针），但函数类型 `func.ty` 在 InternPool 缓存，
且 ZIR param_body 与 param_types 必须同步。**必须的变换**：`fn(params...) T → fn(self, params...) u8`
（self = 帧指针，u8 = yield 信号；用户返回类型 T 保存用于帧的 result 槽）。

**候选 A（*anyopaque self）**：AstGen 对 z_fn 参数列表前插 `param(self: *anyopaque)`
（内建类型，astgen 可写）；zirFuncFancy 变换函数类型（param_types 前插 *anyopaque、返回 u8）；
analyzeFnBodyInner 把 self arg 特判为帧指针（ptrCast 到 *Frame）。
- 优点：非泛型，单实例，类型系统一致；
- 难点：用户返回类型 T 需在变换时保存（func → T 映射，帧类型合成用）；
  ZIR param 指令的类型 body 需生成 ptr_type 指令（可查 Zir 的 ptr_type 指令格式）。

**候选 B（anytype self）**：param_anytype → 泛型实例化（调用处传 *Frame → 单实例）。
- 缺点：用户返回类型在实例化后丢失（u8 覆盖声明类型），需额外映射；泛型机制绕路。

**推荐 A**。下一步：验证 Zir ptr_type 指令格式（或复用 param 的类型 body 生成路径，
在 fnDeclInner 参数循环前直接构造 `ptr_type(anyopaque)` 指令序列）。

## 3.13 今晚收尾状态（2026-08-14 03:10）

- ✅ 步骤 1–2 语法层完整（构建全绿）
- ✅ 块 A：zirSuspendBlock 区分 z_yield（报明确错误）
- ✅ 无 pass 方案定案（§3.11）
- ✅ 函数类型变换候选方案 A（§3.12）
- ⏳ 步骤 3 主体（帧类型合成 + actor 变换 + z_yield/z_call/z_spawn 语义）——下一步开工点：
  候选 A 的 ZIR param 类型 body 生成（§3.12）
