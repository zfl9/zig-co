# fork 相对上游 0.15.2 的差异账本

本档回答三个问题：**我们改了上游哪些文件、为什么改、下次 pull 会在哪里咬人**。基线是上游 `0.15.2`
（tag 指向 `e4cbd752c8c05f131051f8c873cff7823177d7d3`）。pull 的顺序与逐文件钉子在
`docs/port-checklist.md`；本档只记差异本身。

## 0. 基线：recipe ＋ pin

源码树就是仓库根；上游历史留在根 `.git-upstream` —— 一个**裸的、depth-1 的 tag 克隆**，被
`.gitignore` 忽略（`/.git-upstream/`）。它与 `.git` 同级：两个仓库，一个是被量的、一个是量尺。

它不进版本控制不是遗漏，而是它的可再生性：下面这条命令就能从公开 URL 重新导出它（实测 36 MB、约
一分钟），而把一份可重导出的历史塞进仓库只会得到一份没人 review 的 pack。**契约是 recipe ＋ pin**，
两者都编码在 `work/fetch-upstream-baseline.sh` 里（缺基线时自动克隆并核对 pin；`--check` 只核对出来
的 HEAD 是不是 `e4cbd752`）：

```sh
git clone --bare --depth 1 --branch 0.15.2 https://github.com/ziglang/zig.git .git-upstream
git --git-dir=.git-upstream config core.bare false   # 否则 --work-tree 被忽略，什么都不会比较
git --git-dir=.git-upstream read-tree HEAD           # 裸克隆没有索引；缺它则整树报"全删"
```

中间两条缺了会伪装成"整个上游被重写"：索引为空时 `diff 0.15.2` 把每个文件都当删除，本树上是
`0 added / 949986 deleted`。这是本仓库踩过的坑，所以它们在脚本里是硬编码步骤而不是提示。之后差分仍是：

```sh
UP=$(git --git-dir=.git-upstream ls-tree --name-only 0.15.2)
git --git-dir=.git-upstream --work-tree=. diff 0.15.2 --stat -- $UP
git --git-dir=.git-upstream --work-tree=. diff 0.15.2 -U8 -- $UP -- <file>
```

**pathspec 不是可选的**：工作树就是仓库根，根上还活着上游从来没有的目录（`docs/`、`tests*/`、`work/`、
`research/`）；不加 pathspec 的全树 diff 会把它们全部报成新增。清单从基线自己读（`ls-tree`），不在这里
复述第二份 18 条名单。`./work/fetch-upstream-baseline.sh` 已按这个口径实现：缺省即上游顶层条目，并同时打印
两个合计——上游全部条目，以及去掉两处改名与 `.gitignore` 之后的代码面（后者就是 §1 的头条数字）。

`--depth 1` 的克隆会警告 `refs/tags/0.15.2 … is not a commit!` —— 浅 tag 克隆的固定噪音；tag 对象本身
已取到（`git cat-file -t 0.15.2` ⇒ `tag`），`diff 0.15.2` 可用。

新文件（`src/z_lowering.zig`、`lib/std/co.zig`）是未跟踪状态，不在 `diff` 里，用 `wc -l` 计。
两个让位改名（`.github/` → `.github-upstream/`、`README.md` → `README-upstream.md`）在这里表现为
"一删一增"，内容零改动，所以在下面的代码面合计里被排除（见 §1 三分账）。

## 1. 总账

上游 18 个顶层条目按性质分三笔，不混在一起报数：

| 账目 | 内容 |
|---|---|
| **代码面** | **41 个上游文件，+4,486 / −196** |
| 内容 MOD（顶层） | `.gitignore`：上游原 22 行逐字不动 ＋ fork 段（git 只读根 `.gitignore`，无法让位） |
| 纯改名（0 行改动） | `.github/**` → `.github-upstream/**`（7 文件）、`README.md` → `README-upstream.md`（1 文件） |

代码面拆开：

| 项 | 数 |
|---|---|
| 修改的上游文件 | **41** |
| 新增文件 | **2**（`src/z_lowering.zig` 13,553 行、`lib/std/co.zig` 165 行） |
| 上游侵入 | **+4,486 / −196** |
| 新增总量 | 13,553 + 165 + 4,486 = **18,204 行** |
| `z_lowering.zig` 占比 | **74.4%** |
| 改写强度 | 196 / (4,486 + 196) = **4.2%** |

上表是 2026-11-16 的单文件读数。当前 lowering pass 已是门面加内部目录：
`src/z_lowering.zig` 只重导 `lowerFnBody`，实现按职责放在 `src/z_lowering/*.zig`，
源码读取门通过 `lowering_sources` 把整个集合当作一个 pass 来索引。

有删除的文件只有 **21** 个，删除总计 196 行；其余 20 个文件是**纯加法**。

读数时点：2026-11-10，上游 pin `e4cbd752`，树指纹 `ad6e3b6c`，命令（`work/fetch-upstream-baseline.sh`
先核对 pin，再跑同一条；排除项就是上面两笔非代码账）：

> 上面这份读数早于 2026-11-16 落地的 `for` 迭代器协议（非 z 语言面差异，见 §2A），
> 不含它触碰的文件增量；要把它计入就整段重测并换新水线，不把旧读数改写成今天的数字。

```sh
UP=$(git --git-dir=.git-upstream ls-tree --name-only 0.15.2)
git --git-dir=.git-upstream --work-tree=. diff --numstat 0.15.2 -- $UP \
    ':(exclude).gitignore' ':(exclude).github' ':(exclude)README.md'
```

数字是测量口径，重测就整段换掉。文件模式也算在这一面里：搬家时发现 `ci/x86_64-linux-debug-llvm.sh`
与 `test/standalone/cmakedefine/expected_pwd.sh` 在 vendored 树里多了一个执行位（上游 100644），
已恢复，因为"上游零改动"包括 mode。

## 2. 按角色分组

**A. 词法 / 语法 / ZIR（11 个，+694 / −12）** —— z 方言的定义本身

| 文件 | ± | 内容 |
|---|---|---|
| `lib/std/zig/AstGen.zig` | +360/−5 | 5 条新 ZIR 指令的生成 |
| `lib/std/zig/Zir.zig` | +159/−5 | `Tag u8→u16`、指令载荷 |
| `lib/std/zig/BuiltinFn.zig` | +53/−0 | `@Task()` |
| `lib/std/zig/parser_test.zig` | +43/−0 | `zig fmt` 对 z 关键字的往返回归 |
| `lib/std/zig/AstRlAnnotate.zig` | +37/−1 | 高亮 |
| `lib/std/zig/Parse.zig` | +19/−1 | 关键字 → 节点 |
| `lib/std/zig/Ast.zig` | +8/−0 | 节点枚举 |
| `lib/std/zig/ZonGen.zig` | +6/−0 | keyword 表 |
| `lib/std/zig/tokenizer.zig` | +6/−0 | 6 个 `z_` 关键字 |
| `lib/std/std.zig` | +2/−0 | `pub const co` |
| `lib/std/zig/Ast/Render.zig` | +1/−0 | 打印 |

**B. 语义 / IR（12 个，+2,874 / −60）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/Sema.zig` | +1,887/−31 | zfn 的语义分析（最大的一块上游侵入） |
| `src/Air.zig` | +244/−6 | `z_` tag 族、`hasZTag`、`isZFrontendTag`；`dbg_param_ptr`（用户参数的调试记录，非 z tag） |
| `src/Zcu.zig` | +156/−0 | `zfn_frame_types`、`zFrameTypeOf`、`zcall_edges` |
| `src/InternPool.zig` | +306/−11 | erru、函数类型与推断错误集机器返回的 z 扩展 |
| `src/Air/print.zig` | +87/−2 | `z_` 指令与 `dbg_param_ptr` 的 AIR 打印 |
| `src/Type.zig` | +56/−6 | tuple 布局与 `fn (` 打印 |
| `src/Air/types_resolved.zig` | +52/−0 | `z_` tag 与 `dbg_param_ptr` 的类型解析 |
| `src/Zcu/PerThread.zig` | +28/−2 | `wantsLiveness` 迁入 |
| `src/Compilation/Config.zig` | +24/−0 | 强制 LLVM / LLD |
| `src/Air/Legalize.zig` | +17/−2 | `z_` tag 与 `dbg_param_ptr` 的合法化豁免 |
| `src/Air/Liveness.zig` | +12/−0 | `z_` tag 与 `dbg_param_ptr` 的 `unreachable` |
| `src/Air/Liveness/Verify.zig` | +5/−0 | 同上 |

**C. 后端（9 个，+576 / −71）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/codegen/llvm.zig` | +531/−66 | `z_` z instruction 的实现；`z_cond_br` 的 prong 提示（cold 方向作边权）；zfn 的运行时调试记录（`airDbgParamPtr`、zfn 的 `dbg.value` 路径、源码 `DISubroutineType`） |
| `src/codegen/aarch64/Select.zig` | +12/−0 | backstop |
| `src/codegen.zig` | +8/−1 | `hasZTag` 豁免 liveness |
| `src/arch/riscv64/CodeGen.zig` | +5/−0 | backstop |
| `src/arch/sparc64/CodeGen.zig` | +5/−0 | backstop |
| `src/codegen/c.zig` | +5/−0 | backstop |
| `src/arch/wasm/CodeGen.zig` | +4/−0 | backstop |
| `src/arch/x86_64/CodeGen.zig` | +4/−0 | backstop |
| `src/zig_llvm.cpp` | +2/−4 | assertions |

`dbg_param_ptr` 在后端只按既有调试记录同一路透传（非 LLVM 后端不必实现新语义），所以 C 组其余各文件的 `backstop` 一行各自也带这一条；新增 tag 本身是 AIR 面差异，上游合并时按 `docs/port-checklist.md` 的 `src/Air.zig` 项审。

**D. 驱动 / 构建 / 工具（7 个，+333 / −49）**

| 文件 | ± | 内容 |
|---|---|---|
| `CMakeLists.txt` | +120/−22 | 版本推导、编译单元、stage3 目标 |
| `build.zig` | +78/−9 | 版本推导、`dev` 默认、LLVM 默认 |
| `src/dev.zig` | +63/−0 | `.llvm_only` 枚举值与分类断言 |
| `src/print_zir.zig` | +37/−0 | ZIR 打印 |
| `src/main.zig` | +16/−4 | `-fno-llvm` / `-fno-lld` 忽略 |
| `lib/compiler/build_runner.zig` | +10/−6 | `zig build` 默认全量摘要（§4） |
| `src/Compilation.zig` | +9/−8 | C/C++ 优化级别映射（§4） |

**E. 链接（2 个，+9 / −4）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/link/MachO/Atom.zig` | +5/−2 | MachO x86_64 重定位放宽 |
| `src/link/Dwarf.zig` | +4/−2 | aligned tuple 的 Dwarf 成员偏移/对齐 |

## 2A. 非 z 的语言面差异：`for` 迭代器协议

两件事都记在这里，因为 pull 时要一起看：`for` 接受「类型（或一级指针目标）有可访问 `next` 方法」
的迭代器（非 z 语言面），`zfor` 是驱动 `zfn` 版 `next` 的 z 方言循环。语义、所有权与诊断见
`docs/discussions/2026-11-16-iterator-protocol.md`（本文与它并行维护，判据冲突时以它为准）。

| 文件 | 改动面 |
|---|---|
| `lib/std/zig/tokenizer.zig` | 新保留字 `zfor` |
| `lib/std/zig/Parse.zig` | 接受 `keyword_zfor` 的入口与 `keyword_for` 同处（表达式、类型、标签、语句） |
| `lib/std/zig/Zir.zig` | 三个新 tag `for_state`/`for_cond`/`for_capture`，全部落在既有 `pl_node` 载荷（`ForState`/`ForCond`/`ForCapture` 是 extra 结构，不新增 `Data`/`FieldEnum` 成员，锁步表不变）；`ForState.Flags` 只有 `is_inline`/`is_zfor` |
| `lib/std/zig/AstGen.zig` | `forExpr` 对每个非 range 输入以 `.rl = .none` 求值后发 `for_state`，条件发 `for_cond`，捕获发 `for_capture`；`zfor` 分支（分类、位置限制、纯 range 拒绝）、`noteZFor`、`cloneZDefers` |
| `src/Sema.zig` | 三个 handler、`for_loop_states` 状态表、`allocLocal`、`optionalPayloadValue`；操作数类型决定 value 复制进 `iterator_slot` 或 pointer 借用 pointee，接收者形式决定 `Self` load 或指针传参；`zfor` 的循环形式/callee 配对、zfn `next` 的签名读取、`zirForCond` 的 zcall 路径、`attachZCallCleanup`；`sema.code` 每次切换（内联调用体、泛型参数/返回类型求值、zfn UserRet 求值）时同步换状态表，因为 key 是每文件 ZIR 索引 |
| `src/print_zir.zig` | 三个 tag 的打印（含 `for_cond` 的 cleanup 范围） |
| `lib/std/zig/parser_test.zig` | `zig fmt` 对 `zfor` 的往返 |
| `test/cases/compile_errors/for.zig`、`for_loop_error_union.zig` | not-indexable 的 note 加入 iterator 措辞并新增一条 receiver 形状说明；这是有意的语言差异，上游 fixture 更新时同步 |

契约：indexable/range 操作数仍按既有值语义处理，绝不进入迭代器物化路径；迭代器操作数按类型分两类：
非指针的值操作数复制进 mutable `iterator_slot`，指向迭代器的指针操作数借用 pointee。`for (it)` 是
快照，`for (&it)` 是借用；没有语法 place/rvalue 分类，也没有值类型 place 拒绝。迭代器的 AIR 只用既有
`.call`/`.load`/`.store`/`.alloc`/`.is_non_null`/`.optional_payload`/`.cmp_lt`/`elemVal`/`elemPtr`；
`zfor` 的条件就是既有 `.z_call` 站点，`for_cond` 的载荷因带 cleanup 范围而从 `MultiOp` 换成
`ForCond{operands_len, cleanup_index, cleanup_len}`。两者都不新增 AIR tag，`src/z_lowering/` 不感知。

语料分域：`for` 的验收语料在 `tests/iterator-*.zig` 与 `tests-reject/rej-for-*`，和 z 语料共用
`work/run-tests.sh` 与 `work/run-reject.sh` 入口，按文件名区分普通 `for` 与 `zfor`；
`zfor` 的语料在 `tests/zfor-*.zig`、`tests-reject/rej-zfor-*.zig` 与
`tests-reject/rej-for-next-zfn.zig`。

## 2B. 非 z 的语言面差异：类型查询 builtin 的值操作数

十个纯查询 builtin 的第一个操作数可以是值，而不只是类型：`@typeInfo`、`@sizeOf`、`@bitSizeOf`、
`@alignOf`、`@typeName`、`@FieldType`、`@hasField`、`@hasDecl`、`@offsetOf`、`@bitOffsetOf`。
统一判词：操作数是 type 值时保持现有语义（`const T: type = u32; @sizeOf(T)` 仍是 4，不是
`@sizeOf(type)`）；否则查询该值的静态类型，等价于在调用点手写 `@TypeOf(value)`。
**不解引用、不做 peer type coercion、不拆 optional／error union**：指针值问到的就是指针类型，
enum literal 问到的就是 `enum_literal`，`const`、`var`、形参、调用结果一视同仁。普通
`comptime T: type` 形参不因此放宽（`test/cases/compile_errors/struct_init_passed_to_type_param.zig`
仍拒）。

实现分两层，原因是操作数必须**只被分析、不被求值**：

- AstGen 把操作数放进一个 `type_query` ZIR 块（与 `typeof_builtin` 同形：`pl_node` payload 是
  `Block`，体内只有操作数表达式与一个 `break_inline`）。
- `Sema.zirTypeQuery` 在 type-only 子块里分析该体，再按 `sema.typeOf(operand)` 分派：静态类型是
  `type` 时走 `analyzeAsType`（取它表示的类型），否则取静态类型本身；结果以 type 值返回。
- 十个 handler 经 `Sema.resolveTypeQueryOperand` 取这个类型；generic poison 在那里报
  `operand of @x has an unknown type`，而不是走 `resolveType` 的 `.?` unwrap。

type-only 子块不作为运行期求值：操作数可以是运行期值、不要求 comptime，也不会被执行。这正是
`[ @sizeOf(x) ]u8`（comptime 上下文 + 运行期值）与 `fn f(x: anytype, comptime v: @FieldType(x, "v"))`、
`fn f(x: anytype) @FieldType(x, "v")`（签名依赖）能成立的原因：普通值求值会在这两处被
“unable to evaluate comptime expression”拒绝，而 `@TypeOf` 不会。分析不等于执行：调用操作的
callee body 会被分析（`@sizeOf(f())` 与 `@sizeOf(@TypeOf(f()))` 一样会把 `f` 的 body 纳入分析，
body 里的 `@compileError` 会触发），但调用不生成、运行期不执行；操作数里的运行期值同样不被读取
（`const v: u32 = undefined; @sizeOf(v)` 合法）。类型操作数仍要 comptime 求值到它表示的类型
（旧 `typeExpr` 语义）：`@sizeOf(getType())` 问 `u32`，即 4，而不是
`@sizeOf(@TypeOf(getType()))` 的 0（问 `type`）。该分析可能不在源码顺序上
（声明的 `align` 表达式先于类型分析），所以 `AstGen.typeOnlyOperand` 把源码游标定位到操作数首
token 后分析、结束再还原；`AstGen.rewindSourceCursor` 是这次回退的实现。

| 文件 | 改动面 |
|---|---|
| `lib/std/zig/Zir.zig` | 新 tag `type_query`（`pl_node`，payload `Block`）；`data_tags`、`isNoReturn`、`isAlwaysVoid`、`findTrackableBody` 同步 |
| `lib/std/zig/AstGen.zig` | `typeQueryOperand`／`typeOnlyOperand`／`rewindSourceCursor`／`simpleTypeQuery`；四个 `simpleUnOpType` 消费者、`hasDeclOrField`、`offsetOf`、`.FieldType` 改走它 |
| `src/Sema.zig` | `zirTypeQuery`／`resolveTypeQueryOperand`；十个 handler 改走 resolver |
| `src/print_zir.zig` | 新 tag 的块打印 |
| `doc/langref.html.in` | 十个签名加值形式与判词 |

契约：这个差异与 `for` 迭代器协议同域（非 z 语言面），不登记 `z-spec.md`／`z-guide.md`；
`test/cases/compile_errors` 里没有钉住“这些 builtin 的操作数必须是 type”的 fixture，逐条复核后
未同步任何期望（`struct_init_passed_to_type_param.zig` 钉的是普通 `comptime T: type` 形参，仍拒）。

钉子：`tests/type-query-value-operand.zig`（十个值形式与 `@TypeOf` 形式对拍、类型操作数旧语义
（含 comptime 计算出的类型）、指针与 enum literal 不转换、comptime 上下文里的运行期值、
操作数与调用实参均不被求值、未初始化值不被读取、两个签名依赖形状）；
`tests-reject/rej-type-query-generic-poison.zig`（generic poison 走诊断，verdict 是 REJECT 而不是
CRASH）。门：`zir-lockstep`、`air-data`（无 AIR 变化）、`pub-visibility`、`unused-decls`、
`test-scope`、`test-registration` 保持绿。

不采用更简方案（在调用者块里按 `.rl = .none` 求值、Sema 取 `typeOf`）：它把操作数当运行期表达式
求值（`@sizeOf(f())` 会调用 `f`，与 `@TypeOf` 等价性不成立），且在签名依赖与
`[ @sizeOf(x) ]u8` 这类 comptime 上下文中直接拒绝运行期操作数。

## 3. 六处需要人脑逐行审的改写点

删除的 196 行里，绝大多数是机械的（enum 成员表、注册表项、`+#` 计数、版本串拼接）。
剩下六处是**改写上游行为**（下列括号里的行数是 2026-10-28 那一轮逐 hunk 的读数，只随这些改写点自身的改动而变；§1 的合计才是每次重测就换的那一份）：

1. `CMakeLists.txt` + `build.zig`（30 行）：上游的 `git describe` 版本推导被替换成指纹注入
2. `src/Sema.zig`（22 行）：`wantSafetyByMode` 提取、`.zir_call` 的 `num_args`、`analyzeCall` 的
   `inferred_error_set` 分支、`func_index` 参数化
3. `src/codegen/llvm.zig`（28 行）：`iterateParamTypes` 重构
4. `src/InternPool.zig`（14 行）：erru payload 传播、`TypeTuple` 布局
5. `src/Type.zig`（6 行）：tuple 与 `fn (` 的打印
6. `src/Sema.zig`（`zirAsm`，28 行）：拒绝没有运行期表示的 inline-asm 操作数（输入、值输出、
   类型输出；裸函数体值改走 `&f`）。这是上游 0.15.2 的崩溃缺口（`airAssembly` → `lowerValue`），
   配套 codegen backstop；钉子 `tests-reject/rej-asm-*`、`tests/asm-function-pointer.zig`、
   `tests/asm-one-value-runtime-bits.zig`。

## 4. 两处 fork 个性化默认值

两处都不属于 z 语义，但同样是上游侵入：上游若自己改了对应行为，合并时按 `docs/port-checklist.md`
处置，不要静默保留两份。

### `lib/compiler/build_runner.zig`：`zig build` 的默认摘要

| 项 | 值 |
|---|---|
| 文件 | `lib/compiler/build_runner.zig`（+10/−6） |
| 内容 | `Run.summary` 的非 watch 默认 `.failures` → `.all`；`printUsage` 五行把 `all` 标为默认、`new` 标为 `--watch` 默认、`failures` 去掉 `(Default)`；成功路径注释改成事实 |
| 为什么放在这一层 | runner 已拥有完整解析，默认值放在解析终点最小；`build.zig`、`std.Build`、参数注入与自定义 runner 四条路都被逐个排除（见 `docs/discussions/2026-10-26-zig-build-summary-default.md` 的“为什么放在 build runner，而不是其它层”一节） |
| 钉子 | 新门 `work/gates/check-build-summary-default.sh`（`work/gates.sh` 的一道，读三种调用的行为而非源码；变异验证读安装副本那一行即 FAIL） |
| 上游同步要点 | 上游若日后自己改默认值或帮助文本，`check-build-summary-default.sh` 会先红；合并时按 `docs/port-checklist.md` 处置，不要静默保留两份默认 |

### `src/Compilation.zig` ＋ `src/main.zig`：C/C++ 优化级别映射

| 项 | 值 |
|---|---|
| 文件 | `src/Compilation.zig`（+9/−8）、`src/main.zig`（本处 +9/−0）；两者都在 §2 的 D 组 |
| 内容 | `addCCArgs` 的 `.ReleaseFast` 从 `-O2` 改为 `-O3`（`.ReleaseSafe` 的交叉引用注释改写为自足表述）；`ClangArgIterator` 的 `.optimize` 分支把所有级别原样转发进 `cc_argv`，`-O4` 也原样转发，由 driver 视为 `-O3` 并给出告警 |
| 为什么值得改 | 粗粒度 `OptimizeMode` 只有四级，`zig cc -O1/-O2/-O3` 全被折成同一级，连 C 对象缓存键都相同；改后级别既到达 Clang 也进入缓存键 |
| 覆盖关系 | `Compilation.addCCArgs` 的默认 `-O` 先写入，C 源的 `extra_flags` 随后追加；因此 `src/libs/wasi_libc.zig` 自带的 `-O3`/`-Os` 仍覆盖默认值 |
| 钉子 | 手工 port 检查 `work/gates/check-c-opt-flags.sh`：参数表 ＋ 模块模式映射 ＋ 两条路端到端跑起来；上游合并后运行 |
| 上游同步要点 | 上游的 `-O2` 是**有意选择**（注释给了 UB 论证）。合并上游时若它仍写 `-O2`，这是我们的差异而不是上游回归；合并后手工运行 `check-c-opt-flags.sh` 会先红，按 `docs/port-checklist.md` 处置 |

## 5. 记录在哪

- pull 的流程与逐文件钉子：`docs/port-checklist.md`
