# z 代码现状盘点（阶段 A1 产出）

> 日期：2026-09-04；基线 master @ c6301218（334/0）
> 目标：作为阶段 B-E 的搬迁清单（来源→目标模块映射）

## 1. 总量

| 位置 | 数量 |
|---|---|
| Sema.zig z 函数 | 85 个（1830 行函数体） |
| Sema.zig is_z_fn/z 分支点 | 62 处（分散在核心函数内） |
| Sema.zig z 字段 | ~40 个（Sema struct，66-184 区） |
| Sema.zig z 表引用行 | 878 行 |
| Zcu/PerThread.zig z 函数 | 3 个（countZSuspends 3350/setupZFnDispatch 3422/finalizeZFnDispatch 3598） |
| Zcu.zig z 表/字段 | 21 个（63-136 区）+ deinit 2875-2917 |
| PerThread.zig z 引用 | 97 行 |
| Zcu.zig z 引用 | 62 行 |

## 2. Zcu 表清单（21 个，阶段 B 收敛目标）

| 表 | 行 | 内容 |
|---|---|---|
| z_fn_user_ret_ty | 63 | u32(zir body inst) → user 返回类型 |
| z_fn_frame_ty | 67 | u32 → Frame 类型 |
| z_fn_frame_pending | 71 | u32 → void（帧构建中哨兵） |
| z_fn_frame_func | 75 | frame 类型 ↔ func |
| z_fn_local_tys | 79 | u32 → locals 类型列表 |
| z_fn_probe_locals | 86 | u32 → probe locals |
| z_fn_probe_inferred | 91 | probe inferred 槽 |
| z_fn_probe_alloc_tys | 96 | probe alloc 类型 |
| z_fn_probe_const_tys | 102 | probe const 类型 |
| z_fn_probe_local_zinsts | 106 | probe alloc ZIR 序 |
| z_fn_probe_cross_locals | 110 | probe cross locals |
| z_fn_promoted_tys | 114 | 提升结果类型 |
| z_fn_promoted_calls | 116 | 提升 call 表 |
| z_fn_snapshot_reads | 120 | 快照读表 |
| z_fn_promoted_zcalls | 123 | 提升 z_call |
| z_fn_user_param_tys | 126 | 用户参数类型 |
| z_any_task_ty | 129 | @Task() 类型 |
| z_task_header_ty | 133 | TaskHeader |
| z_fn_task_tys | 136 | u32 → Task(f) 类型 |

## 3. Sema z 字段清单（Sema struct 66-184）

| 字段 | 用途 |
|---|---|
| func_is_z_fn | 当前函数是 z_fn |
| z_fn_code | ZIR code 指针（身份校验） |
| z_frame_ptr / z_frame_ty | 帧指针/类型 |
| z_frame_arg / z_task_arg | 隐式参数 refs |
| z_param_insts | 参数 ZIR insts |
| z_yield_seq | yield 序号 |
| z_suspend_labels | 挂起 label 表 |
| z_jump_inst / z_l0_addr_inst | 入口 dispatch |
| z_yield_jumps / z_cancel_jumps | 出口跳转回填表 |
| z_yield_label_inst / z_done_label_inst | label insts |
| z_call_count | z_call 计数 |
| z_alloc_seq | alloc → 槽序 |
| z_probe_alloc_air_to_zir | probe alloc AIR→ZIR |
| z_probe_frame_slot_ptrs | probe 帧槽指针 |
| z_inst_seq | inst → 段序 |
| z_cross_seg_use / z_cross_seg_zir | 跨段使用 |
| z_local_ptrs / z_frame_slot_ptrs | 帧槽指针 |
| z_seg_ranges / z_user_stores / z_mark_base | 快照脏窗口 |
| z_local_count / z_local_insts | locals 槽 |

## 4. z 函数族分类（85 个，目标模块映射）

### 4.1 类型构建族（→ z_layout.zig，~7 个）
buildZFnFrameType 1476 / buildAnyTaskType 1544 / taskHeaderTy 1554 / buildBoundTaskType 1564
buildTaskHeaderType（1531 区）/ deriveZResultSlotPtr 2753

### 4.2 probe/探测族（→ z_lower/z_layout，~9 个）
zProbeRecordAllocTy 2206 / zProbeRecordConstTy 2222 / zProbeAppendLocal 2232 /
zProbeInferredSlot 2242 / zProbeRecordInferred 2248 / zProbeGenericZFnInstance 10815 /
zSpawnInstantiateGenericZFn 10928 / countZSuspends(P) 3350 / scanZCallTargets 1893

### 4.3 提升/重放族（→ z_lower，~20 个）
scanZCallPromotions 2277 / zReloadZCallResults 2676 / zPromoteZCallResult 3885 /
zPromotePlainCallResult 3912 / zPromoteConstSnapshotRead 8410 / zReplayPromotedCall 4286 /
zReplaySnapshotRead 4303 / zReplayNow 4917 / zTryChainReplay 4942 / zRegisterFrameLoadReload 3936 /
zBlockReplaySafe 4367 / zBlockBodyHasSuspend 4402 / zBlockHasEscapingBreak 4444 /
zBlockLikeBody 4325 / zPureChainReplayable 4509 / zChainRooted 4549 / zChainRootKind 4553 /
zChainStackLocalRoot 5040 / zCollectChainPath 4857 / zAirChainTag 4644

### 4.4 快照守卫族（→ 删除，§11，~15 个）
zMarkUserStoresBegin 4663 / zMarkUserStoresEnd 4668 / zIsPtrDerivedStore 4684 /
zUserStoreBetween 4720 / zMemRootId 4785 / zDiscardSemaErr 4902 / zAirOperandRefs 5112 /
zAirReachable 5194 / zDependentSnapshotDirtyFull 5240 / zDependentSnapshotDirty 5277 /
zAirMemReadDirty 5335 / zIsConstSnapshotTarget 5389 / zSnapshotViolationFail 5403 /
zReanalyzeDependents 5416 / zAirIsBinExprTag 5321 / zIsValueTransformUnOp 5369

### 4.5 dispatch/段管理族（→ z_lower，~18 个）
deriveZFnFramePointers 24633 / deriveZIndexPtrForSuspend 24665 / zEmitSuspendExit 24699 /
zEmitZLoadFrameRoot 24760 / zEmitZLoadTaskRoot 24776 / zEnterResumeSegment 24794 /
zDeriveLocalPtr 24832 / zDeriveParamPtr 24868 / zReloadUserParams 24907 /
zLocalSlotOf 24948 / zRedriveLocals 24954 / zPutInstMap 24978 /
zSnapLocalScope 25012 / zRestoreLocalScope 25054 / zMaybeSegmentBoundary 25096 /
zYieldSignal 25106 / zYieldDoneSignal 25113 / setupZFnDispatch(P) 3422 /
finalizeZFnDispatch(P) 3598 / zEnterResumeSegment 24794

### 4.6 ZIR 翻译族（→ z_sema.zig，~8 个）
zirZSpawn 11338 / zirZCall 11670 / zirZCancel 11980 / zirZResume 12011 /
zirZTask 26344 / zirSuspendBlock（核心内）/ zWalkCallArgBodies 1598 /
zWalkBodyInsts 1622 / zWalkSwitchBodyInsts 1779 / zWalkInstSubtree 4342

### 4.7 交叉段检查族（→ z_lower 诊断，~10 个）
zInstSrc 3762 / zCallCurContains 3852 / zIsDependentValue 3865 /
zCheckCrossSegmentUse 3976 / zNotePromotedResolve 4132 / zRegisterDependent 4162 /
zMayFailCrossSegmentUse 4952 / zAirPureRecomputable 4470 / zSwitchOperandPersistent 4493 /
zArgBodyPure 12388

### 4.8 其他
zInstSrc 3762 / zYieldSignal/DoneSignal 25106-25113

## 5. 核心函数钩子（阶段 E 移除点）

| 钩子 | 行 | 用途 |
|---|---|---|
| analyzeBodyInner 尾部 3 钩子 | 2916-2939 区 | zReplayPromotedCall/zReplaySnapshotRead 拦截 |
| analyzeBodyInner 3740-3741 | | zMayFailCrossSegmentUse + zRegisterDependent |
| resolveInst 3837-3841 | | zCheckCrossSegmentUse/zNotePromotedResolve |
| zirLoad/Store/Alloc/RetNode/Try/Call/ValidateConst | 各 ZIR 处理 | z 特判 spill/跨段 |
| analyzeFnBodyInner (P) 2808-2970 | | is_z_fn 分析态设置（2 隐参/占位符/帧类型绑定） |
| analyzeFnBodyInner (P) 3024-3031 | | task/frame 双隐式参数 |
| finalizeZFnDispatch (P) 3598 | | 回填 |

## 6. probe 趟（PerThread ~3063-3171，while iter<5）

- 探测趟独立 Sema + Block 完整 analyzeFnBody（吞错），同序 ZIR
- z_probe_* 表累计 → 不动点（iter<5）
- 正式趟只读 probe 结果（建帧过滤 cross/spill 判定）

## 7. 目标模块映射总结

| 目标 | 函数 | 行数估算 |
|---|---|---|
| z_lower.zig（pass：dispatch/label/spill/重放/段） | 4.3+4.5+4.7 大部 | ~1100 |
| z_layout.zig（FrameLayout 单表：17 表 + 类型构建） | 4.1+4.2 | ~500 |
| z_sema.zig（ZIR 翻译接口） | 4.6 | ~400 |
| 删除（快照守卫） | 4.4 | ~400（函数体）+ 分支点 |
| 留在核心的接口行 | is_z_fn 62 分支 → ~10 接口点 | ~50 |
