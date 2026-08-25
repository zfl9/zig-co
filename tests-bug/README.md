# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 清单与状态

| 用例 | 症状 | 初步根因 |
|---|---|---|
| `bug-labeled-block-break-value.zig` | x86 后端 `airBr`→`genCopy` "unmodifiable destination" 崩溃 | `break :blk` 携带 z_call 结果时块返回值的跨段搬运未实现 |
| `bug-zcall-arg-valuesibling.zig` | x86 后端 `genSetReg` 对 dead ref `unreachable` 崩溃 | z_call 嵌在调用实参里时，**兄弟值实参**（如 `plain(n, z_call leaf(5))` 的 `n`）在挂起前物化的 AIR 引用 resume 后已死；指针实参（`&n`）走帧槽机制反而存活 |
| `bug-method-callarg-zcall.zig` | 同上家族：方法调用实参含 z_call | 同上 + field_call 接收者求值顺序叠加 |
| `bug-slice-fill-wrongresult.zig` | 编译通过但运行结果错（want 18 got 12） | slice 循环填充后 len 读取的跨段重载取到陈旧值 |
| `bug-comptime-inlinefor-crash.zig` | `error.ComptimeBreak => unreachable` 崩溃 | inline for 展开体中登记的依赖在重放分析期命中 ComptimeBreak；regdep 的 comptime-alloc 豁免未覆盖该路径 |
| `bug-recursive-zfn-loop.zig` | "dependency loop detected" 编译错误 | 递归 z_fn 帧类型合成自引用；需间接帧（indirect frame）支持 |
| `bug-two-tasks-shared-helper.zig` | 同上家族 | 两任务共享 helper 的递归依赖环变体 |

## 关联机制坐标（Sema.zig）

- `zWalkBodyInsts` / `zWalkCallArgBodies`：声明期 ZIR 遍历（含 `.call/.field_call`
  实参 body 下钻——V61 补）
- `scanZCallTargets` / 合成 children union：z_call 目标帧联合
- `zRegisterDependent` / `zReanalyzeDependents` / `zReloadZCallResults`：跨段依赖
  登记与边界重放
