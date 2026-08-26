# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 当前状态（V66）：**1 项在账**

### snapshot-load-mid-mutation（V66 发现，预存缺陷）

- **现象**：`const v = arr[0]; arr[0] = 9; @yield(); return v` —— v 应是
  定义时刻快照（5），实测读到写后新值（9）。完整断言 `v*1000+arr[0]`
  期望 5009，实际 9009。
- **定性**：**预存缺陷，非 V66 回归**。已将当轮改动 git stash 后对
  HEAD=9571e078 原生构建复现同一错值（build-f123 日志留档）。
- **根因**：跨段依赖的【边界期重放】（zReanalyzeDependents）无快照守卫。
  use-side 的 zUserStoreBetween 只挂在拒绝路径（B3 分支门）与 use 点即时
  重放（zTryChainReplay）；load 链经 hit_count 连带登记进依赖表后，边界
  重放无条件读【当前帧内存】→ 定义与挂起点之间的用户写被"穿越"。
- **发现途径**：V66 报错质量打磨的语义探针扫描（w5 形态），非崩溃、静默
  错值——比崩溃类更危险。
- **修复方向**（需单独轮次）：重放代际溯源——边界重放依赖时记录
  {orig_def_seq, replay_boundary_seq}；使用点豁免前校验该窗口无用户 store，
  脏则拒绝并落 .slot 类消息。⚠️ 不可简单在边界撤销脏依赖登记：
  `grid[0].x += z_call leaf(10)` 的合法中间段刷新会连带破坏（实测 NAV
  "assigned symbol but not allocated" 崩溃 + malloc tcache 双重释放教训：
  keep-list 所有权转移后不得再 deinit）。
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
