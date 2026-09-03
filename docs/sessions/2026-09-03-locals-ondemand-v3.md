# locals 按需 spill 第三轮（迭代不动点）—— 334/0 全绿

> 日期 2026-09-03 09:3x · 分支 `z-architecture-lazy-frame` · HEAD 334/0  
> 前置：第一轮直接跨段集 `C0` 漏传染闭包（probe-min6 dominance 崩）；第二轮全量伪帧槽误触发快照 23 误拒。  
> 本轮：增量迭代 `C_{n+1}=C_n ∪ { add 被重放引用到的栈 alloc }`，probe 期伪帧槽仅对 `C_n` 生效，快照脏检查在 probe 期跳过。

## 设计

- **数据层**：`Zcu.z_fn_probe_local_zinsts`（与 `z_fn_probe_locals` 同序的 ZIR）、`z_fn_probe_cross_locals`（`{ZIR->void}` 跨段必需集，累计）、`Sema.z_probe_alloc_air_to_zir`（`{AIR Index->ZIR}` 栈 alloc 映射，probe 期登记）、`Sema.z_probe_frame_slot_ptrs`（`{AIR Ref->void}` 本轮伪帧槽，供 `zNotePromotedResolve` / `is_frame_*` 命中）。
- **收集点**：`zCheckCrossSegmentUse` 的 `def_seq<yield_seq` 命中分支（含 `z_reanalyzing` 期）→ `zChainStackLocalRoot` 回溯栈 alloc → `AIR->ZIR` 查表 → 记入 `cross`。`zChainStackLocalRoot` / `is_frame_*` / `zNotePromotedResolve` 均把 `z_probe_frame_slot_ptrs` 视为帧槽（已入 `C_n` 的不再视为栈）。
- **伪帧槽注入**：`zirAlloc` / `zirAllocMut` / `zirAllocInferred` 的 pending 分支在 `z_alloc_seq` 登记后，若 `cross` 已含该 ZIR，则把刚建的栈 `alloc` Air 同时登记进 `z_probe_frame_slot_ptrs`，使本轮后续的 `load` 命中、依赖登记、重放、跨段回溯在同一趟 probe 内完成。
- **迭代**：`PerThread.analyzeFnBodyInner` 与 `Sema.zSpawnInstantiateGenericZFn` 均改为 `while iter<5`，每轮 `cross_before` → 完整 `analyzeFnBody`（新 `Sema_probe`，Air 丢弃）→ `cross_after`，`cross_after==cross_before` 即不动点。非首轮前清空 `probe_locals / local_zinsts / inferred / alloc_tys / const_tys`（`cross` 保留累计），重收集与重编号保持一致。
- **建帧过滤**：`PerThread` 与泛型 `zSpawnInstantiateGenericZFn` 的 `filtered_locals` 按 `cross` 过滤（`cross` 空→全留保守），并 `slot_map` 重编号 `z_fn_probe_inferred` 的槽号。正式趟 `zirAlloc` / `zirAllocMut` 的 `!pending` 分支仅当 `cross.contains(ZIR)` 才 spill 到帧，否则落栈（`cross` 缺失时保守全 spill）。
- **快照隔离**：`zReanalyzeDependents` 的 const 快照脏检查（`zIsConstSnapshotTarget` → `zDependentSnapshotDirtyFull` → `zSnapshotViolationFail`）在 `z_fn_frame_pending` 期间跳过。Probe 的 `z_call_result_reloads` 未建（promotions 占位），误把已提升快照判脏是第二轮 23 误拒根因（`snapshot-load-mid-mutation` 等 19 例，本轮 19 例复现后修复）。

## 验证

- `bash work/build-fast.sh` 2 次增量均成功（~5m）。
- `bash work/run-all.sh`：**334/0**（与干净基线一致，19 快照误拒消失）。
- `bash work/run-bug.sh`：`pass=0 reject=2 crash=0 runfail=1`（与基线一致，`inlinefor` 1 深 bug + `zcall-generic*2` 架构 reject）。
- `work/tmp/probe-min6-final.zig`（`tmp1` 单段 + `acc` 跨段的 `+=` 传染）`result 113` 正确（迭代捕获 `tmp1`）。

## 文件

- `work/zig-src/src/Zcu.zig`：2 新表 + deinit
- `work/zig-src/src/Sema.zig`：2 新 Sema 表 + `zProbeAppendLocal(zinst)` + 3 处 AIR->ZIR + 伪注入 + `zCheckCrossSegmentUse` 双路径记录 + `zNotePromotedResolve` / `is_frame_*` / `zChainStackLocalRoot` 伪识别 + `zReanalyzeDependents` probe 跳过快照 + 2 处 formal spill 判据 + 泛型迭代
- `work/zig-src/src/Zcu/PerThread.zig`：probe 迭代 + 建帧过滤 + 槽重编号
- `work/tmp/probe-min6-final.zig`（验证用，不提交）

## 后续

- 帧瘦身实测（`work/tmp/probe-frame-size2` 对比全量 vs 按需）可补；当前 334/0 已证明按需不破坏正确性。
- 可继续 `@spawn allocator` 抽离或 `z_call` 泛型（V85 教训）等大任务，或先落文档与 push。
