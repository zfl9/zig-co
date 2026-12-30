# fork 相对上游 0.15.2 的差异账本

本档记录本仓相对上游 `0.15.2` 的差异（上游 tag 指向
`e4cbd752c8c05f131051f8c873cff7823177d7d3`）：改了哪些文件、为什么改、下次 pull 时的冲突与风险。

## 0. 基线：recipe ＋ pin

源码树就是仓库根；上游历史留在根 `.git-upstream` —— 一个**裸的、depth-1 的 tag 克隆**，被
`.gitignore` 忽略（`/.git-upstream/`）。它与 `.git` 同级，分别提供上游基线与被测工作树。

`.git-upstream` 由脚本从公开 URL 再生（实测 36 MB、约一分钟）。**契约是 recipe ＋ pin**，
两者都编码在 `work/fetch-upstream-baseline.sh` 里（缺基线时自动克隆并核对 pin；`--check` 核对
出来的 HEAD 是否为 `e4cbd752`）：

```sh
git clone --bare --depth 1 --branch 0.15.2 https://github.com/ziglang/zig.git .git-upstream
git --git-dir=.git-upstream config core.bare false   # 否则 --work-tree 被忽略，什么都不会比较
git --git-dir=.git-upstream read-tree HEAD           # 裸克隆没有索引；缺它则整树报"全删"
```

缺少 `core.bare false` 或 `read-tree HEAD` 时索引为空，`diff 0.15.2` 会把每个文件报成删除
（本树上是 `0 added / 949986 deleted`）；脚本固定执行这两步。之后差分仍是：

```sh
UP=$(git --git-dir=.git-upstream ls-tree --name-only 0.15.2)
git --git-dir=.git-upstream --work-tree=. diff 0.15.2 --stat -- $UP
git --git-dir=.git-upstream --work-tree=. diff 0.15.2 -U8 -- $UP -- <file>
```

**pathspec 限定上游顶层条目**：工作树就是仓库根，根上还有上游没有的目录（`docs/`、`tests*/`、`work/`、
`research/`），全树 diff 会把它们全部报成新增。清单从基线自身读取（`ls-tree`）。
`./work/fetch-upstream-baseline.sh` 缺省即使用上游顶层条目，并同时打印两个合计——上游全部条目，
以及去掉两处改名与 `.gitignore` 之后的代码面（后者就是 §1 的头条数字）。

`--depth 1` 的克隆会警告 `refs/tags/0.15.2 … is not a commit!` —— 浅 tag 克隆的固定噪音；tag 对象本身
已取到（`git cat-file -t 0.15.2` ⇒ `tag`），`diff 0.15.2` 可用。

新文件（`src/z_lowering.zig`、`lib/std/co.zig`）是未跟踪状态，不在 `diff` 里，用 `wc -l` 计。
两个让位改名（`.github/` → `.github-upstream/`、`README.md` → `README-upstream.md`）在这里表现为
"一删一增"，内容零改动，所以在下面的代码面合计里被排除（见 §1 三分账）。

## 1. 总账

上游 18 个顶层条目按性质分三笔，不混在一起报数：

| 账目 | 内容 |
|---|---|
| **代码面** | **46 个上游文件，+7,584 / −477** |
| 内容 MOD（顶层） | `.gitignore`：上游原 22 行逐字不动 ＋ fork 段（git 只读根 `.gitignore`，无法让位） |
| 纯改名（0 行改动） | `.github/**` → `.github-upstream/**`（7 文件）、`README.md` → `README-upstream.md`（1 文件） |

代码面拆开：

| 项 | 数 |
|---|---|
| 修改的上游文件 | **46** |
| 新增文件 | **48**（`lib/std/co.zig` 167 行、`src/z_lowering.zig` 65 行、`src/z_lowering/` 46 个文件 27,657 行） |
| 上游侵入 | **+7,584 / −477** |
| 新增总量 | 27,889 + 7,584 = **35,473 行** |
| lowering 占比 | (65 + 27,657) / 35,473 = **78.2%** |
| 改写强度 | 477 / (7,584 + 477) = **5.9%** |

lowering pass 是 facade 加内部目录：`src/z_lowering.zig` 只重导 `lowerFnBody`，实现按职责放在
`src/z_lowering/*.zig`，源码读取 gate 通过 `lowering_sources` 把整个集合当作一个 pass 来索引。

有删除的文件 **34** 个，删除总计 477 行；其余 **12** 个文件是**纯加法**。

测量时点：2026-12-30，上游 pin `e4cbd752`，工作树（排除 `docs/`），树指纹 `8e58811be296dac93f152d8efde1f98bddeb6ef1fb7bc2c694aa5baff03e3dc8`。
命令（`work/fetch-upstream-baseline.sh` 先核对 pin，再跑同一条；排除项就是上面两笔非代码账）：

```sh
UP=$(git --git-dir=.git-upstream ls-tree --name-only 0.15.2)
git --git-dir=.git-upstream --work-tree=. diff --numstat 0.15.2 -- $UP \
    ':(exclude).gitignore' ':(exclude).github' ':(exclude)README.md'
```

数字是测量口径，重测就整段换掉。文件模式也计入：`ci/x86_64-linux-debug-llvm.sh` 与
`test/standalone/cmakedefine/expected_pwd.sh` 的模式为 100644，与上游一致；"上游零改动"包括 mode。

## 2. 按角色分组

各表只记差异点与合并同步要点；完整语义、所有权与取舍见 `z-spec.md`、`docs/discussions/` 与对应源码注释。

**A. 词法 / 语法 / ZIR（11 个，+1,431 / −94）** —— 语言扩展定义（协程扩展；其他语言扩展与差异见 §2A／§2B／§2C）

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `lib/std/zig/AstGen.zig` | +903/−66 | zfn 作用域与协程原语；`zcall` 站点内联形状判据（`ZFnScope`、`inline_candidate`、`zTailIntervalIsBookkeeping`）；`for`/`zfor`；`type_query`；`@spawn` 3/4 参形状 |
| `lib/std/zig/Zir.zig` | +291/−6 | `Tag u8→u16`；协程指令载荷；`ZCall`/`ZFieldCall.inline_candidate`；`for_state`/`for_cond`/`for_capture`；`type_query`；`ZSpawn.ctx_init_args` |
| `lib/std/zig/parser_test.zig` | +83/−8 | `zfn`/`zcall`/`zfor` 与 `resume`/`suspend` 标识符格式化测试；`nosuspend` 恢复 |
| `lib/std/zig/BuiltinFn.zig` | +53/−0 | `@Task()` 与协程原语注册 |
| `lib/std/zig/AstRlAnnotate.zig` | +37/−1 | 高亮 |
| `lib/std/zig/Parse.zig` | +29/−11 | `zfn`/`zfor`/`zcall` 关键字入口；不新增 AST tag |
| `lib/std/zig/tokenizer.zig` | +9/−2 | 三个 `z_` 关键字；`resume`/`suspend` 是普通标识符（§2C） |
| `lib/std/zig/Ast.zig` | +8/−0 | 节点枚举 |
| `lib/std/zig/ZonGen.zig` | +6/−0 | keyword 表；ZON 中 `zcall` 诊断拒绝 |
| `lib/std/std.zig` | +5/−0 | `pub const co` |
| `lib/std/zig/Ast/Render.zig` | +7/−0 | 打印；`@"resume"`/`@"suspend"` 保持引号（§2C） |

**B. 语义 / IR（12 个，+4,376 / −122）**

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `src/Sema.zig` | +2,872/−86 | zfn 契约与 UserRet、`zcall` 切块/cleanup、站点内联、协程原语、任务头字段 guard、for/`zfor`、类型查询值操作数、主模块 `ZContext` 与 `std.co` 解析、`@spawn` 第 4 参；5 处 MOD 容纳 |
| `src/InternPool.zig` | +306/−11 | `is_zfn` 位、函数类型与 `func_return_override` 解耦、tuple 布局、`getFuncDeclIesMachineReturn` |
| `src/Zcu.zig` | +405/−0 | `zfn_frame_types`、`zFrameTypeOf`、`zTaskType`、`ZHiddenAbiTypes`、UserRet 注册表、`zcall_edges`、`z_drive_status_ty`/`z_ctx_ty` |
| `src/Air.zig` | +403/−13 | 扩展指令 tag 族（`z_*`）与四类谓词；`ZCall`/`ZSpawn`/`ZLabel`/`ZBr`/`ZCondBr`/`ZSwitchBr` 载荷；`dbg_param_ptr`；`SwitchBr.hintBagCount` |
| `src/Air/print.zig` | +130/−2 | 扩展指令与 `dbg_param_ptr` 的 AIR 打印 |
| `src/Type.zig` | +57/−6 | tuple 布局、`fn (` 打印、`zAbiHiddenStart` |
| `src/Air/types_resolved.zig` | +71/−0 | 扩展指令 tag 与 `dbg_param_ptr` 类型解析 |
| `src/Zcu/PerThread.zig` | +45/−2 | `fn_ret_ty` 用 UserRet、lowering 挂点、`wantsLiveness`；legalize 注释；`this` 导入解析（§2C） |
| `src/Compilation/Config.zig` | +39/−0 | 强制 LLVM/LLD；`-ofmt=c` 以 `CBackendUnavailable` 拒绝 |
| `src/Air/Legalize.zig` | +26/−2 | 扩展指令 tag 与 `dbg_param_ptr` 合法化豁免；原位替换/追加子体注释 |
| `src/Air/Liveness.zig` | +16/−0 | 扩展指令 tag 与 `dbg_param_ptr` 的 `unreachable` |
| `src/Air/Liveness/Verify.zig` | +6/−0 | 同上 |

**C. 后端（11 个，+1,172 / −133）**

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `src/codegen/llvm.zig` | +1,092/−96 | 平坦 CFG 的 AIR 表示（`z_label`/`z_br`/`z_cond_br`/`z_switch_br`、块参数 phi、jump table、cold/coverage label）：与源 AIR 的嵌套 body 树同语义，main body 遍历无需递归 child body；隐藏参数属性；zfn 调试记录；`iterateParamTypes` 重构 |
| `lib/std/zig/llvm/Builder.zig` | +7/−18 | cold 标记用 callsite `cold` 属性；`Instruction.Call.Info` 不含 `has_op_bundle_cold`；`ir.zig` 保留 `ColdOperandBundle` abbrev 定义，`Builder.zig` 不写它 |
| `src/codegen/aarch64/Select.zig` | +15/−2 | backstop |
| `src/arch/x86_64/CodeGen.zig` | +13/−8 | backstop ＋ `dbg_param_ptr` |
| `src/arch/riscv64/CodeGen.zig` | +8/−1 | backstop ＋ `dbg_param_ptr` |
| `src/codegen.zig` | +14/−1 | `hasZTag` 豁免 liveness |
| `src/arch/sparc64/CodeGen.zig` | +7/−0 | backstop ＋ `dbg_param_ptr` |
| `src/codegen/c.zig` | +6/−1 | backstop ＋ `dbg_param_ptr` |
| `src/arch/wasm/CodeGen.zig` | +6/−1 | backstop ＋ `dbg_param_ptr` |
| `src/codegen/spirv/CodeGen.zig` | +1/−1 | `dbg_param_ptr` |
| `src/zig_llvm.cpp` | +3/−4 | assertions |

`dbg_param_ptr` 在后端按既有调试记录同一路透传（非 LLVM 后端无需实现新语义）；C 组带 backstop 的文件同时也带这一条。新增 tag 是 AIR 面差异，上游合并按 `docs/port-checklist.md` 的 `src/Air.zig` 项审。

**D. 驱动 / 构建 / 工具（7 个，+469 / −111）**

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `CMakeLists.txt` | +131/−23 | 版本推导、编译单元、stage3 目标；`ZIG_STAGE3_OPTIMIZE` 与 `ZIG_STAGE3_DEV_DIAGNOSTICS` |
| `build.zig` | +127/−58 | `sourceFingerprint`（`-Dprint-source-stamp`）、`dev` 默认、LLVM 默认 |
| `src/dev.zig` | +63/−0 | `.llvm_only` 枚举值与分类断言 |
| `src/print_zir.zig` | +97/−4 | 协程指令、for 三 tag、`type_query` 的 ZIR 打印 |
| `src/main.zig` | +32/−12 | `-fno-llvm`/`-fno-lld` 忽略；`CBackendUnavailable`；`-O1`/`-O2` 转发 Clang；ReleaseSafe 开发档；`--dep` 保留名（§2C） |
| `lib/compiler/build_runner.zig` | +10/−6 | `zig build` 默认全量摘要（§4） |
| `src/Compilation.zig` | +9/−8 | C/C++ 优化级别映射（§4） |

**E. 链接（2 个，+9 / −4）**

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `src/link/MachO/Atom.zig` | +5/−2 | MachO x86_64 重定位 feature gate（`.x86_64_backend` → `.macho_linker`） |
| `src/link/Dwarf.zig` | +4/−2 | aligned tuple 的 Dwarf 偏移/对齐改读 `fieldAlignment` |

**F. 文档与上游 fixture（3 个，+127 / −13）**

| 文件 | ± | 差异点与同步要点 |
|---|---|---|
| `doc/langref.html.in` | +121/−10 | 十个类型查询 builtin 的值操作数签名与判词（§2B） |
| `test/cases/compile_errors/for.zig` | +4/−2 | not-indexable note 用 iterator 措辞，附 receiver 形状说明（§2A） |
| `test/cases/compile_errors/for_loop_error_union.zig` | +2/−1 | 同上 |

## 2A. 其他语言扩展：`for` 迭代器协议

`for` 接受「类型（或一级指针目标）有可访问 `next` 方法」的迭代器，`zfor` 是驱动
`zfn` 版 `next` 的可挂起迭代循环。完整语义、所有权与诊断见
`docs/discussions/2026-11-16-iterator-protocol.md`。

| 文件 | 改动面 |
|---|---|
| `lib/std/zig/tokenizer.zig` | 新保留字 `zfor` |
| `lib/std/zig/Parse.zig` | 接受 `keyword_zfor` 的入口与 `keyword_for` 同处（表达式、类型、标签、语句） |
| `lib/std/zig/Zir.zig` | 三个新 tag `for_state`/`for_cond`/`for_capture` 落在既有 `pl_node` 载荷（extra 结构，不改 `Data`/`FieldEnum` 锁步）；`ForState.Flags` 只有 `is_inline`/`is_zfor` |
| `lib/std/zig/AstGen.zig` | `forExpr` 对非 range 输入按 `.rl = .none` 发 `for_state`/`for_cond`/`for_capture`；`zfor` 分支（分类、位置限制、纯 range 拒绝）、`noteZFor`、`cloneZDefers` |
| `src/Sema.zig` | 三 handler、`for_loop_states` 状态表、`allocLocal`/`optionalPayloadValue`；按操作数类型选迭代器物化；`zfor` 循环/callee 配对、`next` 签名、`zirForCond` 的 zcall 路径、`attachZCallCleanup`；切换 `sema.code` 时同步状态表 |
| `src/print_zir.zig` | 三个 tag 的打印（含 `for_cond` 的 cleanup 范围） |
| `lib/std/zig/parser_test.zig` | `zig fmt` 对 `zfor` 的往返 |
| `test/cases/compile_errors/for.zig`、`for_loop_error_union.zig` | not-indexable 的 note 含 iterator 措辞与一条 receiver 形状说明；这是有意的语言差异，上游 fixture 更新时同步 |

合并要点：indexable/range 操作数保持既有值语义；迭代器操作数按值复制（`for (it)` 快照）或指针借用
（`for (&it)`）分类；迭代器 AIR 只用既有指令，`zfor` 条件复用 `.z_call` 站点（`ForCond` 载荷带
cleanup 范围），不新增 AIR tag，`src/z_lowering/` 不感知。语义、所有权与诊断见上述讨论档；
语料分域：`for` 在 `tests/iterator-*.zig` 与 `tests-reject/rej-for-*`，`zfor` 在 `tests/zfor-*.zig`、
`tests-reject/rej-zfor-*.zig` 与 `tests-reject/rej-for-next-zfn.zig`。

## 2B. 其他语言扩展：类型查询 builtin 的值操作数

十个纯查询 builtin（`@typeInfo`、`@sizeOf`、`@bitSizeOf`、`@alignOf`、`@typeName`、`@FieldType`、
`@hasField`、`@hasDecl`、`@offsetOf`、`@bitOffsetOf`）的第一个操作数可以是类型或值：type 值保持原语义；
否则查询该值的静态类型（等价于调用点手写 `@TypeOf(value)`），不解引用、不做 peer type coercion、
不拆 optional／error union；普通 `comptime T: type` 形参不放宽。操作数只分析不求值：AstGen 引入
`type_query` ZIR 块，Sema 在 type-only 子块按 `sema.typeOf(operand)` 分派；运行期值、未初始化值与
调用实参不被求值，callee body 会被分析，类型操作数仍 comptime 求值到其表示类型；分析可按
`AstGen.typeOnlyOperand`／`rewindSourceCursor` 回退游标。完整设计与取舍见
`docs/discussions/2026-12-04-type-query-value-operand.md`。

| 文件 | 差异点与同步要点 |
|---|---|
| `lib/std/zig/Zir.zig` | `type_query`（`pl_node` payload `Block`）；`data_tags`、`isNoReturn`、`isAlwaysVoid`、`findTrackableBody` 同步 |
| `lib/std/zig/AstGen.zig` | `typeQueryOperand`／`typeOnlyOperand`／`rewindSourceCursor`／`simpleTypeQuery`；各 type query 消费者改走它 |
| `src/Sema.zig` | `zirTypeQuery`／`resolveTypeQueryOperand`；十个 handler 改走 resolver |
| `src/print_zir.zig` | 新 tag 块打印 |
| `doc/langref.html.in` | 十个签名加值形式与判词 |

契约：与 `for` 迭代器同属其他语言扩展，不登记 `z-spec.md`／`z-guide.md`；`test/cases/compile_errors`
没有“这些 builtin 的操作数必须是 type”的 fixture，未同步期望（`struct_init_passed_to_type_param.zig`
针对普通 `comptime T: type` 形参，仍拒）。回归：`tests/type-query-value-operand.zig`、
`tests-reject/rej-type-query-generic-poison.zig`；gate：`zir-lockstep`、`air-data`、`pub-visibility`、
`unused-decls`、`test-scope`、`test-registration`。

## 2C. 其他语言差异：保留导入名 `this` 与普通标识符 `resume`/`suspend`

三件事都属于语言面；当前契约见 `docs/z-spec.md` §1.4 与 `docs/z-guide.md`。合并要点：
`@import("this")`/`@embedFile("this")` 在依赖表之前解析当前 module；模块自身可用 `this` 命名，
但 `--dep` 不能把 `this`、`root`、`builtin` 或非自映射的 `std` 作为导入别名；`resume`/`suspend`
是普通标识符，`nosuspend` 与 `@resume` 不变，编译器与 std 源码保留 `@"resume"`/`@"suspend"`
引号以兼容 stage1/zig1.wasm。

| 文件 | 差异点与同步要点 |
|---|---|
| `src/Zcu/PerThread.zig` | `doImport`/`embedFile` 的 `this` 分支在依赖表之前解析当前 module |
| `src/main.zig` | `--dep` 拒绝保留名 `std`（非自映射）、`root`、`builtin`、`this`；`-M` 模块名允许 `this`；帮助文本列出保留名 |
| `lib/std/zig/tokenizer.zig` | `resume`/`suspend` 是普通标识符，保留 `nosuspend`；`Token.Tag` 保留旧 tag 以缩小 diff |
| `lib/std/zig/Ast/Render.zig` | 对 `@"resume"`/`@"suspend"` 保持引号 |
| `lib/std/zig/parser_test.zig` | `resume`/`suspend` 裸标识符与引号形式格式化测试；`nosuspend` 恢复测试 |

回归：`tests/import-this-module-root.zig`、`tests/resume-suspend-identifiers.zig`、
`work/gates/check-main-module-context.sh`，以及 `work/gates/check-case-batches.py`/`gates-tests` 的
`case_batch_reserved_imports`。

## 3. 七处需要人工逐行审的改写点

删除的 477 行里，绝大多数是机械的（enum 成员表、注册表项、`+#` 计数、版本串拼接）。
剩下七处是**改写上游行为**；括号里的行数来自 2026-10-28 的逐 hunk 测量，只随这些改写点自身的
改动而变，§1 的合计随每次重测更新：

1. `CMakeLists.txt` + `build.zig`：上游的 `git describe` 版本推导被替换成 `build.zig` 现算的源码指纹（单一实现，`-Dprint-source-stamp` 对外暴露）
2. `src/Sema.zig`（22 行）：`wantSafetyByMode` 提取、`.zir_call` 的 `num_args`、`analyzeCall` 的
   `inferred_error_set` 分支、`func_index` 参数化
3. `src/codegen/llvm.zig`（28 行）：`iterateParamTypes` 重构
4. `src/InternPool.zig`（14 行）：zfn 的 `func_return_override` 不让函数类型嵌入推断 error union，payload 传播与 `TypeTuple` 布局相应调整
5. `src/Type.zig`（6 行）：`fn (`/`zfn (` 的打印；tuple 的逐字段声明对齐进入
   `abiAlignmentInner`／`fieldAlignmentInner`／`structFieldOffset` 三处布局计算（零位字段也要算，
   否则与 `lowerType` 的跳过顺序不一致）
6. `src/Sema.zig`（`zirAsm`，28 行）：拒绝没有运行期表示的 inline-asm 操作数（输入、值输出、
   类型输出；裸函数体值改走 `&f`）。这是上游 0.15.2 的崩溃缺口（`airAssembly` → `lowerValue`），
   配套 codegen backstop；覆盖用例：`tests-reject/rej-asm-*`、`tests/asm-function-pointer.zig`、
   `tests/asm-one-value-runtime-bits.zig`。
7. `lib/std/zig/tokenizer.zig`（删除 2 行）：`resume`/`suspend` 是普通标识符；`Ast/Render.zig`
   对引号形式保持引号以维持 stage1 自举，`nosuspend`/`@resume` 不变；覆盖用例
   `tests/resume-suspend-identifiers.zig` 与 `parser_test.zig`。

## 4. 两处 fork 个性化默认值

两处都是与协程扩展无关的上游侵入；上游修改对应行为时按 `docs/port-checklist.md` 处置，合并后只保留一份。

### `lib/compiler/build_runner.zig`：`zig build` 的默认摘要

| 项 | 值 |
|---|---|
| 文件 | `lib/compiler/build_runner.zig`（+10/−6） |
| 内容 | `Run.summary` 的非 watch 默认 `.failures` → `.all`；`printUsage` 五行把 `all` 标为默认、`new` 标为 `--watch` 默认、`failures` 去掉 `(Default)`；成功路径注释与行为一致 |
| 为什么放在这一层 | runner 已拥有完整解析，默认值放在解析终点最小；选择依据见 `docs/discussions/2026-10-26-zig-build-summary-default.md` |
| 验证方式 | gate `build-summary`（`work/gates/check-build-summary-default.sh`；读三种调用的行为，变异验证读安装副本那一行即 FAIL） |
| 上游同步要点 | 上游修改默认值或帮助文本时 `check-build-summary-default.sh` 先变红；合并时按 `docs/port-checklist.md` 处置，只保留一份默认 |

### `src/Compilation.zig` ＋ `src/main.zig`：C/C++ 优化级别映射

| 项 | 值 |
|---|---|
| 文件 | `src/Compilation.zig`（+9/−8）、`src/main.zig`（本处 +9/−0）；两者都在 §2 的 D 组 |
| 内容 | `addCCArgs` 的 `.ReleaseFast` 发 `-O3`（上游为 `-O2`）；`.ReleaseSafe` 的交叉引用注释自足；`ClangArgIterator` 的 `.optimize` 分支把所有级别原样转发进 `cc_argv`，`-O4` 也原样转发，由 driver 视为 `-O3` 并给出告警 |
| 为什么保留 | 粗粒度 `OptimizeMode` 只有四级，`zig cc -O1/-O2/-O3` 会折成同一级，连 C 对象缓存键都相同；该映射让级别既到达 Clang 也进入缓存键 |
| 覆盖关系 | `Compilation.addCCArgs` 的默认 `-O` 先写入，C 源的 `extra_flags` 随后追加；因此 `src/libs/wasi_libc.zig` 自带的 `-O3`/`-Os` 仍覆盖默认值 |
| 验证方式 | gate `c-opt`（`work/gates/check-c-opt-flags.sh`）：参数表、模块模式映射与两条路径端到端执行 |
| 上游同步要点 | 上游的 `-O2` 是**有意选择**（注释给出 UB 论证）。合并上游时若它仍写 `-O2`，这是本仓保留的差异；合并后运行默认全量时 `c-opt` 会先红，按 `docs/port-checklist.md` 处置 |

## 5. 精读批次（上游 0.15.2 → HEAD）

上游侵入按依赖顺序分十一批：越靠左的文件越先失配（`Zir` 一变，`AstGen` 的载荷、`Sema` 的 handler
与后端的 tag 白名单同时静默错位），所以先读左边。批内逐文件、逐 hunk 读；`src/z_lowering/**` 只核
API 面与契约（`maintenance.md` §1），不逐行读实现。结论落在 `open-issues.md`（问题）或承载规则的文档，
不另立评审报告。

| # | 批次 | 文件 | 审什么 |
|---|---|---|---|
| 1 | 词法 / 语法 / ZIR | `tokenizer`、`Parse`、`Ast`、`Ast/Render`、`ZonGen`、`Zir`、`BuiltinFn`、`AstRlAnnotate`、`parser_test`、`std.zig` | `Tag` u16 的空间与 `Data`/`FieldEnum` 锁步；for 三 tag 与 `type_query` 的载荷形状；`zfn`/`zfor`/`zcall` 的关键字入口是否成对；`zcall` 只吃一个后缀表达式 |
| 2 | AstGen | `AstGen` | `ZFnScope` 栈与协程原语的生成；`for`/`zfor` 操作数按 `.rl = .none` 求值；`type_query` 只分析不求值（游标回退）；defer 克隆的范围 |
| 3 | Sema | `Sema` | 5 处 MOD 改动（`wantSafetyByMode`、`zir_call` 的 `num_args`、`analyzeCall` 的 IES、`func_index`、`zirAsm` guard）；`getZContract` 的 zfn 签名校验；`zcall` 切块与 cleanup 范围；UserRet 的 func/nav 两把 key；任务头字段 guard；for 迭代器状态表与 `zfor` 的 callee 配对；`zirTypeQuery` 的 type-only 子块 |
| 4 | AIR 面 | `Air`、`Air/print`、`Air/types_resolved`、`Air/Legalize`、`Air/Liveness`、`Air/Liveness/Verify`、`print_zir`、`codegen.zig` | 新 tag 只增、载荷只走 `extra`；四类扩展指令谓词与 `mustLower` 的边界；`dbg_param_ptr` 的每个消费者；`SwitchBr.hintBagCount` 与上游 `branch_hints_start` 的位宽/袋数一致 |
| 5 | 类型与查询表 | `Type`、`InternPool`、`Zcu`、`Zcu/PerThread` | `is_zfn` 是否进入每个 canonical key（函数类型、声明 IES、实例）；UserRet 注册表的失效时机；`zFrameTypeOf`/`zHiddenAbiTypesOf` 的缓存与 key；`fn_ret_ty` 换 UserRet 后的 return/try 检查；lowering 挂点的调用时机 |
| 6 | LLVM 后端 | `codegen/llvm`、`zig_llvm.cpp` | `z_label`/`z_br`/`z_cond_br`/`z_switch_br` 的 CFG 与 terminator 处理（续行规则只认 zfn 的平坦主 body，显式终结符契约由 pass 与后端断言共同守住）；隐藏参数（前三个区间）的 `align`/extent 替换上游填写值；调试记录的类型/位置（stack 参数首驱值记录与 frame 形参源码序 `arg_no`）与 `DISubroutineType`；`iterateParamTypes` 重构保持参数顺序 |
| 7 | 其余后端 | `codegen/aarch64/Select`、`arch/x86_64`、`arch/riscv64`、`arch/sparc64`、`arch/wasm`、`codegen/c.zig`、`codegen/spirv` | 每个 backstop 是否 fail-closed；`dbg_param_ptr` 是否与 `dbg_arg_inline` 同组（`info args`，`info locals` 另列） |
| 8 | 驱动 / 构建 | `CMakeLists.txt`、`build.zig`、`dev`、`main`、`Compilation/Config`、`Compilation`、`build_runner` | 版本推导的确定性；`dev.check` 的分类是否穷尽；`-fno-llvm`/`-fno-lld` 的忽略路径；C 优化级别转发与缓存键 |
| 9 | 链接 | `link/MachO/Atom`、`link/Dwarf` | MachO 重定位放宽的范围；aligned tuple 的成员偏移/对齐 |
| 10 | 文档与 fixture | `doc/langref.html.in`、`for.zig`、`for_loop_error_union.zig` | langref 判词与实现一致；两个上游 fixture 的差异只在措辞，行为一致 |
| 11 | 新文件 API 面 | `z_lowering.zig` ＋ `z_lowering/` 46 个文件、`lib/std/co.zig` | `lowerFnBody` 的调用契约（时机、失败通道、快照事务）；`maintenance.md` §1 的扩展清单；`std.co` 的公开面与 `ZContext` 钩子 |

拉新上游基线后先按 §1 重测差异，再按本表顺序从左边重读；精读发现写入跨批待核表。

### 跨批待核

精读某批时出现的、属于后面批次文件的契约问题记在这里，读到负责的那批时回答；答完删行，
结论写进承载它的文档（源码注释、`maintenance.md`、`port-checklist.md` 或 `open-issues.md`）。

| 待核 | 由哪批回答 | 出处 |
|---|---|---|
