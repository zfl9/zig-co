# C2 Phase D 根治设计：探测数据 Zcu 级统一 + 泛型实例探测趟（2026-09-02）

> 状态：**完成（328/0）**。Step 1 (03cb42a6) + Step 2 (faa76469) 已提交。
> 分支 z-architecture-lazy-frame，矩阵 328 pass / 0 fail / 0 crash。
> 相关：`2026-09-02-C2-handoff-v3.md`、`2026-09-02-C2-impl-handoff.md`

## 问题本质（3 失败测试根因，已实证）
- 失败测试：`multi-comptime-param-cross` / `zfn-comptime-type-zcall-cross` /
  `zfn-generic-nested-outer-cross`。统一报错 `const r = z_call ...` 行
  "local used across a suspend point is not supported yet"。
- ZIR 形态：`r` = `alloc_inferred` + `store_to_inferred_ptr(z_call 结果)` +
  `resolve_inferred_alloc`；yield 后 `load(r)` 跨段。
- 非泛型 z_fn：探测趟在 resolve 点登记 `z_probe_inferred_map`（alloc inst →
  槽号）→ 正式趟 `zirAllocInferred` 在 alloc 点查表 lift → 入帧。
- 泛型实例（`generic_owner != .none`）：`is_pending` 条件排除泛型
  （PerThread.zig:3063）→ **无探测趟** → `z_probe_inferred_map` 恒空 →
  正式趟查表 miss → 推断 alloc 不 lift → 栈上 → 跨段守卫报错。
  帧由 spawn 点 `zSpawnInstantiateGenericZFn` scan 猜型建（有槽但分析不
  lift → 槽序错位/拒绝）。

## 为什么不能小修（已否决的方案）
- 方案 E+（scanZFnLocals 猜型成功时回填 `{alloc inst -> slot}` 表给正式趟）：
  scan 是**词法序**遍历，正式趟 lift 是**分析序**——分支场景槽位错位；
  且引入第三套并行"帧数据来源"，猜型仍漏复杂形态。不干净，否决。

## 根治设计（两步）

### 洞察
探测数据（locals 收集/推断映射/alloc 类型）本质是 **func 级帧构建数据**，
与 `z_fn_local_tys`/`z_fn_promoted_tys` 同族。当前放在 Sema 字段靠
"探测 sema → 主 sema 字段转移"传递——这只在同一 PerThread 函数内可行。
泛型实例的探测（若在 spawn 点）与正式趟（PerThread）跨函数 → **必须 Zcu 级，
键 = func_index**。

### Step 1：探测数据迁 Zcu（✅ 03cb42a6，325/3 无回归）
已完成。新 Zcu 表 + helper + scan func_key 参数化 + PerThread 清理/读取改造。
新 Zcu 表（deinit 释放嵌套）：
1. `z_fn_probe_locals: AutoHashMap(u32 func, ArrayListUnmanaged(InternPool.Index))`
   —— 探测趟按分析序累计的帧槽候选类型（原 Sema.z_local_tys_tmp）。
   推断 alloc 的 slot 号 = 此 list 的 items.len（resolve 点）。
2. `z_fn_probe_inferred: AutoHashMap(u32 func, AutoHashMapUnmanaged(u32 inst, u32 slot))`
   —— 推断 alloc inst → 槽号（原 z_probe_inferred_map）。正式趟
   zirAllocInferred 查此表决定 lift。
3. `z_fn_probe_alloc_tys: AutoHashMap(u32 func, AutoHashMapUnmanaged(u32 inst, InternPool.Index))`
   —— alloc inst → Air-concrete 最终类型（原 z_probe_alloc_tys）。
   scanZCallPromotions 快照链类型推导查此表。

改动点：
- Sema.zig：删字段 171/176/183 + deinit 1249-1251。
- 收集点（探测 pending 时）：zirAlloc ~8991 / zirAllocMut ~9046 /
  zirResolveInferredAlloc ~9223——直接写 Zcu 表（键 = sema.func_index，
  探测 sema 的 func_index 即当前 func）。
- 正式趟查表：zirAllocInferred ~9073 → Zcu z_fn_probe_inferred。
- scanZCallPromotions 查表 ~2792/2806：**改显式 func key**（ctx 加字段；
  不再隐式依赖 sema 字段）。调用处传 key：PerThread 探测后传 func_index；
  声明期占位（Sema ~15658）传 func_index；泛型实例化（Sema ~12258）传
  func_instance。
- PerThread.zig 探测块（3059-3220）：删字段转移 3157-3160；建帧读 Zcu
  probe_locals（替代 3177 sema_probe 字段读）；探测前清空该 func 的 Zcu
  条目（防残留/重探测）。
- 验证：build + 全量 = 325/3（无回归）。

### Step 2：泛型实例同步探测趟（zSpawnInstantiateGenericZFn）
spawn 点实例化后、建帧前跑探测趟（仿 PerThread 3059-3150 同构）：
1. 先用 scan 三件套建**占位帧**（现状已建；空 locals 或猜型 locals 均可，
   探测趟只用它做 z_frame_ty 占位）。
2. 构造探测 sema（独立 arena/gpa；code = 模板 ZIR；inst_map = synth_map
   拷贝或共享——comptime args 绑定必须可见；owner = func_instance；
   func_is_z_fn；z_fn_code；z_frame_ty = 占位帧；pending 仍在 → 守卫全吞）。
3. 探测分析 body（错误处理同 PerThread：非 ComptimeReturn 则 propagate）——
   期间 z_call/spawn 同步 ensure callee（callee 非泛型定稿 / 泛型递归实例化，
   需防环——analysis_in_progress 已防）。
4. 收集写 Zcu 表（Step 1 的表，键 func_instance）。
5. 重跑 scan（此时能查探测表拿 Air-concrete 类型）→ 过滤 → 建真帧 →
   覆盖 z_fn_frame_ty/z_fn_local_tys/promotions/任务类型注册。
6. 返回 func_instance（调用方后续用真帧）。

注意点：
- 探测 sema 的 inst_map 必须含 comptime 实参绑定（T→u32）——模板 body
  引用 T 处 resolveInst 需要。synth_map 已含；探测 sema 需拷贝或共享
  （拷贝：ensureSpaceForInstructions + put 同条目）。
- 探测期间 `z_fn_frame_pending` 含 func_instance（现 put/defer remove 圈内
  已有）→ 守卫吞 ✓。
- 探测 Air 丢弃；错误 propagate 会让 spawn 失败（现状 scan 也 fail）。
- z_call 结果类型：探测趟 zPromoteZCallResult 查 z_fn_promoted_zcalls
  （scan 占位填的 indices）——占位帧 promotions 须先填（现状 scan 全建）。
- 成功判据：3 测试绿；全量 328/0。

### Step 2：泛型实例同步探测趟（✅ faa76469，328/0）
已完成。zSpawnInstantiateGenericZFn：scan 占位帧（空 locals）→ 新私有函数
zProbeGenericZFnInstance（独立 Sema 探测，comptime binds 从 synth_map 提取）
→ 探测收集写 Zcu 表（func_instance 键）→ 过滤重建真帧 + 重 scan promotions
覆盖注册表 → 后续 task 类型基于真帧。

### Step 3（后续/Phase E 范畴）
- 泛型路径 scan 猜型 fallback 保留（miss 兜底）——Phase E 随猜型家族删。
- 两份探测实现（PerThread 内联 vs Sema zProbeGenericZFnInstance）结构同构，
  可考虑日后抽取公共驱动（不紧急——各绑各的上下文形态）。
- 文档更新 + 术语改名（lift→frame-spill）并入。

## 纪律
- 每步编辑后 git diff 自审；行为改动必须 build + 全量 run-all。
- Step 1 完成单独 commit（无回归 325/3）；Step 2 单独 commit（328/0）。
- build 阻塞等待；日志 work/log/。
