# z-dialect port checklist（上游拉取静默假设防线）

> 地位：每次 pull/rebase 上游 tag 必走（见 `conventions.md` §6 版本策略）。
> 背景：lowering pass 约 60 `@ptrCast`＋35 `else` 的隐式假设全列于此；machine
> 能钉的已钉 comptime（顶层 Index/Ref 布局 pin），钉不了的靠本表人肉。
> 定案 2026-09-09（全量普查零 A 级结论的落地）。

1. **新增 Air tag**：`git diff <old> <new> -- src/Air.zig` 看 Tag 枚举增量→逐一对
   `grep -rn "else =>" src/z_lowering` 定级：fail-closed（reject/false/null/ok=false）
   通过；fail-open（空体跳过且下游无门兜底）必须改显式 reject。
2. **Data/extra 布局**：diff `Air.Inst.Data` 联合＋各 `extraData` 结构→复核 walker
   `visit/extra` 分支、`bodyOf`、`pay+N` 偏移。Index/Ref 改 tag 类型时顶层
   comptime pin 先爆，仍需人肉确认新布局语义。
3. **emit 侧的 else-drop**：`grep -rn "else => {}," src/z_lowering` 的每处命中逐一定级 ——
   fail-closed（reject／false／null／ok=false）通过；fail-open（空体跳过且下游无门兜底）
   必须改显式 reject。发射主开关对未列出的标签由 `TagSets.non_register` ＋
   `check-tag-placement.py` 兜底：集合内每个标签要么有专属臂、要么在拒降名列表里，缺一即 FAIL。
4. **resolveValue 语义**：diff `Sema.zig resolveValue` 系——七处 `sema_mut`
   调用依赖其"失败可转拒绝"语义；上游若改其错误发射/缓存行为，重估三处
   const-shadow 例外。
5. **命名与 z 元素**：只在三处带 z（都是为了跨版本 diff 可检索）——上游文件内的 z 新增
   （关键字/原语/`is_zfn` 位/`z_hidden_param_count` 等）、跨模块的 z 符号（各自的 pub
   API，`Type.zAbiHiddenStart` 这类），以及 **lowering pass 门面的 pub API**：只有
   `lowerFnBody` 一个，其内部类型与工具（`FnLoweringRecord`/`abortCompilation`/`alwaysAssert`/`debugAssert`/
   `AirChecks.checkLowered` 等）**不带** z 前缀。用户可见的 fork 选项值（`dev.Env.llvm_only`，出现在
   `-Ddev=llvm_only` 上）保持自然拼写，fork 身份由文档注释标明而不是改名。
   机械重命名走 `work/tools/rename-identifiers.py`（词边界＋双向字节等价证明＋原子写），
   改完用 `--verify-sweep old` 断言旧名已从全仓（工具与测试头部的锚点也在内）消失；
   禁止 `sed -i`／随手脚本替换。
6. **上游零删除复核**：`git diff <old> <new> -- src/ lib/std/` 逐 hunk 看——本仓只允许新增；
   出现删除行时必须能证明那是上游吸收了我们先前的 z 改动，否则视为移植风险。
   配套在册核对：`tokenizer.zig` 关键字表、`BuiltinFn.zig` 的 `@frame`/`@Frame`/
   `@frameAddress`、`primitives.zig` 的 `anyframe`。
7. **收尾**：照既有纪律全矩阵双绿后合入（Debug＋ReleaseFast reject 集 diff 全同）。
8. **顶层布局**：本树是上游条目逐条对应，但两个名字被本仓占用——上游原件在 `.github-upstream/` 与
   `README-upstream.md`。pull 时上游对 `.github/**` 或 `README.md` 的改动要落在这两份副本上（它们必须与
   基线逐字节、逐 mode 相等），其余上游条目都是**就地**改。三道机器判据：
   `work/tools/fetch-upstream-baseline.sh --check`（pin）、`work/tools/fetch-upstream-baseline.sh`（代码面合计）、
   `work/tools/gates/check-repo-layout.py`（让位副本与退役前缀；已挂在 `work/gates.sh`）。
9. **零位 switch 操作数**：带 `continue` 的 switch 把操作数强制留在运行期，而 0.15.2 的 Sema 只拦
   comptime-only 类型（`operand of switch loop has comptime-only type`），零位运行期类型（`void`、
   `u0`、单变体 enum）照样以 `loop_switch_br` 到后端；`airSwitchBr` 的 jump table 规划却假定操作数有
   运行位、且 case 列表非空（tag 白名单的 `else => unreachable`、`lowerValue` 走到
   `Builder.intType(0)`、`switchCaseItemRange` 的 `min.?`）。上游自 0.16.0 起在 Sema 按
   `onePossibleValue` 把这种操作数折叠成 `loop`/`block`（`continue` 发射 `repeat`），
   `switchCaseItemRange` 同时改返回 `?[2]Value`。拉到该形状之后：`tests-probe/void-switch-ordinary.zig`
   转正为 `tests/`，并复核 lowering pass 的零位 loop switch 折叠是否已冗余（先看 `singleValueRef`
   的调用点：它同时覆盖 zfn 体内非 comptime 的零位 ref）。

## 本仓触碰的上游文件：pull 时的核对顺序

> 权威明细（逐文件 `+n/−m` 与 MOD 计数 ✓）= `docs/fork-divergence.md` §2（2026-10-28 按 pin 重测：
> **40 文件 / +3,765 / −144**）✓；历史逐 hunk 记录见 port 差异审计 §2（36 文件时点，git 历史）✓。
> 本节只回答“**先看哪个文件、每处靠什么钉子**” ✓；上方 1–7 条流程不变 ✓。

**推荐阅读顺序** ✓：`Zir.zig` ✓ → `AstGen.zig`/`BuiltinFn.zig`（语言面 ✓）→ `Sema.zig`（AIR 生成 ✓）→
`Air.zig`/`Air/*`（AIR 表 ✓）→ lowering pass（消费面 ✓）→ `Type.zig`/`InternPool.zig`/`codegen/llvm.zig`
（类型与后端 ✓）→ 其余容纳点 ✓。理由 ✓：上游改了左边、右边就会**静默失配** ✗；越靠左越先爆 ✓。

| 上游文件 | 本仓改动面 | 钉子（缺了就会红 ✓） |
|---|---|---|
| `lib/std/zig/tokenizer.zig`、`lib/std/zig/Parse.zig` | 保留字表与 `keyword_for` 的全部入口都要成对加 `zfor`（表达式/类型/标签/语句四类）；`Parse` 不新增 AST tag（`for_full` 共用） ✓ | `./work/run-unit.sh`（`zig fmt: zfor` 往返） ✓、`tests-reject/rej-zfor-*` ✓ |
| `lib/std/zig/Zir.zig` | Tag 枚举**只增** ✓（空间已升 `u16` ✓）；payload 结构体加字段 ✓；**`Data`/`FieldEnum` 锁步** ✓；`for_state`/`for_cond`/`for_capture` 三个 for 迭代器 tag 落在既有 `pl_node` 载荷上，`ForState`/`ForCapture` 是 extra 结构、不新增 `Data` 成员 ✓；`ForState.Flags` 只有 `is_inline`/`is_zfor`，`for_cond` 载荷换 `ForCond`（仍 `pl_node`） ✓ | `work/tools/gates/check-zir-data-lockstep.py` ✓ |
| `lib/std/zig/AstGen.zig` | 5 处 MOD 容纳 ✓；`@spawn` 第 4 参真结果类型 ✓；`forExpr` 的 for 迭代器骨架（`for_state`/`for_cond`/`for_capture`），操作数以 `.rl = .none` 求值、flags 只有 `is_inline`/`is_zfor` ✓；`zfor` 分支（`noteZFor`、`cloneZDefers`、纯 range/`inline`/comptime 拒绝） ✓ | `tests/spawn-ctx-init-{selfref,runtime-args}.zig` ✓、`tests-reject/rej-spawn-operand-count.zig` ✓、`tests-reject/rej-spawn-ctx-init-arg-type.zig` ✓、`tests-probe/iterator*` ✓、`tests-reject/rej-zfor-*` ✓ |
| `lib/std/zig/BuiltinFn.zig` | 原语注册表 ✓（`@spawn` 用 `param_count = null` 自校验 3..4 ✓） | `work/tools/instruments/spawn-result.py` ✓ |
| `src/Sema.zig` | 5 处 MOD 容纳 ✓；`zirZSpawn`/`zirZCtxInitArgsTy` ✓；`ZTaskContext.init` 签名校验 ✓；头/帧字段写守卫 ✓；`zirAsm` 的 inline-asm 操作数守卫（无运行期表示即拒，裸函数体值走 `&f`） ✓；结果位与任务字段的无值类型拒绝（`Type.isNoReturn`：`noreturn`／`error{}` 各三处，`failIfUserRetNoValue`／`failIfTaskFieldNoValue`） ✓；for 迭代器三 handler、`for_loop_states` 状态表、`allocLocal`／`optionalPayloadValue`，操作数类型（value 复制进 `iterator_slot`／pointer 借用 pointee）与接收者形式分开判定 ✓，`sema.code` 切换时同步换状态表 ✓；`zfor` 的循环形式/callee 配对、zfn `next` 的签名读取与隐藏参数补齐、`zirForCond` 的 zcall 路径、`attachZCallCleanup`（显式 `zcall` 与 `zfor` 条件共用） ✓ | `tests-reject/rej-task-head-field-store.zig` ✓、`rej-task-state-payload-store.zig` ✓、`rej-spawn-ctx-*.zig` ✓、`rej-asm-*` ✓、`rej-*noreturn*` ✓、`rej-*empty-error-set*` ✓、`tests-probe/iterator*` ✓、`tests/zfor-*` ✓、`rej-zfor-*` ✓ |
| `src/InternPool.zig` | `FuncType` 加 `is_zfn` 位 ✓；z 面查询 ✓；推断错误集 zfn 的机器返回走 canonical 函数类型（`getFuncDeclIesMachineReturn`，与 declared-set 路径同序） ✓ | `tests/task-head-layout.zig` ✓、`tests/zfn-inferred-errset-same-signature.zig` ✓、单测 ✓ |
| `src/Type.zig` | 纯增（z ABI / 帧类型 ✓） | 单测 ✓、形状矩阵 metrics ✓ |
| `src/Air.zig` | 新 Tag 只增 ✓（`z_yield`/`z_call`/`z_spawn`/`z_resume`/`z_cancel`/… ✓）；`Data` 成员 ✓ | `tests/**` ✓、锁步门 ✓ |
| `src/Air/print.zig`、`Air/types_resolved.zig`、`Air/Liveness.zig`、`src/print_zir.zig` | 打印 / 校验 / 活性 / IR 打印容纳 ✓；`src/print_zir.zig` 另有 for 迭代器三 tag 的打印 ✓ | 单测 ✓、`./work/run-reject.sh` ✓ |
| `src/Zcu.zig`、`src/Zcu/PerThread.zig` | `frame_ty_of` 查询表 ✓；可见性与 `ret_ty` 容纳 ✓ | 形状矩阵 ✓ |
| `src/codegen/llvm.zig` | **风险最高** ✓（本仓改过多次 ✓，例如把四处 ABI 收窄并为一处 ✓、hidden 三参不建调试变量 ✓） | `./work/run-tests.sh` 全量 ✓、`work/tools/gates/check-dispatch-shape.py` ✓、手工 `work/tools/gates/check-zfn-hidden-debug.py` ✓ |
| `src/arch/*/CodeGen.zig`、`src/codegen/c.zig`、`aarch64/Select.zig`、`src/Air/Legalize.zig` | 占位 / 哨兵容纳 ✓ | 构建即验 ✓ |
| `src/dev.zig`、`src/Compilation/Config.zig`、`src/main.zig` | Env/Feature 门控 ✓（上游新增 `Feature` 必须逐条显式归类 ✓：`.llvm_only` 的 `else` 委托 `.full` 是 Env 委托惯用法，非漏网 ✓）、`use_llvm`/`use_lld` 强制位 ✓、CLI 静默忽略 ✓ | 构建 ✓ |
| `src/Compilation.zig` | C/C++ 优化级别转发（`zig cc -O*` 到 Clang；模块模式映射）✓ | 手工 `work/tools/gates/check-c-opt-flags.sh` ✓ |
| `lib/compiler/build_runner.zig` | `zig build` 成功摘要默认 `.all`；帮助文本与默认值一致 ✓ | `work/tools/gates/check-build-summary-default.sh` ✓ |
| `lib/std/zig/parser_test.zig` | `zig fmt` 对 z 关键字（含 `zfor`）的往返回归 ✓ | `./work/run-unit.sh` ✓ |
| `src/z_lowering.zig` + `src/z_lowering/`、`lib/std/ztask.zig`（均为本仓新文件 ✓） | z 面本体与用户态 API ✓（门面 + 内部目录 ✓） | `./work/run-tests.sh` 全量 ✓ |

**新增面 ✓**：A6 ⇒ `Zir.zig` ✓ + `AstGen.zig` ✓ + `BuiltinFn.zig` ✓ + `Sema.zig` ✓ +
`print_zir.zig` ✓；帧 / ABI 收敛 ⇒ `Type.zig` ✓ + `InternPool.zig` ✓ + `codegen/llvm.zig` ✓ + lowering pass ✓

**上游 for fixture 是有意差异**：`test/cases/compile_errors/for.zig` 与
`for_loop_error_union.zig` 的 not-indexable note 已改成含 iterator 的措辞并附 receiver 形状说明。
上游若在这两个文件上改动，按本仓措辞合并，不要静默退回旧 note。for 迭代器的验收语料与入口是
`tests-probe/iterator{,-reject}/` 与 `work/suites/run-iterator{,-reject}.sh`，
不并入 `tests/`／`tests-reject/` 的 z 语料。
（后三者正是上表“风险最高”那一档 ✓ ⇒ 拉上游时**逐 hunk** 看 ✓）。

**新增三项** ✓：`lib/compiler/build_runner.zig`（`zig build` 摘要默认值，门
`check-build-summary-default.sh` ✓）、`lib/std/zig/parser_test.zig`（`zig fmt` 对 z 关键字的往返，
`run-unit.sh` ✓）、`src/Compilation.zig`（`zig cc -O*` 原样转发，手工 `check-c-opt-flags.sh` ✓）。
三项都属“fork 个性化”而非 z 语义，但同样是上游侵入，pull 时必须逐个看 ✓。

**新增依赖边**：lowering pass 不再直接 `@import` 上游打印器或 `build_options`。操作数差分审计曾引入的
`Air/print.zig`、`std.io.Writer.Allocating` 与 `build_options.enable_debug_extensions` 已随
`ZIG_CO_AUDIT_AIR_OPERANDS` 一起移除；上游改这些点不再经由本 pass 产生编译期红。
“在 pass 内渲染 AIR”的后续代码仍须先查个案：该打印器**不保证对 pass 改写中的 AIR 可渲染** ✗
（容器体会 SIGSEGV ✓）。
