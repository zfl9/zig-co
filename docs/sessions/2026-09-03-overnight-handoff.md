# 通宵交接（2026-09-03 06:00）——回滚到 334/0 干净基线

> 分支 `z-architecture-lazy-frame` · HEAD `058d1ff5` · 矩阵 **334/0** · 工作区干净
> zig 二进制 05:41（eb883ca0 版，**含 locals spill 失败改动**——需 rebuild 回 058d1ff5 源码）
> **注意**：工作区源码 = 058d1ff5（回滚后），但 stage3 zig 二进制还是 eb883ca0（未回滚）——
> 验证请先 `bash work/build-fast.sh` 重建，或直接用源码判断（git 为准）

## 通宵成果（已 commit & push）
- 75437050 V84：errunion 泛型 crash 根治（ret_ty poison 短路）→ 329/0
- 143ea233 / c5258d19：cancel/stress/mixed 勘误转正（测试断言错，行为正确）
- 449d488c：aligncast-u8ptr 探针转正
- tests-bug 8 → **3 在账**：inlinefor（深 bug）+ zcall-generic×2（reject）
- 全量 **334/0**（比基线 329 多 5 个转正测试）

## 关键教训 1：V85 失败（z_call 泛型参数化）
- zInstantiateGenericZFn 用 `user_arg_off = has_allocator?1:0` **错误**
- **ZIR call 容器硬约束**：body 区起点 = args_len（= 偏移数组项数）。@spawn
  混入 allocator 后 args_len=1+N、args_body[0]=allocator 终点=用户 0 起点；
  z_call args_len=N、用户 0 起点=args_len（数组外）。**两者偏移数组长度差 1，
  不能一个 off 统一**
- 已回滚，教训记录于 2026-09-03-overnight-2.md

## 关键教训 2：A1（locals 按需 spill）两轮失败——已回滚
### 第一轮（6a77612e→e0eab3a3，已 revert d9516d73/25b9844b/201b515f）
- 方案：探测趟 zCheckCrossSegmentUse 命中（def_seq<z_yield_seq）记录跨段
  alloc → 建帧过滤（PerThread/Sema 泛型）+ 正式趟提升判据
- **失败**：probe-min6（单段 var tmp1 + 跨段 var acc 的 += 链）LLVM
  dominance 崩。**根因**：正式趟 acc（帧槽）load 命中 → 消费者 add 登记
  依赖 → 边界 zReanalyzeDependents 重放 add → operand 链上单段 tmp1 的
  旧 load（段 0 def）被引用 → tmp1 留栈则旧 native 栈失效 → 崩
- **本质**：判据需**传递闭包**（local 被"登记依赖的指令"引用即需入帧），
  探测趟单趟线性分析无法预测（段 0 分析 add 时 acc 跨段性未知）

### 第二轮（50edf2b5 reapply + 1e9ece43 + 44367a41 + eb883ca0，已 reset）
- 修复：探测趟**伪帧槽模拟**——spill 候选 local 的栈 ptr 登记独立
  z_probe_frame_slot_ptrs，只用于 zNotePromotedResolve 命中 +
  zRegisterFrameLoadReload 登记（依赖登记/重放与正式趟一致）→ 探测趟
  也重放 → 重放期 zCheckCrossSegmentUse 记录（z_reanalyzing 分支）捕获
- **结果**：probe-min6/min2 修复 PASS、纯单段 local 真留栈（帧 40=40 实证）
- **但全量 23 个快照测试回归**（snapshot violation 误拒）：伪帧槽模拟让
  探测趟过早/过度触发快照违规拒绝路径（anon-struct-field-read-cross、
  array-dynamic-index-snapshot、bitcast-snapshot、snapshot-load-mid-mutation
  等 23 个）——**根因未查**（怀疑伪帧槽影响 zCheckCrossSegmentUse 的
  快照判定或 4063 记录点位置，或重放期记录引入误判）
- **已 reset 回滚**。两轮代码均可 git 找回（6a77612e..eb883ca0 链）

## A2（@spawn allocator 抽离）布局分析（未实施）
- **干净形态 = 新 ZIR tag `.z_spawn`**（args_len=N 纯用户 + allocator 独立
  存储）——牵连 Zir.Tag enum + Inst.Data union + AstGen 发射 + Sema 分发 +
  zWalkBodyInsts/scan + print_zir，多处 exhaustive switch，~2h
- **建议白天做**（疲劳期大改 ZIR 层风险高）
- 若 A2 先做，z_call 泛型（V85 目标）可合流共享泛型实例化

## 在账待办（明天优先级建议）
1. **A1 locals 按需 spill**（两轮失败，第三轮方向：查 23 个快照回归根因——
   伪帧槽与快照判定交互；或改判据为不动点迭代；或放弃）
2. **tests-bug 3**：inlinefor（深 bug，ROI 低）+ zcall-generic×2（架构级，
   方案见 2026-09-03-overnight-2.md）
3. **A2 @spawn allocator 抽离**（布局分析见上）
4. 收尾：rebuild + 全量 334/0 + push

## 当前必须动作
1. 源码已回滚 058d1ff5 ✓
2. **rebuild**（stage3 二进制还是 eb883ca0 失败版）：`bash work/build-fast.sh`
3. 全量验证 334/0（可选，源码=058d1ff5 已验过）
4. `git push`（确认所有 commit 已推）

## 工作区文件
- work/tmp/：probe-min2/5/6（留栈崩复现）、probe-min3/4（对照）、
  probe-frame-size2（帧瘦身实证 40=40）、probe-ondemand（混合基线）
- docs/sessions/：2026-09-03-overnight-2.md（V85 教训 + z_call 方案 +
  inlinefor 定位）、2026-09-03-locals-ondemand-spill.md（A1 第一轮失败记录）
