# Review tests/ 第 5 轮（R5）—— 广域扫雷 + 待修 bug 集中攻关前夜

> 承接 R4（2 在账：generic-return-T-poison-crash / generic-multi-instance-dedup，@call 诊断 2 转正，299/299 绿）。本轮**不修泛型**，先做**广域扫描**——把剩余高危边界全部探一遍，确认除泛型家族外是否还有其他 bug，收敛后集中逐个击破/根治。
> 纪律：每次编辑代码后自我 review（git diff），提交前必 git diff（用户强调）。

## R5 目标
- 扫雷：覆盖 R1-R4 未探的**边缘 case + 真实 async-network 常用构造**
- 归零或新增在账：除已知的 2 泛型在账外，确认是否还有新 bug
- 转正：PASS 的通过构造固化到 `tests/`，设计拒绝的进 `tests-reject/`

## 已知在账（待修，R4）
| # | 文件 | 现象 |
|---|------|------|
| 1 | `generic-return-T-poison-crash` | 单实例 `z_fn gen(comptime T, v:T) T` 崩 `generic_poison` |
| 2 | `generic-multi-instance-dedup` | `u32+f64` 多实例 `f64=0`（dedup） |

## R5 扫雷清单（待验证）
> 覆盖维度：错误处理×挂起 / 任务压力 / 控制流×挂起 / 容器×跨段 / OOM / 标准库

- [x] **errdefer + 跨挂起**：`z_fn` 内 `errdefer` 跨 `@yield` 是否泄漏/错序 → PASS
- [x] **错误联合传播链**：`E!T` `try` 穿过多层 `@yield` / `z_call` → PASS（`err-chain-try-3depth`）
- [x] **switch 表达式内 @yield**：各分支分别挂起后 `switch` 值 → PASS
- [x] **100+ task 压力**：循环 100 次 `@spawn` + 逐个 `@resume` 归集结果 → PASS（5050，`@task` 探针修正 `* @Task`→`@TypeOf(first)`）
- [x] **big frame + 多挂起点**：超大帧（多字段大 struct）3 次挂起往返 → PASS（`var x: Big = v` 显式可存类型）
- [x] **@spawn OOM**：`FailingAllocator`（指定次数后 `null`）是否优雅 `error.OutOfMemory` → PASS
- [x] **for + break/continue 含挂起**：循环内 `if (cond) break` / `continue` 跨段后控制流 → PASS（sum=8）
- [x] **嵌套 z_call 深度 3**：`a -> b -> c` 三层 `z_call` 跨段结果链 → PASS（11）
- [x] **slice/opt 边界写入**：`?[]u8` / `[]const u8` 跨段写入回读 → PASS

## 验证记录
> 探针：`tests-probe/p-r5-*.zig` → `run-probe.sh` 单工具调用 → 分类：PASS→tests/，REJECT→tests-reject，CRASH/RUNFAIL→tests-bug

| # | 探针 | 场景 | 结果 | 归宿 |
|---|------|------|------|------|
| 1 | p-r5-errdefer-cross | errdefer 跨 @yield | PASS | tests/errdefer-cross-suspend.zig |
| 2 | p-r5-switch-yield | switch 各分支 @yield | PASS | tests/switch-yield-cross.zig |
| 3 | p-r5-100-tasks | 100 task 压力 | PASS | tests/stress-100-tasks.zig |
| 4 | p-r5-big-frame-3yields | Big 3 次挂起 | PASS | tests/stress-big-frame-3yields.zig |
| 5 | p-r5-oom-spawn | FailingAllocator OOM | PASS | tests/spawn-oom-handling.zig |
| 6 | p-r5-nested-3 | z_call 深度 3 | PASS | tests/zcall-nested-3depth.zig |
| 7 | p-r5-for-break | for break/continue 跨段 | PASS | tests/control-for-break-continue-suspend.zig |
| 8 | p-r5-slice-opt | slice/?[]u8 写入 | PASS | tests/slice-opt-cross-suspend.zig |
| 9 | p-r5-err-chain | E!u32 try 3 层 | PASS | tests/err-chain-try-3depth.zig |

## R5 结论
**9 探针全部 PASS，无新 bug**（除 R4 已知的 2 泛型在账）。
- 探针修正：`p-r5-100-tasks` 的 `*@Task()` → `@TypeOf(first)`（builtin 为小写 `@task()`）；`p-r5-big-frame-3yields` 的 `var x=v` → `var x: Big=v`（显式可存类型，帧提升守卫）。
- 转正 9 `tests/`（errdefer/switch/stress-100/big-frame/OOM/nested3/for-break/slice-opt/err-chain）。
- 下一步：集中攻关 `tests-bug/2`（泛型 `z_fn` 家族），逐个击破/根治。
