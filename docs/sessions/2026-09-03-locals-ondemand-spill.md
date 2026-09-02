# locals 按需 spill 实施设计（任务 1，2026-09-03 凌晨）

> 状态：设计中 → 待实施（本文件随实施更新）
> 源调研：docs/sessions/2026-09-02-C2-liveness-spill.md（结论：不需要 Liveness）

## 目标
帧 locals 槽只含**真跨段** alloc（定义段 < 消费段），单段 alloc 留栈。
帧瘦身 + 减少段边界重载。

## 精确判据（核心）
- **需要帧槽** ⟺ alloc 有消费发生在**定义段之后**（消费段 > 定义段 = z_alloc_seq
  的 def_seq < 消费点 z_yield_seq）
- 同段消费（含"段内声明段内用完"）→ 留栈安全：z_fn 每次 resume = 新 native
  调用，段内 alloc 每次执行到才分配、段内消费完 → 栈够用
- 留栈 alloc 跨段消费 = 正式趟 zCheckCrossSegmentUse 报错（安全失败，不静默）
- **闭环**：探测趟判"跨段" → 正式趟提升（帧槽，检查豁免）；判"不跨段" → 正式
  趟留栈（真不跨段，检查不命中）✓

## 收集机制（探测趟已具备，只缺记录）
- 探测趟 local 落栈（pending 分支不返回 slot_ptr）→ 跨段消费必命中
  zCheckCrossSegmentUse 的 `def_seq < z_yield_seq` 分支（Sema.zig 4063）
  ——帧槽 load 豁免对探测趟不适用（z_local_ptrs/z_frame_slot_ptrs 探测趟空）
- B3 链重放（zTryChainReplay）在 4063 内、标记之前——**记录必须放 4063 分支
  开头**（覆盖 B3/重放/标记全路径）
- 豁免路径（3967-4058 已 return）：帧槽 load/ref-copy/zCallCur/依赖值——探测趟
  里 local 读不走这些（首次跨段消费必到 4063）
- 链根回溯：zChainStackLocalRoot(bad_ai) → .alloc/.inferred_alloc 的 AIR 指令
  （探测趟栈 alloc）——已有（报错路径用）
- AIR→ZIR：探测趟局部表（AIR inst → ZIR inst），z_alloc_seq.put 的 3 处
  （7768/7819/7878）同步登记（pending only）

## 数据
- Zcu 新表：
  - `z_fn_probe_local_zinsts`：func → ArrayList(u32)，与 z_fn_probe_locals
    （types）**同序**（zProbeAppendLocal 同步 append）
  - `z_fn_probe_cross_locals`：func → AutoHashMap(u32, void)（跨段 alloc 的
    ZIR inst 集合）
- 两处探测清除点（PerThread ~3060 / Sema 11153）同步清新表

## 建帧过滤（槽序关键）
- PerThread 3182 / Sema 11155：filtered_locals 加条件——该项 ZIR inst
  ∈ z_fn_probe_cross_locals 才保留（类型过滤保留）
- **推断 alloc 槽号重编号**：z_fn_probe_inferred 的 value（slot = 收集序）
  在过滤后要修正——建帧时遍历：收集序 slot 对应项保留 → 重编号为新槽；
  被滤（不跨段）→ 从 inferred map remove（正式趟查表 miss → 落栈 ✓ 自动）
- 正式趟槽序 = 过滤后序（与 filtered_locals 同）✓

## 正式趟 spill 判据
- zirAlloc/zirAllocMut（非 pending 分支）：加 `cross_locals.contains(inst)`
- zirAllocInferred（非 pending 分支）：zProbeInferredSlot 查表（miss → 落栈，
  已天然支持，无需改判据本身——但要注意 miss 后走 addInstAsIndex 落栈 ✓）
- 非跨段显式 alloc：**不进 z_local_insts**（zLocalSlotOf 等不误判）→ 落栈路径

## 风险与验证
- 判据完整性：记录在 4063 开头覆盖所有非豁免路径；首次跨段消费必命中
  （依赖豁免前已记录）
- 槽序稳定性：探测/正式两趟同判据（跨段集合查表）
- 漏判 → 正式趟报错（安全失败）而非静默错值 ✓
- 验证：全量 334/0 + 帧尺寸对比（跨段 local 保留、单段 local 帧消失）
- 纪律：小步实施 + 每步 ast-check + 相关样本 + 每步 commit

## 实施顺序（每步独立 commit）
1. Zcu 表 + deinit + 清除点
2. zProbeAppendLocal 带 inst（3 调用点）+ 探测趟 AIR→ZIR 局部表登记
3. zCheckCrossSegmentUse 4063 记录（pending）
4. 建帧过滤（PerThread + Sema 11155）+ inferred slot 重编号
5. 正式趟 spill 判据（显式 alloc 加查表）
6. 样本验证（帧瘦身对照）+ 全量 + 文档

## 探针（先写基线，当前应 PASS）
- 单段 local（yield 前声明用完）：应编译 + 帧无此槽
- 跨段 local（声明 → yield → 用）：应编译 + 帧有槽 + 值正确
- 混合：单段 + 跨段各若干，帧只含跨段
- 推断 alloc 跨段/单段
