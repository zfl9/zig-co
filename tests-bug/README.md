# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（2026-09-01 P4 探针后）：**8 文件在账**

### 在账（P1 D1 + P2 回溯 + P2 新探 + P3 新探 + P4 z_call 泛型）
- **zfn-errunion-anytype-cross**（P1 D1，`z_fn worker(x: anytype) !@TypeOf(x)` 双实例 `u32`/`[]const u8`，`try mayFail` 跨 `@yield`）→ `SIGABRT` 编译器崩溃（`run-probe` CRASH，`0x15934e4`）。疑似 `anytype` + `errunion` + `try` 帧合成/类型推导未覆盖。
- **zfn-errunion-comptime-type-cross**（P1 遗漏回溯，`z_fn worker(comptime T, x: T) !T` 双实例 `u32`/`i32`，`@yield` 后 `return x`）→ `SIGABRT` 编译期崩溃（CRASH）。与 D1 同根，`errunion` + `comptime` 帧槽提升联动。
- **inlinefor-yield-comptime-var-cross**（P2 A3，`inline for` 内 `comptime var v` + `@yield`）→ `RUNFAIL` 运行时 `SIGABRT`。疑似 `inline for` 展开后多段重载与 `comptime var` 帧槽。
- **cancel-comptime-cond-cross**（P2 D2，`comptime do_cancel` 分支各 `@yield`）→ `RUNFAIL` 运行时 `SIGABRT`。疑似 `comptime` 分支帧合成。
- **mixed-yield-zcall-defer-cross**（P2 C2，`@yield×3 + z_call×2 + defer/errdefer`）→ `RUNFAIL` 运行时 `SIGABRT`。疑似多事件交替与 `defer` 帧重载。
- **stress-yield-zcall-mix-cross**（P3，深 `@yield×5 + z_call×5` 交替）→ `RUNFAIL` 运行时 `SIGABRT`。疑似多 children 槽与深帧链重载。
- **zcall-generic-anytype-cross**（P4，`z_fn genericAdd(a: anytype, b: anytype)` 被 `z_call`，`@yield` 后 `return`）→ `REJECT` 编译期拒绝 `z_call target is a normal function`（`Sema.zig:1963/3048` `z_fn_frame_ty` 未含泛型模板，`@spawn` 侧已支持 `getFuncInstanceZFn`）。与 `@spawn` 泛型能力不对等。
- **zcall-generic-comptime-cross**（P4b，`z_fn genericAdd(comptime T, a: T, b: T)` 被 `z_call`）→ `REJECT` 同上。

### 最近出账（R5g anytype 根治）
- **generic-anytype-crash**（`z_fn f(val: anytype) @TypeOf(val)` 双实例 @spawn）
  → `LLVM ERROR: Broken module` / `r1.result=0` / `expected u32 found type`。
  根因：`param_anytype`（runtime anytype）实例化未纳入去重/帧合成：
  comptime_args 仅处理 `param_comptime`，`u32`/`f64` 共实例 23078；
  synth_map 切 Zir 后上下文错误（`typeof` 崩）；`zReloadUserParams` 取
  `typeOf(arg)=type` 而非具体类型。修复（Sema 4 处 + PerThread 1 处）：
  comptime_args `j%len` 存具体类型去重 + synth_map 切回 old_code +
  帧槽类型取具体类型 + reload 取 `z_fn_user_param_tys[slot]`。转正：
  tests/zfn-generic-anytype-cross.zig（316/316）。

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
