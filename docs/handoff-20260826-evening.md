# 会话交接 · 2026-08-26 晚（V66 报错质量收尾 + V66.5 快照守卫立项）

> 接续点：到家后从「下一步」第 1 项开始。工作树干净，HEAD 见文末。

## 本轮已完成（已推送）

### 1. V66 报错质量统一打磨 ✅（commit `72c2b0d5`）
- **zInstSrc 重写**：ZIR tag→use-site 坐标按 AstGen data 布局映射（约 230
  个 tag，pl_node/un_node/node/pl_tok/un_tok/tok/str_tok 全家族），历史错误
  全指函数头 4:1 的位置漂移根治；未列 tag 保守降级。
- **z_boundary_src**：`zEnterResumeSegment` 记录边界源坐标，跨段拒绝报错附
  "suspend point here" note → decl+use+boundary 三坐标。
- **zMayFailCrossSegmentUse 分类消息**：.alloc 指针（带类型名）/stack_local
  （裸栈分配）/slot+用户写/寄存器值 四类各自给行动项；内部细节进
  `Z_CO_DIAG=1` 后缀。
- **@spawn/z_call 消息家族**：普通函数误 spawn → "declare it as z_fn"；
  注册表缺失 → compiler bug 标注；声明扫描路径同步。
- **参数守卫去歧义**：type 参数专用消息先于 comptime 通配检查，
  `comptime T: type` 不再误报成 comptime 值参数问题。
- **双矩阵 x86_64/LLVM 各 pass=150 fail=0 全绿**（144 tests + 6 守卫
  expect-fail）。A 类四守卫新措辞逐一实证。

### 2. tests-bug 快照违规在账 ✅（commit `72de2d7f`）
- `tests-bug/snapshot-load-mid-mutation.zig`：`const v = arr[0]; arr[0]=9;
  @yield(); return v` 应 5009 实测 9009（静默错值）。
- **定性=预存缺陷非当轮回归**：stash 当轮改动对 HEAD=9571e078 原生构建
  复现同一错值（build-f123 留档）。
- README 记录根因/修复方向/**两个实验陷阱**：
  ① 边界撤销脏依赖登记会误伤 += 合法刷新（NAV 未分配符号崩溃实证）；
  ② keep-list 所有权转移后再 deinit → malloc tcache 双重释放。

### 3. run-all.sh 退出码修复 ✅（本轮未提交→见下）
- 全绿时 rc=1 的良性假象根治：末尾显式 `exit 1/0`（fail/abort 数判定）。
- 已实测：绿色子集跑 rc=0 ✓。

## V66.5 快照代际溯源守卫（WIP，未完成——接续主战场）

### 设计定稿（影响域分析方案）
- **判定**：边界重放期对依赖表内 load 链做脏检查——窗口 [定义, 本边界]
  内存在用户 store 且该 store **非下游依赖**于 load（BFS 数据可达）→
  快照会被穿越 → 编译期拒绝（带行动项消息）。
- **下游放行**：`x += z_call(...)` 回写形态的 store 以 load 为输入，
  边界新鲜重放读到的是含该输入的最新计算值，语义正确 → 放行。
- 漏边安全方向：AIR 操作数提取未覆盖的 tag 按"无边"处理 → 误判非下游
  → 走拒绝（宁可误拒不静默错值）。

### WIP 实现现状（补丁存档 `docs/wip-v66.5-snapshot-guard.patch`，168 行）
- `zAirOperandRefs`：AIR tag→操作数提取（tag→data 映射已逐一核对
  Air.zig 文档注释；注意 0.15.3 里 `Data.un_op` 是**裸 Ref**、
  `ty_op={ty,operand}`、`pl_op={operand,payload:u32}`、Call 实参在 extra
  **紧贴末尾** args_len、slice payload 是 `Air.Bin`、无 Air.Slice 类型）。
- `zAirReachable`：BFS 数据可达（visited 上限 4096 防爆）。
- `zDependentSnapshotDirty`：load 链 + slot 根 + zUserStoreBetween +
  非下游写过滤。
- 重放门插在 `zReanalyzeDependents` 循环头部（dep.code 校验之后）。
- build-f136 曾全绿；探针表现：w4 形态快照保持 107 ✓、structarray 反而
  被误拦且 zInstSrc 崩、w5 未触发门。

### ⚠️ 未解决的两个问题（接续先查这两个）
1. **zInstSrc panic**：`access of union field 'str_tok' while field
   'un_node' is active`——某 tag 在 zInstSrc 的 str_tok 族里但实际是
   un_node 族。崩在 structarray 触发门取错误坐标时。对照 AstGen.zig 该
   tag 的真实 data 字段修正映射（怀疑 `.elem_ptr`/`.elem_val` 或
   dbg_stmt 邻近 tag 列错族）。
2. **登记点与门不匹配**：w5 的 load 可能不是以 load 自身 ZIR 进依赖表，
   而是 elem_ptr 等消费指令（hit_count 连带机制）；门检查的是
   `inst_map.get(dep.inst)` 的 air 是否 load——若 dep.inst 是 elem_ptr
   则永远 clean。需先插桩确认 w5 在 b1 时依赖表实际内容
   （Z_CO_DIAG 打 dep.inst 的 tag+air tag），再决定：改判据（链上任一
   节点 dirty 即拦）还是改登记（把终端 load 也连带登记）。
3. structarray 误拦说明下游 BFS 有漏边或窗口起点取错（重放后的 L'
   def_seq 作窗口起点会漏掉 seg0 的原始写？——**窗口应从最初定义起算**
   ，需记录 orig_def_seq 而非用当前 inst_map 值的 seq）。

### 接续操作指引
```
git apply docs/wip-v66.5-snapshot-guard.patch   # 恢复 WIP
./work/build-fast.sh                            # ~6min，日志 build-fNNN.log
# 插桩建议：zDependentSnapshotDirty 入口打 dep.inst/tag/air tag/zUserStoreBetween
# 结果到 /tmp/zig-co/ 下，跑 w5 与 structarray 两探针对照
```

## 环境/规约速查（不变项）
- stage3=`work/zig-src/build/stage3/bin/zig`（0.15.3 版本串）；构建
  `./work/build-fast.sh`；矩阵 `./work/run-all.sh [-j8] [--llvm]`
- 缓存目录项目根 `.zig-cache`/`.zig-global-cache`；临时产物 `/tmp/zig-co/`
- 管道退出码必须 `${PIPESTATUS}` 或临时文件捕获；panic 路径 rc∈{124,134}
  属线程池竞态容忍范围
- run-all.sh 陈旧编译器守卫：Sema.zig 新于二进制即拒跑（rc=2），先重建

## Git 状态
- HEAD=`72c2b0d5`（V66）→ 远端已同步；本次交接另含 run-all.sh 修复 +
  本文档 + patch 存档（提交号见 git log）。
- 工作树干净；stage3 对应 HEAD 源码（build-f137 绿，structarray 复验过）。

## 下一步（优先级序）
1. **V66.5 快照守卫**：按上面「未解决问题」清单继续（先插桩定位登记点，
   再修 zInstSrc 族 bug，再校准窗口起点=最初定义）。
2. 守卫绿后：w5 拒绝消息落 tests-fail（转正为预期拒绝），tests-bug 对应
   条目闭环（拒绝即正确行为，README 移入历史区）。
3. 双矩阵回归 ×2 → 提交推送。
4. 之后可选：C 类单态化设计稿 / F1 事件系统 / 按需 spill。
