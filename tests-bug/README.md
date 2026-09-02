# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（2026-09-03 V84 修后复测，run-bug.sh）：**6 文件在账**

> 复测工具：`bash work/run-bug.sh [kw]`（复刻 run-probe 四态，扫本目录）。
> 2026-09-03 复测：2 CRASH（errunion 泛型）已修转正 → 0；2 文件（cancel-\
> comptime-cond / stress）实为**测试断言错**（行为正确，待修正断言转正）；
> 剩余真 bug 4：inlinefor / mixed / zcall-generic ×2。

### 在账（2026-09-03 状态 + 定位更新）
- **inlinefor-yield-comptime-var-cross**（P2 A3）→ `RUNFAIL` 错值：实际
  28（want 12），2 迭代 10（want 6）。**真 bug**：AIR 实证段 2 把两次
  `sum += v` 都基于同一旧帧槽读（%85/%86 同源），且 inline for 展开在
  重放段重复生成迭代体（%87/%88 并行 add，死代码残留）。根因：inline
  for 展开 × z_fn 段切分交互错。
- **mixed-yield-zcall-defer-cross**（P2 C2）→ `RUNFAIL` 错值：实际 35
  （want 135）。**真 bug**：defer `sum += 100` 完全未执行（35 = 无 defer
  的 2+3+10+20）。z_fn 跨段场景 defer 丢失。
- **zcall-generic-anytype-cross**（P4）→ `REJECT`：`z_call target is a
  normal function`——z_call 泛型（anytype）未支持，与 @spawn 不对等。
- **zcall-generic-comptime-cross**（P4b）→ `REJECT` 同上（comptime 泛型）。

### 测试断言错（行为正确，非 bug——待修正断言转正）
- **cancel-comptime-cond-cross**：实际 r1=11/r2=22（want 写 1/2 错——
  忽略 yield 后 `v += 10/20`）。代码语义：true 分支 v=1+10=11、false 分支
  v=2+20=22。**行为正确，断言 want 应 11/22**。
- **stress-yield-zcall-mix-cross**：实际 31（want 5 错——误以为 leaf 每
  次 +1 从 0 到 5；实际 s 作为参数传 leaf(s)=s+1，指数增长 0→1→3→7→
  15→31）。**行为正确，断言 want 应 31**。

### 最近出账
- **zfn-errunion-anytype-cross / zfn-errunion-comptime-type-cross**（V84）：
  根因：泛型模板声明期 `ret_ty=generic_poison`（`!T` + anytype/comptime
  联动）→ `zirFuncFancy` z_user_ret_ty 分支对 poison 调 zigTypeTag →
  InternPool unreachable。修：poison 时跳过 zigTypeTag（z_user_ret_ty 存
  poison，实例化点 zSpawnInstantiateGenericZFn 11052 重求值）。转正
  tests/zfn-errunion-{anytype,comptime-type}-cross.zig（329/0）。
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
