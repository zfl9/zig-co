# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 清单与状态（V63 整理轮更新）

**已清账**：V61.5 修的 3 个 + 断言修正 1 个已全部转正 tests/（V63 轮 git mv，
带严格断言实测通过）；bug-method-callarg-zcall 在 V62 根治并转正
（→ tests/method-callarg-zcall.zig + method-receiver-cross-suspend.zig）。

| 用例 | 症状 | 根因与状态 |
|---|---|---|
| `bug-recursive-zfn-loop.zig` | ❌ 未修："dependency loop detected" 编译拒绝 | 递归 z_fn 帧类型合成自引用；需间接帧（indirect frame）支持，属设计级工作 |
| `bug-two-tasks-shared-helper.zig` | ❌ 未修：同上家族 | 两任务共享 helper 的递归依赖环变体 |

## 关联机制坐标（Sema.zig）

- `zWalkBodyInsts` / `zWalkCallArgBodies`：声明期 ZIR 遍历（含 `.call/.field_call`
  实参 body 下钻——V61 补）
- `scanZCallTargets` / 合成 children union：z_call 目标帧联合
- `zRegisterDependent` / `zReanalyzeDependents` / `zReloadZCallResults`：跨段依赖
  登记与边界重放
- `zBoundarySeq`（本轮新增）：resume 边界序号计数器，供 analyzeCall 实参跨越检测
- `zArgBodyPure`（本轮新增）：实参纯度黑名单检测（调用/存储/原子/extended 等
  一律不纯，保守策略防双执行）
- CodeGen.zig `airBr`：跨段块结果复活（本轮新增，见上表）
