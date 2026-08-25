# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 清单与状态（2026-08-25 bug 攻坚轮更新）

| 用例 | 症状 | 根因与状态 |
|---|---|---|
| `bug-comptime-inlinefor-crash.zig` | ✅ **已修复**：`error.ComptimeBreak => unreachable` 崩溃 | 依赖指令位于 comptime 求值区域（inline for 展开体）；`zReanalyzeDependents` 重放撞上 comptime 控制流。修复：重放层对 `error.ComptimeBreak` 跳过保留首结果（Sema.zig） |
| `bug-labeled-block-break-value.zig` | ✅ **已修复**：x86 `airBr`→`genCopy` "unmodifiable destination" 崩溃 | resume 点 `resetZEntryState` 把块结果的 tracking die 掉（short=.dead），后发的 `br` 拿 .dead 当写入目标。修复：airBr 对 !first_br 且 short==.dead 时从 `long`（die 前保存的原始位置）复活写入目标并重新登记寄存器占用——维持"所有 br 汇聚同一物理位置"的块不变量（CodeGen.zig） |
| `bug-zcall-arg-valuesibling.zig` | ✅ **已修复**：兄弟值实参 resume 后 dead-ref 崩溃 | 实参左→右求值，挂起点之前物化的实参 AIR 引用跨段死亡。修复：analyzeCall 记录挂起跨越的实参下标，对【纯值链】早先实参重新分析（inst_map 已被重载机制刷新 → 得到段内新引用）；含副作用的实参不刷新（入口路径已执行过，重发=双执行，ag2 铁证）（Sema.zig zArgBodyPure + 刷新遍历） |
| `bug-slice-fill-wrongresult.zig` | ✅ **已修复（用例自身错误）**：断言 want 18 手算错误 | 真值基准（同步语义）= 3·1²+3·2²+6 = **21**；修正断言后当前编译器 8/8 稳定通过。疑似随 ComptimeBreak 重放修复顺带痊愈 |
| `bug-method-callarg-zcall.zig` | ❌ **未修**：方法调用实参含 z_call 仍崩 | 同 valuesibling 家族 + field_call 接收者叠加。接收者 bound_arg 在 zirCall 期提前解析（挂起前固化）。已尝试接收者重绑（obj_ptr ZIR 来源穿入 CallArgsInfo + 重放 fieldCallBind），但实测 obj_ptr ZIR 索引完全在 inst_map 范围外（zir=181 vs start=11 len=76）——inst_map 的跨段生存性问题与 codegen tracking 死亡同病。守卫已加（不 mapped 则回退原绑定，避免新 panic）。下一步方向：查 inst_map 在 zEnterResumeSegment 前后的截断/恢复逻辑，或把接收者解析推迟到 analyzeArg(0)（届时 inst_map 已刷新） |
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
