# tests/ -> z-pass 语义迁移计划

> 基线：`run-tests.sh` 全矩阵 pass=13 / fail=320（master 遗产 API）。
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
| meta | 无 | 文件顶 `pub const ztask_traits = struct { ResultType; ResumeArg; }`；缺省全 void | getZTaskInfo |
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
| D. 零散 | 7 | inferred-err（2，显式 error set）；defer-yield（2，**挪 tests-reject**，属窄拒本意）；ResultType（2，补 meta）；oom-type（1，查后定） | M2 |
| E. 运行时行为差 | 未知（编译过后才暴露） | resume-after-done、cancel 语义、net 事件循环等逐个 triage | M3 |

注：`tests/lib/epoll.zig` 自身要先迁（5 个 net-epoll-* 依赖它）。

## 3. 施工顺序与验收

- M0：本计划＋`ztask_traits` 模板行（本文件即 M0 交付）。
- M1a：A1 机械批（脚本改＋逐文件 review＋run-tests 差量验收）。
- M1b：A2 值流重写批（配 `switch (t.state)` 驱动范式，见 `comp-loop-call-min`）。
- M2：B/C/D 结构批（含 2 例挪 tests-reject；`rej-zcall-plain-callee` 已是先例）。
- M3：全量 run-tests triage，行为差逐个修；目标 tests/ 全绿（除恒红语义守卫转 tests-reject）。
- M4：tests-reject `// error:` 注解与新消息对齐审计。

每批验收：`run-tests.sh` 相关子集全过＋探针双矩阵 111/13 不动＋commit。
`tests/` 迁移不设"恒红"：要么迁绿，要么转 tests-reject（窄拒本意），不留 fail 挂账。

## 4. 标准改写模板

```zig
// 顶：每个迁移文件必显式声明（即使全 void；单式惯例，grep 可验）
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// leaf：_ = @yield(); 取注入值：const a = @yield();
// 驱动：while (t.state == .yielded) @resume(t, .{}); 终局另用 switch(t.state) 断言
//   （计数版：循环内 n += 1，n＝驱动次数；重驱 done 系 UB，循环哨兵天然防呆）
// 取消：@cancel(t, arg); 终局 .canceled（见 tests-probe/l2c-cancel-min.zig）；
//   推荐 resume-arg 携带取消信号（spec §1 §5.5），见 tests/cancel-basic.zig
// 断言：一律 if (cond) return error.Name; 禁 @panic/std.debug.panic（探针惯例）
```

## 5. 迁移中发现的编译器缺口（pilot，2026-09-10）

| 编号 | 现象 | 状态 | 迁移对策 |
|---|---|---|---|
| F1 | z_fn 内 `std.debug.print` → 编译器 crash（`lowerLeaf:1525` childType unreachable），非干净拒 | 待修（fail-loud 破缺） | 含 print 的 z_fn 先不动，待编译器侧修后再迁 |
| F2 | leaf 内 `@task()` → 干净拒（`z_yield NYI`；仅 compositor 被探针覆盖） | 缺口（干净，可排队） | 改 resume-arg 信号范式 |

已验证可用的写法：`t.state == .done` 比较、`t.state.done` 直接取 payload、
`_ = switch (@yield())` 接注入 union、labelled `break :outer` 驱动循环。
计数注意：spawn 即时执行已消费第一次挂起，`while yield` 循环观测到的 `.yielded`
次数＝yield 次数－1（如 basic-3yields：3 yield → n=2）；不得臆造原文件没有的断言。
resume-after-done 在 master 曾优雅（返回 done），z-pass 为 UB：一律删重驱，改 state 重读断言。

## 6. 批次台账（pass/干净拒/abort；abort 指纹见下）

| 批 | 文件 | 结果 |
|---|---|---|
| pilot | basic-yield/loop/resume/3yields, cancel-basic | 5 pass |
| 1 | add-overflow…atomic-store（10） | 6 pass / 3 NYI / 1 C1 |
| 2 | big-union…comptime-len-array（10） | 8 pass / 2 C1 |
| 3 | comptime-local…control-while-opt（7） | 2 pass / 5 C1 |
| 4 | crypto-random…enumfromint（7） | 6 pass / 1 C2 |
| 5 | arraylist…defer-order（6） | 2 pass / 4 C1 |
| 6 | errdefer×3 | 2 pass / 1 NYI |
| 7 | errname/errset/control-if/control-yield-if（4） | 3 pass / 1 NYI |
| 8 | control-loop/switch/defer-zcall/loop-switch（4） | 4 pass |
| 9 | extern/float×2/fmt-alloc（4） | 3 pass / 1 C2 |
| 10 | fmt-buf/fp/frame-ptr/generic-inside（4） | 2 pass / 1 C1 / 1 C2 |
| 11 | generic-method/globals/hashmap/if-let（4） | 3 pass / 1 C1 |
| 12 | inferred×2 | 1 pass / 1 NYI |
| 13 | inlinefor×2 | 1 pass / 1 NYI |
| 14 | int×4 | 2 pass / 1 C1 / 1 NYI |
| 15 | locals×4 | 0 pass / 1 mix-clean / 3 C1 |
| 16 | locals×4 | 1 pass / 3 C1 |
| 17 | locals×4 | 2 pass / 1 mix-clean / 1 C1 |
| 18 | many/mem×4 | 4 pass |
| 19 | method×4 | 1 pass / 2 C1 / 1 C3 |
| 20 | multi×4 | 1 pass / 3 C1 |

- 已知 crash 指纹（终修）：C1 `z_lower:9891 findUnskippedRec`；C2 `lowerLeaf:1525→InternPool childType`
  （F1 print/F3）；C3 LLVM `airCall` 断言（methodchain-arena，泛型方法链疑似）。
- 干净拒新形状（排队）：多 z_call 站点 compositor；comp 侧 `catch z_call`；`@task()` 于 leaf。
  迁移对策：单 z_call 化（yield-tail 备用，待编译器支持后可恢复）。
- 已知 crash 指纹：`z_lower.zig:9891 findUnskippedRec`（state 哨兵驱动循环触发；最后修）。
