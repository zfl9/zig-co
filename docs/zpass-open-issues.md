# z-pass 遗留问题台账（功能面 / 测试语义）

> 用途：phase-2（IR 指令会计、spill/promote 精度收紧）开工前的**功能面清零清单**。
> 建立：2026-09-11 夜。基线 commit `61629779` + 本轮 harness 洁净性修复。
> 数据来源：全量 `run-tests.sh` / `run-reject.sh` / `run-probe.sh` / `run-bug.sh`。
> 复核约定：§3/§4 属"测试语义与 z-pass 对不上"，需人工逐条核对后决定修法。

---

## 0. 当前水位

### 0.1 `tests/`（320 例，forward）

同一份代码、同一矩阵，只改编译预算 `ZIG_CO_CC_T`，结论完全不同：

| 编译预算 | pass | reject | runfail | compiled | timeout | crash | total |
|---|---|---|---|---|---|---|---|
| 60s（当前默认） | 134 | 114 | 4 | 0 | **66** | **2** | 320 |
| 300s（历史默认） | 134 | 114 | 4 | 0 | **58** | **10** | 320 |
| **900s** | **134** | **114** | **4** | 0 | **0** | **68** | 320 |

**结论一：`pass` / `reject` / `runfail` 三项与预算完全无关**（恒为 134/114/4）。预算只
决定"崩溃例"被归到 `crash` 还是 `timeout`，即它**不影响通过率，只影响对崩溃的可见度**。

**结论二：58 个 TIMEOUT 没有一个是真挂起。** 在 900s 预算下 `timeout=0`，它们全部完成
编译并 **崩溃**（真实耗时 300–900s，随后 SIGABRT）。

因此：

- `tests/` 的真实水位是 **134 pass / 114 reject / 4 runfail / 68 crash**。
- 预算越小，`crash` 越被 `timeout` 掩盖：900s 见 68 例，300s 只见 10 例，60s 只见 2 例。
- 114 个 reject 是编译器"优雅拒绝"了本应合法编译的程序，属功能面缺口（多为 §1 的崩溃
  路径之前的更早关卡，或 NYI 形状）。

### 0.2 其余 suite

| suite | 结果 |
|---|---|
| `tests-reject/`（15 例，reverse） | 15 REJECT / 0 其它，全绿 |
| `tests-probe/` | 111 pass / 13 reject（恒红语义守卫），双模式一致 |
| `tests-bug/` | 3 reject（在账症状，符合预期） |

---

## 1. 编译器功能面 bug（P0，阻塞 `tests/` 转绿）

68 个 crash 的签名归并（每例取栈顶首个可识别帧）：

| 编号 | 签名 | 例数 | 性质 |
|---|---|---|---|
| **B1** | `z_lower.zig:9891` `findUnskippedRec` | **53** | 无限/超深递归 → 栈耗尽 → SIGABRT |
| **B2** | `InternPool.zig:10560` `childType` unreachable | 9 | F1 族（`lowerLeaf` 类型推导） |
| **B3** | LLVM `Builder.zig` assert（`callInner` / `loadAtomic`） | 3 | C3 族（泛型方法链 / union 载荷） |
| **B4** | `codegen/llvm.zig:4836` `resolveInst`（`air.value` 为 null） | 2 | slice 参数/写回 |
| **B5** | LLVM `Instruction does not dominate all uses!` | 1 | `zip-for-cross` |

### B1 `findUnskippedRec` 无限递归（53 例，最高优先级）

- 栈顶：`z_lower.zig:9891`（`tags[@intFromEnum(inst)]`），递归点在 `:9906` / `:9896`，
  上层 `:9876 findUnskipped` → `:9496 expandDrive` → `:302 lowerFnBody`。
- 触发面极广：`basic-loop`、`basic-yield`、`basic-params-yield` 这类**最基础**的
  循环/挂起形状即命中，说明不是边角。
- **同一根因同时解释 §2 的"慢"**：递归失控时先耗数百秒，再栈耗尽崩溃。修掉它，
  编译预算问题（§2）大概率同步消失。
- 受影响例（53）：`alloc-free-cross` 之外的
  `arraylist-param-cross`、`cancel-comptime-cond-cross`、`comptime-const-arg-alt`、
  `control-loop-continue-label`、`int-trunc-chain-snapshot`、`locals-acc-expr`、
  `locals-complex`、`nested-single-2yields*`、`basic-yield`、`basic-loop`、
  `basic-params-yield`、`callback-cross-yield`、`tuple-anon-index-cross-suspend`、
  `stress-multi-task`、`zcall-discard` …（完整名单见 §6 复现命令）。

### B2 `InternPool.zig:10560 childType` unreachable（9 例）

- 与既有记录 F1 同族（`lowerLeaf:1525` 经 `dataOf(...).ty.childType` 触达 unreachable）。
- 例：`alloc-free-cross`、`cancel-basic`、`cancel-in-loop`、`control-defer-in-loop`、
  `crypto-random-cross`、`fmt-bufprint-cross`、`sort-slice-cross`、`task-pointer`、
  `zfn-calls-plain-fn`。
- 注：其中若干例的 `z_fn` 体内含 `std.debug.print`，与 F1 的"print-in-z_fn"假设吻合；
  但 `sort-slice-cross` / `task-pointer` 等是否也有 print 需逐例复核（原记录的"13 文件"
  口径需重新对账）。

### B3/B4/B5（共 6 例）

| 例 | 签名 |
|---|---|
| `methodchain-arena-cross` | `Builder.callInner` assert（实参类型与形参不符） |
| `opt-if-capture-orelse` | `Builder.loadAtomic` assert（指针类型不符） |
| `zcall-switch-enum-payload` | 同上 |
| `slice-param-mut-cross` | `codegen/llvm.zig:4836 resolveInst`（`air.value` 为 null） |
| `slice-return-writeback` | 同上 |
| `zip-for-cross` | `Instruction does not dominate all uses!` |

### B6 其余功能缺口（非 crash，但堵用例）

- F2：leaf 内 `@task()` → 干净拒（`z_yield marker NYI`），可用 resume-arg 信号范式绕过。
- 114 个 reject 中的 `TODO (LLVM): z_yield/z_call marker reached codegen (z_lower NYI)`
  族，属明确的未实现形状（fail-fast 设计，非缺陷）。

---

## 2. 编译预算与判定（harness 语义）

### H1 小预算会把 CRASH 误报为 TIMEOUT

实测（`-j1` 单跑 vs 并行）：

| 用例 | 单跑 | 并行（4 路） | 判定漂移 |
|---|---|---|---|
| `array-dynamic-index-snapshot` | 41s → CRASH | >60s → TIMEOUT | CRASH 被吞 |
| `cancel-in-loop` | — | 300s 内未完成 | 900s 内 → CRASH |
| `comptime-const-arg-alt` | — | 300s 内未完成 | 900s 内 → CRASH |

**结论**：`CC_T` 在当前代码状态下不是"性能旋钮"，而是**判定正确性旋钮**。
要拿到真实分类必须 `ZIG_CO_CC_T=900`；`60`/`300` 都会把崩例显示成 TIMEOUT。

> 待裁定：默认值取 60（快，但 68 个崩例中只见 2 个）、300（历史值，只见 10 个）还是
> 900（真实，全量约 50 分钟）。修掉 B1 后此问题预计自然消解，届时 60 秒足够。

### H2 已修：bash 信号消息污染 verdict 流

- 现象：编译被信号杀死时，bash 追加
  `/…/run.sh: line N: PID Aborted <cmd>` 到作业 stderr，混入 OUT 文件，被解析成一条
  伪 verdict（`$2 == "line"`）→ 会计不变量报 `other=10`。
- 修法：`pool_launch` 丢弃作业 stderr；`pool_run` 只接受 6 个 verdict 开头的行，并要求
  **每例恰好 1 条**，否则记 RUNFAIL 并打印 stray 行。
- 效果：修复后全量会计不变量通过（`68+114+4+134=320`）。此前的计数静默少算。

---

## 3. `tests-reject/` 与 z-pass 语义对不上（假绿）

15 例中仅 5 例的 `// error:` 注解与实际首错完全一致。**DIFF 不是失败**（它们确实被
拒绝），但拒绝理由与用例本意不符，属"因为错误的原因通过"——一旦上游顺序变化就会
静默变绿。

| 用例 | `// error:` 注解 | 实际首错 | 性质 |
|---|---|---|---|
| `rej-async-Frame-builtin` | `invalid builtin function: '@Frame'` | `local variable is never mutated` | **完全无关**（`var f: @Frame(...)` 未 mutate） |
| `rej-async-anyframe-type` | `use of undeclared identifier` | `local variable is never mutated` | **完全无关** |
| `rej-zfn-recursive` | 递归 z_fn 帧类型无限递归 | `z_fn cannot mix z_call and @yield` | **未测到递归**（被 mix 检查先拦） |
| `rej-zcall-in-plain-fn` | `z_call can only be used inside a z_fn` | `z_fn must contain z_call or @yield` | 拒的是别处的 `z_fn` 定义 |
| `rej-call-auto-zfn` | `expected 2 argument(s), found 1` | `expected 4 argument(s), found 1` | 消息过时（arity 2 → 4） |
| `rej-async-frame-builtin` | `invalid builtin function: '@frame'` | `async has not been implemented …` | 注解与实际不同源 |
| `rej-async-suspend-kw` | `expected ';' after statement` | `async has not been implemented …` | 注解是语法错，实为 async 拒绝 |
| `rej-spawn-not-zfn` | `the @spawn target must be a z_fn (…)` | `@spawn target must be a z_fn` | 措辞过时 |
| `rej-task-in-plain-fn` | `@task is only allowed inside a z_fn` | `@task outside z_fn` | 措辞过时 |
| `rej-yield-in-plain-fn` | `@yield is only allowed inside a z_fn` | `@yield outside z_fn` | 措辞过时 |
| `rej-defer-yield-cross` | `@yield inside defer or errdefer` | 同左（一致） | **驱动是 master 旧 API**（见下） |
| `rej-call-zmodifier` | `expected expression, found '.'` | 同左（一致） | 同上 |

一致（OK，5 例）：`rej-async-async-kw`、`rej-async-await-kw`、`rej-call-zmodifier`、
`rej-defer-yield-cross`、`rej-zcall-plain-callee`。

### 3.1 旧 API 残留在 reject 驱动里

`rej-defer-yield-cross`、`rej-call-zmodifier` 的 `main` 仍是 master 形态：

```zig
while (@resume(rt) != 1) {}   // 单参（z-pass 要求 @resume(t, arg)）
if (rt.result != 5) …          // rt.result 字段在 z-pass 不存在（改为 t.state.done）
```

因首错发生在更早的语义检查，这些旧写法未被暴露；一旦首错被"修掉"，用例会转为
arity/字段错误而非本意错误。

---

## 4. `tests/` 与 z-pass 语义对不上

### 4.1 注释提及已不存在的 `rt.result` 字段

8 个文件的注释仍按 master 的 `rt.result` 描述语义（z-pass 已改为 `t.state.done` payload）：

`errdefer-cross`、`errset-error-path`（5 处）、`ret-optional-cross-suspend`、
`ret-slice-escape`、`zfn-error-union`。

### 4.2 旧 API 注释残留

`tests/nested-spawn-two-level.zig:5` 注释写 `while (@resume(leaf) != 1)`，而实际代码已是
`while (sub.state == .yielded) @resume(sub, .{})`。

### 4.3 断言风格不统一（规范 §4 要求 `return error.Name`）

| 风格 | 处数 |
|---|---|
| `return error.X` | 492 |
| `@panic(...)` | 20 |
| `std.debug.panic(...)` | 2 |

规范明文"禁 `@panic`/`std.debug.panic`（探针惯例）"，但迁移审计中判定其中 6 处为
"还原原稿"（pilot 父提交本就是 `@panic`）。当前 22 处需要在"统一风格"与"忠于原稿"
之间裁定。

### 4.4 无断言（只打印，值错也会 PASS）

- `tests/const-deref-binding.zig`：只 `std.debug.print("ok: {d}")`，未校验 `v == 0x1234`。
- `tests/zfn-loop-std-call.zig`：只打印 `total=…`，未校验期望值。

其余 6 个"无 `return error`"文件经查均有 `@panic`/`std.debug.panic` 或属纯 Zig
（`smoke-plain-zig`），断言有效。

---

## 5. 待裁定（需人工确认）

1. **`CC_T` 默认值**：60 / 300 / 900（见 H1）。
2. **§3 假绿修法**：改注解对齐实际首错？还是修编译器使实际首错符合本意？后者更正确但
   涉及检查顺序（如 `must-contain` 与 `z_call in plain fn` 的先后）。
3. **§4.3 断言风格**：统一为 `return error.X`，还是保留"原稿还原"的 `@panic`？
4. **§4.4**：补断言会引入原稿没有的校验，与"只动 API 面"纪律冲突，是否放行。
5. **B1 优先级**：53 例共因，建议列为 phase-2 之前的 P0。

---

## 6. 复现命令

```bash
./work/run-reject.sh                                        # 15 例，应全 REJECT
ZIG_CO_CC_T=900 ./work/run-tests.sh                         # 真实水位（约 50 分钟）
ZIG_CO_CC_T=900 ./work/run-tests.sh -j1 basic-loop          # B1 最小复现（CRASH）
grep '^crash: ' work/tmp/full-tests-900.out                 # 68 例名单
```

崩溃签名速查：

```bash
d=$(ls -dt work/log/run-tests-[0-9]*/ | head -1)
grep -m1 -oE 'z_lower\.zig:[0-9]+|InternPool\.zig:[0-9]+' "$d/t_<case>.c.log"
```
