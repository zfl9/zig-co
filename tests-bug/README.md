# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（2026-08-31 R5g 发散后）：**1 文件在账**

### R5g 新账（anytype）
- **generic-anytype-crash**（`z_fn f(val: anytype) @TypeOf(val)` 单实例 @spawn）
  → `LLVM ERROR: Broken module` / `Global is external`。根因：`param_anytype`
  分支未纳入 `z_fn` 泛型实例化（comptime_args / 槽序仅处理 `param_comptime`）。

### 最近出账（R5）
- **generic-return-T-poison-crash / generic-multi-instance-dedup**（R4 发现，R5 根治）：
  泛型 `z_fn gen(comptime T, v:T) T` 单实例崩 `generic_poison` + 多实例 `f64=0` dedup。
  根因 7 联动：声明期 poison 未重求值 + comptime_args 布局 vs 去重 key +
  槽序（slot_tys / 存储 / 占位 / reload）对 `comptime` 值参数误判。修复
  （Sema 3 处 + PerThread 2 处）：实例化期重求值返回类型 + comptime_args 改 j 序 +
  4 处 `is_comptime` 判定。转正：tests/zfn-generic-return-T-cross + zfn-generic-multi-instance-cross。

### 最近出账（R2）
- **bug-zfn-loop-plain-call / bug-task-pool-loop-spawn**（R2 发现）：
  z_fn 内循环 + 普通函数调用 → Liveness 崩溃。根因：循环头预扫描
  ZLoopSuspendScan 把所有 `.call` 误判为「有挂起」→ 循环头刷新注入
  循环内 → Liveness 循环体 live_set 增长溢出。修复（Sema.zig zirLoop
  回调）：.call 分支检查 packed_modifier，仅 .z_call_kw 计入。
  转正：tests/zfn-loop-plain-call.zig + zfn-loop-spawn-pool.zig +
  zfn-loop-std-call.zig。

历史账本（V69-V75 各批）见 git log（docs/progress.md 同步记录）。
