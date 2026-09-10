# Handoff: tests-reject 三用例攻坚 + 帧布局架构调研（2026-08-30）

> 本文档承接 V82-3e（alloc-free-cross 转正 + 双矩阵 268/268 全绿）之后的新任务：
> 根治 tests-reject 下最后三个在账用例。前半是已完成的代码修复与定位，后半是
> 围绕"表达式跨段帧化"的架构调研（官方 Zig 0.10.1 / LLVM / GCC 对照），
> 以及待确认的行动方向。

---

## 1. 三个在账用例与依赖拆解

| 用例 | 期望 | 依赖"表达式 const 帧化"决策？ | 真正障碍 |
|---|---|---|---|
| fail-splititerator-ptr-cross.zig | 16 | **强依赖** | `first = it.next().?` 无 alloc 表达式跨段（见 §2.3） |
| fail-arena-methodchain-cross.zig | 42 | 弱依赖 | ① 方法链中间值 `arena.allocator()` 无槽可落（V81 定性）；② 链尾 alloc 是泛型方法——**zGenericMethodRetTy 已打通**（本次修复） |
| fail-anon-struct-field-read-cross.zig | 5009 | 不依赖 | 匿名 struct 类型声明期不可解——zExprStaticType 无 .extended/struct_decl 分支 → 路径 A（~150 行，见 §6.3） |

**共同底层件**：`zExprStaticType` 的扩展（optional_payload_safe / field_call / struct_decl 分支）——
三个用例都要它，与 A/B 决策无关，无论如何都做。

---

## 2. splititerator-ptr 攻坚：两个根因已修复（Sema.zig，未提交）

### 2.1 根因一：namespace 函数首个真实参数被误当 self 跳过（is_container_call）

- 现象：`std.mem.splitScalar` 的泛型 ret_ty 求值崩，ret_ty body 引用 %17278（param T）落空。
- 根因：zGenericMethodRetTy 的 param 扫描用 `first_real` 跳过第一个真实参数（假设是 method 的 self），
  但 splitScalar 是 **namespace 函数**（`std.mem.splitScalar`，obj = 容器 `std.mem`），无 self——T 被误跳过。
- 修复：
  - `zFieldCallObjTy`（Sema.zig 3361）新增输出参数 `is_container_call: *bool`；
    `.field_ptr` 分支（obj = namespace 容器指针）与 `.decl_val/.decl_ref` 容器分支置 true。
  - 沿 `fieldCallRetTy → zirStructMethodRetTy → zGenericMethodRetTy` 传递；
    `first_real` 只在 `has_self`（= !is_container_call）时跳过。
- 已确认：QDIAG 显示 `ZGMRT ret=struct`——splitScalar 泛型 ret_ty 求值成功。

### 2.2 根因二：浅拷贝调用方 inst_map 被 realloc free（use-after-free）

- 现象：分析期 `analyzeArg` 的 `typeOf(uncoerced_arg)` 崩，Air OOB；
  QDIAG 铁证 `UARG ref=2863311530 (0xAAAAAAAA)`——未初始化内存。
- 根因：zGenericMethodRetTy 的 `generic_inst_map` 曾改为**浅拷贝调用方 map**
  （`.items = sema.inst_map.items`）；`ensureSpaceForInstructions` 扩容 realloc 时
  `allocator.free(map.items)` 释放**调用方共享数组** → 分析期 sema.inst_map 悬垂 → resolveInst 读垃圾。
- 修复：改回**独立空 map**（`InstMap = .{}`）+ `ensureSpaceForInstructions` 覆盖
  `fn_info.param_body` 与 `fn_info.ret_ty_body` 两段（嵌套 analyzeCall 的
  analyzeArg `putAssumeCapacity` 需要 ret_ty body 范围的容量）。
- 已确认：编译器不再崩溃（rc=134 → rc=1 优雅错误），`it` 迭代器帧化成功，
  `it.next()` 跨段方法调用可用。

### 2.3 剩余最后一个错误（当前阻塞点）

```
tests-reject/fail-splititerator-ptr-cross.zig:25:17: error:
value computed before the suspend point would be lost on resume
    return first.len * 10 + nxt.len + n * 5;
```

- `const first = it.next().?`——AstGen 生成**无 alloc 纯表达式**
  （`%32 = optional_payload_safe(%30 = field_call next)` + `%34 = dbg_var_val(%32, "first")`）。
- scanZFnLocals **只帧化 alloc 绑定变量**（alloc_inferred*/alloc/alloc_mut），表达式 const 不帧化。
- first 跨段使用（return 时）→ zChainRootKind 链根 .none → "value computed before suspend" 拒绝。
- **语义上是我们的实现缺口**：官方 async 语义里 const 局部跨 await 必须存帧。
- first 求值有副作用（it.next() 推进迭代器）→ 不可重放 → 必须帧化，不能重算。

---

## 3. 修复方案（方案 A/B，待用户最终确认）

**共同骨架（三个必做件，无法绕开）**：
1. **scan 期登记**：哪些 dbg_var_val 表达式需要帧槽 + 类型（帧类型 scan 期合成，槽数固定）
2. **分析期 hook**：`zirDbgVar`（dbg_var_val 紧跟表达式求值，AIR 值已在）→ emit store 帧槽
3. **消费层豁免**：`zCheckCrossSegmentUse` 对登记过的指令 → 现发帧槽 load（复用 is_frame_load / zReloadZCallResults 模式）

**方案 A：精确登记**——scan 期 ZIR 操作数引用分析，只登记真正跨段的（~80 行引用分析，复杂度高）。
**方案 B：保守登记**——挂起前所有具名 const 表达式都登记（遍历已有 zWalkBodyInsts，实现量减半）。
**方案 C（排除）**：错误路径延迟提升——store 必须落在挂起点前（重放从 label 开始），时序不可行。

**当前倾向（用户已认可方向）**：参考 GCC 思路（见 §5.3）——方案 B 保守登记起步。

### 3.1 远期架构钩子（增量路径保证，必须遵守）

**目标**：远期 Rust 级精确（borrowck 后数据流决策）必须是**增量**——复用现有资产，不推翻重构。

**已验证的资产复用点**（远期 Rust 级精确 = 增量替换决策逻辑）：

| 资产 | 现状 | 远期复用 |
|---|---|---|
| `zCheckCrossSegmentUse`（5173） | 分析期精确判"哪个 AIR 指令跨段被用" | **= Rust 的 MaybeLiveLocals 对应物**（已是精确活跃性） |
| `z_inst_seq`（AIR 指令→定义段） | 分析期记录 def 段 | = MIR 的 def 位置 |
| `z_suspend_labels` / `z_yield_seq` | 挂起点集合 | = MIR 的 Yield terminator 集合 |
| `scanZFnLocals` / 槽号机制 | scan 期登记局部槽 | 槽号机制保留，**决策来源换掉** |
| `synthesizeZFnFrameType`（1461） | 前置合成 | 保留，**内容按新决策填充** |
| children union 机制 | 静态嵌入 | **完全保留**（不动） |
| 帧指针派生（z_frame_ptr） | 分析期 | 保留（槽号变则指针偏移变，但机制不变） |

**方案 B 代码形态的三条硬要求**（为远期留钩子，否则迭代成本高）：

1. **scan 期只登记"候选"（类型 + 位置），不登记"必然进帧"**——分析期用
   `zCheckCrossSegmentUse` 判据**激活/惰性化**。远期只需把"保守激活"改为"精确激活"
   （复用同一判据），scan 登记表结构不变。
2. **槽号分配在分析期**（需确认现状）——若 scan 期已定槽号，远期改分析期分配即可。
3. **帧类型合成保持**（synthesizeZFnFrameType 不动）——远期只是"合成内容"变化。

**同一套骨架**：scan 登记候选 → 分析期激活 → 槽位分配 → 帧合成。远期只改"保守激活"
→"精确激活"，不推翻重构。

---

## 4. 官方 Zig 0.10.1 async 调研（ref/zig-0.10.1/stage1_analyze.cpp）

### 4.1 spill 决策（6860-6890）——指令级，分析完成后

遍历函数所有 IR 指令，对每条：
- 跳过自管理指令（await/var_ptr/alloca/spill_begin/spill_end/noop_cast）
- `value->special != Runtime` 跳过（comptime 已知）
- `ref_count == 0` 跳过；类型零位跳过
- **`scope_needs_spill(instruction->scope)`** —— 指令所在作用域含挂起点 → `instruction->spill = ir_create_alloca(...)`

**粒度：指令级 + 作用域近似（scope 含挂起点就 spill，宁多勿少）**。
**天然覆盖表达式中间值**（`foo() + await z` 中 foo() 结果也 spill）——这正是我们 first 缺口。

### 4.2 帧布局（6910-6970）

帧 struct 字段 = @fn_ptr + @resume_index + @awaiter + 结果槽 + 所有参数 + **所有 alloca（spill 槽）**。
alloca 的 `field_index` 记录帧内位置。

### 4.3 child frame 机制（6737-6800）——与我们的 children union 同构！

```
all_calls_alloca = ir_create_alloca(..., "@async_call_frame")   // 单一共享缓冲区
for each async call:
    callee_frame_type = get_fn_frame_type(callee)   // 触发 callee 帧解析
    analyze_fn_body(callee) + analyze_fn_async(callee, true)   // 完整分析 callee
    type_resolve(callee_frame_type)                 // callee 帧大小确定
    largest_call_frame_type = max(callee abi_size)  // 取所有 callee 帧最大者
all_calls_alloca->type = *largest_call_frame_type   // 单一 alloca 用最大类型
```

**本质 = union**（max-size 共享缓冲），与我们的 `children: union { c0: F0, c1: F1, ... }` 完全同构。
唯一区别：官方运行时共享 alloca + 类型擦除（槽号动态），我们显式 union 类型（槽号静态）。

**官方怎么解决"后置死锁"**：父帧 resolve **主动触发 callee 完整分析**（正向依赖：
callee 分析 → callee 帧定 → 父帧取 max 嵌入），循环用 `resolve_loop_type` 检测（"depends on itself"）。
**我们的 scanZCallTargets（scan 期主动触发 callee 声明分析）与官方同构。**

### 4.4 结论

- **"父嵌子"两个架构相同**（都是"触发 callee 先解析"的正向依赖，无死锁）。
- **真正差异只在"父帧 locals/spill 的决策时机"**：官方后置（分析完成后）→ L1 精确；
  我们前置（scan 期）→ L1 保守。
- **后置并不需要改变 children 机制**——印证"分块后置"判断：children 静态块保持 scan 期，
  locals/表达式动态块可移到分析期。

---

## 5. LLVM / GCC 调研

### 5.1 LLVM 协程（ref/llvm/Coroutines-20.x.rst）

- **coro.id.async**：前端给 initial size，lowering 扫描协程体后**把实际 frame 需求写回
  async function pointer struct**（"Lowering will update the size entry"）——帧大小延迟 write-back。
- **分配不是强制 malloc**：coro.alloc/coro.free 协议支持 **allocation elision**（协程完全内联后
  帧变调用者静态 alloca，malloc/free 消除）。但消除依赖通用 inlining pass（"currently ineffective
  at statically eliminating allocations after fully inlining"）——**不保证**。
- **对照**：LLVM 的 malloc 是"通用 IR 的保守默认"；我们的静态帧是**编译期语义保证**
  （不依赖内联、确定性零分配）——这是前置布局的价值，不是缺陷。

### 5.2 GCC coroutines（ref/gcc/coroutines.cc.gcc16）

- **B 阶段分析**：`register_local_var_uses` 为**每个局部变量**（BIND_EXPR vars）在帧里留位
  （不是表达式中间值）。
- **临时值提升**：`maybe_promote_temps` / `flatten_await_stmt`——**await 表达式的 compiler
  temporaries 提升为帧变量**（CO_AWAIT_EXPR 的临时 awaitable）——**这正是我们 first 场景的参照**。
- **C 阶段**："the actual size computation is **deferred until late in the middle end**"
  ——保守帧布局 + 后期精化（优化可 elide 未用帧项）。
- **结论**：GCC 的 maybe_promote_temps = 我们的方案 B（保守登记表达式 const）**同构**，
  且有"conservative frame layout"业界先例背书。

### 5.3 四家对照表

| | 决策粒度 | 决策时机 | 中间值覆盖 | 帧大小 |
|---|---|---|---|---|
| LLVM | 指令级（live-across-suspend） | IR lowering | ✓ 完整 | 延迟 write-back |
| GCC | 局部变量 + await 临时值 | GIMPLE 分析 | ✓（临时提升） | 保守 + 后期精化 |
| Zig 0.10.1 | 指令级（scope_needs_spill） | IR 分析后 | ✓ 完整 | 后置（惰性 resolve） |
| Rust | 局部级（数据流不动点） | MIR（borrowck 后） | ✓（StorageLive 标记） | **编译期前置** |
| **我们** | 变量级（alloc 绑定） | **scan 期（前置）** | ✗（first 缺口） | 前置静态 |

**后置三家（LLVM/GCC/Zig 0.10.1）的共同前提**：调用点不需要完整帧类型
（LLVM: initial size + 延迟补齐；GCC: frame_size 参数后期提供；Zig: @asyncCall 传 *anyframe 擦除）。
**Rust 是例外——它编译期前置大小**（详见 §5.4），与我们的前置同阵营。

## 5.4 Rust async 调研（ref/rust/coroutine_layout.rs，gh 获取）

### 5.4.1 大小时机：编译期前置（与我们一致）

- `size_of::<MyFuture>()` 编译期可求：`layout_of` → `ty::Coroutine(def_id, args)` 分支 →
  `tcx.coroutine_layout` → `cx.calc.coroutine(...)`（rustc_ty_utils/src/layout.rs:552-608）。
- **但 layout_of 对 Coroutine 在 TypingMode::PostBorrowck 之前返回 `LayoutError::TooGeneric`**
  （layout.rs:559-566）——**大小在 borrowck 之前不可求，borrowck 之后才可求**
  （借用分析影响布局：borrowed locals 必须跨挂起保留）。

### 5.4.2 核心机制：locals_live_across_suspend_points（coroutine_layout.rs:83-199）

**4 个数据流不动点分析**（MIR 层，borrowck 后）：

| 分析 | 作用 |
|---|---|
| `MaybeStorageLive` | 局部存储生命周期（StorageLive/StorageDead 显式标记） |
| `MaybeBorrowedLocals` | 曾被借用（借用的局部必须跨挂起保留） |
| `MaybeRequiresStorage` | 需要存储的局部（storage + 借用） |
| `MaybeLiveLocals` | 普通活跃性 |

- **对每个挂起点（Yield terminator）**：取该点"活的局部" ∩ "需要存储的局部" → 该点必须保存的局部
- **并集** = 所有跨挂起保存的局部（`saved_locals`）
- **immovable coroutine**（!movable）：union borrowed_locals（借用保守保留，直到 StorageDead）
- 借用处理：MaybeBorrowedLocals（借用跨挂起保留，raw 引用永远假设存活）

### 5.4.3 布局：compute_layout（coroutine_layout.rs:334）

- **枚举变体布局**：每个挂起点 = 一个 variant，**每个 variant 只含"该点活的局部"**（variant_fields）
- **storage_conflicts**：同时活的局部不能重叠（BitMatrix）→ 布局器用冲突矩阵**复用存储**
  （不同挂起点不同时活的局部可重叠字段）
- 保留 3 个保留 variant：UNRESUMED / RETURNED / POISONED
- **比我们 union 更精细**：我们 union 成员 = z_call 目标（每调用一个槽），Rust 是
  "每挂起点一个 variant，字段按活性复用"

### 5.4.4 状态机（coroutine_drop.rs）

- `make_coroutine_state_argument_indirect`：状态参数间接化（resume index 存帧）
- 每个状态（variant）一个恢复块，drop 时按状态分派清理

### 5.4.5 对照与启示

| 维度 | Rust | 我们 |
|---|---|---|
| 大小时机 | 编译期（**borrowck 后**） | 编译期（**scan 期**） |
| 跨挂起决策 | **4 个数据流分析**（不动点） | **scan 期 ZIR 静态扫描** |
| 局部生命周期 | **StorageLive/StorageDead 显式标记**（MIR 生成） | **alloc 绑定 + dbg_var_val**（ZIR） |
| 布局 | 每挂起点 variant + 字段活性复用 | children union + 局部槽（固定） |
| 状态机 | state 分派 + drop 清理 | resume index + z_suspend_labels |

**关键启示**：Rust 证明"**大小前置**（编译期布局）与**精确决策**（borrowck 后数据流）可以并存"
——前置布局 + 分析期精化决策是 Rust 的架构，也是我们"分块后置"（静态块 scan 期 +
动态块分析期）的蓝图。

**但注意**：Rust 能做到 borrowck 后决策，因为它**有 MIR + 多遍管线**（borrowck 是独立
pass，布局在它之后）。我们**单遍 Sema** 没有这个窗口。**Rust 的"前置布局 + 后置决策"
依赖 MIR 多遍**——我们若要完全复制，需要 MIR 式多遍（数周级）。

**务实结论（不变）**：Rust 证明"编译期大小 + 精确决策"是可行且业界标准的架构，但它的
精确决策依赖 MIR 多遍。我们**单遍 Sema 约束下**，先按"scan 期保守登记（方案 B）+
分析期精化"收三用例；**远期**若要 Rust 级精确，需要引入 MIR 式多遍（记录为远期架构方向）。


---

## 6. 关键架构讨论结论

### 6.1 @spawn 擦除句柄（*@Task() 不绑定 f）

- **擦除本身问题不大**（调用方只读 rt.result，信息隐藏更干净；@Task() 全局单例已有）。
- **但擦除只是后置的必要非充分条件**。真正的门槛：
  - **单遍架构**：AIR 分析期单遍生成，槽号生成时必须定（deriveZLocalPtr(i)/zReloadZCallResults
    按 scan 槽号）。官方/GCC/LLVM 能后置是因为有**中间 IR + 多遍 lowering**——我们没有
    "分析完补帧槽"的 pass。**要后置需先建多遍 lowering（核心工程量）**。
  - **children union 改指针（动态分配）**：性能倒退，**用户明确否决**。
- **结论**：真后置（多遍）是数周级重构 + 性能净损失（children 动态分配），不碰。

### 6.2 children union 静态约束（用户核心卖点）

- z 核心卖点：**task 级可动态分配（size 可延迟 write-back），但 task 内部 z_call 链
  （children 静态 union）必须静态**——最大程度消除动态内存分配、缓存友好、
  避免 C++/Zig 0.10.1 那种 awaiter 反向指针链（callee 完成后沿函数指针链反向 jmp，伤性能）。
- **children 静态嵌入不可改**。

### 6.3 帧最小化（L1 槽位消除）能力边界

| 维度 | 前置（现状） | 后置（分块折中） |
|---|---|---|
| L1 表达式中间值 | 盲区（scan 推不出类型/判不出跨段） | **精确**（分析期 def_seq 已知） |
| L1 控制流分支 | 近似（静态判定偏保守） | **精确**（分支已展开） |
| L1 直线局部 | 精确 | 精确 |
| L2 类型精化 | 受限于 scan 推导能力 | **全知** |
| children 静态 | ✅ 天然满足 | ✅（分块方案仍静态） |
| 单遍架构 | ✅ | ✅ |
| 实现复杂度 | 低（B）~中（A） | 中高 |

**分块后置折中**（未来可选）：帧 = 静态块（参数/children/已知局部，scan 期定）+
动态块（表达式中间值，分析期追加，AIR 生成时即时分配槽号）——不破坏 children 静态、
不需要多遍 lowering。

**务实路线**：先按方案 B（保守登记，GCC 思路）收三个用例（正确性优先）；
**zCheckCrossSegmentUse 已是分析期精确跨段判据**，作为远期帧最小化的现成资产保留
（未来升级分块后置可直接复用）。

---

## 7. 待确认行动方向（下一步讨论要点）

1. **方案 A vs B 最终确认**：倾向 B（GCC maybe_promote_temps 移植：scan 期保守登记
   挂起前 dbg_var_val 表达式 → 帧化）。用户已认可"只能参考 GCC 思路"。
2. **实现顺序**：
   - splititerator（表达式 const 帧化：scan 登记 + zirDbgVar hook + zCheckCrossSegmentUse 豁免）
   - arena-methodchain（zGenericMethodRetTy 已打通，验证方法链中间值落槽）
   - snapshot-field-anon（zExprStaticType 扩展 .extended/struct_decl 分支，路径 A ~150 行）
3. **清理 QDIAG 探针**（resolveInst orelse 写文件、AARG/UARG/AIB/ZGMRT 探针）→ commit + push
   （先转正 tests/ 语义化命名 + tests-reject/README 定性表更新 + 双矩阵验证）。

---

## 8. 当前工作区状态

- **未提交修改**（Sema.zig）：
  - zFieldCallObjTy 加 `is_container_call` 输出参数（.field_ptr/.decl_val/.decl_ref 容器分支置位）
  - fieldCallRetTy / zirStructMethodRetTy / zGenericMethodRetTy 传递 has_self 参数
  - zGenericMethodRetTy inst_map 改独立空 map + ensureSpace(param_body + ret_ty_body)
  - **QDIAG 探针（临时，待清理）**：resolveInst orelse 写 work/tmp/qdiag-resv.log、
    analyzeArg 写 qdiag-aarg.log / qdiag-uarg.log、analyzeInlineBody 写 qdiag-aib.log、
    zGenericMethodRetTy 写 qdiag-zgmrt.log（均为追加模式，绝对路径）
- **日志**：work/tmp/bld_s*.log（构建）、sp*.log（splititerator 运行）
- **关键代码位置**：zFieldCallObjTy 3361、fieldCallRetTy 3546、zGenericMethodRetTy 3619、
  zirStructMethodRetTy 3736、scanZFnLocals 2441、zExprStaticType 2387、zirDbgVar 11397、
  zCheckCrossSegmentUse 5173、zReloadZCallResults ~3850、synthesizeZFnFrameType 1461、
  zirSuspendBlock 10683
- **文档**：docs/handoff-20260830-testsfail-arch.md（本文档）
