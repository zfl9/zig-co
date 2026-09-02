# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（2026-09-02 Phase E 后复测，run-bug.sh）：**8 文件在账**

> 复测工具：`bash work/run-bug.sh [kw]`（复刻 run-probe 四态，扫本目录）。
> 2026-09-02 复测结果：pass=0 reject=2 crash=2 runfail=4。Phase E（推导树
> 删除）后无一自动转正。

### 在账（2026-09-02 复测状态 + 定位更新）
- **zfn-errunion-anytype-cross**（P1 D1，`z_fn worker(x: anytype) !@TypeOf(x)` 双实例 `u32`/`[]const u8`）→ `CRASH`：InternPool.zig:12459 `generic_poison_type => unreachable`（zigTypeTag），栈：`zirFuncFancy` 31512 `z_user_ret_ty` 推导 `ret_ty.zigTypeTag` 遇 poison——泛型实例化期 ret_ty 未重求值（errunion + anytype 联动）。
- **zfn-errunion-comptime-type-cross**（`z_fn worker(comptime T, x: T) !T` 双实例）→ `CRASH` 同栈（与 D1 同根）。
- **inlinefor-yield-comptime-var-cross**（P2 A3）→ `RUNFAIL` 错值 panic（非 SIGABRT）：`inlinefor comptime var fail`，rt.result != 12。
- **cancel-comptime-cond-cross**（P2 D2）→ `RUNFAIL` 错值：实测 `r1.result=11`（want 1）、`r2.result=22`（want 2）——comptime 分支的 v 赋值与 `v += 10/20` 都执行了（want 只是分支内先赋值后加？语义 bug：真/假分支都跑）；v 帧槽在 comptime 分支合并处重载错。
- **mixed-yield-zcall-defer-cross**（P2 C2）→ `RUNFAIL` 错值 panic `mixed defer fail`（rt.result != 135）。
- **stress-yield-zcall-mix-cross**（P3）→ `RUNFAIL` 错值 panic `stress mix fail`（rt.result != 5）。
- **zcall-generic-anytype-cross**（P4）→ `REJECT`：`z_call target is a normal function`——z_call 泛型（anytype）未支持，与 @spawn 不对等。
- **zcall-generic-comptime-cross**（P4b）→ `REJECT` 同上（comptime 泛型）。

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
