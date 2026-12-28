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
   （关键字/原语/`is_zfn`／站点 payload 的 `inline_candidate`/`z_hidden_param_count` 等）、跨模块的 z 符号（各自的 pub
   API，`Type.zAbiHiddenStart` 这类），以及 **lowering pass 门面的 pub API**：只有
   `lowerFnBody` 一个，其内部类型与工具（`FnLoweringRecord`/`abortCompilation`/`alwaysAssert`/
   `AirChecks.checkLoweredAir` 等）**不带** z 前缀。用户可见的 fork 选项值（`dev.Env.llvm_only`，出现在
   `-Ddev=llvm_only` 上）保持自然拼写，fork 身份由文档注释标明而不是改名。
   机械重命名走 `work/rename-identifiers.py`（词边界＋双向字节等价证明＋原子写），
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
   `work/fetch-upstream-baseline.sh --check`（pin）、`work/fetch-upstream-baseline.sh`（代码面合计）、
   `work/gates/check-repo-layout.py`（让位副本与退役前缀；已挂在 `work/gates.sh`）。
9. **零位 switch 操作数**：带 `continue` 的 switch 把操作数强制留在运行期，而 0.15.2 的 Sema 只拦
   comptime-only 类型（`operand of switch loop has comptime-only type`），零位运行期类型（`void`、
   `u0`、单变体 enum）照样以 `loop_switch_br` 到后端；`airSwitchBr` 的 jump table 规划却假定操作数有
   运行位、且 case 列表非空（tag 白名单的 `else => unreachable`、`lowerValue` 走到
   `Builder.intType(0)`、`switchCaseItemRange` 的 `min.?`）。上游自 0.16.0 起在 Sema 按
   `onePossibleValue` 把这种操作数折叠成 `loop`/`block`（`continue` 发射 `repeat`），
   `switchCaseItemRange` 同时改返回 `?[2]Value`。该形状现收在 `tests-bug/void-switch-ordinary.zig`
   （已从 `tests-probe/` 移入）；拉到上游形状后转正为 `tests/`，并复核 lowering pass 的零位 loop
   switch 折叠是否已冗余（先看 `singleValueRef` 的调用点：它同时覆盖 zfn 体内非 comptime 的零位
   ref）。
10. **`zcall` 纯尾判据的静默假设**：形状判据（`AstGen.fnDeclInner` +
    `zTailIntervalIsBookkeeping`）把三件上游行为当事实用，任一件变了都要重估；机制、发射点普查与
    “为什么不用每函数 ZIR 列表/结构化路径”的记录在站点内联讨论档的「簿记表的边界」与「为什么读
    全局指令表」两节（`discussions/2026-12-08-zcall-site-inline.md` §10.13、§10.14）。
    * `callExpr` 先占 call 槽、再把每个实参发进**自己的 sub-block**；`tail_pos` 取在 `callExpr` 返回
      之后，所以实参前缀在区间之外。核对：`git diff <old> <new> -- lib/std/zig/AstGen.zig`，看
      `fn callExpr` 里占槽与 `arg_block` 的相对次序。
    * `deferStmt` **不向语句所在指令表发射任何指令**（body 作为 range 进 `astgen.extra`）；站点之后
      声明的 defer 是靠它 body 里的指令被区间看见的。上游若给 defer 加上“语句本身”的指令，方向是
      保守（更容易拒），但“空 body 的 defer 可接受”这句结论要重写。
    * 簿记表的 tag 集合与 `.extended` 的 opcode 归属：上游可能改名、新增，或把 `dbg_empty_stmt` /
      通用 `restore_err_ret_index` 移出 `.extended`。改名会先编译失败（tag 名参与穷尽 switch），
      新增默认按 caller-authored（保守）；要放宽则按 opcode 点名，并在同一提交里带一个需要它的正例。
    钉子：`tests/zfn-inline.zig`（正例 `alias_tail`/`arm_tail`，负例 `alias_tail_observed`/
    `alias_arm`/`alias_defer_tail`/`alias_errdefer_tail`）、`tests/zfn-inline-cancel.zig`（取消结果）、
    门 `zcall-inline` 的 `EXPECT`（逐符号 call edge）。

## 本仓触碰的上游文件：pull 时的核对顺序

> 权威明细（逐文件 `+n/−m` 与 MOD 计数）= `docs/fork-divergence.md` §2；逐 hunk 过程归 git。
> 本节只回答“先看哪个文件、每处靠什么钉子”；上方流程不变。

**推荐阅读顺序** ✓：`Zir.zig` ✓ → `AstGen.zig`/`BuiltinFn.zig`（语言面 ✓）→ `Sema.zig`（AIR 生成 ✓）→
`Air.zig`/`Air/*`（AIR 表 ✓）→ lowering pass（消费面 ✓）→ `Type.zig`/`InternPool.zig`/`codegen/llvm.zig`
（类型与后端 ✓）→ 其余容纳点 ✓。理由 ✓：上游改了左边、右边就会**静默失配** ✗；越靠左越先爆 ✓。

| 上游文件 | 本仓改动面 | 钉子（缺了就会红 ✓） |
|---|---|---|
| `lib/std/zig/tokenizer.zig`、`lib/std/zig/Parse.zig` | 保留字表与 `keyword_for` 的全部入口都要成对加 `zfor`（表达式/类型/标签/语句四类）；`Parse` 不新增 AST tag（`for_full` 共用）；同时从关键字表移除 `resume`/`suspend` 使其成为普通标识符，`nosuspend` 与 `@resume` 不变（token tag 与既有 Parse/AstGen 旧分支可保持不可达） ✓ | `./work/run-unit.sh`（`zig fmt: zfor` 与 resume/suspend 标识符往返） ✓、`tests/resume-suspend-identifiers.zig` ✓、`tests-reject/rej-zfor-*` ✓ |
| `lib/std/zig/Ast.zig`、`Ast/Render.zig`、`ZonGen.zig`、`AstRlAnnotate.zig`、`lib/std/std.zig` | 节点枚举、渲染、ZON keyword 表、高亮与 `pub const co` 都是纯注册面：上游加节点/关键字时逐个对齐；`Ast/Render.zig` 还要对已引号的 `@"resume"`/`@"suspend"` 保持引号，因为 bootstrap 的 stage1/zig1.wasm 仍按关键字词法处理它们（fork tokenizer 接受裸标识符也不改变这个引号规则） ✓ | `./work/run-unit.sh` ✓、`check-zon-z-keywords.sh` ✓、`tests/resume-suspend-identifiers.zig` ✓ |
| `lib/std/zig/Zir.zig` | Tag 枚举**只增** ✓（空间已升 `u16` ✓）；payload 结构体加字段 ✓；**`Data`/`FieldEnum` 锁步** ✓；`for_state`/`for_cond`/`for_capture` 三个 for 迭代器 tag 落在既有 `pl_node` 载荷上，`ForState`/`ForCapture` 是 extra 结构、不新增 `Data` 成员 ✓；`ForState.Flags` 只有 `is_inline`/`is_zfor`，`for_cond` 载荷换 `ForCond`（仍 `pl_node`） ✓；显式 `zcall` 的 direct/field 两条路径各有专用载荷 `ZCall`/`ZFieldCall`（仍 `pl_node`，cleanup range 与 `inline_candidate` 是 extra 字段），`z_field_call` 是新 tag；`type_query` 同样用 `pl_node`/`Block`，`data_tags`/`isNoReturn`/`isAlwaysVoid`/`findTrackableBody` 四处同步 ✓；`inline_candidate` 是站点 payload 字段，没有函数级 bit；`FnInfo` 不携带它 ✓ | `work/gates/check-zir-data-lockstep.py` ✓、`tests/zfn-inline*.zig` ✓ |
| `lib/std/zig/AstGen.zig` | 5 处 MOD 容纳 ✓；`@spawn` 语法接受 3/4 参，第 4 参结果位置由 `z_ctx_init_args_ty` 提供，必传/禁传由 Sema 按 `ZContext.init` 判定（有 `init` 必传含空 tuple，无 `init` 禁传） ✓；`forExpr` 的 for 迭代器骨架（`for_state`/`for_cond`/`for_capture`），操作数以 `.rl = .none` 求值、flags 只有 `is_inline`/`is_zfor` ✓；`zfor` 分支（`noteZFor`、`cloneZDefers`、纯 range/`inline`/comptime 拒绝） ✓；站点内联的源码形状判据（`ZFnScope` 的站点/`final_ret_operand` 跟踪、`callExpr` 把 `cloneZDefers` 的范围写进站点 payload 并复用空集、`ZCallSite` 的 ref 与实参前缀之后的全局位点、`fnDeclInner` 用 `zTailIntervalIsBookkeeping` 检查区间后回填 `inline_candidate`；簿记表与全局区间的取舍见讨论档「簿记表的边界」/「为什么读全局指令表」，rebase 核对项见本文流程第 10 条） ✓；十个类型查询 builtin 的操作数包进 `type_query` 块（`typeQueryOperand`/`typeOnlyOperand`/`rewindSourceCursor`） ✓ | `tests/spawn-ctx-init-{selfref,runtime-args}.zig` ✓、`tests-reject/rej-spawn-operand-count.zig` ✓、`tests-reject/rej-spawn-ctx-init-arg-type.zig` ✓、`tests/iterator-*` ✓、`tests-reject/rej-for-*` ✓、`tests-reject/rej-zfor-*` ✓、`tests/type-query-value-operand.zig` ✓ |
| `lib/std/zig/BuiltinFn.zig` | 原语注册表 ✓（`@spawn` 用 `param_count = null` 自校验 3..4 ✓） | `work/instruments/spawn-result.py` ✓ |
| `src/Sema.zig` | 5 处 MOD 容纳 ✓；主模块契约从 `zcu.main_mod` 根源文件解析（`getZTypes`），`std.co` 从 `zcu.std_mod` 根文件经 `getZStdCoNamespace` 解析；`getZTypes` 与 `getZDriveStatusType`/`funcCommon` 在任何 lowering 前发布 `std.co.DriveStatus`（`ZFnAbi.publishedDriveStatusType` 缺失即 abort）；`zirZSpawn`/`zirZCtxInitArgsTy` ✓（有 `init` 缺第 4 参、无 `init` 传第 4 参都在 Sema 拒绝）；`ZContext.init` 签名校验 ✓；头/帧字段写守卫 ✓；`zirAsm` 的 inline-asm 操作数守卫（无运行期表示即拒，裸函数体值走 `&f`） ✓；结果位与任务字段的无值类型拒绝（`Type.isNoReturn`：`noreturn`／`error{}` 各三处，`failIfUserRetNoValue`／`failIfTaskFieldNoValue`） ✓；for 迭代器三 handler、`for_loop_states` 状态表、`allocLocal`／`optionalPayloadValue`，操作数类型（value 复制进 `iterator_slot`／pointer 借用 pointee）与接收者形式分开判定 ✓，`sema.code` 切换时同步换状态表 ✓；`zfor` 的循环形式/callee 配对、zfn `next` 的签名读取与隐藏参数补齐、`zirForCond` 的 zcall 路径、`zCallCleanupBody` 与 `expandZCall`/`attachZCallCleanup`（显式 `zcall`、field 形式与 `zfor` 条件共用同一条 payload → AIR 读取路径） ✓；`zirTypeQuery`／`resolveTypeQueryOperand` 与十个类型查询 handler 的值操作数分派 ✓；站点内联（`ZCallSite.inline_candidate` 来自站点 payload；`z_inline_possible` 在 Sema 叠加 callee/类型条件；`z_site_inlined`/`z_inline_user_ret` 在 body 后置位） ✓ | `tests-reject/rej-task-head-field-store.zig` ✓、`rej-task-state-payload-store.zig` ✓、`rej-spawn-ctx-*.zig` ✓、`tests/drive-status-field-default-resume.zig` ✓、`work/gates/check-main-module-context.sh` ✓、`rej-asm-*` ✓、`rej-*noreturn*` ✓、`rej-*empty-error-set*` ✓、`tests/iterator-*` ✓、`tests-reject/rej-for-*` ✓、`tests/zfor-*` ✓、`rej-zfor-*` ✓、`tests/type-query-value-operand.zig` ✓、`tests-reject/rej-type-query-generic-poison.zig` ✓ |
| `src/InternPool.zig` | `FuncType` 加 `is_zfn` 位 ✓；z 面查询 ✓；推断错误集 zfn 的机器返回走 canonical 函数类型（`getFuncDeclIesMachineReturn`，与 declared-set 路径同序） ✓ | `tests/task-head-layout.zig` ✓、`tests/zfn-inferred-errset-same-signature.zig` ✓、单测 ✓ |
| `src/Type.zig` | tuple 的逐字段声明对齐参与 `abiAlignmentInner`／`fieldAlignmentInner`／`structFieldOffset` 三处布局计算（零位字段也参与）；`fn (`／`zfn (` 打印按类型身份；`isZFn`／`zAbiHiddenStart` 纯增 ✓ | 单测 ✓、形状矩阵 metrics ✓、`tests/frame-align-*` ✓、`tests/zst-aligned-*` ✓ |
| `src/Air.zig` | 新 Tag 只增 ✓（`z_spawn`/`z_resume`/`z_cancel`/`z_yield`/`z_call`/`z_task` 与 lowering 插入的 `z_label`/`z_br`/`z_cond_br`/`z_switch_br` ✓，`dbg_param_ptr` 是调试记录而非 z tag ✓）；`Data` 成员 ✓；四类 z 谓词（`isZFrontendTag`/`isZFnOnlyTag`/`isZInsertedTag`/`hasZTag`） ✓；`ZCall`/`ZSpawn`/`ZLabel`/`ZBr`/`ZCondBr`/`ZSwitchBr` 载荷 ✓；`z_label(T)` 的 `ty_pl.ty` 块参数类型与 `z_br` 的 `pl_op` 分支实参 ✓；`SwitchBr.hintBagCount` 与上游 `branch_hints_start` 的袋数/位宽必须同源 ✓ | `tests/**` ✓、锁步门 ✓ |
| `src/Air/print.zig`、`Air/types_resolved.zig`、`Air/Liveness.zig`、`src/print_zir.zig` | 打印 / 校验 / 活性 / IR 打印容纳 ✓；`src/print_zir.zig` 另有 for 迭代器三 tag 的打印 ✓ | 单测 ✓、`./work/run-reject.sh` ✓ |
| `src/Zcu.zig`、`src/Zcu/PerThread.zig` | `frame_ty_of` 查询表 ✓；UserRet 注册表（func key 与 nav key 两把）与 `zHiddenAbiTypesOf` 的缓存 ✓；体内 `fn_ret_ty` 换 UserRet、lowering 挂点、`wantsLiveness` ✓；`@import("this")` 与 `@embedFile("this")` 在依赖表之前解析为当前文件所属 module（`doImport`/`embedFile` 的 `this` 分支）✓；`z_drive_status_ty` 与任务类型/`funcCommon` 同步发布 ✓ | 形状矩阵 ✓、`tests/zfn-inferred-errset-same-signature.zig` ✓、`tests/zfn-inline*.zig` ✓、`tests/import-this-module-root.zig` ✓、`work/gates/check-main-module-context.sh` ✓ |
| `src/codegen/llvm.zig` | **风险最高** ✓（本仓改过多次 ✓，例如把四处 ABI 收窄并为一处 ✓、hidden 四参不建 formal parameter（具名 local 单独暴露；第四参 `params` 不建记录）✓、`cold_z_labels` 的冷标记（记录→`airZLabel` 消费→`updateFunc` 体末断言）✓、`coverage_z_labels` 的 `-ffuzz` 覆盖标记（记录→`airZLabel` 消费并加 counter/pc→体末断言）✓、`airZSwitchBr` 的 case/else 直接指向 `z_label` 块（冷标记记录到 case/else label，jump table/权重复用 `lowerSwitchDispatch`）✓、平坦主 body 的显式终结符契约与续行规则（`isFlatMainBody(body)` 内收 `is_zfn` 并以 `Air.getMainBody()` 的 body 身份为界；`Air.Legalize` 在 pass 之后追加的嵌套 source body 走上游 return；`airZLabel` 只断言当前块已终止；`z_label(T)`/`z_br(pl_op)` 的预扫入边计数、延迟 `WipPhi.finish` 与块首 phi 先于 marker ✓）、`legalizeFeatures` 新增条目须在 review 中证明其子体以终止符收尾（续行规则对嵌套 body 已不生效，落到这类截断时不会在规则处报错，只会以坏模块收场：未终止块或未定义值）✓） | `./work/run-tests.sh` 全量 ✓、`work/gates/check-dispatch-shape.py` ✓、门 `zfn-debug-info` ✓、门 `zcall-tail-cancel` ✓、门 `branch-hints` ✓、`work/probe-zfn-debug.sh` ✓ |
| `lib/std/zig/llvm/Builder.zig` | cold 标记从 `llvm.assume` 的 `"cold"` operand bundle 改为 callsite `cold` 属性（`fnAttrs` 建组；文本与 bitcode 两条写出路径同步）；`Instruction.Call.Info` 去掉 `has_op_bundle_cold`，`lib/std/zig/llvm/ir.zig` 的 `ColdOperandBundle` abbrev 保留但不再写 ✓；载体写法只在“该代 LLVM 有消费者”时有效，换 LLVM 代际要复测（见下表后的「跨 LLVM 代际的复测」条） | 门 `branch-hints`（`check-branch-hint.py` 数 callsite 属性）✓、`tests/zfn-branch-hint.zig` ✓、`./work/run-tests.sh` 全量 ✓ |
| `src/arch/*/CodeGen.zig`、`src/codegen/c.zig`、`src/codegen/spirv/CodeGen.zig`、`aarch64/Select.zig`、`src/Air/Legalize.zig`、`src/zig_llvm.cpp` | 占位 / 哨兵容纳 ✓；`dbg_param_ptr` 与 `dbg_arg_inline` 同组透传（`info args` 而非 `info locals`） ✓ | 构建即验 ✓、门 `zfn-debug-info` ✓ |
| `src/dev.zig`、`src/Compilation/Config.zig`、`src/main.zig` | Env/Feature 门控 ✓（上游新增 `Feature` 必须逐条显式归类 ✓：`.llvm_only` 的 `else` 委托 `.full` 是 Env 委托惯用法，非漏网 ✓）、`use_llvm`/`use_lld` 强制位 ✓、CLI 静默忽略 ✓；`std_options.log_level` 与 `main` 的分配器选择按 fork 的开发档（ReleaseSafe）归类 ✓；`--dep` 拒绝保留导入名 `std`（仅允许自映射）、`root`、`builtin`、`this`，诊断用 `conflicts with reserved import name`；模块自身名允许 `this`（`-Mthis` 与位置参数 `this.zig` 均可），帮助文本列出保留导入名 ✓ | 构建 ✓、门 `build-config` ✓、`work/gates/check-main-module-context.sh` ✓ |
| `src/Compilation.zig` | C/C++ 优化级别转发（`zig cc -O*` 到 Clang；模块模式映射）✓ | 手工 `work/gates/check-c-opt-flags.sh` ✓ |
| `lib/compiler/build_runner.zig` | `zig build` 成功摘要默认 `.all`；帮助文本与默认值一致 ✓ | `work/gates/check-build-summary-default.sh` ✓ |
| `lib/std/zig/parser_test.zig` | `zig fmt` 对 z 关键字（含 `zfor`）的往返回归 ✓；`resume`/`suspend` 作为裸标识符与已引号形式往返、`nosuspend` 恢复测试 ✓ | `./work/run-unit.sh` ✓ |
| `doc/langref.html.in` | 十个类型查询 builtin 的签名加了值操作数形式与判词：值操作数只取静态类型、不求值、不 deref、不做 peer coercion、不拆 optional/error union；`type` 值操作数仍解析成它表示的类型（`const T: type = u32; @sizeOf(T)` 是 4 而不是 0）✓ | `tests/type-query-value-operand.zig` ✓ |
| `src/link/MachO/Atom.zig`、`src/link/Dwarf.zig` | MachO x86_64 重定位放宽的 feature 门改为 `.macho_linker`：`hasLldSupport(.macho)` 为假，LLVM-only 构建仍走自托管 MachO 链接器，放宽是活路径 ✓；aligned tuple 的 Dwarf 成员偏移/对齐改读 `fieldAlignment`，与 `structFieldOffset` 同一套 floor 语义（该文件只服务自托管对象写入，LLVM-only 构建走不到，靠逐行对表而非运行验证）✓；合并时逐 hunk 看 ✓ | `./work/run-cross-targets.sh --suite macos`（`got_load` 案例走 `relaxGotLoad`，TLV 由 Debug/ReleaseSafe 的 panic 路径覆盖）✓ |
| `CMakeLists.txt`、`build.zig` | 版本推导换成指纹注入（祖先 tag 只允许不新于本仓版本：本仓 patch 停在上游最新 tag 上，所以 equality 是正常形状 ✓）、`dev` 与 LLVM 的默认值、编译单元与 stage3 目标 ✓；上游改动 §2 的 D 组时逐 hunk 合并，不要静默保留两份推导 ✓ | `./work/build.sh --full` ✓、`check-build-config.sh` ✓ |
| `src/z_lowering.zig` + `src/z_lowering/`、`lib/std/co.zig`（均为本仓新文件 ✓） | z 面本体与用户态 API ✓（门面 + 内部目录 ✓）；`BlockParams.zig` 物化块参数 `z_label(T)`/`z_br(label,arg)` 并重指读者，发射序 join 节点与 block-param 独立放置/load 账目已落地 ✓；无值容器槽概念或专用表 ✓ | `./work/run-tests.sh` 全量 ✓、`./work/run-unit.sh` ✓、`./work/gates.sh` 全量 ✓ |

**跨 LLVM 代际的复测（不在门上）**：cold 标记的效力不归本仓管——它成立的前提是该代 LLVM 从
`llvm.assume` 上读出这个属性（LLVM 20 的 BPI/BFI 不读 `"cold"` operand bundle，症状就是冷块频率与
父块同频）。换 LLVM 代际时手工复测一次：`--verbose-llvm-ir` 编 `tests/zfn-branch-hint.zig` 取 pre-opt IR，
用系统 `opt`（本仓不附带，与 stage3 同代，如 `opt-20`）跑 `-passes='print<block-freq>'`，
`ordinary_cold_if` 的冷块要低于父块一个数量级（读数与命令见 `perf-baseline.md` 的块级 cold 行）；
同频即该代不再消费这个形态，`Builder.callIntrinsicAssumeCold` 的载体要与门 `branch-hints` 的形态断言、
`perf-baseline.md` 的读数同批重定。

**新增面 ✓**：新 ZIR 指令／原语 ⇒ `Zir.zig` ✓ + `AstGen.zig` ✓ + `BuiltinFn.zig` ✓ + `Sema.zig` ✓ +
`print_zir.zig` ✓；帧 / ABI 收敛 ⇒ `Type.zig` ✓ + `InternPool.zig` ✓ + `codegen/llvm.zig` ✓ + lowering pass ✓

**上游 for fixture 是有意差异**：`test/cases/compile_errors/for.zig` 与
`for_loop_error_union.zig` 的 not-indexable note 已改成含 iterator 的措辞并附 receiver 形状说明。
上游若在这两个文件上改动，按本仓措辞合并，不要静默退回旧 note。for 迭代器的验收语料是 `tests/iterator-*.zig` 与 `tests-reject/rej-for-*.zig`，
按文件名与 `zfor` 语料分域，统一由 `run-tests.sh`／`run-reject.sh` 驱动。
（后三者正是上表“风险最高”那一档 ✓ ⇒ 拉上游时**逐 hunk** 看 ✓）。
