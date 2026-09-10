# 泛型/comptime 支持总体设计（B 类 + C 类根治）

日期：2026-08-29（V81 后）
状态：设计定稿，待实施
前置：V67-V81 全部机制（快照提升/值变换/边界重载）已就位

---

## 0. 问题重述

B/C 类 8 个在账用例，表面形态各异，**根因同一个**：z 扩展的介入时机
（z_fn 声明分析期）早于 zig 泛型/comptime 求值完成点，且我们自己的
scan 求值路径没有走 zig 原生实例化流程。

| 类 | 用例 | 表面矛盾 |
|---|---|---|
| B | fail-zfn-generic-param | 泛型 z_fn 无帧类型可合成 |
| B | fail-zfn-comptime-param | @resume 重入无法提供 comptime 参数 |
| B | fail-snapshot-field-anon-crash | 匿名 struct 类型"声明期不可解" |
| C | fail-generic-method-const-bind | 泛型方法调用结果提升 |
| C | ~~fail-alloc-free-cross~~ | ✅ 已转正 tests/alloc-free-cross（zGenericMethodRetTy 方法级泛型实例化 + try 提升 + airArg 专用槽） |
| C | fail-arena-methodchain | 方法链中间值 + 泛型方法 |
| C | fail-splititerator-ptr-cross | 局部变量类型 = 泛型实例 |

（rej-zfn-recursive 除外——帧自引用是真问题，不属本设计；
heap 帧方案另议。）

## 1. zig 0.15.2 泛型/comptime 机制全景（源码实证）

### 1.1 泛型 fn 实例化 = comptime 评估 + lowering 为具体 fn

`Sema.zirCall`（Sema.zig:12560 起）五步：

1. **泛型参数求值**（:12632）：每个 `param` 的类型表达式在
   `generic_block`（namespace = fn 实例 namespace，inst_map =
   `generic_inst_map`）中 `resolveInlineBody`。comptime 实参逐个映射进
   `generic_inst_map`（param_inst_idx → 常量 ref），后续参数/ret type
   可引用。
2. **ret type 求值**（:12767）：`resolved_ret_ty`：
   - 非泛型：直接取 `func_ty_info.return_type`；
   - 泛型：**ret_ty expr 在 generic_block 里 resolveInlineBody**
     （`fn_zir_info.ret_ty_ref/body` + analyzeAsType）。
   **关键**：全程只依赖 comptime 参数值——与 runtime 实参零耦合。
3. **实参分类**（:12880）：每个实参 is_comptime =
   `paramIsComptime(i)` 或类型 comptime-only →
   `resolveValue` 常量化进 `comptime_args` 表；runtime 实参进
   `runtime_args`。
4. **实例创建**（:12922）：`ip.getFuncInstance`——**新 func intern**：
   - `generic_owner = 模板 fn`
   - `comptime_args = [逐参常量，runtime 槽位 .none]`
   - `param_types = 仅 runtime 参数类型`（comptime 参数从 ABI 剔除）
   - `bare_return_type = 具体类型`
5. **调用降级**（:12937 起）：普通 `call` AIR 指向实例 func +
   `ensureFuncBodyAnalysisQueued` → 实例 body 进入分析队列。

**结论**：实例化后产物就是"普通具体 fn"——comptime 参数已消失
（固化进 comptime_args），类型全部具体。这正是"先评估 comptime、
再 lowering 为普通 fn"。

### 1.2 实例 body 分析的 comptime 上下文

`Zcu.PerThread.analyzeFnBodyInner`（:2788 起）：

- `func.comptime_args.len != 0` 时**预填充 inst_map**（:2908）：
  param inst → 常量 ref——body 引用 comptime 参数 = 读常量；
- body 分析照常（resolveFunctionBody），仅对 runtime 参数 emit airArg。

### 1.3 captures（closure）机制

- 泛型 fn body 内定义的匿名 struct/union，其 ZIR（struct_decl 等）
  携带 **captures** 列表（引用 param inst / 外层捕获）；
- 类型 intern 时 captures 固化到 namespace.owner_type；
- body 分析中 `zirClosureGet`（:22384）从
  `namespacePtr(block.namespace).owner_type` 读 captures：
  `.nested` → parent captures；`.instruction` → resolveInst。
- **captures 收集**（:7072 getCaptures）会 resolveInst 捕获源。

### 1.4 z 侧现状挂点

- z_fn 降级发生在**模板 func 的 body 分析**
  （analyzeFnBodyInner `is_z_fn_analysis` 分支，:2923）：
  `z_fn_user_ret_ty` / `z_fn_frame_ty` / `z_fn_user_param_tys` 按
  **fn_tracked（zir body inst）** 登记（:2852）。
- 帧合成 + scanZCallPromotions 在声明分析期（spawn 之前）完成。
- M1 注释明言"声明期拒绝 comptime/generic 参数，comptime_args 恒空"
  ——B 类是**人为守卫**，非机制不可能。

## 2. 根因定位（逐类）

### C 类根因：scan 期私有求值路径绕开了原生实例化

`scanZCallPromotions`（声明期）对 call 目标求 ret type 时走
`resolveInlineBody`（B3 同款）直调泛型 fn body——**没有**
generic_inst_map / comptime_args / captures 上下文：

- body 内 struct_decl 的 captures 收集 resolveInst(param inst) → 无映射；
- `closure_get` 读 owner_type captures → 空表越界（V80 panic 实证）。

而**原生 zirCall 的 ret type 求值（1.1 步骤 2）完全不碰 runtime
实参**——C 类场景（`Wrap(u32).get(w)`、`splitScalar(u8, text, ',')`、
`a.alloc(u32, 4)`）的类型推导只需要 comptime 实参（类型/字面量常量），
runtime 实参（w/text/4）根本不参与。

→ **C 类 = 我们 scan 期缺一个"类型层泛型求值器"**，非架构缺陷。

附：arena-methodchain 另有链中间值问题（allocator() 返回值无 const
绑定无槽）——独立小项，见 Phase 2。

### B 类根因：z 降级挂在模板而非实例

- 泛型 z_fn **模板 body 永不分析**（只有实例 body 分析）→ 我们挂在
  body 分析上的降级（帧合成等）不会发生；
- 注册表按 fn_tracked（body inst）登记——**泛型实例与模板共享
  body inst**，同 key 多实例必然冲突（帧类型/用户参数类型逐实例
  不同）；
- spawn `@spawn(job(u32))` 拿到的是**实例 func**（zirCall 产物），
  帧类型必须从实例取。

→ **B 类 = 把 z 降级挂点从模板移到实例 func**，注册表 key 化。
非架构不可能——zig 已保证实例 body 分析时全部类型具体。

### anon-crash 根因

`var s = struct{...}{...}` 匿名 struct 类型值在 decl init 正式分析时
原生可求值（非泛型无 captures 问题）——"声明期不可解"是我们
zirTypeInstLazy 的私有限制。Phase 1 类型求值器覆盖 inline 形态，
其余形态 spawn 前正式分析 decl init 即可（Phase 4）。

## 3. 分阶段实施方案

### Phase 1：scan 期类型层泛型求值器（C 类 4 项解锁）

**新增 `zGenericCallRetTy`**（Sema.zig，scan 专用）：

输入：ZIR call inst（callee + args 的 ZIR operand 列表）。
流程（严格复刻 zirCall 泛型前半段，**跳过 runtime 实参**）：

1. callee 求值 → func 类型；`typeToFunc().is_generic` 不成立 →
   走现有 fieldCallRetTy（非泛型路径不变）；
2. 逐实参求**常量值**：实参 ZIR operand 用 resolveInlineBody 单表达式
   求值（泛型实参天然是 int/decl_val/类型字面量常量；求值失败或
   含副作用形态 → 保守 return null，上层守卫拒绝）；
3. `paramIsComptime(i)` 或类型 comptime-only 的实参 → 进
   generic_inst_map（param inst → 常量 ref）；runtime 实参 → 跳过
   （不参与 ret type）；
4. param type exprs（如引用前参）按序在 generic_block 求值；
5. ret_ty expr 在 generic_block 求值（resolveInlineBody +
   analyzeAsType）→ **具体 ret type**；
6. method call 形态：obj 类型已由现有 fieldCallRetTy 链反推 →
   Self 已知 → bound method 的 ret ty expr 求值同上。

产出接入点：scanZCallPromotions 的 call/field_call 判定分支，替换
现有 resolveInlineBody 直调。parse 后所有 C 类用例的 pcalls/snaps
类型推导解锁 → 结合现有快照提升/边界重载机制逐个转正。

**风险与对策**：
- anytype param / 默认参数 / error union ret：按 zirCall 同款守卫，
  推不出 → return null → 优雅拒绝（不静默错值）；
- 实参非常量形态（`a.alloc(T, n)` 的 n 无所谓，但 `Wrap(comptime
  x()` 的 x() 有副作用）→ 步骤 2 失败 → 拒绝；
- 回归：267 tests 全绿 + QDIAG 用毕清零纪律。

### Phase 2：方法链中间值槽（arena 完全转正）

`arena.allocator().alloc(u32, 4)`：Phase 1 后类型层全通
（allocator() 非泛型，Allocator ret 已有 fieldCallRetTy 分派）。
剩**生命期**问题：allocator() 中间值跨挂起存活。

方案：scan 期识别"链中间值被后续 call 作为 obj 引用且跨挂起"→
帧加**匿名中间值槽**（编号化，同提升槽族）→ 分析期在中间值求值点
store 进槽、obj 引用点从槽 load。机制与现有提升槽同构，工程量中等。

### Phase 3：B 类——z 降级实例化（泛型/comptime z_fn）

三个子步（有依赖顺序）：

**3a. 注册表 key 化**
`z_fn_user_ret_ty` / `z_fn_frame_ty` / `z_fn_user_param_tys` /
`z_fn_snapshot_reads` 等 key 从 fn_tracked 改为
**func_index（实例级）**：
- 非泛型：模板 = 实例，key 变化无行为差异；
- 泛型：逐实例登记，互不冲突。
迁移点：所有 `zcu.z_fn_*.get/put(@intFromEnum(fn_tracked))` 调用点
（grep 清点，约 10+ 处），传入当前 sema.func_index。

**3b. 帧合成挂点移到实例 body 分析**
analyzeFnBodyInner `is_z_fn_analysis` 分支：
- 现状：帧类型从 `z_fn_frame_ty.get(fn_tracked)` 读（声明期已合成）；
- 改为：comptime_args 非空的 z_fn（泛型实例）——帧合成**延迟到此**
  （此时 comptime args 已在 inst_map、param types 具体化）：
  用实例的 comptime_args + 用户参数类型合成 Frame 类型（含提升槽，
  scan 在帧合成内同步跑——scan 期此时上下文完整，Phase 1 求值器
  仍在）；
- 非泛型 z_fn 保持现状路径（声明期合成）不变。
- **spawn 时序**：`@spawn(job(u32))` 分析时实例 body 可能未分析
  （队列化）——spawn 需要 frame_ty 立即可用。方案：spawn 处理中
  对目标 func **同步执行帧合成**（帧合成只依赖 ZIR + 类型，不依赖
  body AIR——与声明期合成同性质，可提前）；实例 body 分析时
  若帧已合成则直接复用（幂等标记）。

**3c. comptime-param 专项**
`z_fn job(comptime N: u32)`：N 在实例 comptime_args 中 → 帧内
`[N]u8` 等可布局；`@resume(rt)` 重入：rt 指针类型已绑定实例 →
重入无需再提供 comptime 参数（已固化）——B 类 comptime-param 的
"重入无法提供参数"矛盾在实例化模型下**自然消解**（帧即实例）。
泛型 z_fn（type 参数）同理。

**风险与对策**：
- 帧类型嵌 comptime 常量（数组长度等）→ 实例依赖该常量值
  （declareDependency comptime_args）——增量编译正确性；
- spawn 同步帧合成的重入/递归 spawn 防护（合成中再 spawn 同一
  模板 → wip 标记拒绝）；
- 回归矩阵全量 + 新增泛型 z_fn 正反用例。

### Phase 4：anon-crash 收尾

匿名 struct inline 求值若 Phase 1 未覆盖（struct_decl 需要
namespace 创建形态），fallback：spawn 前对 decl init 正式分析
（原生路径求值类型值）→ 帧合成读取。量小，跟随解锁。

## 4. 实施顺序与验证纪律

1. **Phase 1 → C 类逐个转正**（每个：修 → build-fast → 探针 →
   双矩阵 → 转正 → commit+push；QDIAG 用毕清零）；
2. **Phase 2 → arena-methodchain 转正**；
3. **Phase 3a/3b/3c 串行**（3a 纯重构先行，行为零变化全绿后进 3b）；
4. **Phase 4 收尾**；
5. 每阶段结束更新 tests-reject/README 定性表 + 本文档状态。

预计 Phase 1 是收益/成本比最高的一步（4 个用例解锁 + 机制复用
原生语义零私有风险）；Phase 3 是最后的架构级工程。

## 5. 明确不做

- rej-zfn-recursive：帧自引用真问题（heap 帧另立项）；
- 泛型 z_fn 的**跨实例快照语义**：快照提升槽按实例独立（帧即实例），
  无跨实例共享问题——无需额外设计。
