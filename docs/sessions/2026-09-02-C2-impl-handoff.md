# C2 实施进度（2026-09-02 16:10 交接快照 v2）

> 分支 `z-architecture-lazy-frame`。**325 pass / 3 fail / 0 crash**（基线 328/0）。
> B 组（anon-struct const 快照）已解决。剩 3 个 A 组（泛型 + z_call 结果跨段，阶段 3 范围）。
> 未 commit（本快照待 commit 存档）。

## 本 session 新增（相对 v1）

### B 组修复：匿名 struct const 快照跨段（9009 → 5009 正确）
- **根因**：`var s = struct{...}{...}` 的 s 是推断 alloc，匿名 struct 类型**探测趟才知道**；但 `scanZCallPromotions`（声明期跑，正式趟前）对推断 alloc 用旧猜型 `zInferredLiftTy`/`zSnapDestTy` 登记 alloc_tys——**匿名 struct init 解不出 → s 不入 alloc_tys → `const v = s.x` 快照读链根类型缺失 → snap 不入表 → 不提升** → `v` 值别名跨段靠 `is_frame_derived` 豁免放行 → resume 重派生读 9（9009）。
- **修复**（3 处，干净符合两趟架构）：
  1. Sema 新字段 `z_probe_alloc_tys: AutoHashMap(u32 ZIR inst → InternPool.Index ty)`——探测趟在 append `z_local_tys_tmp` 处同步登记（显式 alloc 在 alloc 点 2 处 + 推断在 resolve 点 1 处）→ 全量 inst→ty 映射。
  2. `PerThread.zig`：探测趟 analyzeFnBody 一结束**立即 transfer** 两张表（`z_probe_inferred_map` + `z_probe_alloc_tys`）给主 sema（原来 transfer 在建帧后——scan 在建帧前跑读不到）。
  3. `scanZCallPromotions` 的 `.alloc/.alloc_mut` 与 `.alloc_inferred` 家族分支：**先查 `z_probe_alloc_tys`**（Air-concrete 真相），miss 才 fallback 旧猜型（泛型实例无探测路径保底）。
- 实证：具名 S 版本本来就 5009（scan 能解 decl_val）；匿名修复后同 5009。

## 当前失败（3 个，全 A 组：泛型 z_fn + z_call 结果 const 跨段）

`multi-comptime-param-cross` / `zfn-comptime-type-zcall-cross` / `zfn-generic-nested-outer-cross`
- 统一报错在 `const tmp = z_call leaf(...)` 一行："local used across a suspend point is not supported yet"。
- **根因分析**：泛型 z_fn 走 `zSpawnInstantiateGenericZFn`（Sema.zig ~11992，spawn 点实例化）——**无探测趟**（`is_pending` 要求 `generic_owner == .none`），实例帧合成用 synth_block + scan 三件套（scanZFnLocals/scanZCallPromotions）**纯声明期猜型**。z_call 结果 const 的提升（pcalls/zcall promotion）在猜型下没生效 → tmp 跨段被守卫拒。
- **下一步候选**（阶段 3）：给泛型实例路径也上两趟（实例 body 已 concrete，可跑探测趟；入口在 Sema.zig 非 PerThread，需同构移植）——或先修 scan 在 synth_block 下对 z_call 结果 const 的提升。

## 清理清单（阶段 4）
- `collectPendingLocalTys`（Sema.zig ~2538）死代码——旧"Air 后扫"方案残留，被两趟取代。
- `z_local_alloc_refs_tmp` 字段 + deinit + 3 读者（zChainRootKind ~5812 / zMemRootId ~6040 / zChainStackLocalRoot ~6298）——写入已删（探测趟不再记录栈 alloc），恒空无害。
- 正式趟 `z_local_tys_tmp` append（zirAlloc/zirAllocMut 的 !pending 分支 9049/9112）——无消费方（建帧只用探测收集）。
- llvm.zig FIELDMAP 诊断打印（`Z_LLVM_DBG_FIELD` env-gated）+ Liveness live_set 打印（verbose-air 前置）。
- Sema.zig ~8993 ZALLOC env 打印（`ZFN_DEBUG_ALLOC`）。

## 自审记录（2026-09-02 16:00，编辑后 diff 全审）
- PerThread：toSemaError 辅助函数收编 4 处重复 switch ✓；探测趟独立 Sema/Block/err_trace/arena 全 defer deinit ✓；transfer 提前 ✓；旧重写块整体删除 ✓；setupZFnDispatch 加 `z_local_ptrs.len==0` 守卫（正式趟空表重派生）✓。
- Sema：lift 判据统一（lift_ok ∧ hasRuntimeBits，两趟同）✓；推断查表 + z_inferred_lifts/z_inferred_resolve 登记 ✓；scan 查表 fallback 猜型 ✓；zirZSpawn/zirZCall 同步 ensureFuncBodyUpToDate + analysis_in_progress 防环 ✓；zCollectChainPath labeled while + resolve 不 append ✓。
- 无状态污染：probe 独立 Sema，两趟共享仅 z_probe_* 表 + Zcu 注册表 ✓。
- 风险点记录：zirZSpawn 同步分析使 spawn 链深度优先（潜在深递归，全量 325 无崩）；推断 alloc 探测趟 comptime/runtime 判定与正式趟一致性（同路径应一致）。
