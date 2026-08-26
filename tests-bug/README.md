# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 当前状态（V64）：**已清空** ✅

七项历史 bug 全部清算完毕：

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
