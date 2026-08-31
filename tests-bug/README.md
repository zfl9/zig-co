# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（2026-08-31 R4 发现，待修）：**2 文件在账**

### R4 新账（泛型 z_fn）
- **generic-return-T-poison-crash**（最小：`z_fn gen(comptime T, v: T) T` 单实例 @spawn）
  → 编译器崩溃 `reached unreachable code` @ `Type.abiSizeSema` / `Type.zigTypeTag`
  （generic_poison_type）。根因：声明期 `zirFuncFancy` 对泛型返回存 poison，
  实例化 `zSpawnInstantiateGenericZFn` 未重求值 → 帧 result 槽 poison。
- **generic-multi-instance-dedup**（`u32(42)` + `f64(3.5)` 同模板两实例）
  → `f64` 实例返回 `0`（`u32` 正常）。根因联动：`comptime_args` 布局与
  `InternPool.extraFuncInstance` 去重 key（`funcTypeParamsLen`）不一致 +
  `PerThread` 绑定对 z_fn 隐式参数（2 个）错位。单实例 `f64` 可 PASS，
  多实例即现形（`zfn-generic-param-cross` 用 `[]const T` 绕过）。

### 最近出账（R2）
- **bug-zfn-loop-plain-call / bug-task-pool-loop-spawn**（R2 发现）：
  z_fn 内循环 + 普通函数调用 → Liveness 崩溃。根因：循环头预扫描
  ZLoopSuspendScan 把所有 `.call` 误判为「有挂起」→ 循环头刷新注入
  循环内 → Liveness 循环体 live_set 增长溢出。修复（Sema.zig zirLoop
  回调）：.call 分支检查 packed_modifier，仅 .z_call_kw 计入。
  转正：tests/zfn-loop-plain-call.zig + zfn-loop-spawn-pool.zig +
  zfn-loop-std-call.zig。

历史账本（V69-V75 各批）见 git log（docs/progress.md 同步记录）。
