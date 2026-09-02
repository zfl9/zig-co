# Phase B 调研结论（2026-09-02）——scan 猜型家族去留与推进建议

## 现状盘点（grep 实证）

### scanZCallPromotions / scanZFnLocals 的真调用点（3 处，均"必要"）
1. **Sema.zig:15658** 非泛型 z_fn 声明期占位帧（空 locals + promotions）——@spawn/z_call
   声明期需查帧类型。**占位帧猜型错误无实际危害**：spawn 点已同步
   `ensureFuncBodyUpToDate` → 调用方拿真帧；PerThread 探测后重跑 scan 覆盖全部表。
2. **Sema.zig:3165-3167** (PerThread) 非泛型 z_fn 探测趟后建真帧——**已有 `z_probe_alloc_tys`
   可查**（B 组修复），猜型仅作 fallback（miss 极少）。
3. **Sema.zig:12187** 泛型实例（zSpawnInstantiateGenericZFn）——**无探测趟**（Phase D 暂缓），
   猜型是唯一类型源。

### 猜型家族（F5）当前角色
- `zInferredLiftTy`/`zCallResultTy`/`zStaticInitTy`/`zExprStaticType`：scanZFnLocals（12187 泛型）+ scanZCallPromotions fallback + zFieldCallObjTy。
- 快照推导树（zSnapDestTy/zSnapLeafTy/zSnapOperandTy/zBlockSnapTy/zBlockBreakOperandTy/zBlockSnapCb）：scan 的 snap 类型推导。
- field_call 推导（zFieldCallObjTy/zGenericMethodRetTy/zirStructMethodRetTy）：scan 快照链 field_call 根类型。

**都不是死代码**——两趟架构后仍在服务：占位帧（临时）+ 泛型路径（Phase D 前唯一源）。

## 关键结论

1. **"猜型家族退役"的正确时机 = 泛型也上探测趟（Phase D）之后**。之前删 = 泛型路径无类型源。
2. **非泛型路径已基本干净**：B 组修复后探测表命中率 100%（325/3 中 3 个失败全是泛型），
   猜型 fallback 实际不触发。
3. **占位帧的 scan 跑两遍是冗余但无害**（声明期一遍 + 探测后一遍覆盖）；优化空间：
   声明期那遍可只跑"够占位帧"的最小集——但收益低风险高，不建议现在动。

## 建议推进顺序（务实版）

- **Phase B（现在，低风险）**：不删猜型，做"单一类型源"收敛——
  a. 非泛型探测后 scan 的猜型 fallback 保留（无害兜底）。
  b. 把"占位帧 → 真帧覆盖"的机制文档化（已在做）。
  c. **确认无隐藏的猜型依赖**：全量矩阵 325 已是"非泛型全绿 + 泛型 3 失败"——
     即非泛型的猜型 miss 已清零（否则会有更多失败）。
- **Phase D（泛型探测趟）后**：猜型家族（~800 行）+ scanZFnLocals + 占位帧 scan 整体删除，
  探测趟成为唯一类型源。
- **Liveness/spill 调研**（独立文档）待 Phase B 后单独实施。

## 待你决策
1. 是否接受"猜型保留到 Phase D 后删除"？还是现在就要删（接受泛型路径暂时用更窄的
   兜底/守卫拒绝）？
2. Phase B 的"单一类型源收敛"是否就按上面 a-c 做（主要是验证+文档），还是你有更具体的
   清理目标（比如某个具体 hack/函数让你不满意）？
