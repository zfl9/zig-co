# Phase E 方案 X 操作方案（2026-09-02，已实施）

> 状态：**✅ 已实施完成（2026-09-02 深夜，8 commit 链 e85ba475..74cb4a25）**。
> 完成记录见 `2026-09-02-C2-phaseE-impl.md`。本文件保留设计过程供参考。
> 动机见 `2026-09-02-C2-phaseE.md` 与 `2026-09-02-C2-phased-probe-unify.md`。
> 用户定性：ZIR 期静态类型猜测/强行介入 Z 语义 = 架构错误，必须删除
> （推导树 ~800 行 V67-V83 返修区，实际删 1117 行）。

## 已完成（可 push 状态）
- 6617df7d：scan alloc 家族猜型 fallback（zSnapDestTy/zInferredLiftTy 登记
  兜底）删除，328/0 实证。
- 2d92d783：实证记录。
- 未 commit：`2026-09-02-C2-phaseE-design.md`（本文件前身）+ 本文件。

## 槽序机制（探索实证，方案 X 正确性基石）

locals 尾部提升槽 = 单一阵列（scan 的 promoted_tys，逐次 append）：
1. **z_call 结果槽**：pj = 0..(n_zcall-1)，n_zcall = promoted_zcalls.len。
   scan 的 `indices.append(ord)`（zcall ord）与 `tys.append(result_ty)` 同条件
   同步——promoted_tys 前段与 indices 一一对应。正式趟
   zPromoteZCallResult pj = indexOfScalar(promoted_zcalls, z_call_count)。
2. **plain call 槽**：pj = tys.len（紧接 z_call 段）。
3. **快照槽**：pj = tys.len（再接）。
- deriveZResultSlotPtr: slot = locals(base) + pj。
- 帧类型 = buildZFnFrameType(local_tys ++ promoted_tys)——槽序即字段序。

**方案 X 要求**：探测登记必须保持此全局槽序。z_call 槽序仍由 scan（事件序）
固定；plain/snap 槽若改由探测登记 → 登记序 = 分析序 vs scan 词法序
（walk 序）可能不一致 → 需**探测登记替换 scan 的 plain/snap 段**（不是并存），
槽序由探测登记序决定，scan 相应段删除。z_call 段保留 scan（其类型来自
callee 帧 result 字段——已真实，非猜型）。

## 收集点设计（探测期，func pending 中）

### A. plain-call 提升登记（替代 scan pcalls 段）
- 触发：zirCall（plain modifier）完成、zirTry 尾部、zirZSpawn 尾部——
  与消费点 zPromotePlainCallResult 调用点（11927/25066/12753）同点。
- 探测期（z_fn_frame_pending 含 sema.func_index）且 func_is_z_fn：
  **跨段判定 = call 结果的消费是否跨段**——精确事实难在 call 点判定
  （消费在后面）；但**探测期先跑、消费登记在正式趟**——探测期在 call
  点无法预知后续消费。→ 需要分析序收集：**validate_const 是消费点**，
  探测期在 validate_const 处判定 operand def_seq < z_yield_seq（跨段）
  → 登记。**统一在 validate_const 收集 plain/snap 两类**（operand 链根
  是 plain call/field_call 结果 → plain 槽；是 local/param/bin → 快照槽）。

### B. 快照登记（替代 scan snaps 段）
- 触发：zPromoteConstSnapshotRead / zirValidateConst（9633）——探测期表
  空 miss，在此改为：pending 时若 operand 跨段（def_seq 判定）→ 登记
  {vc_inst 或链根 zinst, typeOf(operand AIR)}。

### C. z_call 段不动（scan 保留）
- 事件序扫描 + callee 帧 result 类型（真实）。scan 瘦身为：zcall 事件序
  + 跨段判定 + validate_const 消费点收集（若 A/B 全迁探测则 scan 只留
  zcall 段 + children 预扫描）。

## 实施步骤（✅ 全部完成，实际提交见 phaseE-impl.md）
1. **探测期登记（并存验证）**：zirValidateConst 处 pending 分支登记
   plain/snap 候选到新表（func 键，{zinst, ty, kind}），scan 不动 →
   全量绿（行为不变，纯新增只读路径）。
2. **scan 改查探测表**：pcalls/snaps 段类型从探测表取；探测表空（声明期
   占位 scan）→ 跳过 → 占位帧 promotions 空（无害，探测后 scan 有表）。
   scan 的 plain/snap 推导树调用点全部摘除 → 全量绿。
3. **删推导树死代码**：fieldCallRetTy/plainCallRetTy/zFieldCallObjTy/
   zGenericMethodRetTy/zirStructMethodRetTy/zSnapLeaf/zSnapOperand/
   zBlockSnap 树/containerElemTy/zSnapDestTy(若仅剩链角色)/zInferredLiftTy
   树/zCallResultTy/zStaticInitTy/zExprStaticType + scanZFnLocals(已死) →
   unused fn 逐个删 → 全量绿。
4. **术语改名 lift→frame-spill**（独立机械，最后做）。
5. 文档更新 + push。

## 风险与验证点
1. **可达性一致性**：探测可达 == 正式可达（同输入同路径）——若 validate
   const 探测没走到（comptime 分支），正式趟同样走不到。验证：全量 +
   快照家族（fail-*snapshot、p14、params-ptr-cross、slice-opt-cross 等）。
2. **槽序稳定性**：探测登记序（分析序）在两次分析（探测/正式）间一致。
   若不一致（comptime 展开抖动）→ 正式趟 pj 错位 → 需 slot 在正式趟
   登记而非探测（但类型在探测拿……）→ 若出现此问题，备选：探测只收集
   {zinst→ty}（无序 map），槽序由 scan 的事件序/词法序分配 pj（scan
   保留结构序，类型查表）。**此备选更稳**：scan 保留"哪些 validate_const
   是跨段快照候选"的结构判定（词法），类型查探测表；推导树只删类型部分。
   → 实施时优先此备选（改动小、槽序零风险）？
   → **结论：实施步骤改为——先只做"类型查表"**：scan 的 pcalls/snaps
   保留结构收集（词法窗口/链下潜/事件序），但每个候选的类型从探测表
   （validate_const→ty 映射）取；推导树整体删除；miss（探测未达）→
   候选跳过（保守，守卫兜底）。槽序完全不变（scan 的 tys append 序）。
   这样改动面：探测期登记 {vc_inst 或候选 zinst → typeOf} 一张 map；
   scan 的 maybe_ty/快照链类型查表；推导树删除。**风险最小**。
