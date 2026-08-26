# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 当前状态（V66.5）：**0 项在账** —— 全部闭环 🎉

### snapshot-load-mid-mutation（V66 发现 → V66.5 修复转正）

- **原现象**：`const v = arr[0]; arr[0] = 9; @yield(); return v` —— v 应是
  定义时刻快照（5），实测读到写后新值（9）。完整断言 `v*1000+arr[0]`
  期望 5009，实际 9009。
- **修复**：V66.5 快照代际溯源守卫（zDependentSnapshotDirty + 重放门）——
  仅【const 绑定】（validate_const 目标）的帧槽快照读做「定义→边界」窗口
  脏检查，遭非下游用户写即拒绝并给行动项。用例移入
  `tests-fail/fail-snapshot-load-mid-mutation.zig` 作 expect-fail 守卫。
- **关键教训**：①复合赋值回写经常量折叠后 AIR 无数据边（store rhs 直变
  常量），BFS 下游判定必须先按 validate_const 目标集合过滤，否则误拦；
  ②arr[0] 读是 array_elem_val tag（bin_op 承载 lhs=指针），非 .load；
  ③链中途可出现 .load 节点需可穿越；④ZIR .load 是 un_node 族非 str_tok
  （zInstSrc 映射曾列错致崩）。
- **定性**：预存缺陷，非 V66 回归。已对 HEAD=9571e078 复现验证
  （build-f123 日志留档）。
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
