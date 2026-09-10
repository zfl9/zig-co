# tests/ -> z-pass 语义迁移计划

> 基线：`run-all.sh` 全矩阵 pass=13 / fail=320（master 遗产 API）。
> 约束：只改 `tests/*.zig` 代码，不挪文件；`tests-probe/` 范式＋编译器实现为准。
> 地面真相：`docs/zpass-final.md` §1 ＋ `Sema.getZTaskInfo`（:7006）＋ `BuiltinFn` 签名。

## 1. API 增量表（master -> z-pass）

| 项 | master | z-pass | 出处 |
|---|---|---|---|
| `@resume` | `(t) -> T`（返回值＝yield 带出值） | `(t, arg) -> void`（arg 注入 leaf，类型＝ResumeArg） | BuiltinFn param_count=2 |
| `@cancel` | `(t)` | `(t, arg) -> void`（canceling=true＋resume 薄封装，幂等） | 同上；语义 §1 §5.5 |
| `@yield` | `(v)`（v 带出给 driver） | `() -> ResumeArg`（返回本次 resume 注入的 arg） | param_count=0 |
| `@spawn` | `(alloc, f, args)` | 不变；但 f 须 z_fn **且 user 返回 == ResultType** | §1 §5.1 |
| `@task()` | 无 | `() -> *@Task()`，任意 z_fn 内拿当前 task（canceling 检查） | §1 R3 |
| `z_fn` 纯度 | 可混 z_call＋@yield | compositor（仅 z_call）／leaf（仅 @yield）二选一；**混用拒、无 z 元素拒** | §1 §1.1 |
| 结果观测 | resume 返回值 | `switch (t.state)`：`.yielded`／`.done => \|v\|`／`.canceled` | §1 §2 |
| meta | 无 | 文件顶 `pub const ztask_meta = struct { ResultType; ResumeArg; }`；缺省全 void | getZTaskInfo |
| defer/errdefer 内 suspend | 允许 | **窄拒**（`@yield inside defer or errdefer`） | zpass-final §2 §6 |
| resume 已终态 task | 未定义行为待定 | UB（unreachable；Debug panic） | §1 §4 |

值流向反转（最关键）：master 是"out 方向"（yield 带出 v，resume 取回）；
z-pass 是"in 方向"（resume 注入 arg，yield 取回；结果走 `.done` payload）。
凡用 `resume()` 返回值的用例一律结构性重写，不是加参能解决的。

## 2. 失败分类与处方（320 fail 对应）

| 族 | 规模 | 处方 | 批次 |
|---|---|---|---|
| A. arity（`expected 2 arguments`） | ~312 文件 | A1：resume/cancel 返回值未用→加参＋补 meta（`ResumeArg=struct{}`＋`.{}`），半机械；A2：用了返回值→按值流反转重写驱动循环 | M1a / M1b |
| B. mix（`cannot mix`） | ~40 文件 | 拆 compositor＋leaf：外层 z_call 壳＋内层 @yield 工人 | M2 |
| C. must-contain | ~30 文件 | 无 z 元素→转 plain fn，或补挂起点（二选一，看用例本意） | M2 |
| D. 零散 | 7 | inferred-err（2，显式 error set）；defer-yield（2，**挪 tests-fail**，属窄拒本意）；ResultType（2，补 meta）；oom-type（1，查后定） | M2 |
| E. 运行时行为差 | 未知（编译过后才暴露） | resume-after-done、cancel 语义、net 事件循环等逐个 triage | M3 |

注：`tests/lib/epoll.zig` 自身要先迁（5 个 net-epoll-* 依赖它）。

## 3. 施工顺序与验收

- M0：本计划＋`ztask_meta` 模板行（本文件即 M0 交付）。
- M1a：A1 机械批（脚本改＋逐文件 review＋run-all 差量验收）。
- M1b：A2 值流重写批（配 `switch (t.state)` 驱动范式，见 `comp-loop-call-min`）。
- M2：B/C/D 结构批（含 2 例挪 tests-fail；`fail-zcall-plain-callee` 已是先例）。
- M3：全量 run-all triage，行为差逐个修；目标 tests/ 全绿（除恒红语义守卫转 tests-fail）。
- M4：tests-fail `// error:` 注解与新消息对齐审计。

每批验收：`run-all.sh` 相关子集全过＋探针双矩阵 111/13 不动＋commit。
`tests/` 迁移不设"恒红"：要么迁绿，要么转 tests-fail（窄拒本意），不留 fail 挂账。

## 4. 标准改写模板

```zig
// 顶：按文件内 z_fn 返回＋resume 注入值声明（缺省全 void 时可省）
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// leaf：_ = @yield(); 取注入值：const a = @yield();
// 驱动：@resume(t, .{}); switch (t.state) { .yielded => {}, .done => |v| {...}, ... }
// 取消：@cancel(t, .{}); 终局 .canceled（见 tests-probe/l2c-cancel-min.zig）
```
