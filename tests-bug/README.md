# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 当前状态（V68）：**1 项在账** 🚧

### fail-snapshot-field-anon-crash（V68 发现，根因已定位未修）

- **原现象**：匿名 struct local 的字段快照读跨挂起（定义与挂起之间遭用户写）
  → link 段 panic "symbol 1939 but not allocated!"（rc=134）。
- **根因**：`var s` 的 AIR tag 是 `.alloc_mut`，而守卫链 `zChainRootKind` /
  `zChainStackLocalRoot` 只识别 `.alloc` —— 匿名 struct（未提升）链判定返回
  `.none` → `zDependentSnapshotDirty` 放行 → 重放 field_val 引用已弃栈 alloc
  → AIR 损坏 → link 崩。
- **修复指引**：链识别扩展到 `.alloc_mut`（及 var 家族）→ 守卫对未提升 local
  快照读优雅拒绝（`.stack_local` → 已支持 return true）。修复后移入
  `tests-fail/`（匿名 struct 类型声明期不可解，拒绝是终态）。
- **关联坐标**：zChainRootKind（Sema.zig:4435）/ zChainStackLocalRoot
  （:4648）/ zDependentSnapshotDirty（:4813+）/ struct_field_val 下潜（V68 已加）。

### snapshot-load-mid-mutation（V66 发现 → V66.5 守卫 → **V67 提升实现转正**）

- **原现象**：`const v = arr[0]; arr[0] = 9; @yield(); return v` —— v 应是
  定义时刻快照（5），实测读到写后新值（9）。完整断言 `v*1000+arr[0]`
  期望 5009，实际 9009。
- **V66.5 守卫**（zDependentSnapshotDirty + 重放门）：仅【const 绑定】的
  帧槽快照读做「定义→边界」窗口脏检查，遭非下游用户写即拒绝给行动项。
- **V67 提升实现（转正）**：声明期识别 const 快照读（validate_const 目标，
  elem_val_node/load 经解引用链透传直指帧内 local）→ 分配尾部提升槽；
  定义时刻值入槽（分析期 store）+ 边界 reload 接管 inst_map + 重放臂钩子
  短路（zReplaySnapshotRead，同 zReplayPromotedCall 构）——快照语义由值
  入槽硬保证，**编译通过且运行得 5009**。守卫降级为复杂形态（非直链）的
  安全网。用例转正回 `tests/snapshot-load-mid-mutation.zig`。
- **关键教训**：①arr[0] 读的 lhs 是 **load(alloc)** 形态（var 数组在内存，
  元素索引前先 load 数组值），解引用链透传才能找到 alloc；②ZIR .load 是
  un_node 族非 str_tok；③复合赋值回写经常量折叠后 AIR 无数据边，BFS
  下游判定必须先按 validate_const 目标集合过滤。
- **定性**：预存缺陷，非 V66 回归。
- **关联坐标**：zRegisterDependent / zReanalyzeDependents / zIsDependentValue
  （豁免链传递）/ zUserStoreBetween / z_seg_ranges。

## 历史（V64）：七项全部清算完毕 ✅

| 用例 | 去向 | 说明 |
|---|---|---|
| comptime-inlinefor-crash | → `tests/inlinefor-zcall.zig` | 重放层 ComptimeBreak 跳过（V61.5） |
| labeled-block-break-value | → `tests/labeled-block-break-zcall.zig` | airBr 跨段复活（V62） |
| zcall-arg-valuesibling | → `tests/zcall-arg-valuesibling.zig` | 纯值链实参新鲜化（V62） |
| slice-fill-wrongresult | → `tests/slice-fill-cross-suspend.zig` | 用例断言手算错，真值 21（V62） |
| method-callarg-zcall | → `tests/method-callarg-zcall.zig` | 接收者跨段新鲜化根治（V62 家里轮） |
| recursive-zfn-loop | 删除（与 `tests-fail/fail-zfn-recursive` 重复） | 自递归前置拦截给专门诊断 |
| two-tasks-shared-helper | 删除（同上家族） | 间接环由通用依赖环兜底 |

## 关联机制坐标（Sema.zig）

- `zWalkBodyInsts` / `zWalkCallArgBodies`：声明期 ZIR 遍历（含 `.call/.field_call`
  实参 body 下钻——V61 补）
- `scanZCallTargets` / 合成 children union：z_call 目标帧联合；自递归前置拦截
- `zRegisterDependent` / `zReanalyzeDependents` / `zReloadZCallResults`：跨段依赖
  登记与边界重放
- `zBoundarySeq` + `zArgBodyPure`：analyzeCall 实参跨越检测与纯度黑名单
- `scanZCallPromotions` + `z_fn_promoted_calls` 表 + `zPromotePlainCallResult`：
  M2.5 普通 const-call 结果提升（plain-call-cross-suspend）
