# Sema 报错时为什么会多出一条 `z_call marker reached codegen`（2026-09-18 傍晚 ✓）

## 1. 现象（用户报告 ✓）

`rej-zcall-arg-extra` 这类探针故意写错时 ✓，编译输出里**除真正的类型错误外**总还会多一条 ✗：

```
tests-probe/rej-zcall-arg-extra.zig:8:17: error: expected type 'u32', found 'void'
tests-probe/rej-zcall-arg-extra.zig:10:5: error: TODO (LLVM): z_call marker reached codegen (z_lower NYI)
```

那条 TODO 由 `src/codegen/llvm.zig:5226` 发出 ✓ —— 含义是"**没有被 z_lower 展开的 z 标记走到了 LLVM 后端**"✓。

## 2. 实测证据（不是推理 ✓）

用 `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-probe.sh rej-zcall-arg-extra` 抓日志 ✓：

* 全日志 **1357** 条 `z_lower` 行 ✓，但：
  * **没有任何** `is_z_fn=true` 行 ✗ ⇒ **失败的 z_fn（`comp`）根本没走到 lowering 钩子** ✓
    （钩子 `zLowerFnBody` 在 `Zcu/PerThread.zig:3051` ✓ 位于 `analyzeFnBodyInner` 的**末尾** ✓，
    而函数状态在那之前就已被置为 success ✓）⇒ 该函数体分析**提前以 `error.AnalysisFail` 返回** ✓。
  * **没有任何** `flat cfg` 行 ✓ ⇒ 与上一条一致 ✓（不是"lowering 拒绝"✓，而是"lowering 从未运行"✓）。
* 唯一一条**带标记**的钩子行是：
  ```
  func @enumFromInt(22928) is_z_fn=false markers call=1 spawn=1 yield=0 resume=0 cancel=0 task=0
  ```
  ⇒ 它是 **`main`** ✓（`@spawn` ⇒ `spawn=1` ✓）；`is_z_fn=false` ⇒ 走不到 flat 发射器的 z_fn 分支 ✓；
  且它能打出这条日志 ⇒ **`main` 的体分析是"成功"的** ✓ ⇒ `main` 被送去 codegen ✓ ⇒ 残留的 `z_call` 标记 ⇒ 第二条错误 ✓。

## 3. 机制（已证实的部分 ✓）

1. z_fn 体（`comp`）里的实参强制失败 ⇒ Sema 报错 + 该函数体分析返回 `AnalysisFail` ✓
   ⇒ **lowering 钩子不运行** ✓ ⇒ 该函数 AIR 里的标记**永远不会被展开** ✓。
2. 调用侧（`main` 的 `@spawn`）分析**成功**结束 ✓（证据 = 它打出了钩子日志 ✓），
   但它的 AIR 里**仍留着** `z_spawn`/`z_call` 标记 ✓ ⇒ main 被 codegen ✓ ⇒ 后端 `todo()` ⇒ 第二条错误 ✗。
3. ⇒ **结论**：这条 TODO 是**下游症状** ✓，不是独立缺口 ✗；它只在"**某个 z_fn 分析失败**"时出现 ✓ ——
   所以用户看到"似乎总是附带一条" ✓ 属**预期行为** ✓（编译该失败还是失败 ✓，只是多了一条误导性输出 ✗）。

## 4. 尚未查清（诚实标注 ✗）

调用侧（`main`）的标记**为什么**留在 AIR 里 ✓，有两种可能未分辨：

* **(a) 吞错 ✗**：`@spawn` 路径把子函数的 `error.AnalysisFail` 吞掉 ⇒ 调用侧"成功" ✗；
* **(b) 时序 ✗**：调用侧的标记展开被安排在"全部分析无错之后"的某个阶段 ✓ ⇒ 一旦有错就永不运行 ✓。

区分二者的办法 ✓：读调用侧 `@spawn` 展开里对子函数分析结果的 `catch` 处理 ✓（`Sema.zig` 的 spawn 分支 ✓），
或在同一次运行里看 `main` 之后是否还有其它 phase 日志 ✓。**未做** ✗。

## 5. 建议（诊断质量，不是正确性 ✗）

正确性无碍 ✓（编译确实失败 ✓ 且第一条错误是准确的 ✓）。可选改进：

1. **随行说明化** ✓（推荐）：把这条 TODO 变成**附着在第一条错误上的 note** ✓（"因该函数未通过分析，z 标记未被展开" ✓）
   ⇒ 读者不会再误以为有两个问题 ✓；
2. **后端不再对标记报错** ✓：仅在**本次编译已有错误**时抑制它 ✓（`zcu` 侧可查 ✓）；
3. **维持现状 + 纪律** ✓：已在纪律里写明"看到 `z_call marker reached codegen` 先清同函数的 Sema 错误" ✓。

## 6. 顺带（本次新钉子 ✓）

用户手工拷进 `tests-probe/` 的变体（`z_call leaf({})` ✓ = 实参类型不匹配 ✓）与既有
`tests-reject/rej-zcall-arg-extra.zig`（实参个数不匹配 ✓）**不是同一个形状** ✓ ⇒ 已转正为
`tests-reject/rej-zcall-arg-void.zig` ✓（注解第一条错误 ✓，第二条例外行按 `uncovered` 允许 ✓）。
