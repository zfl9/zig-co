# Review tests/ 第 2 轮（R2）——缺口验证与拒绝边界固化

> 日期：2026-08-31 · 状态：进行中
> 承接 R1（docs/review-tests-r1.md）：语义基准已澄清（@spawn 首发即
> 运行到首挂起点、@resume 是接续 0=挂起/1=完成）。

## R1 遗留缺口（本轮处理）

| # | 缺口 | 优先级 | 状态 |
|---|------|--------|------|
| 2 | @call 的 z_call/z_spawn modifier 拒绝边界 | 高 | 本轮验证 |
| 3 | z_fn 内循环 spawn 任务池 | 高 | 本轮验证 |
| 4 | std.io/fs/posix 封装 | 中 | 后续 |
| 5 | @cImport C 互操作 | 中 | 后续 |
| 6 | std.fmt 复杂格式化 | 低 | 后续 |

## 本轮新识别的语义点（待验证）

（待填）

## 验证记录

（待填）

## R2 结论

（待填）

## 重大发现：z_fn 内循环 + 普通函数调用 = 编译器崩溃

**最小复现**（tests-probe/p-r2-min7.zig，固化为 tests-bug/bug-zfn-loop-plain-call.zig）：
```zig
fn plain(v: u32) u32 { return v + 1; }
z_fn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += plain(i);   // ← 普通 fn 调用在 z_fn 循环内
    }
    return sum;
}
```
**崩溃**：Liveness.zig:1293 analyzeInstBlock `num_deaths = live_set.count() -
block_scope.live_set.count()` 断言失败（reached unreachable code, rc=134）。

**对照实验**（逐步最小化定位）：
| 形态 | 结果 |
|------|------|
| 循环内 z_call leaf(i)（z_call 关键字） | ✅ PASS（multi-task-loop-zcall 同款） |
| 循环内 @spawn + resume 子任务 | ❌ CRASH（同根，p-r2-task-pool） |
| 循环内 @spawn（丢弃结果） | ❌ CRASH |
| 循环内普通 fn 调用 | ❌ CRASH |
| 循环内普通 fn 调用（z_fn 不 spawn，直接调） | ✅ PASS（p-r2-min8） |
| 普通 fn（非 z_fn）循环+调用 | ✅ PASS |
| z_fn 内循环无调用（仅 @yield） | ✅ PASS（control-yield-in-loop） |

**结论**：任何「z_fn 内的循环 + 非 z_call 调用」都触发 Liveness 崩溃。
z_call 有特殊处理（多段挂起结构）绕过了；普通调用路径的 Liveness
分析缺陷。**这是 z 语义的基础 bug**（真实网络程序里循环内调用普通
函数是常态，如字符串处理/计算）。

**影响**：真实代码里 z_fn 循环内调用 std.mem / std.fmt / 自定义 helper
都会崩。**优先级 P0**（比测试缺口严重——是编译器崩溃）。

**在账**：tests-bug/bug-zfn-loop-plain-call.zig（最小）+ 
tests-bug/bug-task-pool-loop-spawn.zig（任务池形态）。

## 其他验证

- @call(.z_call, ...)：语法层拒绝（`.z_call` 无法解析，z_call 是关键字）
  ——Sema 的拒绝路径实际不可达。已探针确认（p-r2-call-mod REJECT）。
- @call(.auto, z_fn, ...)：报「expected 2 argument(s)」——z_fn 的 fn 类型
  被转为双参 actor 签名，用户侧调用参数数不匹配被拒。合理拒绝。
- 缺口 2 结论：@call 的 z_modifier 是语法死路径，无需 tests-reject 固化
  （错误消息是通用语法错误，非 z 优雅拒绝）。**低优先级**。

**影响面确认**（P0）：
- 循环内调用普通运行时函数（自定义 fn / std.mem.indexOfScalar 等）→ 全崩
- 循环内调用 inline 函数（std.math.clamp 等编译期展开）→ ✅ PASS
- 循环内 z_call → ✅ PASS
- **收窄**：崩溃条件是「z_fn 循环内非 inline 运行时函数调用的 AIR call
  指令」——Liveness 分析循环体内 live_set 增长（block_scope.live_set >
  data.live_set）→ num_deaths 溢出 panic。
- inline 函数无 AIR call（调用点展开）→ 不受影响。

## P0 bug 修复完成（z_fn 循环内普通调用崩溃）

**修复**（Sema.zig 循环头预扫描，~10490）：ZLoopSuspendScan 回调的
`.call` 分支检查 `packed_modifier`——仅 `.z_call_kw` 设 found=true；
普通 call（modifier != z_call_kw）不计入，不再触发循环头刷新
（zEnterResumeSegment）注入循环内 → Liveness 循环体 live_set 增长
溢出崩（reached unreachable code / integer overflow）根除。

**变量遮蔽坑**：修复初版用 `inst_data` 与外层同名 → zig 编译错误
（local constant shadows）→ 改名 `cd`/`call_extra` 后构建通过。

**验证矩阵**（修复后全 PASS）：
| 探针 | 场景 | 修复前 | 修复后 |
|------|------|--------|--------|
| p-r2-min7 | 循环内普通 fn 调用 | CRASH | ✅ PASS |
| p-r2-task-pool | 循环内 @spawn+resume 聚合 | CRASH | ✅ PASS |
| p-r2-std2 | 循环内 std.mem.indexOfScalar | CRASH | ✅ PASS |
| p-r2-fs | z_fn 内 std.fs 写文件 | — | ✅ PASS |
| p-r2-cimport | @cImport C 函数跨挂起 | — | ✅ PASS |

**转正**（5 个新测试）：
- tests/zfn-loop-plain-call.zig（最小复现，sum=6）
- tests/zfn-loop-spawn-pool.zig（任务池，sum=100）
- tests/zfn-loop-std-call.zig（std 运行时函数，total=3）
- tests/zfn-fs-write.zig（std.fs 写文件+读回）
- tests/zfn-cimport.zig（@cImport，lib/r2-c.h）

**tests-bug 清空**（bug-zfn-loop-plain-call / bug-task-pool-loop-spawn 移除）。

## R2 其他结论

- 缺口 2（@call z_modifier）：语法层拒绝（`.z_call` 无法解析）——Sema
  拒绝路径不可达；@call(.auto, z_fn) 报参数数不匹配。均合理拒绝，
  无需 tests-reject 固化（低优先级）。探针保留 p-r2-call-mod/auto 存档。
- 缺口 4/5/6（fs/cimport/fmt）：fs + cimport 已转正（上述）；fmt
  复杂格式化已有 fmt-allocprint-cross 基础覆盖，暂不补。

## @cImport 的 libc 依赖处理（run-all.sh 增强）

**发现**：@cInclude 在无 `-lc` 时：
- 绝对路径自定义头 → PASS（不依赖 libc include 路径）
- 相对路径/系统头（stdio.h）→ 误报 "libc headers not available"
  （zig 0.15 的 include 路径探测依赖 -lc）

**处理**：run-all.sh run_one() 对 `*cimport*` 测试自动加 `-lc`
（extra_args 机制）。zfn-cimport 用 stdlib.h 的 abs() 验证跨挂起
调用 C 函数。验证：`ok: cimport abs` rc=0 ✓。
