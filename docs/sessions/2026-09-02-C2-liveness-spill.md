# C2 调研：用 Liveness 指导 frame.locals Spill？——结论：不需要，探测趟已有精确跨段检测

> 日期：2026-09-02 · 分支 `z-architecture-lazy-frame` · 状态：设计调研（未实施）
> 关联：`docs/sessions/2026-09-02-C2-impl-handoff.md`（实施进度）、`2026-09-02-C2-arch-decision.md`（两趟架构定稿）

## 1. 问题（用户提出）

目前探测趟把**所有** lift 候选（`lift_ok ∧ hasRuntimeBits`）收集入 `z_local_tys_tmp`
→ 全部进 frame.locals 槽——包括**只在一个段内使用、从不跨 yield** 的 local
（帧浪费；且类型静态不可解 `lift_ok=false` 的 local 即使不跨段也被迫留栈/拒绝）。

问：**是否可以利用 Liveness 指导 locals 的 Spill 算法——只把真正跨越了 yield
的 locals 提升到 frame.locals 槽位？**

## 2. 调研发现（关键事实，含行号）

### 2.1 探测趟的段序机制完整运行（pending 时也执行）
- `z_yield_seq`：Sema.zig:93 字段；`zirSuspendBlock` 10849 `+= 1`；`zirZCall` 12849 `+= 1`（z_call 也是段边界）
- `z_alloc_seq`：Sema.zig:133，alloc 点登记（9062/9121/9180 都跑，pending 无豁免）
- `z_inst_seq`：Sema.zig:134，AIR 指令 def 段登记（1054 等）

### 2.2 探测趟已跑跨段消费检测，只是结果被吞
- `zCheckCrossSegmentUse`（Sema.zig:5243）：**无 pending 早退**——探测趟 resolveInst
  时完整执行；内部已做段序比较 `def_seq < sema.z_yield_seq` → 判跨段（5292）。
- 但 `zMayFailCrossSegmentUse`（6190）：pending 时把 `z_cross_seg_use`/`z_cross_seg_zir`
  清空 return（检查吞掉，不报错）。

**推论**：探测趟分析完，**隐式知道"哪些 alloc 跨段被消费"**——每次 resolveInst 触发
跨段检查即是一个消费证据。缺的只是**记录**（目前是检测 → 吞），不是检测能力。

## 3. 结论：不需要 Liveness；用探测趟的跨段消费检测

### 3.1 为什么 Liveness 不是正确工具
1. **Liveness 是段内的**：算"指令结果活到段尾"，但活到段尾 ≠ 跨段（可能段尾被消费/覆盖）。
   跨段的精确判据 = `def_seq < use_seq`（`z_inst_seq`/`z_alloc_seq` 已记，两趟都跑）。
2. **Liveness 不携带段边界语义**：frame 槽是内存，local alloc 指针跨段 = 内存跨段；
   Liveness 的 alloc 存活判定不含 yield 边界。
3. **Liveness 不知道"有重载机制"的豁免**：帧槽 load/重载/依赖表承载的跨段引用
   （`zCheckCrossSegmentUse` 5243-5267 的豁免路径）**不需要新槽**——探测趟的检测
   天然区分（豁免路径不触发标记），Liveness 会误报。

### 3.2 设计（probe 跨段集合 → 过滤 → 正式趟查表）
```
探测趟：
  zCheckCrossSegmentUse 判跨段（def_seq < use_seq）且根是 z_fn alloc
    → 登记 z_probe_cross_seg: AutoHashMap(u32 alloc_zir → void)
  （豁免路径不登记——那些有重载机制，正式趟自行处理）

PerThread 建帧前（3160 过滤点）：
  z_local_tys_tmp ∩ z_probe_cross_seg → 真帧槽（只提升真跨段的）
  记录槽映射：原收集序 → 新槽号（供正式趟查表，同 z_probe_inferred_map 机制）

正式趟：
  lift 判据加"查 z_probe_cross_seg"——命中才 lift（查表得槽）；miss 落栈
  （探测趟证明不跨段 → 落栈安全，守卫不会误拒）
```

### 3.3 收益
- frame 更小（只含真跨段 local）。
- **消除一类现有拒绝**：`lift_ok=false`（类型静态不可解）的显式 alloc 若探测趟证明
  **不跨段** → 正式趟留栈 → 编译通过（现在被迫入帧失败/拒绝）。
- 与"100% 类型推断/匿名类型"目标一致：类型解不出不再致命，只要不跨段。

## 4. 三个坑（实施时必须处理）

1. **跨段集合的探测趟语义完整性**：`zCheckCrossSegmentUse` 豁免路径（帧槽 load、
   重载、依赖表）让部分跨段消费**不触发标记**——这些是有重载机制的，不标记正确
   （不需要额外槽）；但**必须确认豁免集合与正式趟"不需要槽"集合一致**，否则
   正式趟对豁免的跨段消费落栈后守卫仍放行（有重载）——语义闭环要验证。

2. **const 快照/值别名（无 alloc）**：`const v = s.x` 跨段走**尾部提升槽**
   （snap_pj/plain_pj），不是 locals 槽——跨段集合管不到，仍需 validate_const 点
   登记（Phase B：探测趟在分析点登记权威类型，scan 只剩事件序）。

3. **推断 alloc 的顺序问题**：类型 resolve 点才知，但跨段集合要全函数跑完才完整
   → 探测趟跑完后**事后过滤**（PerThread 3160 已有过滤点，改造成查集合 + 建
   槽映射即可）——不要试图在 alloc 点实时决定。

## 5. 推进顺序建议

1. **Phase A（低风险纯删除）**：死代码——`collectPendingLocalTys`（2538）、
   `z_local_alloc_refs_tmp` 字段+deinit+3 读者（5812/6040/6298 恒空）、正式趟
   `z_local_tys_tmp` 无消费 append（9049/9112）、诊断打印（llvm FIELDMAP/
   Liveness/verbose-air 前置/ZALLOC env）。
2. **Phase B（登记机制）**：探测趟在分析点直接登记权威数据（validate_const →
   快照类型；z_call/plain-call → promotion 类型；alloc → 已登记）→
   scanZCallPromotions 只剩事件序扫描，类型推导全查表 → **F5 猜型家族整体退役**
   （zInferredLiftTy/zCallResultTy/zStaticInitTy/zExprStaticType/zFieldCallObjTy/
   zGenericMethodRetTy/zirStructMethodRetTy/zSnapDestTy/zSnapLeafTy/zSnapOperandTy/
   zBlockSnapTy 等；泛型实例路径保底暂留）。
3. **本调研设计（跨段子集过滤）**：依赖探测趟跨段检测完善 + Phase B 的登记框架，
   **单独做**——一次只动一件事，避免槽序全链路（z_local_ptrs/z_local_count/
   z_local_insts/zRedriveLocals/zReloadUserParams）大改的风险叠加。
4. **Phase D**：泛型实例上探测趟（A 组 3 失败）——**用户已拍板暂缓**。

## 6. 相关代码锚点
- `Sema.zig:5243` zCheckCrossSegmentUse（跨段检测，无 pending 早退）
- `Sema.zig:6190` zMayFailCrossSegmentUse（pending 吞检查）
- `Sema.zig:10849` zirSuspendBlock（z_yield_seq += 1）
- `Sema.zig:133-134` z_alloc_seq / z_inst_seq
- `Zcu/PerThread.zig:3160-3180` 建帧前 locals 过滤点（改造落点）
- `Sema.zig:2227` zInferredLiftTy（F5 猜型家族之首，Phase B 退役目标）
