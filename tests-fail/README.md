# tests-fail —— 期望编译拒绝组（run-all.sh 扫描本目录）

每个文件是一个**设计如此**的拒绝用例：编译期被 z 扩展守卫优雅拒绝
（rc != 0 即 PASS），**不是 bug**。编译器崩溃（panic/assert）计
ABORT（0 容忍）。

> 对照：`tests-bug/` = 真 bug 铁证（错值/崩溃，修复后转正 tests/）；
> `tests/` = 正例（必须带严格断言）。分拣判决见 docs/conventions.md §3。

## 注解惯例（zig 上游 compile_errors 风格）

文件**首行**必须携带 `// error: <一句话拒绝原因>`（对仗 zig 上游
`test/compile_errors/` 的 error 注解）；随后可附自由格式补充注释
（根因推导、可行性评估、替代方案）。「期待」由文件自身携带，不依赖
目录名语义。

## 当前定性表（7 项，全部终态）

### 设计如此守卫（6 项）——架构限制，替代方案已写入文件注释

| 用例 | 拒绝原因 | 性质 |
|---|---|---|
| `fail-spawn-not-zfn.zig` | @spawn 目标必须是 z_fn（普通函数无帧类型，无法合成 Task 帧） | 语义守卫 |
| `fail-task-in-plain-fn.zig` | @task 只能在 z_fn 内使用 | 语义守卫 |
| `fail-yield-in-plain-fn.zig` | @yield 只能在 z_fn 内使用 | 语义守卫 |
| `fail-zfn-comptime-param.zig` | comptime 值参数：@resume 重入无法提供编译期参数值（替代：运行时参数 + 调用点常量） | 重入机制约束 |
| `fail-zfn-generic-param.zig` | 泛型 z_fn：frame 声明期合成、泛型类型声明期不可布局 | 帧合成约束 |
| `fail-zfn-recursive.zig` | 递归 z_fn：frame 自引用 = 无限大小递归类型，声明期无法合成 | 帧合成约束 |

### 终态拒绝（1 项）

| 用例 | 拒绝原因 | 性质 |
|---|---|---|
| `fail-snapshot-field-anon-crash.zig` | 匿名 struct 字段快照读跨挂起：类型声明期不可解（zirTypeInstLazy），无法值入提升槽 | 类型可解性约束（文件内含路径 A/B 可行性评估，暂不实现） |
| `fail-packed-field-cross.zig` | packed struct 位字段读+写跨挂起：字段访问走 backing int 值变换链（bitcast/trunc/intcast），V69 决策值变换快照保守拒绝 | 值变换守卫策略（普通字段读已转正；packed 如需支持需扩展值变换提升链） |

## 历史账本

- 早期探问负例（plain fn 内 z_call 等）已并入上述定性或转正
  （`zcall-*` / `method-call-*` 家族），详见 git log 与
  docs/progress.md 各阶段记录。
- V68 起统一「优雅拒绝」纪律：任何新的拒绝路径必须先保证不崩
  （0 容忍），再谈消息质量。

## 提交纪律

新增负例：必须带 `// error:` 注解 + 补充注释说明根因；跑全量矩阵
确认双绿（x86_64 + LLVM）后随收口提交。