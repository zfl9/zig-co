# 构建、测试与提交流程

## 1. 构建与测试命令

构建与测试统一通过 `work/` 下的入口脚本执行：

```bash
./work/build.sh                   # 构建 stage3；自动判断全量或增量
./work/build.sh --full            # 强制完整 CMake 构建（bootstrap 链变化时）
./work/run-tests.sh [kw...]       # tests/ 全量矩阵（始终使用 LLVM；默认并发为半核，限制在 2..16）
./work/run-reject.sh [kw...]      # tests-reject/ 期望拒绝矩阵（reverse 模式）
./work/gates.sh                   # 运行结构 gate（默认并行 nproc/4 且限制在 2..4）
./work/gates.sh --list            # 列出全部 gate 名（按声明顺序）
./work/gates.sh --preflight       # 编译前的源码 gate 反馈档（由 build.sh 自动调用）
./work/gates.sh --list --preflight
./work/gates.sh --only layout,zir-lockstep   # 只运行指定 gate
./work/gates-tests.sh             # 运行 gate 测试（验证每个 gate 能失败且边界不误报）
./work/gates-tests.sh --only enum_cast_unmarked
./work/run-tests.sh anytype       # 按用例名子串过滤
```

- **编辑后先自审再构建**：阅读 `git diff` 确认代码逻辑，再运行 `./work/build.sh`。build 先执行 `./work/gates.sh --preflight`（格式化、语法与其他源码 gate），失败时直接停止，不会输出 `BUILD OK`。不要在 build 前手工运行 `./zig fmt --check` 或 `./zig ast-check`：它们已由 preflight 中的 `format` 与 `ast` 覆盖，重复运行不产生新证据；`ast-check` 只用于 §3 列出的单步取证场景。首次构建尚无 stage3，或现有 stage3 来自更早的 fork 代时，preflight 会跳过：此时源码 gate 会卡在 AST 桥的版本校验上，拒绝构建也会阻止产生可用编译器。构建完成后仍需运行全量 gate。需要跳过时使用 `./work/build.sh --no-preflight` 或 `ZIG_CO_NO_PREFLIGHT=1`；全量 gate 不受影响，其中 `format` 与 `ast` 仍会运行。批量标识符重命名使用 `work/rename-identifiers.py`，见 `docs/naming.md`。
- **`work/run-<suite>.sh` 是套件入口**，证据写入 `work/log/run-<suite>-<stamp>/`；文件名约定不依赖底层引擎。`run.sh` 是引擎本身，直接调用会报错退出。`run-tests` 在 exec 引擎前调用 Python 生成批量根与 plan；`run-reject`、`run-probe`、`run-bug` 是声明套件与模式的薄壳；`run-shape` 在引擎前后分别执行 `gen`（生成语料）与 `report`（读取结论）；`run-unit` 不经过引擎，直接运行 `zig build test-unit`，参数为 `[filter]`，没有 `-jN` 与 keyword 过滤，只共享运行目录、锁、缓存与裁剪。五个经引擎运行的入口共享 CLI（`[-jN] [keyword...]`）、verdict 词表与 summary 格式；引擎依赖单向，不反向依赖任何薄壳。读取矩阵产物作判断的逻辑不放进薄壳：注解对账、重复诊断与 z 指令残留三个 gate 随 `gates.sh` 运行，共同读取 `work/log/run-reject` 的 transcript，因此 `run-*.sh` 只回答“这套语料是否通过”。默认并发为半核（2..16），因为每个 stage3 编译自身已开线程；非必要不使用 `-jN`，默认并发已足够。
- **gate 与矩阵是两个入口，判定体系独立**：`gates.sh` 并行运行（默认 `nproc/4` 且限制在 2..4，各 gate 自己的编译也可并行），每个 gate 输出一行 `pass/red <名字> <耗时>`，失败的 gate 附带完整输出，日志写入 `work/log/run-gates-<stamp>/gate-<name>.log`。该默认值来自实测：12 核用 `-j3`、20 核用 `-j4` 能保持吞吐且不丢失判定，更高并发只会增加相互拖慢。减少运行范围只有三种显式选项：`--only` 运行指定 gate，`--quick` 运行固定的低成本子集，`--preflight` 运行编译前的反馈子集；默认全量仍是收口判据。
- **成败只看脚本摘要**：脚本自行写入 `work/log/`，退出时输出摘要（`BUILD OK`，或 `==== <suite> summary ====` 的六词 verdict）。不要用 `| grep`、`> file` 手工重定向，也不要截取 `head` 或 `grep` 片段作为结论，因为会丢失摘要行。输出较长时（`run-tests`、`run-reject`、`run-probe`、`run-bug`、`run-unit`、`gates-tests.sh`）可以用 `| tail -N` 收窄上下文，但 `N` 必须覆盖完整摘要块（至少 8 行）。管道会改变退出码：`$?` 是最后一个命令（通常是 `tail`）的状态，`cmd | tail -3; echo $?` 返回 0，与被判定命令的退出码无关；需要取被判定命令的退出码时使用 `${PIPESTATUS[0]}`，或在没有管道的命令中读取。失败细节从 `work/log/` 的逐例证据读取。`tail` 是唯一允许的输出收窄方式。`gates-tests.sh` 同样输出固定摘要：`gates-tests: pass=... fail=... skip=... (total=...)`，失败时输出 `GATES-TESTS FAILED: <用例名...>` 与 `gates-tests log: <路径>`；逐例输出写入同目录的 `case-<name>.log`，无需因查找失败用例而重跑整轮。
- **一次 bash 调用只执行一种任务**：`build`、`run-*`、`ast-check`、`git` 与文件操作不得串联或并联在同一条命令中。不同动作的判定标准不同（构建看 rc 与 `BUILD OK`，矩阵看六词 verdict，检查看自身输出），混在一起无法逐项判读；而且管道会改变退出码，`&&` 后面的 guard 会静默失效。`tail` 只用于收窄输出，不能把多个任务串成一条命令，判定也不依赖 `tail` 的退出码。
- **默认前台阻塞运行**：直接运行 `./work/build.sh` 或 `./work/run-*.sh` 并等待返回。不要用 `nohup ... &` 后轮询，也不要在命令外再套 `timeout N ./work/...`：外层超时会中断脚本，使唯一判据 `BUILD OK` 或 `==== <suite> summary ====` 无法输出，只剩不完整日志。超时预算交给调用方：agent 使用工具的超时参数，人工查看终端。脚本内部已有时间预算（`docs/workspace.md` §6 的 `*_TIMEOUT`，全量构建另有时限），不需要第二层。
- **后台运行只用于调用方没有超时控制的场景**（例如人工盯着终端的长构建）：`nohup ./work/build.sh > /dev/null 2>&1 &`，然后轮询 `work/log/build.pid`；该文件为单入口单 pid，模式写在日志首行。这是备选方式；默认方式为前台阻塞运行。
- **判定语义**（统一六个词，通过集合随 MODE 变化）：`PASS` 编译并运行成功；`REJECT` 编译期优雅拒绝；`COMPILED` reverse 模式下本应拒绝却编译通过；`RUNFAIL` 运行失败、运行超时或无 verdict；`TIMEOUT` 编译超时；`CRASH` 编译器崩溃（128+signal，包含 OOM killer 的 SIGKILL；零容忍）。forward（tests/probe/bug）的通过判定是 `PASS`，reverse（tests-reject）的通过判定是 `REJECT`。收尾校验各桶之和等于 total 且 `other == 0`，否则输出 `SUITE-ACCOUNTING-ERROR` 并以 1 退出。
- **结构 gate 的判定**（`./work/gates.sh`）：`pass` 表示已运行并接受当前树；`red` 表示已运行并拒绝（各 gate 自己输出原因，汇总行后列出名称）；`skip` 表示无法运行（只有读取 reject transcript 的 `annot`、`dup`、`z-unlowered` 会因缺少 transcript 被跳过）。退出码为 0（全部通过）、1（存在 red）或 2（无 red 但存在 skip，无法认证）。汇总行为 `pass=N red=N skip=N (total=N)`；校验每个 `gate` 行要么运行要么被 skip，不满足时输出 `GATES-ACCOUNTING-ERROR`。矩阵退出码 0 与 gate 退出码 0 含义不同，汇报基线时必须分别说明。`./work/gates.sh --quick` 运行低成本的源码形状档（成员见 `--list --quick`，汇总多一行 `profile: quick`），用于同一主题的迭代反馈。`./work/gates.sh --preflight` 运行为源码改动提供反馈、且修改后需要重新 build 的 gate（成员见 `--list --preflight`，汇总多一行 `profile: preflight`），由 `build.sh` 在编译前调用；测试语料覆盖、AST 桥自身与工作树 gate 仍留在默认全量中。默认全量是收口与里程碑判据：修改 gate 自身、profile 成员、核心 lowering 或合并上游时，收口必须运行默认全量，两个 profile 不能替代。
- **矩阵规模按改动面选择**：只改注释或单个用例（包括新增、修改用例文件）时，使用 keyword 过滤子集（如 `./work/run-tests.sh <kw>`）。全量矩阵只用于编译器源码（`src/`、`lib/std/`）改动的收口或里程碑；不要为了获得新的总数而重跑全量；报数规则为“上一轮全量 + 本轮 keyword 子集”。
- **批量 unit 以 unit 为编译单位**：`run-tests.sh` 将共享同一 `ZContext` 契约的用例编译为一个 unit；keyword 只筛选运行用例，不改变编译面，同一 unit 中任一 case 编译失败都会报告给被选中的 case。需要逐例编译或隔离排障时使用 `ZIG_CO_NO_BATCH=1`，生成器会输出逐例 plan（unit=case），分类与 mode-scope 规则不变。该变量不是第二次全量测量：用户裁定（2026-11-09），全量矩阵只运行批量一遍；plan 与批量加速的目的是让全量只支付一次编译。该变量只用于逐例日志仪器（frame-bytes、corpus-footprint、loop-census）与 keyword 隔离排障。编译预算按 unit 计（`ZIG_CO_RUN_COMPILE_TIMEOUT`，Debug 默认 60 秒，三档 Release 默认 120 秒），运行预算按 case 计。
- **迭代中抽样，收口时一次全量**：同一主题的多步修改（即使涉及 `src/`）不必每一步都运行全量；中间状态不会被引用，全量用于测量基线。按受影响的关键词族抽样（例如修改失败分类运行 `run-tests.sh zcall spawn`，修改 resume 路径运行 `run-tests.sh resume`），并在主题收口、交接或阶段判据处运行一次全量，用该次测量值汇报基线。需要确认抽样覆盖当前改动：若改动落在抽样覆盖不到的语料面，抽样通过不足以证明正确。
- **运行模式**：日常验证只运行 Debug；`-OReleaseFast` 与 `-OReleaseSmall` 只在里程碑运行（并入主干、大切片落地、最终评估前）。例外是改动触及只在 Release* 下出现的危险类（悬垂指针、生命周期、未定义行为、类型解析延迟、`Air.Inst.Data` 读写面）时，随改动补跑对应模式，因为 Debug 下这些问题不可见，集中到里程碑会提高定位成本。汇报基线时必须写明运行的优化模式；未运行的模式不表示通过。
- **纯标识符改名的验证**：`git diff` 自审、`work/build.sh` 以及按改动面选择 keyword 的抽样测试即可，不运行单测、四套矩阵与 `gates.sh`（用户裁定，2026-11-20）。该规则只适用于纯改名；改名同时修改语义、发射序或诊断文本时，按常规基线执行。

## 2. 编译源码单测

- 入口：`./work/run-unit.sh [filter]`，运行 `src/**` 与 `lib/std/**` 中的 `test` 块；只看关心的用例时传 `-Dtest-filter=<子串>`。
- 编译器源码（`src/`、`lib/std/`）发生改动时必跑。单测不进入 `gates.sh` 的收口关闸，因为只有源码改动时才有意义，放入关闸会拉长日常检查。
- **作用域规则**：lowering pass（`src/z_lowering.zig` 与 `src/z_lowering/`）中的 `test` 块必须位于文件根作用域，不能放入 `struct`、`union` 等嵌套容器。facade 的 `test` 块创建的是模块根类型，嵌套容器中的测试可能不被分析，从而静默掉出 `test-unit` 且没有用例失败。`test-scope` gate 依据 source-ast 的 owner 事实判定，`test-registration` 检查模块 import，两者缺一不可。
- **单测与语料的互补关系**：语料验证运行结果是否正确，无法覆盖分层决策是否正确（用例可能仍通过，而结构已构成静默未定义行为）。单测用于验证纯逻辑与边界形状（空组、rank 不回退、哪些指令算写者）；AIR 遍历、发射与运行期语义仍由语料覆盖。

## 3. 工具选择与源码结构查询

禁止自行创建新的 run 脚本或矩阵脚本，禁止手动拼接 `./zig build-exe ...` 运行探针。现有设施覆盖构建、矩阵、gate、单测与探针；重复实现会增加维护负担并导致判定标准漂移。下表列出常用需求与对应工具；详细判定逻辑与选项由工具自身说明承载：

| 需求 | 工具 |
|---|---|
| 构建编译器 | `./work/build.sh`（自动选择全量或增量，日志自动写入） |
| 查询 `*.zig` 的结构（函数、switch、循环、容器、token 位置、表达式形状） | `work/source-ast/` 的 `zig_source_ast_client.load_file`/`load_files`、`SourceText`、`find_container`、`fields_for_container`、`members_for_container`、`declarations`，以及 `air_facts.py`、`expression_facts.py`。禁止行窗口、正则边界、手写 brace 计数器或按缩进推断作用域 |
| 查询调用实参（格式串、消息字面量、参数边界） | `token_facts` 的 `call` 事实：`parts` 为实参 span，`arg_literals` 与之对应并给出字符串字面量 run，`complete` 区分完整字面量与 `++` 前的头部。禁止用固定行窗口划定调用边界 |
| 抹掉注释与字符串字面量后的文本 | `work/lib/strip_comments.py`（保持字节长度，可直接得到行号）；不用于结构查询 |
| 函数或文件规模、注释占比、switch 臂行数、分支嵌套、重复调用 | `python3 work/instruments/source-metrics.py [FILE...]`；span 来自 `source-ast/`，注释与空白拆分来自 `strip_comments.py`。禁止用 `wc -l` 或缩进推断函数边界与嵌套深度 |
| pre-opt IR 中帧字段、alloca 的 load 与 reader 数 | `python3 work/instruments/slot-load-census.py [RUN_DIR] [--case SUBSTR] [--top N] [--all]`；按 `frame[N]`/`alloca` 解析直接 load、非 debug use 与 store，跟随 cast/GEP，其他指针形状记为 `other`。只读工具，不替代逐例 gate |
| 模块入口与内部目录的 import 边界 | `python3 work/gates/check-import-boundaries.py`；facade 与内部文件从源码树和上游基线推导，import 路径来自 `source-ast/` 的 `call` 事实。禁止手写文件名白名单或用正则推断 import |
| `pub` 声明是否被其他文件显式命名 | gate `pub-visibility`（`python3 work/gates/check-pub-visibility.py`）判定；修复使用 `python3 work/audit-pub-visibility.py [--apply] [-v]`。声明与引用来自 `source-ast` 事实；判定规则与已知盲区由工具说明定义。修改导出面时按 `docs/code-rules.md` 的可见性规则处理 |
| 文件根声明是否已无引用 | `python3 work/zig-tidy.py --unused-decls`（gate `unused-decls`）：私有声明只能被本文件引用，helper、数据表与 import 适用同一规则；引用来自 token 扫描（注释与字符串不计），对只被另一个死声明引用的声明迭代到不动点；`extern` 同样按文件私有检查；`export` 豁免（消费者是链接器）；没有其他文件显式调用的 `pub export fn` 仍会被 `pub-visibility` 报为多余 `pub`（去掉 `pub` 后符号照常导出）；退出码 1 表示发现未使用声明 |
| 声明是否仍使用 typed literal（如 `var x: T = .{}` 之外的 `T{}`） | `python3 work/zig-tidy.py --literal-check` 逐条报告并以 1 退出，改写用 `--literal-types --apply`。声明与字面量来自 `source-ast` 的 `initializers` 事实，四类边界由事实判定，见工具说明 |
| 内部模块单测是否被 `test-unit` 注册 | gate `test-registration`（`python3 work/gates/check-test-registration.py`）：内部文件集从目录推导，注册面读取 facade `test` 块的 `@import` call 事实；缺少 import 会导致该模块测试静默掉出 |
| lowering pass 的 `test` 是否都在文件根作用域 | gate `test-scope`（`python3 work/gates/check-test-scopes.py`）：test 的 owner 来自 `source-ast` 的 `test_declarations`（`null` 为文件根），并与 `root_declarations` 对账 |
| 合并源集（`lowering_sources`）的 span 是否为绝对偏移 | gate `source-set-rebase`（`python3 work/gates/check-source-set-rebase.py`）：逐实体验证每个 `{start,end}` 等于文件内 span 加文件偏移；span 字段集合从桥的输出推导，不维护键名清单 |
| `tests/` 全量矩阵 | `./work/run-tests.sh [kw...]`（内部先运行 `gen-case-batches.py` 生成批量根与 plan） |
| `tests/` 批量根生成与分类检查 | `python3 work/gen-case-batches.py --check`（覆盖、去重、确定性；`--plan`/`--gc` 用于手工排查） |
| `tests-reject/` 期望拒绝矩阵 | `./work/run-reject.sh [kw...]` |
| 发布档与剥离符号下的 lowering 发射后自检 | gate `release-lowering`（`./work/gates/check-release-lowering.sh`）：对 `-fstrip`（`Sema` 不发射 `dbg_stmt`）与 `-OReleaseFast`（关闭安全检查，穷尽 switch 的 else 体为空）分别编译受检形状；编译器指纹与源码不符即失败 |
| 结构 gate 全量运行 | `./work/gates.sh [logdir]`（缺少 reject transcript 时以 2 退出并标记 SKIP；`--list` 查看全部） |
| guard 覆盖清点 | `./work/gates/check-guard-coverage.py [-v]` |
| 拒绝注解与实际首错对账 | `./work/gates/check-reject-annotations.py [-v] [logdir]`（由 `gates.sh` 自动调用；transcript 中的用例已不存在时报告 `NOFILE` 并失败） |
| 失败原点的日志与返回值同源 | `./work/gates/check-failure-origins.py`（gate `failure-origins`；规则见 `docs/failure-handling.md`） |
| 日志事件与字段 schema | `./work/gates/check-log-schema.py`（gate `log-schema`：事件名 kebab-case、字段 snake_case、失败记录使用 `failure:`/`spawn-refusal:`、无 `getenv`/`ZIG_CO_*` 调试开关） |
| 缓存组锁 | `./work/gates/check-cache-lock.sh`（gate `cache-lock`：互斥、释放后重取、嵌套仅继承父锁） |
| `tests-probe/` 探针矩阵 | `./work/run-probe.sh [kw...]` |
| `tests-bug/` 在账 bug 矩阵 | `./work/run-bug.sh [kw...]` |
| 批量标识符重命名 | `./work/rename-identifiers.py --file F --map old=new[,old=new...]`（词边界、双向字节等价证明与原子写），完成后运行 `--verify-sweep old[,old...] [--except PREFIX]` 确认旧名已从受控文件消失；禁止 `sed -i` 或临时脚本替换 |
| 文件存放位置 | 按 `docs/workspace.md` §1 的表：`tests*/`、`work/tmp`、`work/log` 各司其职 |

**唯一允许手动调用 `./zig` 的场景**：源码级诊断与单步取证，例如 `./zig ast-check <file>`、`./zig build-exe -fllvm --verbose-air <file>`、`--debug-log <scope>`（如 `z_lowering`）、`--verbose-llvm-ir`。产物写入 `work/tmp` 或 `work/log`；缓存使用 `work/cache/local`，global 使用共享的 `work/cache/global`；不得在 `work/tmp` 中自行创建缓存目录。

### 3.1 源码结构查询必须使用索引桥

行窗口与手写词法在 Zig 源码上必然被以下形状破坏，因为这些形状中“看起来像代码”的文本与实际结构不一致：

1. **注释与字符串中的 `{` `}`**：格式串（如 `log.debug("failure: {s}", ...)`）与文档注释都包含花括号。按行计数 `depth += line.count("{") - line.count("}")` 会静默偏移，偏移后的窗口仍可能落在合理文本上。例如 `lib/std/zig/Zir.zig` 的 `Data` union 文档包含带 `}` 的说明，手写 `braced_block` 会把 union 截成 0 个字段。
2. **缩进不表示作用域**：大量 `fn` 是缩进的方法（`genBody` 在 `llvm.zig` 中也是方法）。按列 0 匹配函数会漏掉这些方法；按“同缩进即下一个声明”切分则会把方法体边界截到下一个 `fn` 的行号。`AirView.of` 调用既可能属于持有它的方法，也可能属于外层自由函数，无法由缩进区分。
3. **关键字与子句**：`fn f() !u32` 的 `!` 被解析器在解析返回类型前消费，行扫描 `fn_body_end` 无法恢复它，漏掉 `!` 会把推断错误集相关的 spawn 误报为类型不匹配。`zfn` 与 `fn` 共用同一 AST 节点（关键字在 `main_token` 上），按名字或体内容推断都会把普通函数误判为 zfn。
4. **调用边界**：用“从当前行往后 N 行、遇到 `);` 停止”划定调用范围，会把下一个调用的实参算入当前调用。例如 `.emittedBody(.exit_pair, "native_ret={d}", .{...})` 以 `});` 收尾，固定行窗口会继续读入后续两个调用。多出的实参往往是重复键，字段词表检查看不出差异，但只出现在下一个调用中的键会被误认为已输出。

固定窗口还有另一个失效特征：读起来像“扫描范围”，实际是“扫描上限”，越界时报告内容错误，不报告越界错误。`check-source-parsing.py` 禁止用 `range(start, start + N)` 确定调用边界；边界必须是结构事实（调用自己的 `span`）。该 gate 的行窗口正则只检查 `.py`，`.sh` 仍需人工审阅。

因此规则是：**结构问题查询 AST，文本问题处理文本**。

- 结构问题（范围、所属函数／容器／switch 臂）从桥获取 span，不自行计算。
- 只需要词法处理的问题（注释内容、去掉注释与字符串后的文本）使用 `work/lib/strip_comments.py`；它保持字节长度并直接保留行号，但不提供结构信息。
- 非 `*.zig` 输入（`.ll` IR、`*.log` 运行日志、`manifest.tsv`）由各工具按自身格式解析；扫描全体源文件的文档引用或 spec 编号只需要行文本，可以直接读行。

桥的 span 单位是**字节偏移**（`std.zig.Ast` 的 tokenStart 即字节偏移），不是 Python 字符串下标。含非 ASCII 字符的文件中两者不同；错位切片仍可能切出看起来像代码的段落。因此必须使用 `SourceText.slice`／`SourceText.collapsed` 读取 span 文本，不得用 `read_text()` 的结果切 span；按字面量定位偏移时使用 `SourceText.index`。桥公布 `span_unit: "byte"`，客户端在拿不到该字段时拒绝运行，避免单位歧义。

## 4. 测试用例纪律

- **严格断言**：结果不符时直接 `@panic` 或返回错误。只打印而不判定会导致用例在 run-all 中假通过，因为套件只看退出码。
- **用例回收自己持有的内存**：堆使用 `tests/lib/Heap.zig`，其 `deinit` 将仍存活的分配判为失败。`std.testing.allocator` 的泄露检查依赖 test runner，而矩阵通过 `build-exe` 加运行二进制，触及不到它；`Heap` 底层使用同一个 `DebugAllocator`，因此用例可以自行检查。task 用 `defer task.free(alloc)`（`free` 要求任务已达 `.done` 或 `.canceled`）；没有用户驱动循环、需要清理停在 `.yielded` 的句柄时，使用 `tests/lib/task.zig` 的 `settle_and_free`，它先取消并驱动到终态再释放。带语义化 resume 值的用例保留自己的驱动序列。存量语料的回收情况见 `docs/open-issues.md`。
- **spawn 返回值称为任务句柄**：`@spawn` 返回 `task = [task_head, root_frame]` 的句柄，变量名使用 `task` 族（`task`、`t`、`t1`/`t2`、`t_a`/`t_b`、`task_a`/`task_b`），不使用 `root` 或 `rt`；`root` 只指 root zfn 与 root zfn frame。注释与打印串中的句柄名随变量同步更新。
- 转正模板见 `tests/zfn-generic-anytype-cross.zig`（文件头注释说明场景语义与覆盖点，main 内断言期望值）。
- **探针分拣**：结果为 ok 且值正确时转正到 `tests/`；优雅拒绝转正到 `tests-reject/`；错值或崩溃归入 `tests-bug/` 并记录根因与修复路线；废弃探针直接删除，不保留无断言文件。探针与用例统一放在 `tests-probe/`（由 git 跟踪），不得先放 `work/tmp/` 再手拼命令行循环；`work/tmp` 中的 scratch 不随 git 保留，任何需要复现或转正的形状在创建时即写入 `tests-probe/`（即使暂时未加断言或尚未 staged）。
- **用例文件名必须自解释**：`rej-*` 名称以实际首错的主题开头，变体形状在后，格式为 `rej-<area>-<subject>-<variant>.zig`，读者不必打开文件即可判断拒绝的具体内容。`area` 使用被禁面的原语名：`call` 指普通调用语法或修饰符面，`zcall`/`zfn`/`zfor`/`spawn` 指对应 z 原语面；`variant` 描述触发形状。改名时同步更新两处 README、账本引用与讨论档（见 `docs/naming.md` §8），并运行 `run-reject.sh` 与 `gates.sh`（注解对账 mismatch=0）。活账本必须同步。
- **循环用例的域**：`zfor` 指 z 方言循环；`iterator` 指普通 `for` 的 `next` 协议；`for`/`control`/`inline` 指普通循环形式与控制流（沿用既有的 `control-*`、`inline*` 家族）。`tests/iterator-*` 是普通 `for` 的正例，`tests-reject/rej-for-*` 是反例；`tests-reject/` 跨域时保留 `zfor`/`for` 的 area。签名变体统一为 `next-*`；接收者变体写作 `-receiver-value`、`-receiver-mut-pointer`、`-receiver-const-pointer`。操作数语义使用 value operand / pointer operand 描述，不使用语法 place/rvalue 分类命名。
- **`tests-bug/` 保持名称**：该目录表示“当前实现存在 bug，等待修复”。先完成 bugfix，修复后再分拣到 `tests/`（按覆盖点命名）或 `tests-reject/`（按上述主题优先规则命名）。
- **批量根是派生文件**：`work/run-tests.sh` 先调用 `work/gen-case-batches.py`，将共享同一 `ZContext` 契约的用例编译进隐藏根 `tests/.z-batch-<hash>.zig`，并写出 `case -> unit -> run_arg` 的 plan。`run.sh` 每个 unit 只编译一次，每个 case 仍由独立进程运行。批量键为 `Result` 与 `ResumeArg` 的精确类型；含 context 字段或 hook、命名类型、引用自身 `ZContext`、自定义 `panic` 或 `@cImport` 等不确定形状退化为 legacy 单文件，不能为了速度改变语义。用例源文件保持独立可编译；批量根只是派生文件，`/tests/.z-batch-*.zig` 加入 `.gitignore`，由生成器按内容寻址覆盖，`--gc` 仅在手工或持有套件锁时清理陈旧根。`tests/lib/` 只放用例 import 的共享模块（批量根使用的 `batch.zig`、泄露检查堆 `Heap.zig` 等）；生成器与引擎只扫描 `tests/*.zig`，不会把 helper 当作用例。
- **发布档缺席由用例注解声明**：用例在注释中写 `// mode-scope: safety-only`，表示它只在 runtime safety 开启的档位成立（Debug、ReleaseSafe）；safety 关闭的两档（ReleaseFast、ReleaseSmall）会编译掉该用例验证的安全检查，生成器将整个用例移出 plan（不编译、不运行），plan 头行与矩阵摘要都会列出被排除的用例，total 相应减少且有明确记录。注解毒必须为整行注释、取值闭集，拼写错误或重复即 fail-fast；判定维度是 safety，因此 ReleaseSafe 仍运行。gate `mode-scope` 对每个带注解的用例双向对账：Debug 必须 `PASS`，`-OReleaseFast` 必须编译通过并 `RUNFAIL`；条件不再成立时删除注解，不保留不断增长的排除表。`tests-reject/`、`tests-bug/`、`tests-probe/` 不得使用该注解，因为没有任何消费者会读取它。

## 5. 提交与共享工作区

- 每轮收口：同步 `tests-bug/README.md`，全量矩阵通过后执行 commit 与 `git push origin master`。收口状态（HEAD、矩阵数、在账清单、下一步坐标）写入提交信息；不另写纯交接文件，因为 git 提交已经保存过程，交接文件会成为会过期的第二份记录。机制级确认的结论写入拥有它的现行文档（spec、台账、源码注释）；讨论档按 `docs/naming.md` §8 同步更新。取证原件与过程测量值保留在 git 历史中，不另设归档目录。
- **提交信息的引号与转义**：多段消息使用 heredoc 传给 `git commit -F -`，不要在双引号中拼 `-m`：消息中的反引号、`"`、`$` 会被 shell 解释，需要反复转义。单引号 `-m '...'` 只适合不含撇号的单行；有撇号或换行时使用 heredoc：

  ```bash
  git commit -F - <<'MSG'
  fix(scope): subject

  Body keeps `backticks`, "quotes", $vars and apostrophes literally.
  MSG
  ```

- **`git commit --only` 与重命名**：`--only` 只提交点名路径的差异。`git mv A B` 在索引中表现为“新增 B + 删除 A”，只点名 B 会产生“新增 B、A 仍存在”的半完成提交；重命名提交必须同时点名新旧两个路径。
- **回退纪律**：`git checkout -- <path>` 只能回退已提交的树；未提交的改动使用反向编辑恢复。回退故障注入前先确认落地代码已提交，否则会一并丢弃未提交改动。回退与丢弃在并行工作区中属于高危操作，规则与替代方式见 §5.1。

### 5.1 工作区可能同时有其他人

同一棵树可能被多个 agent 和人工会话同时编辑，它们的改动经常未提交。因此工作区里的一切不等于“我改的东西”。凡是作用于整个工作区的 git 命令都会销毁他人的在途工作：`reset --hard` 与 `checkout .` 抹掉已跟踪文件的改动，`clean` 删除未跟踪文件，`add -A` 与 `commit -a` 把他人的改动混入自己的提交。这些操作通常无法恢复：`git fsck` 只能找到尚未被 gc 的对象，执行 gc 后永久丢失。

提交前必须完成以下三步。

1. **逐条阅读 `git status --short`**，将每个条目归类为“自己的”或“他人的”。判断依据是本次会话实际写过的文件；不确定时按“他人的”处理。
2. **只点名自己修改的路径**：使用 `git add <path>...`，不得使用 `-A`、`.` 或 `-u`。提交后分别阅读 `git diff --cached --stat` 与 `git show --stat`，确认没有混入其他改动。
3. **文件内混有他人的 hunk 时不要整文件提交**：将干净版本（HEAD 加上只含自己改动的重新应用）暂存，他人的版本留在工作区；具体做法按 §5.3 的优先级选择。

以下操作会静默销毁未提交的工作，禁止使用：

| 禁止操作 | 原因 | 替代方式 |
|---|---|---|
| `git reset --hard` | 抹掉工作区所有已跟踪文件的未提交改动，包括他人的（未跟踪文件不受影响） | `git restore --staged <path>` 只撤销索引，不碰工作区；丢弃自己的改动用反向编辑。不要用 `git reset --soft` 代替：它会连暂存内容一起退回工作区 |
| `git checkout .`／`git checkout -- .` | 还原整个工作区的已跟踪文件（不影响未跟踪文件，但同样会丢失他人的改动） | 只点名单个文件，并确认其中没有他人的改动 |
| `git clean -fd`／`git clean -fdx` | 删除所有未跟踪文件，包括他人的新文件、探针与草稿 | 点名删除；先用 `-n` 查看清单 |
| 不带路径的 `git stash` | 收走整个工作区的已跟踪改动，他人下次编辑会误以为工作区干净 | `git stash push -- <path>...` 只收自己的改动 |
| `git commit -a` | 提交所有已跟踪文件的改动 | 点名路径；文件内混有他人 hunk 时按 §5.3 处理 |
| `git commit --amend`／`rebase`／`filter-branch` 改写已推送的提交 | 改写历史后他人的本地分支无法对齐 | 只改写尚未 push 的提交；先用 `git log origin/master..HEAD` 确认范围 |

**改写未推送提交是允许且推荐的**：提交中包含他人的改动，或提交信息中的数字与实测不符时，使用 `--amend` 或 `rebase` 比追加修补提交更清晰。前提是 `git log --oneline origin/master..HEAD` 列出的全部是自己的提交。**已经推送的提交一律不改写**，那属于他人的基线。

**他人工作丢失时必须立即告知**：发现自己的操作（或某个脚本）抹掉不属于自己的改动时，第一件事是告知用户丢失范围以及能否通过 `git fsck` 恢复，不要自行“重做一份差不多的”。重做出来的是自己的版本，无法代替他人的工作。

### 5.2 完成即提交

未提交改动只存在于工作区，而工作区共享且易失：他人的一次 `reset`、`checkout .`、`clean`，或脚本的 `rm -rf` 都会使其消失；`git fsck` 只能在没有 gc 时找回 blob，gc 后永久丢失。攒到最后统一提交会增加被他人操作连带清除的风险。

- **一个可独立验证的改动对应一个提交，落地即提交**。不要为了攒一个完整提交而把可运行改动留在工作区；后续改动继续追加提交，收口时用 `git rebase -i`（未 push）整理成适合阅读的历史。`rebase` 要求工作区干净：不带 `--autostash` 时会直接拒绝并保留工作区，带 `--autostash` 时会收走改动、重放提交再还原（包括他人的改动）。它不会销毁工作，但会把所有改动重新写回工作区；运行前仍需查看 `git status --short`，他人的改动可用 `git stash push -- <path>` 单独收走。
- **提交可以很小**：纯注释、一行文档修正或一条回归用例都可以独立提交。
- **只提交自己的改动**：见 §5.1。并行工作时，落地即提交还会把改动移入 git 对象库，使他人的 `reset --hard` 无法触及；提交本身就是备份。
- **验证未完成也可以提交**：未提交的半成品与他人操作一起丢失后更难恢复；有缺陷但已提交的改动至少可以追踪。提交信息中写明已验证的范围（运行了哪些套件、哪些未运行），不得声称全部通过。
- **提交前清理临时文件**：删除 `work/tmp/scratch/` 下的探针、`/tmp` 中的转储与对比脚本，或把需要保留的形状推进 `tests-probe/`。这些是会话中间态，不属于仓库资产。

### 5.3 文件内 hunk 混在一起时

同一文件内自己的改动与他人的改动相邻或交织时，按以下优先级处理：

1. **能等待时先等待**：`git stash push -- <自己的路径>` 收走自己的部分，等对方提交后 `git stash pop`。代价最小，最不易出错。
2. **按 hunk 分离**：用 `git diff <path>` 获取完整补丁，删除不属于自己的 hunk，重新生成干净版本，用 `git apply --cached` 只暂存自己的部分；工作区保留对方的完整版本。hunk 上下文行数可能变化，写入后需重新阅读 `git diff --cached`。
3. **同一行内混合**：无法按 hunk 分离，只能人工重建：把自己那一版写成“HEAD + 只含自己改动”的完整文件并暂存，把对方的版本还原到工作区。这一步最容易出错，完成后必须对照 `git diff --cached` 与 `git diff` 双向核对。

无论采用哪种方式，都不要为了省事把他人的改动一起提交：他人的改动没有经过自己的验证，其提交信息也不应由自己编写。

### 5.4 `git worktree`：隔离源码树，不隔离仓库

`git worktree add` 为工作区创建另一套完整树根（`PROJ_ROOT` 及其 `build/`、`work/cache/`、`work/log`、`work/tmp`），两套源码可以分别构建与运行矩阵而互不干扰。它适用于分支级或长期并行的源码树，不解决会话间共享工作区的问题。

git 的共享与隔离边界如下：

| 属于 | 内容 | 会话 A 的动作是否影响 B |
|---|---|---|
| 每个 worktree 独立 | 工作区文件、`index`、`HEAD`、`work/{cache,log,tmp}` | 不影响（`reset --hard`、`checkout .`、`clean` 只影响该树） |
| 整个仓库共享（common-dir） | 对象库、`refs/heads`、`refs/tags`、`refs/stash` | 会影响 |

关键点在于 `git stash` 写入 `refs/stash`，`git rebase` 与 `--amend` 修改共享 refs，它们都位于 common-dir。换 worktree 不会换仓库，§5.1 的禁止清单在 worktree 中照常适用。

两个直接后果：

- **同一分支不能同时 checkout 到两个 worktree**：`git worktree add <path> master` 在 `master` 已 checkout 时被拒绝。唯一绕法是 `--detach`，但 detached worktree 的提交进入无人跟踪的游离 HEAD，`refs/stash` 仍然共享，隔离收益消失，只剩换分支的便利。
- **隔离的前提是提交落地**：worktree 的隔离收益来自 §5.2 的“完成即提交”。已提交内容位于对象库，其他会话的 `reset`、`stash` 不会影响它；未提交改动即使换了 worktree，仍可能被无路径 `git stash` 收走。

**成本**：一个 checkout 的源码树约 288M；`build/` 约 901M、`work/cache/` 约 2.1G，且每棵新树各需一份，还要再执行一次 `build.sh --full`。只有在两个分支需要各自长期可构建时才值得创建 worktree；两个会话修改同一批文件时，worktree 无法提供帮助。

**根目录判定依赖 `.git` 存在**：普通克隆中 `.git` 是目录，worktree 中它是文本指针文件。`work/lib/dir.sh` 与 `work/lib/repo.py` 都只检查 `-e .git` 或 `exists()`，因此每棵 worktree 都会得到自己的 `PROJ_ROOT` 与 `work/` 树。新增代码的判据是 `.git` 存在，与它是否为目录无关；把“本仓”判定为“存在 `.git` 目录”会在 worktree 中静默指向错误树根。
