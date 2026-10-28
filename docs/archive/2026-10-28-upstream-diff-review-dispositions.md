# 上游 diff review 的处置批次（归档快照）

> 本档是当时的 `upstream-diff-review.md` 第 36 节的冻结副本（该档现名 `docs/fork-divergence.md`）：
> 六轮 review 的发现按批处置的记录。
> 它记录的是**当时怎么处置**，不是现在的规则；现行契约与判据在 `docs/open-issues.md`，
> 差异的当前形状用 `work/tools/fetch-upstream-baseline.sh` 现场量。

## 36. 处置记录

### 2026-10-24：五条 port note 与一条死 tag

§34.2 列的五条风险，前三条已落到代码里；R4-01 已删；R1-01 仍记账。

| 编号 | 处置 | 提交 | 落点 |
|---|---|---|---|
| R4-01 | **已修** | `aca890a7` | 删 AIR 层死 tag + 9 个后端的 backstop 臂 + 5 处 `z_lower` 列举；`tag_count` 222→221（门验证） |
| R4-02 | **已修** | `d2b3cd97` | `Air.zig` 的 `select` doc 加 port note：借用的是“无人断言”，不是承诺 |
| R3-01 | **已修** | `d2b3cd97` | `Type.zig` 的零位字段注释改成“规则不是 z 特有的，每个 tuple 偏移都走这里” |
| R2-01 | **已修** | `d2b3cd97` | 删 `Zir.zig` 的裸文档引用（判据本来就在代码里） |
| R1-01 | **已修** | `f3d4b1ee` | `build.zig` 拒绝空 metadata（与 `work/build.sh:98` 同口径 fail loudly；实测空串 exit 1） |

### 2026-10-24：P0 批（四条会碎或指错方向的）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R5-01 | **判词下调** | `2afe5201` | 不是语义矛盾：`save_err_return_trace_index` 由 Sema 按**模块级** `error_tracing`＋输入是否可能为 error 发射，trace 的安装按**函数级** `has_error_trace`。两层判断留出窗口，0 是死值。严重度 中 → 低（注释精度） |
| R3-02 | **已修** | `ea50a417` | `lowerDebugType` 的 tuple 分支跟上已改口径：零位字段 forward 但不列出。`lowerType` / `structFieldOffset` / `lowerDebugType` 三处现在一致 |
| R2-02 | **已修** | `876857bc` | `AstRlAnnotate` 拆成三臂：`@resume`/`@cancel` 的 `args[1]`、`@spawn` 的 `args[3]` 用 `type_only`。今天两路碰不到（`nodes_need_rl` 只记 ptr 标记），但两处说法相反是定时炸弹 |
| R1-01 | **已修** | `f3d4b1ee` | 守卫其实在**源头**（`build.sh:98` 一个检查覆盖两个消费点）；缺的是 `build.zig` 自身，补上后空串实测 exit 1 |

R5-01 的调研顺带回答了一个悬了一整轮的问题：**为什么 z body 会发射 `save_err_return_trace_index` 却没有 trace**。
答案是两层判断（模块级发射条件 vs 函数级安装条件）在旧 pruning 下从不相遇，deliveness 全量发射之后才相遇。

R3-02 则推翻了一个预设：以为能写探针验证，实际写不出来——普通 Zig 的零位字段值总是 comptime，
那个分支只有 fork 合成的 tuple 能进。于是这条修复靠“三处口径一致”论证，而不是靠跑一个程序。

### 2026-10-24：P1 批（守卫缺口，六条同一形状）

六条的共同点：**这份文件已经是对的机制，只是没有用到隔壁那个地方**。没有一条是新想法。

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R6-02 | **已修** | `fff3f118` | `audit` 的 absent-locals 分支补三条等式（下一组恰好从 params 结束处开始 / 无任何组时 `len == after_params`）——这是唯一能抓到 `param_count` 偏短的判据 |
| R6-10 | **已修** | `fff3f118` | `UnenumeratedFieldReport.add` 溢出改 `@compileError`（调用方是 `comptime` 块 ⇒ 可行；“16 够不够”从隐性假设变显式约束） |
| R6-11 | **已修** | `fff3f118` | `Survey.run` 的 `parent < body_id` 从 `debug.assert` 改 `assertAlways`（这是本段唯一一处该上而没上的，不是一片漫溃） |
| R6-12 | **已修** | `fff3f118` | 三张 drain 表在填表后断言长度两两相等（两张同一个循环填、第三张另起一循环，正是要查的理由） |
| R6-24 | **已修** | `fff3f118` | 两条 `emitBody` 的 `std.debug.assert` 上的 comptime 事实（成员关系）搬进已存在的七断言 comptime 块，RF 构建不再丢；臂只剩动作 |
| R5-04 | **已修**（新门） | `fff3f118` | 11 处无门重复 → 新门 `check-terminator-arms.py`（闸 22 → **23**）：两个半各计数（11 consult / 3 skip），新臂落错半边即红；两方向变异各自红；数字同时写在 `zTerminatorFollowedByLabel` 旁 |

两个数字订正：R5-04 原文写“12 处”，实测 **11 处** consult（另外 3 个 `br`/`repeat`/`switch_dispatch`
是有理由的不 consult）。R5-04 原判词给的修法是“doc 写清让 `grep -c` 可对账”，实际做成了真正的门——
因为“数一个数字”本身无人守，而新臂落错半边的后果是静默截断。

### 2026-10-25：P2 批（判据不在现场，七条全改注释）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R5-02 | **已修** | `f09bf373` | 删掉 `(review section 8)` 裸文档引用（`check-source-doc-refs.py` 看不见这种写法），把 deliveness 的论证写出来；**这是最后一处** |
| R5-03 | **已修** | `f09bf373` | `llvm.zig` 唯一一句 `std.debug.panic` 旁说明为何不用 `ice`：`ice` 是 `z_lower` 的 decline 体系，跨模块拿不到 |
| R5-05 | **已修** | `f09bf373` | “the one” → “one of the three”，并说明 `br`/`repeat` 被重写为 `z_br`、`switch_dispatch` 不被重写 |
| R5-06 | **已修**（注释，非门） | `f09bf373` | `Air.isZResidueTag` 的 doc 写清两集合与 9 处 backstop 的关系。**判词“低”是对的**：漏改会 panic 而非静默，与 R5-04 的静默截断不同——那条要门，这条不要 |
| R6-01 | **已修** | `f09bf373` | per-body 前提（`Sema.analyzeBody` 把表交出去并清空）写在计数器旁，因为它决定两条 `ice` 的语义 |
| R6-03 | **已修**（注释） | `f09bf373` | ctx 豁免的散文改成“前提在 `emitSpawnCtx`”。**否决机器化**：`emitSpawnCtx` 无条件 `appendCall` 到同一个 `out`，机器检查等于复述它已由构造保证的事实 |
| R6-25 | **已修** | `f09bf373` | `emitBody` 兜底补“为何拒绝名单里的 tag 不能走这条路”，并把 `check-tag-placement.py` 里那句 “the pass believes someone else will handle it, and nobody was told” 搬到现场 |

测量插曲：要在 `Air.zig` 写“九处”，正则以 `\.\"z_\w+\"` 匹配时漏了 `@`，第一次数出 7 个；补上后
确认 **8 处列 9 个**（六个后端 ＋ `Liveness` ×2 ＋ `Verify`）、`llvm.zig` 列 **6 个**（planted 三个有真臂）。
`aarch64/Select.zig` 又是第三种形态（trailing comma ＋ `=> unreachable` 单独一行），需单独确认。

### 2026-10-25：P3 批（报文与命名契约，三条）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R6-08 | **已修**（统一报文） | `20a48994` | `.survey(else)` 与 `.emit_shape` 的括号改冒号 ⇒ 现在**真的**只有一种句型（subject ＋ 冒号 ＋ 什么停了），doc 的 “reads the same way” 因此成立。依据：唯一一条 `// error:` 钉文是 `spawn_shape`（本来就走冒号），而 `tests/` 里 8 处注释引用的 `z pass could not lower z_call: emit_shape` **本来就写的冒号**——代码比注释落后 |
| R6-13 | **已修**（重命名） | `20a48994` | `assertLowered`→`checkLowered`、`assertEmitOrder`→`checkEmitOrder`、`assertChildren`→`childrenOf`（第三个根本不是断言，是返回 `?ZChildren` 的解码器）。三个剩下的 `assert*` 全是 void/ICE。命名纪律写进 `assertAlways` 的 doc |
| R6-18 | **已修**（29 处改名） | `20a48994` | `spawnSkip*` 的 reason 从源码条件文本改成症状名（`frame-too-large` 而非 `if (frame_start + frame_size > std.math.maxInt(u32))`）。doc 写清为什么：条件的副本是代码的第二个陈述，两者会漂——与 `declineStep` 同一理由 |

R6-13 的两处意外收获：`check-body-container-lockstep.py` 里写死了 `assertChildren`/`assertLowered`
（重命名后门直接红），`check-glossary-anchors.py` 报 `stale anchor: assertLowered`。
**两个门都按设计工作了**，这就是纪律“重命名要扫全仓”的现场验证。

R6-13 还顺带使本节上方的判词表变成历史：1214/1227 两行里写的 `assertLowered` 现在是 `checkLowered`，
保留原文是因为它是**当时的观察**，而处置记在这里。

### 2026-10-25：P4 批（fmt 规约与卫生，两条）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R2-03 | **已修**（补 5 条测试） | `c5f019c5` | `parser_test.zig` 从 344 → 349 条：`z_fn` 声明、`z_fn` 指针类型、`z_call`、`z_call` 优先级、`z_call` 成员后缀。`z_fn` 只靠 `fn_proto` 的 main token 活着、`z_call` 只在 `renderExpression` 一个臂里，所以往返是唯一能钉住的东西。**变异验证**：让 `z_call` 从错误的 token 渲染 ⇒ 三条测试当场打印 diff 并失败 |
| R2-04 | **已修**（210 个文件） | `29ab7b49` | `tests/` **210 / 559 → 0**，+926/−284，无 token 变化；558/558 仍绿。判词范围外顺手清楚了 `tests-reject`（18）/`tests-probe`（4）：`70b100ff` |

**两个测量陷阱，都值得记**：

1. **R2-03 的跑法**。`zig test` 的 `@import("std")` 解析到 `zig env` 的 `std_dir`，即**构建时的 lib 快照**
   （`work/zig-src/build/stage3/lib/zig/std`）。所以改 `work/zig-src/lib/std/zig/Ast/Render.zig` 再跑
   `zig test lib/std/zig/parser_test.zig`，测的是**上一次构建**——第一次变异“毫无反应”正是这个原因。
   正确跑法两者都要：显式指 lib，且测试文件必须在模块树外（否则 `file exists in modules 'test' and 'std'`）：

   ```
   cp work/zig-src/lib/std/zig/parser_test.zig work/tmp/p4/parser_test.zig
   ./zig test --zig-lib-dir work/zig-src/lib work/tmp/p4/parser_test.zig
   ```

2. **R2-04 的计数**。`zig fmt --check <dir>` 对**目录**会把不可 parse 的文件报成格式问题：
   `tests-reject/rej-call-zmodifier.zig` 钉的就是 `@call(.z_call, …)` 的 parse 失败，fmt 拒绝它，
   于是目录形式 exit=1 而实际 **0 个文件不合规**。诚实的形式是逐文件：
   `find <dir> -name '*.zig' | xargs zig fmt --check`。

两种陷阱同一个形状：**工具默认读的不是你以为的那份东西**，而两者都先给出了“正常”的读数。

### 2026-10-25：P5 批（杂项六条，**28 条 OPEN 全部清零**）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R1-02 | **已修** | `1802fe28` | `CMAKE_CONFIGURE_DEPENDS` 改为 `rev-parse --absolute-git-dir`（此处 `/home/zfl9/zig-co/.git`），并**从两处合并为一处**（两分支各自登记同一事实）。根因：不存在的依赖路径在 CMake 里不是错误，是**静默没有依赖** |
| R1-03 | **已修**（注释） | `a4bd8945` | `error.EmittingLlvmModuleRequiresLlvmBackend` 需要 `use_llvm == false`，而上一行已把该目标判给 LLVM ⇒ 它是 **backstop 不是路径**，但方向一致，留着 |
| R1-04 | **已修**（注释） | `a4bd8945` | `-fno-libllvm -femit-bin` 起草时以为行为一致，**实测才发现**：上游走 self-hosted 后端能编出来，fork 因为那些后端已不存在改报 `EmittingBinaryRequiresLlvmLibrary`。判词只要求“写进注释”，注释因此写的是**两个不同结果**而不是“同一结果早一步” |
| R2-05 | **已修** | `c6cd576b` | `z_call` 臂 10 行复制改为**转调** `astrl.expr(inner, block, ri)` ⇒ 上游改 `.call` 的裁决时这臂自动跟随（原本还有一条 NOTE 在做同样承诺）。保留“非 call 操作数”的保守返回：非法形状由 AstGen 报，不能去注解一个不存在的 call |
| R2-06 | **已修** | `c6cd576b` | 三函数共同的两行提为 `zFnTopOrFail(astgen, node, what)`，`what` 用 comptime 拼进报文；调用方只剩**真正不同的部分**（defer 检查 + 置位，`@task` 则什么都没有） |
| R3-03 | **已修**（删冗余） | `c6cd576b` | `machine_ret_ty` 块的 nav-only 写入被两条后继路径同值覆写。**删除的前提必须查证**：`!has_body && is_z_fn` 不可达——`"z_fn declaration requires a body"` 在 `AstGen.zig:4185` 就拒了。注释把这个前提写在现场，不让下一个读者重推 |
| R6-31 | **已修** | `ca6057a8` | `drains_used` 从 list 改 set：唯一被问的问题是成员资格，用 list 把检查做成 drain 站数的平方 |
| R6-35 | **已修**（注释） | `ca6057a8` | 锁规则本来写在 `Zcu.zig` 三张表的 doc 上，缺的是**边界**：这里锁是因为它是函数里唯一读 Zcu 表的地方，而 `run.plan`/emitter/writer 是本分析私有状态，锁它们不守任何东西 |

**28/28 清零**：P0 四条、P1 六条、P2 七条、P3 三条、P4 两条、P5 六条。P5 里两条（R1-04、R3-03）的处置
靠**实测或查证**才站得住：一条推翻了起草时的假设（行为并不一致），一条找出了删除的**唯一**失败前提。

### 2026-10-25：处置弧的自我 review（19 笔全部复审）

审的是**处置本身**，不是上游 diff：逐笔读 `git diff`，把每条注释里的**可验证声称**都拿去对代码。

| 笔 | 内容 | 结论 |
|---|---|---|
| `ea50a417` | R3-02 零位字段 offset | **核实** `structFieldOffset` 的 tuple 分支确实“先 forward 再 continue”，与 `lowerDebugType` 新分支同形 |
| `876857bc` | R2-02 三臂 | `@resume`/`@cancel` 的 `args[1]`、`@spawn` 的 `args[3]` 与 AstGen 的 `.rl` 对齐 |
| `71061cac` | R1-01 空 metadata | 两个声称实测：`SemanticVersion.parse("0.15.2+ztask.")` → `error.InvalidVersion`；`Builtin.zig:58` 确实是 `catch unreachable` |
| `b84e9c99` | P1 五处 ＋ 新门 | `audit` 的 `else-if` 链**完备**（只约束“第一个存在的组”，因为前面各组宽度为 0；spills 组多槽所以后面只能 `>=`）。门做了变异：把 `.br` 臂改成多行块 ⇒ 门立即 FAIL 并点名缺 `br` |
| `75fb7362` | P3 改名/报文 | 29 个 reason 全是症状名；两处多行改动语义不变；报文统一不影响钉文（70/70 ＋ 注释检查） |
| `c5f019c5` | P4 五条测试 | 已变异验证（`z_call` 从错误 token 渲染 ⇒ 三条红） |
| `29ab7b49`/`70b100ff` | 格式化 232 文件 | **逐文件去空白哈希**：唯一差异是 `control-if-else-chain.zig` 的 switch prong trailing comma（fmt 添加，无语义） |
| `c6cd576b` | P5 三处 | `z_call` 转调传 `ri` 无害（`.call` 臂不看它）；删 machine 块后 `zGetTaskTypes` 由 `zRecordUserRetTy` 调 |
| `1802fe28` | CMake | 登记从两处合一；`GIT_DIR_STATUS != 0` 时无依赖正确（版本号也不会用 git） |
| `a4bd8945` | Config 注释 | 报文实测 |
| `ca6057a8` | R6-31/R6-35 | hash set 的 `deinit`/`put`/`contains` 三处对称 |
| `f09bf373` | P2 注释 | R6-01 的前提核实：`PerThread.zig:3043` 的 `defer` 确实 `air_instructions = .empty` |

**没有发现 bug。** 两处值得记：

1. **我自己的一次误判**。审 `check-terminator-arms.py` 时判定 `DIRECT_ARM` 只认单行是缺口——多行写的 skip 臂会逃逸。实测否决：多行后 `skipping` 集合少一个，门立刻 FAIL 并点名。门比审它的人以为的严。这条留在这里是因为“看起来能绕过的门”必须真的去绕一次才知道。
2. **一处注释不完整**（`ca6057a8` 引入）。`drains_used` 改 set 的注释只讲了渐近收益，没讲 drain 站点今天极少、常数成本反而更高。补上了：这个改动买的是**对的容器**，不是实测提速。

R4-01 的删除证实了 §29 那条“能力死而不删”的判断：删掉之后没任何东西碎，`tag_count` 门把新旧
数字对得清清楚楚，单元测试从断言一个不可能的状态变为断言一个真实的状态。

三条 port note 的共同点：它们写的都是“**读者会误以为这是 z 专用的**”。语法、tuple 布局、
`select` 的标量用法——三处都能被一个只读 z 代码的人闭门造车地验证，而真正的判据在上游。
