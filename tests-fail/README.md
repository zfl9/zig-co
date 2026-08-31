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

## 当前定性表（14 项）

### 设计如此守卫（7 文件·6 组）——架构限制，替代方案已写入文件注释

| 用例 | 拒绝原因 | 性质 |
|---|---|---|
| `fail-spawn-not-zfn.zig` | @spawn 目标必须是 z_fn（普通函数无帧类型，无法合成 Task 帧） | 语义守卫 |
| `fail-task-in-plain-fn.zig` | @task 只能在 z_fn 内使用 | 语义守卫 |
| `fail-yield-in-plain-fn.zig` | @yield 只能在 z_fn 内使用 | 语义守卫 |
| `fail-zcall-in-plain-fn.zig` | z_call 只能在 z_fn 内使用（plain 中转 z_call 非法） | 语义守卫（2026-09-01 定性，见 discussions/2026-09-01-zcall-plain-rejection-and-test-gaps.md） |
| `fail-zfn-recursive.zig` | 递归 z_fn：frame 自引用 = 无限大小递归类型，声明期无法合成 | 帧合成约束 |
| `fail-call-auto-zfn.zig` / `fail-call-zmodifier.zig` | 普通 call 调 z_fn / z 修饰符滥用（需 z_call/@spawn） | 调用约定守卫 |

### 前端已删关键字/内建优雅拦截（6 项）——保留 Zir 残骸但前端拦截为错误

| 用例 | 拒绝原因 | 性质 |
|---|---|---|
| `fail-async-async-kw.zig` / `fail-async-await-kw.zig` / `fail-async-suspend-kw.zig` | `async`/`await`/`suspend` 关键字已删（Parse 阶段 `expected ';' after statement`） | 语法层守卫 |
| `fail-async-anyframe-type.zig` | `anyframe` 类型已删（`undeclared identifier`） | 语法层守卫 |
| `fail-async-frame-builtin.zig` / `fail-async-Frame-builtin.zig` | `@frame`/`@Frame` 内建已删（`invalid builtin function`） | 内建守卫 |

### 终态拒绝（1 项）

| 用例 | 拒绝原因 | 性质 |
|---|---|---|
| `fail-anon-struct-field-read-cross.zig` | 匿名 struct 字段快照读跨挂起：类型声明期不可解（zirTypeInstLazy），无法值入提升槽 | 类型可解性约束（文件内含路径 A/B 可行性评估，暂不实现） |

### 暂定边界·待攻（0 项）——已全部转正

> V83 转正记录：`fail-splititerator-ptr-cross` →
> tests/splititerator-ptr-cross（validate_const 快照链支持 field_call 根：
> it.next().? 链根用 fieldCallRetTy 推返回类型 + 帧槽 load 派生链豁免
> is_frame_derived）；`fail-arena-methodchain-cross` →
> tests/methodchain-arena-cross（方法链中间值提升：arena.allocator() 作为
> alloc 的 obj 跨段，ref reload 重引用旧段死值 → scan 期提升方法链中间值
> field_call）。
> V80/V81/V82 转正记录：`fail-comptime-len-array` →
> tests/comptime-len-array-cross（zirLenLazy block_comptime 官方求值）；
> `fail-union-switch-const-bind` → tests/union-switch-const-bind
> （switch_block 重放 + operand 窄守卫）；`fail-int-ptr-roundtrip` →
> tests/int-ptr-roundtrip-cross（地址取值特判——帧内派生槽地址跨段恒定，
> 写穿越判据不适用）；`fail-packed-field-cross` →
> tests/packed-field-snapshot-cross（scan 期 resolveFields 补字段名表
> lazy + zAirMemReadDirty 补值变换下钻防断链静默错值）；
> `fail-alloc-free-cross` → tests/alloc-free-cross（方法级泛型实例化
> zGenericMethodRetTy：调用点 comptime 实参求 ret_ty + 声明文件 ZIR
> 切片 + try 包裹跨段提升 + 指针派生写守卫放行 + airArg 专用入口槽）；
> V82 Phase 3 泛型族根治：`fail-zfn-generic-param` →
> tests/zfn-generic-param-cross、`fail-zfn-comptime-param` →
> tests/zfn-comptime-param-cross（spawn 点实例化：comptime 实参求值
> 固化 → getFuncInstanceZFn（z_fn M1 ABI 专用变体）→ 实例帧合成
> 全序列 → @resume 重入走实例 func，comptime 参数已固化无需再提供）。
> V82-3d：`fail-generic-method-const-bind` →
> tests/generic-method-const-bind-cross（fieldCallRetTy obj 推导抽取
> zFieldCallObjTy 递归支持 ref；make_ptr_const 的 block_comptime 类型
> ref 走 B3 执行门；zirStructMethodRetTy ret_ty body 切实例 namespace
> 取 closure_get captures）。
> 早期边界（arena-methodchain / splititerator-ptr / int-ptr-roundtrip /
> comptime-len-array / alloc-free）的定性注释见各文件头。

## 历史账本

- 早期探问负例（plain fn 内 z_call 等）已并入上述定性或转正
  （`zcall-*` / `method-call-*` 家族），详见 git log 与
  docs/progress.md 各阶段记录。
- V68 起统一「优雅拒绝」纪律：任何新的拒绝路径必须先保证不崩
  （0 容忍），再谈消息质量。

## 提交纪律

新增负例：必须带 `// error:` 注解 + 补充注释说明根因；跑全量矩阵
确认双绿（x86_64 + LLVM）后随收口提交。