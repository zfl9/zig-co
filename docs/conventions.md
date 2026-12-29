# 工作规范（活文档 · 强制纪律）

> 违反即返工。Agent 照此直接执行，除方案选择、方向讨论外无需请示；必要时记档方便回溯。
>
> 本文与根目录 `AGENTS.md` 共同构成仓库规范：`AGENTS.md` 定义核心原则与入口，本文承载本仓的
> 具体纪律、契约与判据；具体契约以本文为准。
>
> 本文是**纪律与判据**，不是实现说明。

## 1. 文件收纳纪律（禁用 /tmp）

**禁止使用 /tmp 及项目目录之外的任何位置存放工作文件**（源码探针、
测试用例、取证脚本、日志、二进制产物——一律不许）。

所有文件必须落在项目目录内，按性质归位。**根目录就是上游 0.15.2 源码树**（fork 就地做增量），
所以本仓自己的东西只有三类落点：上游目录内的新文件、下面这些根条目、以及 `work/`。

| 位置 | 性质 | 版本控制 |
|---|---|---|
| `docs/` | 文档（含索引与权威层级：`docs/README.md`） | ✅ git |
| `tests/` | 转正正例（必须带严格断言：结果不对 `@panic`）；`tests/lib/` 只放用例共享的 import 模块（`batch.zig` 是批量根、`Heap.zig` 是泄露检查堆、`task.zig` 是任务清理、`assert.zig` 是 panic 断言、`counter.zig` 是跨文件迭代器 helper），不是用例 | ✅ git |
| `tests-reject/` | 期望编译期拒绝组（优雅拒绝，不得崩溃）；`tests-reject/lib/` 只放 helper，不是用例 | ✅ git |
| `tests-bug/` | 在账 bug 铁证（run-tests 不扫描；修复后转正并移除） | ✅ git |
| `tests-probe/` | 探针暂存区；产线外长期套件也可按 `<suite>/` 保留语料（`cross-targets/`、`coroutine-cost/`），入口是 `work/run-<suite>.sh`；`lib` 是指向 `../tests/lib` 的 symlink，让 probe 在模块根内 import 同一组 helper | ✅ git |
| `tests-shape/` | 形状矩阵（派生数据，生成器是 `work/shape-matrix.py`，由 `run-shape.sh` 驱动） | ❌ gitignore |
| `research/` | 研究材料：第三方源码摘录与文档快照（非文档、不作判据） | ✅ git |
| `work/` | 本仓入口与工具树：`build.sh`、`gates.sh`、`run-*.sh`（其中 `run-cross-targets.sh`、`run-coroutine-cost.sh` 是产线外套件的入口，语料在 `tests-probe/<name>/`）、`run.sh` 引擎；`gates/`（`gates.sh` 调的门，一门一文件）、`lib/`（被 source/import 的共享件，永不执行）、`source-ast/`（上游 AST 索引桥）、`instruments/`（只读仪器），根上是手跑工具；清单见 `work/README.md` | ✅ git |
| `work/tmp/` | 临时区：脚本与人工共用，顶层形状（`transient/`、`scratch/`、`locks/` 等）与保留规则见 §4.2 | ❌ gitignore |
| `work/log/` | 构建日志与运行目录（脚本自治落盘与裁剪；目录形状、软链与保留规则见 §4.1） | ❌ gitignore（.gitkeep 保留） |
| `work/cache/` | 编译器 cache 树：按**什么使它失效**分组；`{local,global}` 是手跑默认对，见 §1.1 | ❌ gitignore |
| `.git-upstream/` | 上游基线裸克隆（`work/fetch-upstream-baseline.sh` 可再生）；放在根上与 `.git` 对仗——两者都是拿来对照的仓库 | ❌ gitignore |
| （树根）`build/` | 编译器构建产物与自举链的中间件（产物 `build/stage3/bin/zig`） | ❌ 上游 `.gitignore` + fork 段 |
| （树根）`.zig-cache/` | 手跑命令的合法访客（`zig fmt`、`ast-check` 会建一个空的 `.zig-cache/tmp`）；**构建与测试的 cache 不许落在这里**——它们一律在 `work/cache/`（§1.1）。`o/`、`h/`、`z/` 下出现条目有两个生产者：① 脚本拉起的编译（两个 cache 变量没传到编译器）；② **编辑器/LSP 拉起的编译**（如 ZLS 的 build-on-save 用默认 cache 目录、cwd 就是树根）。树本身分不出生产者，所以门与 `build.sh` 都不判它——存在不是证据；脚本侧漏传由 `work-tree` 门的静态检查兜（脚本必须点名自己的 cache 角色，§1.1）。要消掉这份噪音就把 `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 给它或关掉该功能，别追脚本 | ❌ 上游 `.gitignore` + fork 段 |

**顶层与上游逐条对应**——`src/ lib/ test/ doc/ tools/ ci/ cmake/ stage1/ build.zig build.zig.zon
CMakeLists.txt bootstrap.c LICENSE .mailmap .gitattributes` 全是上游条目，就地修改。同名冲突只有一条规则：

1. **让位**：上游条目与本仓同名时，**本仓占原名，上游原件加 `-upstream` 后缀**（`.github/` ← 本仓，
   `.github-upstream/` ← 上游原样；`README.md` ← 本仓，`README-upstream.md` ← 上游原样）。后缀名是
   `-upstream`，不是 `_` 也不是 `.`，更不是 `origin`：`origin` 在 git 里指本仓自己，方向正好相反；
   `_` 已经是 locale 后缀的位置（社区惯例 `README_<locale>.md`）；`.` 在本仓是扩展名分隔符。内容不改，`git diff` 必须是纯 rename（R100）。
2. **例外**：`.gitignore` 不能让位——git 只读根 `.gitignore`。它是上游 18 条中**唯一发生内容追加**的
   （上游原 22 行逐字不动，其后接 fork 段）。
3. **派生件**：上游基线克隆是本地派生副本、不是让位，落根 `.git-upstream/`（gitignore，与 `.git` 同级）。

判据由 `work/gates/check-repo-layout.py` 守（挂在 `work/gates.sh`）：每个 `*-upstream` 副本与基线
**逐字节、逐 mode** 相等；没有名字对不上上游的孤儿副本；`.gitignore` 以上游字节为前缀；
`work/zig-src/` 下无 tracked 文件；基线克隆不在场时 fail-closed（rc=2，不静默变绿）。
“上游条目就地修改”（代码面）不归它管：那是 `fork-divergence.md` 的账。

- 编译用例的 cache 一律用项目内路径：缓存变量由 `lib/dir.sh` 的 `zig_co_use_cache` 导出（见 §1.1 与 §2.3），
  `femit-bin` 同理落 `work/tmp` 或运行目录。
- `work/build.sh` / `run-*.sh` 的 TMPDIR 统一为 **`work/tmp/transient/`**，2h TTL 只作用于
  该子目录。
- 运行目录、锁、日志保留与 `work/tmp` 的顶层形状见 §4.1／§4.2；这里只管“东西放哪”。

### 1.1 缓存树（`work/cache/`）

**一个目录 = 一个失效事件**，而不是一条代码路径。分组依据是什么会使之失效，而不是谁去读它：

| 组 | 目录 | 预算 | 谁写 | 何时整删 |
|---|---|---|---|---|
| `local` | `work/cache/local/` | 1024M | **手跑命令**（`./zig ast-check`、一次性 `build-exe` 等） | 超预算 |
| `global` | `work/cache/global/` | 1024M | 所有 stage3 消费者 | 编译器内容变化（`run.sh` 的版本戳）、超预算 |
| `build` | `work/cache/build/{local,global}/` | 1024M | `build.sh`（zig1 → zig2 → stage3） | `build.sh --full`、超预算 |
| `tests` | `work/cache/tests/local/` | 128M | `run-*.sh` 引擎 | 编译器变化、超预算 |
| `unit` | `work/cache/unit/local/` | 768M | `run-unit.sh` | 源码变化、超预算 |
| `gates` | `work/cache/gates/<gate>/{local,global}/` | 384M | 会 spawn 编译器的门 | `gates.sh` 开跑前、超预算 |
| `cross` | `work/cache/cross/{local,global}/` | 128M | 交叉矩阵 | 超预算 |
| `probes` | `work/cache/probes/local/` | 128M | 协程成本探针 | 超预算 |
| `source-ast` | `work/cache/source-ast/{local,global}/` | 256M | AST 索引桥（本树构建的 stage3） | 超预算 |

- **默认对只给手跑**：`work/cache/{local,global}` 是整棵树里唯一不表示角色的两个目录——手跑命令的 local
  条目落 `local`，global 条目复用共享的 `global`。脚本必须点名自己的角色组（`zig_co_use_cache tests/local`
  这类），这在卫生门里是**静态检查**：脚本引用默认对即红。理由不是洁癖——两个消费者共用一个 cache 会让
  "脏缓存"重新变成假绿/假红的来源，而下面的清理事件都是按角色绑定的。
- **一个编译代一个 global**：stage3 的消费者共享 `global`（它们编译的确实是同一批产物：compiler_rt、C 头文件），
  自举链与 AST 索引桥各有一份。自举链的那份理由是版本串相同而产物不同代；AST 桥的那份理由是**所有权**：
  它跑在本树构建的编译器上、报同一个版本串，但它的条目（工具自身的目标文件与依赖）与 stage3 的工作集
  不相干，而裁剪与清空都是**按组整删**——两者共用一个目录，任一方的预算裁定与换代清空就会掷掉对方的
  全部条目。内容寻址不会因此出错，代价只是每次都要冷启动。
- **local 按消费者各一份**：它们的清理事件不同，且每次都是整删（见下）。
- **预算取该组一次冷构建实测 ×2 并向上取整**（推导在 `dir.sh` 的注释里）；默认对例外：它没有 owner、
  工作集又小，两个目录共用 1024M 这一个宽上限——排查途中被清掉比多留一点更糟。预算是跑飞护栏，
  不是工作上限：低于工作集就会几乎每次运行都清，比不清更差。`tests` 偏小是因为显式 `femit-bin`
  让单次编译不走对象缓存（上游行为），该组只装依赖的 ZIR。
  **`ZIG_CO_CACHE_KEEP=1` 是一次运行的逃生口**，不是调参手段。
- **清理一律整删，且只在开工前**：manifest 里没有“对象名 → 引用它的 manifest”的稳定映射，删单条会留下悬垂引用；
  在编译途中抽走目录不是冷启动而是崩溃。
- **一次运行只裁一次，由所有者做**：`gates.sh` 用 `zig_co_trim_all` 把整棵树裁一遍并打上
  `ZIG_CO_CACHE_TRIMMED`，它的所有子进程（包括嵌套跑的引擎与门）看到该标记就不再裁。没有这条，
  一个门会在兄弟门已经开工后才清空共享组——它把对方正在写的目录删了，而对方只是“变慢”。
- **每组 cache 一把 `flock`**：`zig_co_cache_lock` 在 `work/tmp/locks/<group>.lock` 上取独占锁；
  `zig_co_use_cache` 在导出路径前自动锁 local/global 两组，`zig_co_trim_all` 锁全部组。顶层入口
  先拿锁再清/裁/编译；嵌套进程通过 `ZIG_CO_CACHE_LOCKED_GROUPS` 继承，不再重复加锁，请求父进程
  没持有的组直接报错。冲突默认打印组名并等待，`ZIG_CO_CACHE_LOCK_WAIT=0` 改为立即失败。锁文件在
  `work/tmp` 而不是 `work/cache`，所以整组 `rm -rf` 不会删掉别人正持有的锁；`flock` 在进程退出
  （包括被 kill）时自动释放。`gates.sh` 因 `zig_co_trim_all` 持有全组锁，门的池内子进程共享它，
  池的并发不变。
- **缓存不是档案**：要留证的读数写进 `docs/`，不靠 cache。

## 2. 构建与测试：一律走自治脚本（禁止手动重定向）

```bash
./work/build.sh                   # 构建 stage3；自动判定全量/增量（~2-5m 增量，日志自治）
./work/build.sh --full            # 强制 cmake 全量（bootstrap 链变更时）
./work/run-tests.sh [kw...]       # tests/ 全量矩阵（恒走 LLVM；并发默认半核，2..16）
./work/run-reject.sh [kw...]      # tests-reject/ 期望拒绝组（reverse 模式）
./work/gates.sh                   # 结构门全跑（默认并行 -j3；读 work/log/run-reject 的 transcript）
./work/gates.sh --list            # 列出全部门名（声明顺序；数量以 grep -cE '^[[:space:]]*gate ' work/gates.sh 为准）
./work/gates.sh --preflight       # build 前的源码门反馈档（build.sh 自动调用，红门直接停构建）
./work/gates.sh --list --preflight         # 列出 preflight 成员
./work/gates.sh --only layout,zir-lockstep   # 只跑这几道（迭代单个门时用）
./work/run-tests.sh anytype       # 关键字过滤（用例名子串匹配）
```

- **编辑后两步**：`git diff` 自审（确认代码逻辑 OK）→ 再 build。build 自己先跑
  `./work/gates.sh --preflight`（fmt/ast/tidy 与源码门）：红门直接停住，不会给出假 `BUILD OK`。
  **不要在 build 前手跑 `./zig fmt --check` 或 `./zig ast-check`**：`format` 与 `ast` 已经是 preflight
  的门，手工重复不产生新证据；`ast-check` 只在 §2.2 点名的单步取证场景里用。首次构建没有 stage3、
  或树上的 stage3 是更早 fork 代的产物时跳过（后者的源码门会全部卡在 AST 桥的版本守卫上，在那里
  拒绝构建就拒绝了产生可用编译器的那条命令），构建后仍要跑全量门。
  例外用 `./work/build.sh --no-preflight`（或 `ZIG_CO_NO_PREFLIGHT=1`）跳过整份 preflight，全量门不受影响
  （`format`／`ast` 在那里照跑）。
  批量标识符重命名走 `work/rename-identifiers.py`，见 §2.2。
- **`work/run-<suite>.sh` 是该套件的入口，证据落在 `work/log/run-<suite>-<stamp>/`**——这是文件名的
  承诺，与用哪个引擎无关。`run.sh` 是引擎本身，不属于这一族（直接调用会报错退出）。
  `run-tests` 在 exec 引擎前加一步（调 Python 生成批量根与 plan）；`run-reject`／`run-probe`／`run-bug`
  仍是薄壳（声明套件与模式后 exec 引擎）；`run-shape` 在引擎前后各加一步（`gen` 派生语料、
  `report` 读回结论）；`run-unit` 不由引擎驱动
  （`zig build test-unit`，用法 `[filter]`，没有 `-jN` 与 keyword），只共享运行目录、锁、缓存与裁剪。
  薄壳统一 CLI（`[-jN] [keyword...]`）、verdict 词表与 summary 格式。默认并发是**半核（2..16）**，
  因为每个 stage3 编译自己已经开线程；`-jN` 只在确需改变并发度时用。
- **门与矩阵是两条命令、两种口径**：`gates.sh` 并行跑（默认 `nproc/4` 且不超过 4；各门自己的编译也并行），
  每门一行 `pass/red <名字> <耗时>`、红门附全文，日志落
  `work/log/run-gates-<stamp>/gate-<name>.log`。默认并发是实测值而非猜测：12 核上 `-j3`、20 核上 `-j4`
  既快又不丢判决，再宽只会让各门互相拖慢。**少跑只有三种显式点名，都不是默认**：`--only` 点单门，`--quick` 跑固定的低成本子集，
  `--preflight` 跑 build 前的反馈子集（判据见下面「结构门是另一条命令」条）——一道从不在关闸时跑的门等于不存在。
- 脚本自治落盘 `work/log/` 并在退出时展示摘要——**判成败只认摘要**（`BUILD OK` /
  `==== <suite> summary ====` 的六词 verdict）。不要再 `| grep`、`> file` 手动重定向，也不要
  管进 `head/grep` 取开头或片段当结论：那会丢错误摘要行。输出很长时（`run-tests` / `run-reject` /
  `run-probe` / `run-bug` / `run-unit` / `work/gates/sweep.sh`），**允许并建议 `| tail -N`** 收窄 agent 上下文，但 N 必须
  覆盖整个摘要块（至少 8 行）；管道会吃掉退出码——`$?` 只是管道**最后一个命令**（通常是 `tail`）
  的状态，`cmd | tail -3; echo $?` 报的是 `tail` 的 0，不是被判命令的（要读被判命令用
  `${PIPESTATUS[0]}`，或根本不在带管道的命令里取 rc）⇒ 判定仍只读尾部摘要，失败细节到
  `work/log/` 的逐例证据里读。`tail` 是唯一允许的输出收窄方式。
  `work/gates/sweep.sh` 也是这类长输出入口：它尾部固定给出 `sweep: pass=... fail=... skip=... (total=...)`、
  失败时的 `SWEEP FAILED: <用例名...>` 与 `sweep log: <路径>`；逐例输出落同目录的 `case-<name>.log`，
  不必为了找哪个牙齿红了就重跑整轮。
- **一次 bash 调用只做一种任务**：`build` / `run-*` / `ast-check` / `git` / 文件操作**不得串联或并联**
  在同一条命令里。理由：① 各类动作判定口径不同（构建看 rc + `BUILD OK`，矩阵看六词 verdict，
  检查看自身输出），混在一起无法逐项判读；② **管道会吃掉退出码**，`&&` 守卫**静默失效**。
  `| tail -N` 是唯一允许的输出收窄方式（见上）；它不能把多个任务串成一条命令，判定也不看它后面的 rc。
- **默认前台阻塞运行**：`./work/build.sh`、`./work/run-*.sh` 就直接跑，等它返回。**不要** `nohup ... &`
  后轮询，也**不要**在命令里套 `timeout N ./work/...`——外层超时会把脚本自杀在半路，
  `BUILD OK` / `==== <suite> summary ====` 这些**唯一判据**随之中断，剩下的只有半截日志。
  超时预算交给调用方：agent 侧用工具的 timeout 参数，人工侧看终端。
  脚本内部已有各自的时间预算（§4.3 的 `*_TIMEOUT`；全量构建另有时限），不需要第二层。
- 后台运行只在**调用方没有超时控制**时才用（人盯终端时的长构建）：`nohup ./work/build.sh > /dev/null 2>&1 &`，
  轮询 `work/log/build.pid`（单入口单 pid，模式写在日志首行）。这是备选姿势，不是默认姿势。
- 判定语义（统一六词，绿集随 MODE 变化）：`PASS` 编译+运行成功；`REJECT` 编译期优雅拒绝；
  `COMPILED` reverse 模式下不该编过却编过；`RUNFAIL` 运行失败/运行超时/无 verdict；
  `TIMEOUT` 编译超时；`CRASH` 编译器崩溃（128+signal，含 OOM killer 的 SIGKILL；0 容忍）。
  forward（tests/probe/bug）绿=PASS；reverse（tests-reject）绿=REJECT。
  收尾有会计不变量：各桶之和 == total 且 `other==0`，
  否则报 `SUITE-ACCOUNTING-ERROR` 并 exit 1。
- **结构门是另一条命令，另有自己的判决词**（`./work/gates.sh`）：`pass` 跑了并接受这棵树；
  `red` 跑了并拒绝（各门自己印原因，汇总行后列出名字）；`skip` 跑不了（只有读 reject transcript 的
  `annot`／`dup`／`z-unlowered` 会：缺 transcript 时）。退出码 **0 全绿 / 1 有 red / 2 无 red 但有 skip**（无法认证）。
  汇总行：`pass=N red=N skip=N (total=N)`；会计不变量是“每个 `gate` 行要么跑了要么被 skip”，
  不成立即 `GATES-ACCOUNTING-ERROR`。**矩阵的 0 与门的 0 是两件事**，报水线必须分别写。
  `./work/gates.sh --quick` 只跑低成本的源码形状档（成员由 `--list --quick` 给出，汇总多一行
  `profile: quick`），用于同一主题的迭代反馈。`./work/gates.sh --preflight` 只跑源码改动能改红、
  且修完要 rebuild 才有意义的门（成员由 `--list --preflight` 给出，汇总多一行 `profile: preflight`），
  由 `build.sh` 在编译前调用；测试语料覆盖、AST 桥自身与工作树门仍留在默认全量里。
  默认全量仍是收口/里程碑判据。改 gate 自身、profile 成员、核心 lowering 或上游合并时，收口必须跑默认全量，
  两个 profile 都不能代替。
- **矩阵规模按改动面匹配**：纯注释/单用例改动（含新增/修改用例文件）用 keyword 过滤子集即可
  （如 `./work/run-tests.sh <kw>`）；**全量矩阵只留给编译器源码（`src/`、`lib/std/`）改动收口 / 里程碑**；
  **“想拿一个新的总数报数”不是理由**——报数口径 = **上一轮全量 + 本轮 keyword 子集**。
- **批量 unit 的编译面是 unit，不是 case**：`run-tests.sh` 把同一 `ZContext` 契约的用例编成一个
  unit；keyword 只筛运行，**不改编译面**——同 unit 任一 case 编译失败会报给被选中的 case。要逐例编译 /
  隔离排障用 `ZIG_CO_NO_BATCH=1`（生成器改出逐例 plan，分类与 mode-scope 规则仍是同一套）。
  **它不是第二遍水线**（用户裁定 2026-11-09）：全量矩阵只跑批量这一遍，plan+batch 的加速就是
  为了让全量只付一次编译；该变量只留给逐例日志仪器
  （frame-bytes／corpus-footprint／loop-census）与 keyword 隔离排障。编译预算按 unit 计
  （`ZIG_CO_RUN_COMPILE_TIMEOUT`，默认按优化档推导：Debug 60s，三档 Release 120s），不是按 case；运行预算仍按 case。
- **迭代途中抽样，收口时一次全量**：同一个主题的多步改动（即使动的是 `src/`）不必每步跑全量——
  中途形状是没人会引用的中间态，而全量是水线的测量，不是进度条；跑法按“受影响的关键词族”抽样
  （如改失败分类走 `run-tests.sh zcall spawn`、改 resume 路径走 `run-tests.sh resume`），
  并在**主题收口 / 交接 / 阶段判据**处跑**一次**全量，用那一次的读数报水。中途自己也要判断
  “这次改动到底能不能被抽样看见”：改的是抽样覆盖不到的语料面时，抽样的绿不算证据。
- **模式频率**：日常验证**只跑 Debug**；`-OReleaseFast` 与 `-OReleaseSmall`
  **只在里程碑跑**——并入主干、大切片落地、最终评估前。
  * **唯一例外**：改动若触及**已知“只有 Release* 才现形”的危险类**（悬垂指针 / 生命周期 /
    未定义行为 / 类型解析延迟 / `Air.Inst.Data` 读写面），仍随改动落地就补一次对应模式——
    这类问题 Debug 恒看不见，攒到里程碑只会把定位成本推高。
  * **报数口径**：报水线时必须**写明跑了哪个模式**；未跑的模式**不隐含通过**。

### 2.1 编译源码内单测

- 入口：**`./work/run-unit.sh [filter]`** —— 跑到的是 `src/**`、`lib/std/**` 里的 `test` 块
  （只跑关心的用例用 `-Dtest-filter=<子串>`）。
- **何时必跑**：凡改动编译器源码（`src/`、`lib/std/`）—— 与“全量语料的唯一正当理由”同策；
  **不进 `gates.sh` 关闸**（单测只在源码改动时才有意义，避免拉长关闸）。
- **作用域铁律**：lowering pass（`src/z_lowering.zig` + `src/z_lowering/`）里的 `test` 块必须写在文件根作用域，不能塞进 `struct`／`union` 等嵌套容器。门面 test 块创建的是模块的根类型，嵌套容器未必被分析，测试会静默掉出 `test-unit` 而没有任何用例变红。`test-scope` 门按 source-ast 的 owner 事实判红；`test-registration` 只管模块 import，两者缺一不可。
- **单测的定位（与语料互补，不是替代）**：语料只能回答“**运行结果对不对**” —— 它看不见“**layering 决定对不对**”
  （用例可以照旧绿，而结构已静默 UB）；单测拿来钉：**纯逻辑 + 边界形状**（空组 / rank 不回退 /
  “哪些指令算写者”）。反之，AIR 遍历 / 发射 / 运行期语义仍归语料管。

### 2.2 脚本复用纪律（禁止重复造轮子）

**禁止自造新 run 脚本/矩阵脚本**；禁止手动拼 `./zig build-exe ...` 跑探针。
现有设施覆盖构建、矩阵、门、单测与探针；重复造轮子 = 维护负担 + 判定口径漂移。
下表的门类工具都挂在 `gates.sh`，不再逐行注明：

| 需求 | 唯一正确工具 |
|---|---|
| 构建编译器 | `./work/build.sh`（自动全量/增量；日志自治落盘） |
| **问 `*.zig` 源码的结构问题**（哪个函数／哪条 switch／哪个循环／哪个容器／某个 token 在哪、某段表达式是什么形状） | **`work/source-ast/`**：`zig_source_ast_client.load_file`／`load_files`／`SourceText`／`find_container`／`fields_for_container`／`members_for_container`／`declarations`，以及在其上的 `air_facts.py`／`expression_facts.py`。**禁止**行窗口、正则边界、手写 brace 计数器、`splitlines()` 后按缩进猜作用域 |
| 问“这次调用的某个实参是什么”（格式串、消息字面量、参数表边界） | `token_facts` 里的 `call` 事实：`parts` 是实参 span，`arg_literals` 与之一一对应并给出该实参的字符串字面量 run（`complete` 区分"整段就是字面量"与"`++` 前的头部"）。**禁止**用"从这里往后 N 行"的窗口定调用边界 |
| 问“这段文本去掉注释后说什么” | `work/lib/strip_comments.py`（保字节长度，行号可直出）；**不是**结构问题的答案 |
| 问某个函数／某个文件的规模与形状（函数体行数、注释占比、switch 臂占多少行、if／循环／switch 的分支嵌套、重复调用） | `python3 work/instruments/source-metrics.py [FILE...]`：函数体、switch 臂、循环体、`if` 两支与 switch 臂目标的 span 来自 `source-ast/`，注释/空白拆分来自 `lib/strip_comments.py`；**禁止**用 `wc -l` 或在缩进上猜函数体边界与嵌套深度当读数 |
| 问某次 pre-opt IR 里帧字段／alloca 的 load 与 reader 数（container、alloc 等没有放置事件读写回 load 的来源） | `python3 work/instruments/slot-load-census.py [RUN_DIR] [--case SUBSTR] [--top N] [--all]`：按 `frame[N]`／`alloca` 解析直接 load、非 debug use 与 store；cast/GEP 跟随，其余指针形状报 `other`；只读，不改编译器，也不替代逐例门 |
| 问某个模块的入口／内部目录边界（`foo.zig` 与 `foo/*.zig` 谁能 import 谁） | `python3 work/gates/check-import-boundaries.py`：门面与内部文件从树和上游基线推导，import 路径从 `source-ast/` 的 `call` 事实读取；**禁止**手写文件名白名单或用正则猜 import 边界 |
| 问某条 `pub` 声明是否被别的文件使用（模块导出面是否最小） | 门 `pub-visibility`（`python3 work/gates/check-pub-visibility.py`）判红；要动手就用 `python3 work/audit-pub-visibility.py [--apply] [-v]`。声明与引用都来自 `source-ast` 的事实（只有成员/被调名算引用，注释与声明头不算），判定一侧保守：receiver 是函数内局部绑定时留 `pub`（实例上调用的方法、局部类型别名/`comptime` 类型参数上的成员读），namespace 级 `const`/`var`（文件根或容器内，静态存储）的声明类型无法解析时也按名字保留；声明类型能解析时（注解，或推断声明的 initializer）调用同静态函数一样严格解析到该容器成员（值接收者的成员读是字段访问，不算声明引用）。静态函数、容器与 `const`/`var` 在任意嵌套深度都必须是解析到该声明的 `NS.name`（解析会跟踪别名，含 builder 的 `return struct` 命名空间；容器能否离开文件按公开签名、字段与根别名推导，并沿根别名追到它调用的类型构造器，所以私有泛型工厂的 `return struct` 也算可达）；decl literal 调用 `.name(args...)`（§7.6）的期望类型不在表达式事实里，空的接收者 call fact 对已暴露容器上的同名静态函数保留 `pub`，非调用的 `.name` 字面量不产生证据。红行表示门未找到显式引用；按 §7.2 的真实外部命名需求判定：需要外部显式命名的声明保留 `pub` 并修工具盲区，无需外部命名的声明才去 `pub`，不得用显式类型标注制造引用证据；函数、容器、文件根与容器内的 `const`/`var` 都从声明 span 读（桥发布成员的 `kind` 与 owner），文件根 `pub const Foo = @This();` 别名单独按 span 拦 |
| 问某个文件根声明（`const`／`var`／`fn`／import）是否已无代码引用 | `python3 work/tidy-zig-layout.py --unused-decls`（门 `unused-decls`）：Zig 没有包级私有，私有声明只能被本文件引用，所以 helper、数据表与 import 是同一条规则；引用取自 token 扫描（注释与字符串不算），并对“只被另一个死声明引用”迭代到不动点；`extern` 照常判（它只声明“符号在别处定义”，不赋予任何可见性——`extern fn f` 与 `fn f` 一样是文件私有的，除非本文件自己调它）；`export` 豁免但不是因为可见性，而是因为它的消费者是链接器，“本文件没有名字引用它”不构成未使用的证据；这与 `pub-visibility` 的判据是两个问题：那边不豁免 `export`，一个没有别的文件叫过的 `pub export fn` 在那里会被报为多余的 `pub`（去掉 `pub` 后符号照旧导出）；发现即退出 1 |
| 问某条声明是否还用 typed literal 写（`var layout = Storage{};` 而非 `var layout: Storage = .{};`） | `python3 work/tidy-zig-layout.py --literal-check` 逐条报出并退出 1，动手用 `--literal-types --apply`。声明与字面量都来自 `source-ast` 的 `initializers` 事实（`type_span`／`brace_span`／`annotation_span`／`inferred_length`／`anonymous_type`），**禁止**用正则找 `Foo{`；四条边界靠事实判：`[_]T` 的推断长度不能进标注、就地声明的容器类型无名可搬、标注与字面量类型不一致不是同一个 coercion、类型与花括号之间有注释（改写会删掉那个区间） |
| 问内部模块的单测是否仍会被 `test-unit` 注册 | 门 `test-registration`（`python3 work/gates/check-test-registration.py`）：内部文件集从目录推导，注册面从门面 `test` 块的 `@import` call 事实读取；少一个 import 就是该模块的测试静默掉出套件，必须红 |
| 问 lowering pass 源码里的 `test` 是否都写在文件根作用域 | 门 `test-scope`（`python3 work/gates/check-test-scopes.py`）：每条 test 的 owner 来自 `source-ast` 的 `test_declarations`（`null` 即文件根），并与 `root_declarations` 的 test 视图对账；嵌套即红。`test-registration` 管模块 import，本门管声明作用域，不能互相替代 |
| 问合并源集（`lowering_sources`）里的 span 是否都是绝对偏移 | 门 `source-set-rebase`（`python3 work/gates/check-source-set-rebase.py`）：逐实体验证合并记录里的每个 `{start,end}` 等于“文件内 span + 该文件偏移”。**span 字段从桥的输出推导，不是一份键名清单**——清单漏一个字段就把一个事实静默留成文件内偏移，而读者仍按绝对偏移解释（`first_param_type_span` 随 schema 10 加入后就这样错了 458 处，只因恰好没有消费者读它而未被发现） |
| tests/ 全量矩阵 | `./work/run-tests.sh [kw...]`（内部先跑 `gen-case-batches.py` 生成批量根与 plan） |
| tests/ 批量根生成/分类检查 | `python3 work/gen-case-batches.py --check`（覆盖、去重、确定性；`--plan`/`--gc` 供手工排查） |
| tests-reject/ 期望拒绝矩阵 | `./work/run-reject.sh [kw...]` |
| 问发布档／剥离符号下的 lowering 是否仍过发射后自检（Debug 矩阵看不见的形状） | 门 `release-lowering`（`./work/gates/check-release-lowering.sh`）：`-fstrip`（`Sema` 不发 `dbg_stmt`）与 `-OReleaseFast`（关安全检查，穷尽 switch 的 else 体为空）各编一遍钉住的形状；编译器指纹与源码不符即红 |
| 结构门全跑（源码形状 / 文档锚点 / 锁步 / 构建配置 / workspace 树 / 跑用例的门） | `./work/gates.sh [logdir]`（缺 reject transcript 时退 2 并标 SKIP；`--list` 看全集） |
| 守卫覆盖清点（“有守卫无钉子”） | `./work/gates/check-guard-coverage.py [-v]` |
| 拒绝注解与实际首错对账（`// error:`／`// note:` 漂移检测） | `./work/gates/check-reject-annotations.py [-v] [logdir]`（`gates.sh` 自动附带调用，读 `work/log/run-reject`；transcript 里的用例已不存在（改名后未重跑）即 `NOFILE` 红，不再当“检查了 0 例也是绿”） |
| 失败原点的日志与返回值同源（规则见 `failure-handling.md`） | `./work/gates/check-failure-origins.py`（门 `failure-origins`） |
| 日志事件/字段 schema（事件名 kebab-case、字段 snake_case、失败记录用 `failure:`/`spawn-refusal:`、无 `getenv`/`ZIG_CO_*` 调试开关） | `./work/gates/check-log-schema.py`（门 `log-schema`） |
| cache 组锁（互斥、释放后重取、嵌套只继承父锁） | `./work/gates/check-cache-lock.sh`（门 `cache-lock`） |
| tests-probe/ 探针矩阵（六态） | `./work/run-probe.sh [kw...]` |
| tests-bug/ 在账 bug 矩阵 | `./work/run-bug.sh [kw...]` |
| 标识符批量重命名（大规模改名） | `./work/rename-identifiers.py --file F --map old=new[,old=new...]`（词边界＋双向字节等价证明＋原子写），全部改完后跑 `--verify-sweep old[,old...] [--except PREFIX]` 断言旧名已从全仓消失（**禁止** `sed -i`／随手脚本替换） |
| 文件收纳 | 按 §1 表：tests*/ 与 work/tmp、work/log 各司其职 |

**源码结构必须走索引桥，不是品味问题。** 行窗口与手写词法在 Zig 上有三类必然出错的形状，都与“这行看起来像代码”有关：

1. **注释与字符串里的 `{` `}`**。拆分前的单文件 pass（2026-11-18 读数）有 157 行的字符串字面量含花括号（`log.debug("failure: {s}", ...)` 这类格式串），
   写出 `depth += line.count("{") - line.count("}")` 的函数作用域计算会在这里静默偏移，而偏移后的窗口仍然“看起来合理”。
   `lib/std/zig/Zir.zig` 的 `Data` union 文档里就有带 `}` 的说明，手写 `braced_block` 读到它就把 union 截成 0 个字段。
2. **缩进不表示作用域**。拆分前的单文件 pass（2026-11-18 读数）有 365 个 `fn`，其中 198 个是缩进的方法；`genBody` 在 `llvm.zig` 里也是方法。
   任何“列 0 才是函数”的正则都看不见这 198 个；任何“同缩进就是下一个声明”的规则都会把方法体的边界划到下一个 `fn` 的行号上。
   实测：一条列 0 规则把 52 个 `AirView.of` 捕获中的 18 个归到了外层自由函数而非真正持有它的方法；不同缩进的相邻声明使 `genBody` 的窗口多算了 10 行。
3. **关键字与子句**。`fn f() !u32` 的 `!` 被解析器在解析返回类型前吃掉，`fn_body_end` 式的行扫描无法把它补回，
   而错一个 `!` 就把每个“推断错误集”的 spawn 报成类型不匹配。`zfn` 与 `fn` 共用同一个 AST 节点（关键字在 `main_token` 上），
   按名字或按体内容推断都会把普通函数误当 zfn。

窗口还有一个伪装：它读起来像"扫描范围"，写下来是"扫描上限"，而失效时**报的是内容错误**。
`check-source-parsing.py` 禁止用 `range(start, start + N)` 定调用的边界：窗口会把相邻调用的实参算进当前调用，
报出来的是字段名对不上，而不是"扫描没走到"。边界应是**结构事实**（调用自己的 `span`），
不是某个当时够用的数字。该门的行窗口模式只认 `.py`，`.sh` 仍然要靠审阅发现。

第四类形状是**调用的边界**。用"从这行往后 N 行、遇到 `);` 停"来定一个调用的范围，会把相邻调用的实参算进当前调用：
lowering pass 的 `.emittedBody(.exit_pair, "native_ret={d}", .{...})`（现位于 `src/z_lowering/FailureChannel.zig`）以 `});` 收尾而不是 `);`，
窗口于是一路吃到下面两个调用，把 53 处 helper 格式串读成 62 处。多出来的都是重复键，所以字段词表检查
看不出差别——但一个只在**下一个**调用里出现的键会被这里当成已打印而放行。

所以判据是**结构问题看 AST，文本问题看文本**：

- 结构问题（“哪段范围”、“属于哪个函数 / 容器 / switch 臂”）——桥给 span，不自己算。
- 真正只需要词法的问题（“这行注释里说了什么” 、“拍平字符串字面量前这段文本长什么样”）——`lib/strip_comments.py`，
  它保字节长度，所以行号能直出；**但它不是结构信息的替代品**。
- 非 `*.zig` 的输入（`.ll` IR、`*.log` 运行日志、`manifest.tsv`）——桥不管，按各工具自己的格式解析，这是合理的例外。
- 扫全体源文件的文档引用／spec 编号——只需要行文本，不需要结构，允许直接读行。

桥的 span 是**字节偏移**（`std.zig.Ast` 的 tokenStart 就是字节），不是字符串下标。含非 ASCII 的文件里两者不同，
且错位后的切片仍然能切出“看起来像代码”的文本（实测：拆分前的单文件 pass 有 27 个非 ASCII 字节，首个在文档注释的 em dash 上，
之后的 475 个 token fact 用 `str` 切片全部偏位）。所以：**永远用 `SourceText.slice`／`SourceText.collapsed` 取 span 文本，
不要拿 `read_text()` 的结果去切 span**；要按字面量定位偏移用 `SourceText.index`。桥公布 `span_unit: "byte"`，
客户端拿不到它就拒跑，所以单位不会靠猜。

- 探针/用例一律进 `tests-probe/`（git 跟踪），禁止放 `work/tmp/` 后手拼命令行循环。
  **scratch 不随 git 走**：只留在 `work/tmp/` 的形状，换机器或换会话就没了 ⇒ 任何还想留着复现或
  转正的形状，落笔当时就进 `tests-probe/`（哪怕先 staged、无断言）。
### 2.2.1 实现语言：逻辑重的走 `.py`，`.sh` 只做入口与守卫

工具的**语言**按它要做的事选，不按它挂在哪选：

- **逻辑重的一律 `.py`**：解析、对账、清点、状态机、allowlist/pin 校验、任何超过“跑几条命令并比较退出码”的东西。
  理由是这些逻辑要用到结构化数据（桥的 facts、JSON、行号与字节偏移），而 `awk`/`sed` 在这类数据上会静默截断：
  `guard_literals` 的 `"[^"]+"` 读不了 `\"`，`sed -E` 抽不出跨行拼接的消息，`grep -c` 的行数统计当不了“某条消息还在”。
  实测一次迁移：同一份守卫清单，正则版把两条 `++` 拼接的消息截成带尾空格的碎片，并把两条经 `zFnScopeTopOrFail`
  转发的消息漏在清单外——**读数差 2，而门是绿的**。
- **`.sh` 保留给**：入口壳（`build.sh`、`run-*.sh`、`gates.sh`）、必须 `source lib/dir.sh` 的 cache/锁/TMPDIR 守卫、
  以及“起一个进程并判退出码”的薄检查脚本（`check-c-opt-flags.sh` 这类）。这些的复杂度不在逻辑，在环境正确。
- 判据一句话：**要遍历数据结构的写 `.py`，要摆好环境的写 `.sh`**。`.sh` 里出现 `awk` 状态机或多个嵌套
  `while read` 校验循环，就是该迁的信号——`check-guard-coverage.sh`（282 行 awk + sed + 三段 pin 校验）
  迁成 `check-guard-coverage.py` 后，逻辑相同而清单多出 2 条真实守卫、少 2 条被截断的假消息。
- 迁语言不是重写判定口径：迁移必须让**读数可逐条对账**（谁的集合多了谁、为什么），对不上就先查清再改。
  纯数量相同不算对上——上面那次 57 对 57 的数字一致，集合差了 4 条。
- **手写白名单是待还的债，能推导就别列。** 白名单的失效方式是最安静的一种：清单里少一项，读数少几条，
  而门是绿的。`check-guard-coverage.py` 的 `FORWARDING_HELPERS` 曾如此——漏掉一个"把消息转手给失败 helper"
  的包装函数，它下面的守卫就从清单里消失。现在这份清单由签名形状**推导**（函数把自己 `[]const u8` 形参
  放进失败 helper 的消息位，就是转发），`EXPECTED_FORWARDING_HELPERS` 只记录"当前推导出什么"，
  多一个少一个都按名字报红。结论：白名单应当是**推导结果的快照**，而不是推导的替代品。

- 工具清单与状态（门 / 库 / 一次性）见 `work/README.md`（新增工具时一并登记）。
- 五个走引擎的入口统一由 `work/run.sh` 承载，默认并行是**半核（2..16）**（`ZIG_CO_RUN_JOBS` 可覆写）；
  `run-unit.sh` 的并行度属于 `zig build test-unit`。依赖单向：引擎不反向依赖任何薄壳。
  **读矩阵产物做判断的东西不进薄壳**——注解对账、重复诊断、z 指令残留三门随 `gates.sh` 跑
  （前两门读 `work/log/run-reject` 的 transcript），所以 `run-*.sh` 只回答“这套语料过没过”。
- **例外（唯一允许手调 `./zig` 的场景）**：源码级诊断与单步取证——
  `./zig ast-check <file>`、`./zig build-exe -fllvm --verbose-air <file>`、
  `--debug-log <scope>`（如 `z_lowering`）、`--verbose-llvm-ir` 等，产物落
  `work/tmp|work/log`，cache 落 `work/cache/local`（global 用共享的 `work/cache/global`）；
  **不要**在 `work/tmp` 里自造 cache 目录。

### 2.3 脚本公约（新增或修改 `work/` 下的入口时）

目录与锁全部来自 **`work/lib/dir.sh`**（shell）与 **`work/lib/repo.py`**（Python）。**一个目录概念
只有一份实现**，入口不得自己 `mkdir` 一套，也不得教 `..` 层数：数层数的工具在树搬完家后会默默指向别处。

- 入口第一件事 `source "$SCRIPT_DIR/lib/dir.sh"`（根入口直取 `lib/dir.sh`，`work/gates/`
  下一层的门取 `../lib/dir.sh`；两者指同一份实现）；它设定 `PROJ_ROOT`
  （向上找 `.git`）、`CACHE_ROOT`/`LOG_ROOT`/`TMP_ROOT`，盯住 `PYTHONDONTWRITEBYTECODE`，并规定 cache 预算。
  那条 export 是**唯一**阻止解释器把 `.pyc` 写在源码旁边的机制：漏了它的入口会把 `work/**/__pycache__`
  写进源码树，而这种文件被 gitignore、不随源文件消失，所以 `work-tree` 门替人盯着它。
- 路径一律从 `PROJ_ROOT` 拼，或用 `repo.anchor()`；绝对不写 `../..`。
- 解释器写死 `#!/bin/bash`（树在 Linux/WSL 上开发，`/bin/bash` 就是脚本假定的 5.x）。`set` 行按脚本实际
  行为选，不是模板：读 `grep`/`diff` 退出码的用 `set -uo pipefail`，不读的用 `set -euo pipefail`；但把**可能
  很大的输出**管进 `grep -q` 或 `| head` 的脚本不能开 `pipefail`——上游吃 SIGPIPE 得到 141，会把"匹配到了"
  读成"失败"（`run.sh` 的崩溃判定、`build.sh` 的 `| head` 就是这两类）。缺 `-u` 的脚本会把拼错的变量名
  当空串跑到底。
- 目录只经 `dir.sh` 的工厂函数：`zig_co_cache <key>`（建目录并裁组）、`zig_co_run_dir`/`zig_co_run_prune`（运行目录与其
  保留）、`zig_co_scratch_dir`/`zig_co_workdir`（一次性/稳定工作目录）、`zig_co_tmpdir`（`TMPDIR` 与 2h 老化）。
  需要串行就 `zig_co_lock`，并在自己的 `EXIT` trap 里删 pid 文件——一个 script 一个 trap，顺序才能一眼读完。
- **临时编译必须同时给 local 与 global**：`zig_co_use_cache <local key> [global key]` → 导出
  `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR`。只给 local 会把 global 落回 `~/.cache/zig`（脱离 §1.1 的预算与整组清理）；
  默认 global 就是 stage3 那一份，只有另一个编译器代（自举链、AST 索引桥）才显式另给。
  两个变量会被每个子命令读取（`build`/`build-exe`/`run`/`test`/`cc`，以及 `zig build` 转给 build runner 的 argv），
  所以 export 一个就够——它连脚本没点名的编译器也盖住；命令行 flag 仍然优先，需要同时用多个 cache 的单次调用
  才前置方式覆盖。
- **时长一律以秒计**（`ZIG_CO_RUN_COMPILE_TIMEOUT`、`ZIG_CO_CROSS_RUN_TIMEOUT`）：`timeout 60` 不用 `1m`，
  默认值写在使用处，与 §4.3 的表对齐。
- **新入口/新扇区要登记**：工具清单进 `work/README.md`；新 suite 名与 gate 名由
  `check-work-tree-hygiene.sh` 从脚本自身推导（`zig_co_run_dir <suite>`、`gate <name>` 行），不另维护清单。
- **Python 工具**：`sys.path` 指向 `work/lib`，用 `repo.py` 的 `REPO_ROOT`/`anchor()`；默认路径不依赖调用者的
  cwd。写到草稿树就放到 `zig_co_scratch_dir` 给你的目录里，不要往 `work/tmp` 顶层写。入口一律
  `sys.exit(main(sys.argv[1:]))`、`main` 标注 `-> int`（退出码只从这一条路出去，否则往里加 `return 1` 会被静默丢掉）；
  解析器深处"这个文件不是我以为的样子"的中止仍用 `sys.exit(msg)`，那是 fail-fast，不是返回值。
- **测试用例的二进制在自己的运行目录里跑**：引擎 `cd "$RUN_DIR"` 后才启动它，用例写相对路径就落在本次运行的证据
  目录里（`tests/zfn-fs-write.zig` 就是依赖这件事），不会滴到仓库或 `work/tmp` 顶层。
- **模式位说明文件的用法，不是口味**：有 shebang 的文件是**拿来跑**的（755，入口、门、手工工具），没有 shebang
  的模块是**拿来 import** 的（644，`lib/` 与 `source-ast/` 的事实层）。两边漏掉都安静到出错才显形：少了 x 是
  `Permission denied`，多了 x 是让人去跑一个 import 不进来的文件。`work-tree` 门按首两字节与模式位断言它——
  这条规则写进门而不是注释，是因为**改模式位的往往是人以外的工具**：临时文件加原子替换默认留下 0600，
  批量改名若不回填原模式，就会把入口剥成不可执行。

## 3. 测试用例纪律

- **严格断言强制**：结果不对直接 `@panic`（或 `return error.X`），
  杜绝只 print 不判——run-all 只看 rc，无断言的用例 = 假绿。
- **新用例回收自己持有的内存**：堆用 `tests/lib/Heap.zig`，`deinit` 把仍存活的分配判成失败——
  `std.testing.allocator` 的泄露检查属于 test runner，矩阵是 `build-exe` + 运行二进制，够不到它；
  堆在底层是同一个 `DebugAllocator`，所以用例自己就能问同一个问题。task 用
  `defer task.free(alloc)`（`free` 要求任务已达 `.done`／`.canceled`）；没有用户驱动循环、
  需要清理停在 `.yielded` 的句柄时用 `tests/lib/task.zig` 的 `settle_and_free`：它先取消并驱动
  到终态再释放。带语义化 resume 值的用例保留自己的驱动序列。存量语料的回收面见
  `open-issues.md`。
- **spawn 返回值叫任务句柄**：`@spawn` 返回的是 `task = [task_head, root_frame]` 的句柄，
  变量名用 `task`／`t` 系（`task`、`t`、`t1`／`t2`、`t_a`／`t_b`、`task_a`／`task_b`），不要叫 `root`／`rt`；
  `root` 只指 root zfn 与 root zfn frame。注释和打印串里的句柄名随变量同批更新。
- 转正模板见 `tests/zfn-generic-anytype-cross.zig`（头部注释写场景语义与覆盖点，main 内断言期望值）。
- 探针五态分拣：ok+值对→转 tests/；优雅拒→tests-reject/；错值/崩→
  tests-bug/（记根因与路线）；废案→直接删，不留无断言文件。
- **用例文件名必须自解释**：`rej-*` 的名字以**实际首错的主题**打头，变体形状在后
  （`rej-<area>-<subject>-<variant>.zig`）——不打开文件也要能判断“rej 的是什么”。
  **术语**：`area` 用被禁面的原语名——`call` = 普通调用语法/修饰符面，
  `zcall`/`zfn`/`zfor`/`spawn` = 对应 z 原语面；`variant` 写清触发形状。改名时
  同步更新两处 README、账本引用与讨论档（见 §8.7），并跑一遍 `run-reject.sh` ＋ `gates.sh`（注解对账 mismatch=0）。
  活账本必须同步。
- **循环用例的域**：`zfor` = z 方言循环；`iterator` = 普通 `for` 的 `next` 协议；
  `for`/`control`/`inline` = 普通循环形式与控制流（按既有 `control-*`、`inline*` 家族）。
  两批语料都在产线：`tests/iterator-*` 是普通 `for` 的正例，`tests-reject/rej-for-*` 是它的反例；
  `tests-reject/` 跨域，反例保留 `zfor`/`for` 的 area。签名变体统一 `next-*`；接收者变体按
  `-receiver-value`/`-receiver-mut-pointer`/`-receiver-const-pointer` 描述。操作数语义按 value
  operand / pointer operand 描述，不再使用语法 place/rvalue 分类命名。
- **`tests-bug/` 不改名**：该目录的语义是“当前实现有 bug，待修”；**先 bugfix，修好实现后才能定性**，
  再分拣到 `tests/`（按覆盖点命名）或 `tests-reject/`（按上面的主题优先规则命名）。
- **批量根是派生文件，不是用例**：`work/run-tests.sh` 先调用 `work/gen-case-batches.py`，
  把共享同一 `ZContext` 契约的用例编译成一个隐藏根 `tests/.z-batch-<hash>.zig`，并写出
  `case -> unit -> run_arg` 的 plan；`run.sh` 每个 unit 只编译一次，每个 case 仍单独进程运行。
  批量键是 `Result` / `ResumeArg` 的精确类型；有 context 字段或 hook、命名类型、引用自身
  `ZContext`、自定义 `panic`/`@cImport` 等拿不准的形状退化为 legacy 单文件，绝不为了速度
  改变语义。用例源文件保持独立可编译，
  批量根只是 derived：`/tests/.z-batch-*.zig` 进 `.gitignore`，由生成器按内容寻址覆盖，
  `--gc` 只允许手工或持有套件锁时清理陈旧根。`tests/lib/` 只放用例 import 的共享模块
  （批量根用的 `batch.zig`、泄露检查堆 `Heap.zig`）；生成器与引擎只扫 `tests/*.zig`，不会把
  helper 当用例。
- **发布档缺席靠用例自己的注解，不靠白名单**：用例在注释里写 `// mode-scope: safety-only`，就表示它
  只在 runtime safety 打开的档位成立（Debug／ReleaseSafe）；safety 关掉的两档（ReleaseFast／
  ReleaseSmall）里它 pin 的检查已被编译掉，生成器把它整例移出 plan（不编译、不运行），plan 头行与
  矩阵摘要都列出被排除的用例，total 变小不静默。注解必须是整行注释、取值闭集，拼错或重复即 fail-fast；
  维度是 safety 而不是“release”，所以 ReleaseSafe 照跑。门 `mode-scope` 对每个带注解的用例双向
  对账：Debug 必须 PASS，`-OReleaseFast` 必须编译通过并 RUNFAIL——哪天真成立就删注解，不许把排除
  表养长。`tests-reject/`、`tests-bug/`、`tests-probe/` 不得带这条注解：没有读者，带了就是假声明。

## 4. 日志与取证纪律

**三棵树各有一个写者，互不越界**——这是本节其余规则的前提，也是"这个文件该放哪"的唯一判据：

| 树 | 写者 | 人/agent 可以做什么 | 不可以做什么 |
|---|---|---|---|
| `work/log` | 只有入口脚本（`run.sh`、`run-unit.sh`、`work/run-cross-targets.sh`、`gates.sh`、`build.sh`、`work/gates/sweep.sh`） | **读**（transcript、逐例证据、门读的 `run-reject` 都是它的用途） | 建文件、建目录、改名、把实验落盘在这里 |
| `work/cache` | 只有编译器与工具 | **整组** `rm -rf`（§1.1 的整删是合法操作，代价只是冷启动） | 建文件、删单条（manifest 没有反向索引，删单条留悬垂引用） |
| `work/tmp` | `<tool>-<stamp>/`、`<tool>/`、`transient/`、`locks/` 归脚本；`scratch/` 无主 | 在 `scratch/` 里任意写（脚本不读也不清理，只卡 1024M） | 写进别人的 `<tool>-<stamp>/`；删正在运行的 tool 目录 |

两条容易走偏的口径：**"手工跑脚本"不算人工写入**（写者仍是脚本，`work/log` 替它记这次运行）；**对
`work/log` 唯一允许的人工破坏性操作是整目录删，并且连指向它的 `run-<suite>` 指针一起处理**——只删
`run-tests-<stamp>/` 会留下悬空指针，那正是 `work-tree` 门报红的形状，正确做法是让套件再跑一次
（它的剪枝整组处理），或删目录后 `ln -sfn` 改指。

- **fn id 每次编译漂移**（cache 状态不同 InternPool 编号不同）——跨构建对照日志必然得出假结论；
  日志对照必须同一次构建的输出。
- **编译器二进制按内容指纹判陈旧，不按 mtime**：`build.zig` 的 `sourceFingerprint` 是唯一实现，
  它同时产生 stage3 的版本 metadata 与陈旧判据；`work/build.sh` 构建成功后从二进制自己
  （`build/stage3/bin/zig version` 的 `+co.` 之后）把值写进 `build/stage3/.source-stamp`，
  `work/run.sh` 在跑矩阵前通过 `zig build -Dprint-source-stamp` 重算并比对，不一致则拒绝
  （`ZIG_CO_ALLOW_STALE=1` 放行）；`work/lib/source-stamp.sh` 只是这两条查询的薄包装，**不再自己
  计算**。指纹覆盖**编译器的全部构建输入**：`src/`（含 CMake 链接进去的 `.cpp`/`.h`）、
  `lib/std/`、`lib/compiler/`、`build.zig`、`build.zig.zon`、`CMakeLists.txt`，**不按文件类型过滤**
  ——只扫 `*.zig` 时 C++ 源、`aro` 模块与构建配置都在摘要之外。相对路径按**字节序**排序后连同内容
  一起进 sha256：重命名算改动、移动 checkout 不算，且不经过 locale，跨机可比；行尾 CRLF 是另一
  独立因素。
  **构建输出必须看到 `BUILD OK` 行**；失败构建不会写新戳，旧戳继续描述磁盘上那个旧二进制。

### 4.1 `work/log` 布局契约

工作区日志不是随手堆出来的文件堆，是一个有主、有上限的树。当前运行自己建、自己剪：

- **一次运行 = 一个目录** `work/log/run-<suite>-<stamp>/`：transcript 与逐例证据同处一个目录，
  剪枝因此能把它俩当一个整体删掉——transcript 永远不会指向一个已被删除的证据文件。
  每套件另有一个软链 `work/log/run-<suite>` 指向最新一次（`work/log/run-reject` 就是门读的那份）。
  **软链只落在本次运行所在的根里**：门用 `ZIG_CO_RUN_ROOT` 把运行挪进私有根，私有根就得到
  `run-<suite>` 指针，共享的 `work/log/run-<suite>` 不动——否则共享名字会指进它本该躲开的树
  （`work/tmp` 的一次性 scratch、另一个门的运行根），而那份目录的裁剪节奏与日志树无关。
- **保留规则只有一条**：每套件留最新 `ZIG_CO_LOG_KEEP` 个目录（默认 1；交叉编译矩阵用 2，
  它跑一次很贵、上一次的证据值得对照），**在该套件自己开跑时**剪。按**计数**不按年龄：
  目录 mtime 每次写入都刷新，年龄规则会让连续运行永远“新鲜”。当前运行按**路径**排除，
  所以时钟跳变也剪不到它；只匹配目录，所以软链永远不会成为目标。
- **实现只有一份**：`work/lib/dir.sh` 的 `zig_co_run_dir` / `zig_co_run_prune`，
  `run.sh`、`run-unit.sh`、`work/run-cross-targets.sh`、`gates.sh`、`work/gates/sweep.sh` 都 source 它。**新增入口必须接它**，
  不许自己再 `mkdir` 一套：旁路入口没人剪，散文件会一路堆到没人认得它们是什么。
- **锁不强行统一，但都走 `zig_co_lock`**：pid 文件落在它保护的那组运行目录**旁边**，而不是共享的
  `work/log`——门用私有 `ZIG_CO_RUN_ROOT` 并发跑矩阵时，同一个文件名会让它们互相拒绝。
  `run.sh` 的锁在 `$RUN_ROOT/run-<suite>.pid`（跨矩阵在 `work/log/run-cross-targets.pid`；后台轮询读
  `kill -0 $(cat …)`）；同一 suite 同时只允许一个矩阵：pid 指向存活进程则 rc=2 退出，否则接管覆盖。
  `gates.sh` 的锁是 `$RUN_ROOT/run-gates.pid`，管的是同一个 gates 运行系列：保留数默认 1，第二个
  池子开跑后的剪枝会把前一个**仍在写**的目录整删，它的门随后报 `No such file or directory`，
  汇总读到空 meta 则死在 `ms: unbound variable`。嵌套池（`cache-isolation` 用私有根起一个只跑单门
  的池子）因锁随运行根走而互不拒绝。
  **建目录与剪枝都在 suite 锁之内**：`run.sh` 先锁再建；`gates.sh` 先锁、再 `zig_co_trim_all`、最后
  建目录——等 cache 组锁可能要好几分钟，先建目录会先把 `run-gates` 指针指向一个空目录、剪掉上一份
  完整证据，被打断时还留下一个空运行目录（`work-tree` 门判红）。
  **锁冻结的是同系列的第二个入口，不是“目录里没有活写者”的证明**：只打 owner 的 pid（一条
  `kill <pid>`，而不是整个进程组）时，门子进程会留在原地，继续写下一次要剪的运行目录与它自己的
  local cache；`SIGKILL` 抓不到，pid 文件还躺着，下一次按上面的规则接管。要停一个池子就发进程组
  （`kill -- -<pgid>`，或 GNU `timeout` 的默认模式——终端产生的信号本来就落在前台进程组上）。
  目录名不带 pid，时间戳已足够；不同 suite 可各自启动，共享 `global` 的在 §1.1 的 cache 组锁上排队。
- **`work/log/` 顶层只允许这几类**：`run-<suite>-<stamp>/` 目录、`run-<suite>` 软链、
  状态戳（`.test-cache-stamp`、`.cross-target-cache-stamp`）、`*.pid`、`.gitkeep`、`build.log`（＋它自己
  留一份 `build-<stamp>.log`）、门的私有运行根 `gate-<name>/`。
- **手工实验进 `work/tmp/scratch/`**（§4.2），不散落任何顶层：`work/log` 顶层没有留给散件的格子，
  它的每一条都是某次运行的产物。顶层条目数因此有界，“顶层干净”才敢写成判据：`work/gates.sh` 的
  `work-tree` 门（`work/gates/check-work-tree-hygiene.sh`，一道门管 `work/log`、`work/tmp`、
  `work/cache` 三棵树）断言上面这份允许清单、每套件的保留数、`run-<suite>` 软链指向本套件自己
  仍存在的运行目录，以及 suite/gate 名字的**闭集**（名字从脚本自身推导：一次改名留下的旧运行目录
  会被点名，而不是当历史证据留着）。改名要连同旧名的运行根一起清：门没有指针，整目录删
  `work/log/gate-<旧名>/` 即可；套件按上面那条连 `run-<suite>` 指针一起处理。`gates.sh` 与
  `run.sh` 都不会剪不归自己名字的目录，留着它 `work-tree` 每轮都红。
- **一次性的大 dump**（`--verbose-llvm-ir` 之类）只能落在会被剪的运行目录里，不许落顶层：
  顶层没人剪，一次 2G 的取证会一直躺到下一次同套件运行。
- **要长期留证的读数写进 docs / 交接档**，不靠 `work/log`——它是缓存，不是档案。
- **善用 zig debug 选项**（`zig build-exe --help` 可查）：`--verbose-air`、
  `--verbose-llvm-ir`、`--debug-log [scope]`（常用 scope：`liveness`、`z_lowering`）。
- **判 LLVM 优化面（属性、循环结构、内联、转发）只认 `-femit-llvm-ir=<path>`**：它写的是
  **优化后**的模块。“优化后”指**该次编译所用优化级**的流水线之后：矩阵默认编 Debug，那里它与
  `--verbose-llvm-ir` 同形，所以 `ZIG_CO_IR=opt` 要叠上 `ZIG_CO_ZFLAGS='-OReleaseFast'` 才是真正
  的优化面读数（手编时直接把 `-OReleaseFast` 写进命令行）。`--verbose-llvm-ir` 名不副实，写的是
  **未优化** IR（`--help` 原文 “unoptimized LLVM IR”，实现走 `pre_ir_path`），那里后端自己推出来的
  `memory(argmem: …)`、`nocapture`、逐参 `readonly`／`writeonly`、内联结果一律看不见——
  于是“LLVM 什么都不敢动”这类结论会被推出来，而它只是读错了文件。
  拿优化面读数前先看这条。
- **隔离 LLVM 实验用系统 `opt`**（本仓不附带，与 stage3 同代，如 `opt-20`）：手改
  `--verbose-llvm-ir` 的未优化 IR 副本，两边都过 `opt -passes='default<O3>'`，差异只能来自手改。
  `opt` 不是编译路径：验证 fork 源码必须走 `./work/build.sh`。
- 取证插桩统一 env 开关，仅 env 开启时打印，收口前 grep 确认 0 残留；
  插桩清理本身要过全量矩阵。TEMP 调试打印破案后必删；报案时贴“症状→抓手”而非原始 log 堆砌。
- 编译期 crash 先补探针（`tests-probe/`）复现再修根因，不许凭猜测下刀。

### 4.2 `work/tmp` 契约

`work/tmp` 是**可丢的**：任何东西消失都不应影响复现性（要留的形状当时就进 `tests-probe/` 或 `docs/`）。
没有形状约束时它会变成无主散件堆——顶层没有任何人敢删的东西。现在只有六种形状，全部由 `lib/dir.sh` 产生：

| 顶层条目 | 谁建 | 保留 |
|---|---|---|
| `transient/` | `zig_co_tmpdir`（`TMPDIR` 落点） | 内容超 2h 自动删 |
| `scratch/` | 人 / agent | 脚本**不读取也不清理**；>1024M 报红 |
| `<tool>-<stamp>/` | `zig_co_scratch_dir` | 每个工具只留最新 `ZIG_CO_SCRATCH_KEEP` 个（默认 1） |
| `<tool>`（软链） | 同上 | 指向该工具最新一次；悬空即报红 |
| `<tool>/`（固定名） | `zig_co_workdir` | 入口清空重建；只给“路径必须跨运行不变”的场景（`zig build` 以 build root 为键编 build runner，换路径就重编 15s） |
| `locks/` | `zig_co_cache_lock` | 每 cache 组一个 `flock` 文件；不裁剪，进程退出自动释放 |

- 整个树另受 `ZIG_CO_SCRATCH_TOTAL_MB`（默认 2048）管；`scratch/` 单独受 `ZIG_CO_SCRATCH_HAND_MB`（默认 1024）。
- **工具不往顶层写**：`zig_co_workdir` 与 `zig_co_scratch_dir` 已经是唯一两个工厂，自己 `mkdir work/tmp/xxx` 就是下一个无主目录。
- 案例的二进制的相对写入落在**本次运行的日志目录**（引擎 `cd` 进 `$RUN_DIR` 后启动），不进 `work/tmp`。
- 判据：`check-work-tree-hygiene.sh`（`work-tree` 门）按上面这张表判，固定名从 `zig_co_workdir` 调用点推导。

### 4.3 `ZIG_CO_*` 环境变量全表

当前 **37 个**（以 `grep -rhoE 'ZIG_CO_[A-Z0-9_]+' work --include='*.sh' --include='*.py' | sort -u` 为准）。
未列的 `ZIG_*` 是 zig 自带的（`ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 由 `dir.sh` 导出，见 §2.3）。

**目录与保留**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_RUN_ROOT` | `work/log` | 本次运行目录落在哪（门用私有根，以免与共享日志/锁相互干扰；指针随之落在该根，见 §4.1） |
| `ZIG_CO_LOG_KEEP` | `1` | 每套件留多少个运行目录（交叉矩阵固定 2） |
| `ZIG_CO_SCRATCH_KEEP` | `1` | 每个工具的 `work/tmp/<tool>-<stamp>/` 保留数 |
| `ZIG_CO_SCRATCH_TOTAL_MB` | `2048` | `work/tmp` 总量上限 |
| `ZIG_CO_SCRATCH_HAND_MB` | `1024` | `work/tmp/scratch/` 上限 |

**缓存**（树与规则见 §1.1）

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_CACHE_KEEP` | 未设 | `=1` 本次运行不裁剪任何 cache，也不做编译器换代时的整组清空（逃生口；嵌套跑的引擎必须设它） |
| `ZIG_CO_CACHE_TRIMMED` | 未设 | **内部**：池的所有者已裁完整棵树，子进程不再裁 |
| `ZIG_CO_CACHE_LOCKED_GROUPS` | 未设 | **内部**：当前进程继承的 cache 组锁；子进程不得再锁 |
| `ZIG_CO_CACHE_LOCK_WAIT` | `1` | `0` 时 cache 组冲突立即失败；默认等待并打印组名 |
| `ZIG_CO_LOCAL_CACHE_MB` | `1024` | `work/cache/local` |
| `ZIG_CO_GLOBAL_CACHE_MB` | `1024` | `work/cache/global` |
| `ZIG_CO_BUILD_CACHE_MB` | `1024` | `work/cache/build` |
| `ZIG_CO_TESTS_CACHE_MB` | `128` | `work/cache/tests` |
| `ZIG_CO_UNIT_CACHE_MB` | `768` | `work/cache/unit` |
| `ZIG_CO_GATES_CACHE_MB` | `384` | `work/cache/gates` |
| `ZIG_CO_CROSS_CACHE_MB` | `128` | `work/cache/cross` |
| `ZIG_CO_PROBES_CACHE_MB` | `128` | `work/cache/probes` |
| `ZIG_CO_SOURCE_AST_CACHE_MB` | `256` | `work/cache/source-ast` |

**矩阵引擎**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_SUITE_DIR` / `ZIG_CO_SUITE_MODE` | 由薄壳设 | 薄壳→引擎的契约：语料目录（`tests`/`tests-reject`/…）与 `forward`/`reverse` |
| `ZIG_CO_SUITE_PLAN` | 未设 | 可选的 `case -> unit -> run_arg` TSV；设置时每个 unit 编译一次、每个 case 单独跑，未设时保持一文件一用例的旧行为 |
| `ZIG_CO_NO_BATCH` | 未设 | `=1` 时 `run-tests.sh` 让生成器出逐例 plan（unit=case），不做批量分组；逐例日志仪器（frame-bytes／corpus-footprint／loop-census）用它取得逐例 compile log，keyword 隔离排障也用它。**不是全量水线的第二遍**（§2；用户裁定 2026-11-09） |
| `ZIG_CO_RUN_JOBS` | 半核，2..16 | 并发槽位（`-jN` 也改它）；每个编译自身已开线程，默认不再叠满核心 |
| `ZIG_CO_RUN_COMPILE_TIMEOUT` | `60`（Debug）／`120`（三档 Release） | 单次编译（一个 unit，可含多例）墙钟上限（秒）；默认值由 `lib/optimize-mode.sh` 从 `ZIG_CO_ZFLAGS` 的 `-O` 推导，显式设置优先 |
| `ZIG_CO_RUN_TIMEOUT` | `10` | 单例运行上限（秒；协程成本探针用 300） |
| `ZIG_CO_ZFLAGS` | 空 | 透传给每次 `build-exe` 的额外 flag（如 `--debug-log z_lowering`） |
| `ZIG_CO_IR` | 未设 | `pre`/`opt`：把每个编译 unit 的模块（pass 产物 / **该次编译优化级**的流水线之后）留在运行目录，供语料级 IR 读者（`instruments/loop-census.py`）使用；legacy unit 即一例，批量 unit 的 case 口径是 unit，逐例读数要叠 `ZIG_CO_NO_BATCH=1`。矩阵默认 Debug ⇒ `opt` 与 `pre` 同形，读优化面要叠 `ZIG_CO_ZFLAGS='-OReleaseFast'`（§4.1）；这是引擎变量而不是 `ZIG_CO_ZFLAGS` 的内容，因为路径必须按 unit 命名 |
| `ZIG_CO_ZIG` | `build/stage3/bin/zig` | 受测编译器（交叉矩阵的交叉编译器也从这里换） |
| `ZIG_CO_ALLOW_STALE` | 未设 | `=1` 放行“编译器与源码指纹不一致”（默认拒跑） |

**构建**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_BUILD_JOBS` | `6` | C/C++ 自举段的 `-j`（stage3 的并行由 zig 自己定） |
| `ZIG_CO_NO_PREFLIGHT` | 未设 | `=1` 跳过编译前的整份 preflight profile（等价于 `./work/build.sh --no-preflight`）；全量门不受影响 |
| `ZIG_CO_EXTRA_BUILD_ARGS` | 空 | 额外 stage3 构建参数（CMake cache entry，必须显式传） |

**门**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_GATES_TIMING` | 未设 | 非空则汇总行改印逐门耗时排序（而不是只印最慢四道） |

**交叉矩阵**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_CROSS_ARTIFACT_KEEP` | `2` | 交叉矩阵 scratch 目录保留数（它跑一次很贵，上一次的证据值得对照） |
| `ZIG_CO_CROSS_COMPILE_TIMEOUT` | `120` | 单目标编译上限（秒） |
| `ZIG_CO_CROSS_RUN_TIMEOUT` | `15` | 单目标 qemu/Node 运行上限（秒） |
| `ZIG_CO_CROSS_MIN_FREE_MB` | `2048` | 开工前的磁盘余量闸（不足则拒绝，不半路失败） |

## 5. 提交纪律

- 每轮收口：`tests-bug/README` 同步 + **全量矩阵全绿** → commit → push（`git push origin master`）。
  收口状态（HEAD、矩阵数、在账清单、下一步坐标）写进提交信息；**不写纯交接档**——git 提交已经
  保存过程，交接档是第二本会过期的账。机制级确认的结论必须写进拥有它的活文档（spec／台账／源码
  注释）；讨论档按 §8.7 同批更新。取证原件与过程读数归 git 历史，不另立归档目录。
- **提交信息的引号与转义**：多段 message 用 heredoc 送到 `git commit -F -`，不要在双引号里
  `-m` 拼——message 里的反引号、`"`、`$` 会被 shell 解释，于是每个都变成一层转义，改一句话就要重数
  反斜杠。单引号 `-m '...'` 只适合没有撇号的单行；有撇号或换行就一律 heredoc：
  ```bash
  git commit -F - <<'MSG'
  fix(scope): subject

  Body keeps `backticks`, "quotes", $vars and apostrophes literally.
  MSG
  ```
- **`git commit --only` 与重命名**：`--only` 只提交被点名路径的差异。`git mv A B` 在索引里是
  "新增 B ＋ 删除 A"，只点名 B 会形成"新增 B、A 仍在"的半吊子提交——
  重命名提交必须**同时点名新旧两个路径**。
- **回退纪律**：`git checkout -- <path>` 只能回退**已提交**的树；对未提交改动一律用反向编辑。
  回退故障注入前，先确认落地代码已提交，否则会把未提交的改动一并抹掉。回退与丢弃的操作在并行工作区里
  本身就是高危动作，判据与替代写法见 §5.1。

### 5.1 工作区可能同时有别人：默认假设有

同一棵树会被多个 agent 与人工会话同时编辑。它们的改动**经常未提交**，所以“工作区里的一切”不等于
“我改的东西”。在这种前提下，凡是“作用于整个工作区”的 git 命令都会一次销毁别人的在途工作：
`reset --hard` 与 `checkout .` 抹掉已跟踪文件的改动，`clean` 删掉未跟踪文件，`add -A` 与
`commit -a` 把别人的改动混进你的提交。而 git 通常**救不回来**——`git fsck` 只能捞到尚未被 gc 的
对象，一次 `gc` 之后就是永久丢失。

**提交前必做的三件事**，缺一步就不要 `commit`：

1. **`git status --short` 逐条读**，把每个条目归类成“我的”或“不是我的”。判据是**你本次会话实际写过的
   文件**，不是“看起来像我的任务”。不确定就按“不是我的”处理。
2. **只点名你自己改的路径**：`git add <path>...`，绝不用 `-A`/`.`/`-u`。
   提交后用 `git diff --cached --stat` 和 `git show --stat` 各读一遍，确认没有夹带。
3. **文件里仍混着别人的 hunk 时**，别整文件提交：把干净版本（HEAD 加上只含自己改动的重新应用）暂存，
   别人的版本留在工作区。具体做法按 §5.3 的优先级选。

**禁止的操作**（它们都会静默销毁未提交的工作）：

| 禁止 | 为什么 | 替代 |
|---|---|---|
| `git reset --hard` | 抹掉工作区所有**已跟踪**文件的未提交改动，包括别人的（未跟踪文件不动） | `git restore --staged <path>` 只撤索引、不碰工作区；要丢自己的改动就反向编辑那几个文件。不要用 `git reset --soft` 代替：它会连同已暂存的内容一起退回工作区 |
| `git checkout .`／`git checkout -- .` | 还原整个工作区的**已跟踪**文件（未跟踪的不动，所以它比 `reset --hard` 少丢一类，但那并不减少别人的损失） | 点名单文件，且只在你确认它没有别人的改动时 |
| `git clean -fd`／`-fdx` | 删掉所有未跟踪文件（别人的新文件、探针、草稿） | 点名删除；`-n` 先看清单 |
| `git stash`（不带路径） | 收走整个工作区的已跟踪改动，别人下次编辑会以为工作区是干净的 | `git stash push -- <path>...` 只收自己的 |
| `git commit -a` | 提交所有已跟踪文件的改动 | 点名路径；文件内仍有别人的 hunk 时见 §5.3 |
| `git commit --amend`／`rebase`／`filter-branch` 改写**已推送**的提交 | 改写历史后别人的本地分支全部对不上 | 只改写尚未 push 的提交；先 `git log origin/master..HEAD` 确认范围 |

**改写未推送提交是允许的，也是应该的**：一个提交里夹了别人的改动、或者提交信息里的数字与实测不符时，
`--amend`／`rebase` 比再叠一个修补提交干净。前提只有一条：`git log --oneline origin/master..HEAD`
列出的全部是你自己的提交。**已经 push 的一律不动**——那已经不是你的工作区状态，是别人的基线。

**别人的东西丢了要立刻说**：发现自己（或某个脚本）抹掉了不属于自己的改动，第一件事是告诉用户丢了
什么范围、能否从 `git fsck` 捞回，而不是自行“重做一份差不多的”。重做出来的是你的版本，不是它的。

### 5.2 做完就提交，不要养在工作区

未提交的改动只存在于工作区里，而工作区是**共享且易失**的：别人一次 `reset`／`checkout .`／`clean`，
或者一个脚本的 `rm -rf`，就没了；`git fsck` 在没有 gc 时还能捞到 blob，gc 之后永久消失。所以
“等收口再一起提交”是**负债**：一次会话里攒的改动越多，被别人的操作连带清掉时损失越大，而多个 agent
并行时这种事故不是小概率。

- **一个可独立验证的改动 = 一个提交，落地即提交**。不要为了“攒一个漂亮的提交”而把已经能跑的东西
  留在工作区；后续改动用新提交叠上去，收口时用 `git rebase -i`（未 push）整理成读者能读的形状。
  `rebase` 要求工作区干净：不带 `--autostash` 时它直接拒绝并原样留下工作区，带上的
  则是“收走、重放、再还原”，实测连别人的改动也完整回来。所以它不会销毁在途工作，
  但它会在还原时把所有改动重新写进工作区——跑之前仍然先 `git status --short` 看清楚，
  别人的那几行用 `git stash push -- <path>` 收走更稳。
- **提交可以很小**：纯注释、一行文档修正、一条牙齿用例，各自成提交都比攒着好。
  小提交不丢人，丢工作才丢人。
- **只提交自己的**：见 5.1。并行作业时“落地即提交”还有第二个作用——它把你的工作移进 git 对象库，
  从此别人的 `reset --hard` 再也碰不到它。**提交本身就是备份**，这是它相对工作区的唯一优势，
  也是本节存在的理由。
- **没跑完验证也可以提交**：工作区里的半成品一起丢，比一个有 commit 但有缺陷的提交更难查。
  提交信息里写明已验证到什么程度（哪些套件跑了、哪些没跑），不要假称全绿。
- **提交前把临时文件清干净**：`work/tmp/scratch/` 下的探针、`/tmp` 里的转储、为对比而写的脚本，
  提交时一并删掉或推进 `tests-probe/`。它们是会话的中间态，不是仓库的资产。

### 5.3 文件内 hunk 混在一起时

同一个文件里你的改动与别人的改动相邻或交织时，三种做法按优先级：

1. **先问能不能等**：`git stash push -- <自己的路径>` 把自己的部分收走，等对方提交后再 `stash pop`。
   代价最小，也最不容易出错。
2. **按 hunk 分离**：`git diff <path>` 取出完整补丁，删掉不属于自己的 hunk，重新生成干净版本，
   用 `git apply --cached` 只暂存自己那份；工作区保留对方的完整版本。
   hunk 的上下文行数会变，所以落盘后要 `git diff --cached` 再读一遍。
3. **同一行内混在一起**（两边都改了同一行）：无法按 hunk 分离，只能人工重建——把自己那一版写成
   一个“HEAD ＋ 只含我的改动”的完整文件暂存，对方的版本还原回工作区。这一步最容易出错，
   做完必须 `git diff --cached` 与 `git diff` 双向核对。

无论哪种做法，**不要**为了省事把自己的改动和对方的一起提交——对方的改动没有经过它自己的验证，
它的提交信息也不该由你写。

### 5.4 `git worktree`：隔离源码树，不隔离仓库

`git worktree add` 给一个工作区另开一套完整的树根（`PROJ_ROOT` 与它的 `build/`、`work/cache/`、
`work/log`、`work/tmp`），因此两套源码可以各自构建、各自跑矩阵而不互相踩。它是**分支级或长期并行
源码树**的工具，不是并行会话的工具。

**它挡不住会话间的事故，判据是 git 自己怎么分家**：

| 属于 | 内容 | 会话 A 的动作会不会碰到 B |
|---|---|---|
| 每个 worktree 自己一份 | 工作区文件、`index`、`HEAD`、`work/{cache,log,tmp}` | 不会（`reset --hard`、`checkout .`、`clean` 只影响它自己那棵树） |
| 整仓共享（common-dir） | 对象库、`refs/heads`、`refs/tags`、**`refs/stash`** | **会** |

第二行是本节真正的判据：`git stash` 写的是 `refs/stash`，`git rebase`／`--amend` 动的是共享 refs，
两者都在 common-dir 里。**换一个 worktree 不等于换一个仓库**，所以 §5.1 的禁止清单在 worktree 里
逐条照旧。把它当“我不在别人那棵树上，所以安全”的许可，正是它最容易造成的误判。

两个直接后果：

- **同一分支开不了第二个 worktree**。`git worktree add <path> master` 在 `master` 已 checkout 时被拒；
  唯一绕法是 `--detach`，但 detached worktree 的提交写进一个没人跟踪的游离 HEAD，`refs/stash` 仍然
  共享——隔离收益归零，只省下换分支的动作。
- **隔离的前提是先把工作落地**。让 worktree 真正起作用的不是它自己，而是 §5.2 的“落地即提交”：
  已提交的东西在对象库里，任何会话的 `reset`／`stash` 都碰不到。仓里至今唯一一次（未提交改动被
  另一会话的无路径 `git stash` 整体收走）正是 §5.1 的禁止操作被执行了一次，换 worktree 只会换掉
  被收走的文件所在的那棵树。

**成本**（实测，本仓）：一个 checkout 的源码树 288M；`build/` 901M、`work/cache/` 2.1G **按树各一份**。
所以新开一棵等于多一整份构建产物与缓存预算，外加一次 `build.sh --full`——`build.sh` 自己的读数是
7-17m，改一行源码是 ~2-5m。先问树要解决什么：**两个分支各自长期可构建**才值得开 worktree；
**两个会话改同一批文件**它一点忙也帮不上。

**工具的根判定依赖 `.git` 存在**：普通克隆里 `.git` 是目录，worktree 里它是一个几十字节的文本指针
文件，`work/lib/dir.sh` 与 `lib/repo.py` 都只判 `-e .git`／`exists()`，所以每棵 worktree 天然得到
自己的 `PROJ_ROOT` 与整份 `work/` 树。新增代码若把“本仓”写成“有 `.git` 目录”，它在 worktree 里会
静默指错树根——判据是 `.git` **存在**，不是它的类型。

## 6. 版本策略

**核心目标**：跟随上游 zig 版本，保持与现有 zig 代码库/项目兼容；
本 fork 是「最小侵入性增加 z 语义扩展」。

**版本格式**（semver build metadata，`+` 后不参与优先级比较）：

```
release：0.15.2+co
  zig2（bootstrap）：0.15.2+co.<commit_hash>
  stage3（测试对象）：0.15.2+co.<source_fingerprint>
```

- **patch 跟随上游**（不改上游版本号）：程序检查 `patch == 2`、
  `zig_version.order(上游) == .eq` 等均可通过——兼容性最优。
- **+co 标识 fork**：官方 dev 用 `-dev.N+hash`（pre-release，排序低于
  上游，可能被版本检查误拒）；我们用 `+co.<metadata>`（build metadata，
  与上游排序相等）——避免 pre-release 语义差异，兼容性更好。
- **metadata 随产物性质不同**：`+` 后参与缓存键，所以它必须跟随
  **该二进制自身的内容**而非仓库历史：zig2 只在 `--full` 时改变 → 用 commit
  hash；stage3 每次编辑编译器源码即改变 → 用源码指纹（`build.zig` 的 `sourceFingerprint`，
  与陈旧检查同一实现）。
- **缓存隔离**：cache manifest 以版本串为键，+co 后缀与上游/自家旧版区分，防撞键复用旧缓存条目。
- **缓存位置**：全部落在项目内，按“什么使之失效”分组（树、预算与裁剪见 §1.1）。构建缓存的失效点是
  **zig2** 变化，测试缓存是 **stage3** 变化；`run.sh` 的版本戳守卫在 stage3 变化时整删自用缓存，
  两者同处会把增量构建缓存连带删掉。清理一律**整删**，旋钮是 §4.3 的九条 `*_CACHE_MB`。
- **版本戳外置**：`run.sh` 的编译器指纹存 `work/log/.test-cache-stamp`，
  不放在缓存目录内——整删缓存会连戳一起删，下次运行便凭空触发一次无谓的双缓存全清。

**实施位置**：拼装只在 `build.zig` 一处——`zig2` 的 hash 由 `CMakeLists.txt` 的 `ZIG_VERSION_*`
块追加，stage3 的指纹由同一文件里的 `sourceFingerprint` 现算，没有调用方需要提供；机制与特殊覆盖
（`-DZIG_VERSION`／`-Dversion-string`／`-Dversion-metadata`）见 `build-guide.md`。**禁止**把版本串
硬编码进 `work/build.sh`，也禁止在任何一处重新实现指纹（脚本只查询
`zig build -Dprint-source-stamp`）——那会造出第二个构造点。

## 7. 代码纪律（高内聚·低耦合·最小侵入）

**目标**：`z` 语义对上游 `zig 0.15.2` 最小侵入；变体逻辑收敛在 lowering pass（`src/z_lowering.zig` + `src/z_lowering/`），各层仅留最小必要改动与门禁，
方便 `git diff --stat` 一键重放 `port` 到新版上游。

**模块门面与内部目录**：Zig 的 `pub` 只控制一个文件模块的导出面，没有包级私有。本仓新增模块沿用社区惯例：`foo.zig`
是唯一公共入口，`foo/*.zig` 是它的内部实现；外部只 import `foo.zig`，内部文件之间可以互相 `pub`，但门面本身只导出
真正对外的符号。该边界由 `import-boundaries` 门守护：它从上游基线推导哪些门面是本仓新增的，再从 AST 桥的 `call`
事实读 `@import` 实参，检查外部是否直接 import 内部文件、以及每个内部文件是否从门面可达；上游已有的嵌套门面例外
不追改，新增模块不得再制造例外。

**内部文件的命名**：文件名表达它的导出面，不按序号或层名。一个文件以 struct 或大驼峰 namespace 为主角时，文件名
与类型名逐字相同（含大小写），文件顶层就是该类型：用 `const Foo = @This();` 自引用，字段与 decl 直接写在顶层，不再套 `pub const Foo = struct { ... };`。`src/Air/Liveness.zig`、`src/Compilation/Config.zig`、`src/Zcu/PerThread.zig` 都是这个形状；import 方写 `const Foo = @import("Foo.zig");`，不取同名成员。该自引用是文件内部的名字，**不写 `pub`**：外部 `@import("Foo.zig")` 已经拿到同一类型，`pub` 只会多出一个同名导出。它在 AST 桥里是文件根声明而不是容器，所以不由声明事实审计；`pub-visibility` 门按根声明的 span 单独拦它。文件根声明按顺序排列：import 块与由 import 派生的 const alias 别名块在最前；随后是 `const T = @This();` 及其字段块（若文件有自引用）；最后才是其他声明。纯 namespace 文件没有自引用与字段块这一段。字段类型与字段索引常量放在字段块之后，不夹在自引用与字段块之间，也不放到自引用之前。`tidy-zig-layout.py` 会为自引用与字段块之间补空行，并在 `--check` 中检测违反上述顺序的形状（包括夹在自引用与字段块之间的声明；命名容器按全部直接声明——成员、直接方法、嵌套容器——检查同一形状）：只报错退出，不自动重排，位置由人手工决定。文件同名类型（`const T = @This();` 及其字段）紧跟 imports/aliases，放在其他声明之前，读者打开文件先看到主题。文件头的类型块只留给跨函数共享的词汇；只服务一个函数及其私有 helper 的支持类型放在该函数上方，不要因为“类型都在开头”而把它推到几十行之外。只被另一个文件调用、又不操作本文件主题类型或不属于本文件主题命名空间的 free function 是放错位置的信号：移到消费者，或成为主题类型的命名构造器/主题命名空间的入口（`CallSites.childSlotSummary`、`PlacementAudit.report`）。

不使用 `const Self = @This();`：fork 新增或改写的文件直接在类型位置写 `@This()`，`@This()` 已经足够短，且嵌套类型里再定义一个 `Self` 很容易出现内外两个同名别名。嵌套类型需要外层类型时，把 helper 收回外层容器或用显式类型名，不要靠别名穿透。上游沿用 `Self` 的文件不为此改动。
纯过程集合同样用 PascalCase 命名，文件本身就是那个 namespace：`FailureChannel.zig`、`AirView.zig`、
`TaskDrive.zig`、`Session.zig` 都可直接写顶层函数，不再套 `pub const TaskDrive = struct { ... };`。文件顶层已经是
一个 struct，`const TaskDrive = @This();` 只在该文件以 struct 为主角时使用；纯 namespace 不需要自引用。
union 与 enum 不能成为 `.zig` 顶层类型：顶层天然是匿名 struct，这种文件保留 `pub const Foo = ...;` 包装，
或把它收进某个 struct namespace，不为同名强行改造。只服务一个 owner 的小类型留在 owner 文件里成为 `Owner.Child`；
被多个文件独立引用的类型才单独成文件。

**import 风格**：模块一律作为 namespace 导入，写成 `const AirView = @import("./AirView.zig");`，调用点写
`AirView.tagOf(...)`、`Operands.find(...)`，让 owner 在阅读处可见。只有名字本身已经足够自明、namespace 只是
噪音的原语可以保留直接 alias：`abortCompilation`、`alwaysAssert`、`log`。大写类型与类型构造器
可以保留 `const BodyRef = AirView.BodyRef;`、`const FailureSink = FailureChannel.FailureSink;`，因为类型名本身就是契约；
其余 `const tagOf = ...`、`const airViewOf = ...` 这类函数 alias 不再使用。

**receiver 方法调用**：函数声明在类型 `T` 的命名空间内，且第一个参数是 `T`、`*T` 或 `*const T`（操作该
实例的 receiver）时，调用点写 `value.method(...)`／`ptr.method(...)`，不写 `T.method(value, ...)`。Zig 的
点号调用只是把首参放到点号左侧，声明仍是普通函数（`fn liveAcrossSuspend(graph: *SuspensionGraph, ...)`、
`fn build(plan: *Plan, ...)`），receiver 参数名不强制叫 `self`。**反例是对称关系或比较 helper**：
`InstLoc.sameBody(a, b)` 没有“操作 a”的不对称 receiver 语义，点号写成 `a.sameBody(b)` 反而让 b 退居次席；
这类两元关系保持 `Type.method(a, b)` 的 namespace 调用。静态入口与输入结构同理：`Type.eql(a, b, zcu)`、
`PointerFlow.analyze(input)`、`EmittedBody.check(options)`、`Storage.build(input)`。模块级自由函数
（如 `Operands.find(walker, ...)` 的 owner 是 `Operands` 模块而非首参类型）若要改成方法，必须先改声明归属，
不属本条。上游既有文件不为该风格批量改写；fork 新增或改写的 lowering 源码按本条执行。

**禁魔术值／禁补丁式修复**：架构正确优雅，bug 根治；考虑 port 到新版本 zig
的 friendly 程度（逻辑收敛到 lowering pass 内部，AstGen/ZIR/Sema/AIR/CodeGen 只做
最小必要改动）。

**禁用 `@constCast` 与契约式回收**：fork 新增或改写的代码禁止 `@constCast`，`@fieldParentPtr` 与
`@ptrCast` 也不得用来丢弃 const——const 限定是编译器无法在 cast 处验证的承诺，绕过它会把 bug
变成 UB。唯一允许的是契约式回收：值确实是某个可变外层对象的成员，这一成员关系是执行 cast 的
API 的文档化前提（C `container_of` 的形态）。这种 cast 只出现一处，doc comment 写明前提以及什么
使该值可变；参考实现 `Task.from_ctx`：入参必须是 live task 的 `ctx` 字段，该 head 由 `@spawn`
分配。其他位置一律用 `*const` 参数与 `*const` 结果。优先写 `@alignCast(@fieldParentPtr(...))` 而非
`@alignCast(@ptrCast(...))`：字段偏移 comptime 已知且可能非零，`@ptrCast` 会把指针指向错误字节却
仍然编译通过。上游既有文件不为本条批量改写。

**禁链式枚举强转**：不要直接写 `@enumFromInt(@intFromEnum(x))`。单个 `@intFromEnum` 或
`@enumFromInt` 各自只说明一侧（读值／构造），语义清楚；把两者串起来就是把一个 enum 的数字
直接当成另一个 enum（或同一 enum 的另一个值）的构造参数，类型系统不检查源与目标是不是同一个
域。`InternPool.Index`、`InternPool.Nav.Index`、`Air.Inst.Ref`、`Zir.Inst.Index` 等即使都写成
`enum(u32)`，也索引不同的表：一个的数值可以恰好等于另一个的某个条目，而 `get`/`put` 不会检查
来源，结果是静默答错或覆盖（同表的 function key 被 nav key 覆盖就是这样发生的）。同域转换优先
用类型自己的 helper（`toOptional()` 等）；确需同域原始运算（前驱、位运算、payload 解码）时，
把它收进一个具名 helper，helper 的注释写明不变量，并在那一行写 `// enum-cast: <原因>`；调用点
不得再写链式强转。门 `enum-casts` 扫 fork 新增行（对 `.git-upstream` 基线做 diff），未标注即红；
上游自己的强转不在本仓纪律内。

**命名**：方言专名见 §8.11；通用规则见 §8。本节的其余部分只管代码结构。

**结构体封装的输入参数（`input: XxxInput`）**：当函数需要多个相关参数、参数列表过长，或存在多个同类型参数而按位置传参容易错位（类型匹配使编译器可能放行，错误要到运行期才暴露）时，把输入收进专用结构体，参数声明为 `input: XxxInput`。类型名一律用单数 `XxxInput`（不写 `XxxInputs`），参数与局部量一律用单数 `input`（不写 `inputs` 等复数或带前缀别名）；字段用描述性名词，调用点用带字段名的结构体字面量传入，使对应关系在调用处自明。函数只有一个自然输入或参数列表本身已无歧义时保留普通参数，不为形式强套 wrapper。现行例子：`Storage.build(input: BuildInput)`、`PointerFlow.Flow.init(input: FlowInput)` / `PointerFlow.analyze(input: FlowInput)`、`FrameSignature.assertMatches(input: MatchInput)`、`TaskDrive.decodeDriveInput(...) -> DriveInput`。

**失败账本参数（`sink` / `failure_sink`）排在最后**：函数接收 `*FailureChannel.FailureSink` 时，把它作为参数列表的最后一个参数，业务输入与输出参数在前（例如 `LoweredTry.lower(sema, body_tree, lowered_try_of, failure_sink)`、`TaskSpawn.expand(pt, sema, out, sink)`）。这样以后插入或重排业务参数不会把账本指针夹在中间，调用点也能一致地把它读作“这次调用从哪里报错”。结构体里持有账本指针的字段与 `FailureSink.fail`/`absorb` 的接收者 `self` 不属于此条。

**owner 对象的字段访问与 API 边界**：这里的 owner 指持有可变状态、容器/表、阶段结果或内存所有权并维护其不变量的对象（`Session` 的各域子对象、`Plan` 的各规划子 owner，以及 `FrameLayout`、`FlatBody`、`SpillRecord`、`ParamFact`、`CallSites`、`ValueRequests` 等）。字段能否直接访问按字段本身和调用方式判定，不按字段数量或点号数量机械判定，也不要求为每个字段配 getter/setter。

1. **可公开字段与直接访问。** 一个字段可以作为 owner 的公开 API 面：它是可直接消费的最终数据/数据记录字段，或是一个独立子 owner／对象引用，调用方拿到它只是继续调用该子对象自己的 API，不需要解释 owner 的内部表示或组合其他状态。这类字段直接读写，不套只做 `return self.x`／`self.x = v` 的形式化 getter/setter；组合根/对象图字段如 `session.plan`、`plan.body_tree`、`plan.spill_record`、`session.flat_body` 属于此类，纯数据记录字段如 `CallSite.frame_ty`、`FrameAccess.frame_ptr_inst`、`ResultPointer.insts`、`ParamFact.entries` 也属于此类。视图门面（如 `Storage`）只把查询方法作为公开 API，它内部借用的 owner 指针不作为可直接取用的字段。字段可公开不等于任何用法都可直接取字段：如果调用方还需要查询该字段内部、对多个字段做派生/组合，或执行带时序/容量/所有权约束的动作，应走 owner 的方法。
2. **从使用方判定是否应提供 API。** 直接字段访问只应出现在调用方不需要知道 owner 内部布局也能写对的地方：读取最终数据值，或把子对象/只读数据记录交给下一步 API。只要调用方必须知道容器键类型、空值/越界约定、并行列关系、写入时机或生命周期，或者要对字段做二次查询、转换、派生、校验、合并、失效处理，这项能力就属于 owner；由 owner 提供能直接表达调用意图和最终结果的方法（查询返回最终值/`bool`/`?T`/只读切片，动作负责不变量和失败路径），不把内部容器或中间状态作为跨模块接口。同一字段路径或推导在第二个调用点重复出现时，也收归 owner。已有 `CallSites.siteOf`／`hasSite`、`Storage.callResultFrameSlot`、`SpillRecord.putSlot`、`FrameLayout.appendLocalSlot`、`LabelTables.continuationLabel` 是这一形态；例如 `spill_record.defs`、`flat_body.alloc_forwarded_loads`、`label_tables.join_label_of` 的跨文件直接操作属于缺口。
3. **叶子 owner 的内部状态不配形式化 getter/setter。** owner 自己持有的容器（list/map/索引表）、阶段结果、跨阶段写入的内部槽/句柄，以及带跨字段不变量、容量、所有权或借用约定的字段，其他文件只能通过 owner 的方法访问；不要为它们生成只做 `return self.x`／`self.x = v` 的逐字段 getter/setter，因为那既没有隐藏内部表示，也没有表达操作语义。方法按调用者的能力命名（`bodyCount`、`nextInBody`、`markAllocLoadForwarded`、`addDefinition`、`putSlot` 等），在 owner 内完成遍历、不变量、容量/所有权和失败处理。若确实是稳定且可直接消费的数据面，就按第 1 条把字段作为公开 API，而不是再套一层无意义的读写函数。
4. **对象图访问深度有限。** `Session`／`Plan` 这类组合容器只承载一层子 owner，最多两层对象引用（如 `session -> plan -> body_tree` 一类的字段导航止于子对象）；取子对象的字段本身可以直读，但再向下取叶子 owner 的内部容器/状态字段不再是对象导航，而是第 2、3 条的能力访问。需要三层以上 owner 字段链或穿透多个内部结构通常说明对象图分层过深或缺少 owner API，先把能力放回对应 owner 或调整所有权，而不是新增转发 getter 把深度藏起来。本条的“层”只数对象/数据字段的嵌套，不限制调用方法或读取方法返回值。
5. **API 归真正拥有状态的叶子 owner，公开面按跨文件需求决定。** 跨文件消费者需要的能力加在持有该状态的 owner 上；不在父对象（`Session`/`Plan`）上转发子 owner 已有的能力，只保留父对象自己拥有的跨 owner 组合动作或对账入口（如 `CallSites.childSlotSummary`、`PlacementAudit.report`）。只有另一个文件确实需要显式调用或命名的方法才写 `pub`；只在本文件内部使用的 helper、只为整理本文件步骤的辅助函数保持普通 `fn`，不要为测试或布局方便新增只在本文件使用的 `pub` helper。调用方已经持有目标 owner 时直接调用该 owner 的接口；只有不持有该 owner 或问题跨多个 owner 需要合成时，才走 `Storage` 的最终存储事实查询，不在同一文件里混用两种入口。
6. **短访问器允许 `pub inline fn`，但只限真正短的操作。** 单字段读取/设置、返回切片/布尔/指针的简单 getter、简单 setter 或纯转发可以写成 `pub inline fn`；这是允许的表达方式，不是必须套用的格式。不要为了风格批量把现有普通 getter 转成 `inline`；包含循环、解码、分配、失败处理、遍历或多个状态判断的方法保持普通 `pub fn` 或 `fn`。

**接口归口与链式访问（调用链 / 字段链）**：调用点是接口的使用者，不是补全目标模块内部形状的地方。出现以下任一形态，判为接口缺口，必须把能力收进拥有该状态或事实的模块：

1. **容器状态穿透**：经另一个模块或类型的字段操作其内部容器来回答语义问题（`owner.map.get`/`contains`/`put`，在 `owner.list.items` 上查询、追加或判定，集合、索引表、阶段状态表同理）。拥有者提供具名查询或动作接口（如 `CallSites.siteOf`/`hasSite`、`Storage.callResultFrameSlot`、`LabelTables.continuationLabel`），调用点不需要知道键类型、空值约定、成员存在性或写入时机。遍历本身就是能力时（按发射序遍历、整表对账、批量登记），由拥有者在内部完成，或提供明确的只读迭代入口；不把底层容器形态作为跨模块接口。
2. **转换链**：同一个表达式或同一个动作连续完成两步以上派生或转换（索引→类型→intern→引用；解码结果→字段→类型转换；构造→转换→消费），而中间值没有独立语义。掌握第一步事实的模块提供返回最终消费值的 helper（如 `TypeFacts.naturalPtrRef`/`ptrTypeRef`/`nullValueRef`、`AirView.typeOfIndex`）；调用点不重复 `.toIntern()`/`.toType()`/`internedToRef(...)`、空值回退或边界包装；上游已有的直接入口（如 `pt.intRef`）优先复用。
3. **临时视图或句柄外露**：查询需要从 live 表建立视图、偏移句柄或解码对象时，构造器留在拥有该表的模块内，公开面只提供“构造＋查询”合并的一步包装（`AirView` 的 `airOf` 私有，外部只调 `tagOf`/`typeOf`/`typeOfIndex`/`valueOf`/`mustLower` 等）；外部不得先取得视图或句柄再链式调用其方法，也不得把裸切片或中间对象返回给调用点跨增长使用。返回值承载借用时，由类型或句柄写明生命周期约束。

**判定顺序**（以“调用点是否被迫知道只有拥有者才知道的事实”为准，不按点号数量）：

1. 检查中间步骤是否暴露了内部表示（容器布局、键类型、空值或越界约定、阶段状态、借用生命周期）或两步以上转换的中间类型。任一为是即属拥有者接口缺口：补接口，删除消费端的穿透写法。
2. 同一字段路径或转换序列在第二个调用点出现时，必须收进拥有者并由所有调用点共用；不得靠复制局部别名扩散。
3. 若中间步骤可由拥有者直接命名并保证其不变量，接口返回消费者实际使用的最终形态（`bool`、`?T`、最终引用或句柄、只读切片），不返回内部表、中间类型或未决 `optional` 让消费者二次组合。
4. 不为缩短调用点而在消费者侧增加无所有权的转发包装；不因工具看不见某形状而改变真实契约要求的导出面、字段可见性或控制流来绕行（§7.2：可见性由真实外部命名需求决定，必要的 `pub` 不删，多余的 `pub` 不留，工具盲区修工具）。改接口的同一提交更新所有调用点、检查该形状的门与相关文档。

**不判为接口缺口的形态**：

- 直接读取纯数据记录的字段或上下文/身份字段（`CallSite.frame_ty`、`FrameAccess.frame_ptr_inst`、`SpillRecord.Def.def`、`param_insts.task`、`pt.zcu`、`sema.gpa`）：字段本身是值数据，不发生容器查询、派生或生命周期中转；
- 组合根或父对象读取直接子 owner 的对象字段并交给该子 owner 的方法（`session.plan`、`plan.body_tree`、`plan.spill_record`、`session.flat_body`）：这是对象图导航，不是字段封装缺口；子 owner 的内部状态仍按上面的 owner 规则经其 API 访问，不能把子对象的内部容器或阶段状态当作共享数据契约；
- typed 解码层按公开契约返回记录后的单次字段读取（`InstView.dataAs(...).field`），以及拥有者自身文件内对自身字段的读写；
- 作为算法参数整体传递的只读索引表（如 `&emission_order.pos_of`）：仅限整表交给分析函数的参数，不把按 key 查询、遍历或修改内部表当成合法用法；一旦出现后两种用法，仍按 owner API 收口；
- 只为缩短本文件内重复路径、没有跨所有权边界的局部别名；
- 子 owner 通过自己的公开 API 返回的只读切片/句柄：其借用约束由该接口声明，调用点不因拿到返回值而获得直写 owner 内部字段的许可。

**注释**：
- 每处新增首行 `// z-dialect：` 或 `/// z-dialect：` 段注，写清职责、时序与守卫原因；无注释的新分支视为未完成。
- `AIR` 新 `tag` 就是 `z_lowering.zig` 的输入契约，其余层只做防御透传；控制流展开不离开 lowering pass
  （Sema 只做发射层合成，`port` 边界见 `z-spec.md` 的“最小侵入”节）。

**瘦身铁律（编译期剔除，禁止删上游文件）**：删上游文件制造 git diff 噪音，上游更新 rebase 冲突爆炸。
一律：`dev.Env` 加环境分支 + `Feature` 开关 + 分发点 `dev.check`
（编译期失活）+ `Config` 静默强制 + CLI 忽略对应 `-fno-*`。

**Zig 语法要点**：块体 `for` 后禁 `;`；`zcall`/`zfn`/`zfor` 是关键字，作为枚举成员或标识符时必须写成
`@"zcall"`/`@"zfn"`/`@"zfor"`；tag 名 `z_call` 不是关键字，`.z_call` 可以直接写。
Ref 编码 bit31＝1 即指令号（先算术解码，勿猜）。

**格式化**：一律用仓库根的 `./zig fmt`（符号链接到 stage3）。系统 `zig`（stock 0.15.2）不认识
`zcall`/`zfn`/`zfor` 这些 fork 关键字，可能把 `@"zcall"`/`@"zfn"`/`@"zfor"` 的引号当成冗余去掉，随后 fork 直接
解析失败。`zig fmt` 只在同一编译器内幂等：fork 与 stock 的输出不同，且 stock 的输出**不能编译**。
同理，任何“拿系统 zig 试一下”的捷径在 fork 源码上都不成立。

### 7.1 `air_extra` 借用纪律

**背景**：`Sema.air_extra` 是 lowering 既**读**又**增**的单条数组，而 Zig 没有借用检查。
**在增长之前取下的切片，增长之后即指向已释放内存**——Release 下不填充也不检查，body 里会静默
留下任意残值（miscompile 且难查）。

**写法**：lowering pass（以及任何新增的 `air_extra` 写入方）一律
**先算容量 → 一次性 `ensureUnusedCapacity` → 再借用 → 全程 `Assume*`**；此后不得再出现可增长的
`addExtra`/`append`。body 一律经 `BodyRef`（偏移句柄，每次 `get()` 从 live 表重算基址）或
`BodyCursor`（循环形，每次 `next()` 重算基址）持有，禁止把切片绑在可能增长的语句两边。
**跨调用不借**：`resolveValue`／`ensureFuncBodyUpToDate` 会重入 Sema（经它到达另一个体自己的
`analyzeFnBodyInner`），切片与 `AirView` 不许跨过这类调用——借用门对跨文件调用假定 pure，
这一侧的合法性只能靠“偏移先存值、重入后再取表”写出来。

完整规则与门（`work/gates/check-borrow-lifetimes.py`）见 `docs/failure-handling.md` 的
“借用纪律”节，以该节为准；本节只记这条纪律本身。

### 7.2 代码是主，外围是派生

**判据**：日志 schema、门与工具脚本、取证与改名脚本、诊断文本、测试注释、活文档与讨论档，
都是代码的**消费者**或派生记录，不是代码的设计约束。一个更准确的命名、更统一的表示或更清晰的
结构若要求这些外围同步改动，同步改动就是该次改动的完成条件，不是可选项。

**范围与做法**：

- 日志事件名与字段名、`work/gates/check-log-schema.py` 的 allowlist、
  `docs/failure-handling.md` 的日志表，以及引用该符号的脚本、探针、测试与文档，必须与源码标识符
  同一批改完。
- 禁止“代码先改、外围留旧名”，也禁止“保留旧日志键以免动 schema”。旧名留在工具或文档里，
  就是一个看起来仍有效、实际已不匹配的锚点；读者或脚本按它行动时才会发现失效。
- 改名的完成证明是双向的：源码内用 `work/rename-identifiers.py`，全仓用
  `--verify-sweep` 证明旧名不再出现在 tracked 文件里；确有例外（改名审查档、第三方摘录）用精确
  `--except` 点名，不得整目录豁免。§8.10 的第 4 步是这条规则在命名审查上的具体流程。
- 外围不是“不重要”，而是“由代码派生”：它们可以也必须被改，只是不能反过来决定代码叫什么、
  日志长什么样。
- **工具的红先判真伪，再判归属。** 门、lint、审查脚本报红时，第一步是回答“这段代码在编译期或
  运行期错在哪”。答得出，红是真的，改代码；答不出、只是工具的解析到不了那里（分析能力边界），
  那是**工具盲区**，改工具。判据是红所描述的对象：描述的是代码必须守住的不变量（`work-tree` 的
  收纳、日志 schema、`air_extra` 借用、schema 锁步），照做；描述的是工具自己的视野（接收者类型
  推断不出来、类型逃逸路径没跟踪），去补视野。
- **禁止让代码形状迁就工具。** 因为一个门看不见某处调用而删掉真实契约需要的 `pub`、改导出面、
  拆函数、改命名、换控制流形状，属于本条的典型违反：它把工具的盲区写成了代码的事实标准，
  下一位读者会把被迫的形状当成设计结论。确需临时绕行时，两件事缺一不可：代码处注明“绕因是
  该工具的盲区”，并在 `docs/open-issues.md` 开条目写清盲区、修法与验收牙齿；没有这两条的
  绕行，按违反本条处理。
- **可见性由真实外部命名需求决定，不由门倒推。** 一个声明只在另一个文件的源码必须**显式命名**
  它时才加 `pub`：例如另一个文件要调用或读取它的名字，或公开签名、字段等跨文件契约要求调用方
  显式写出它的类型名；这个真实使用点就是 `pub-visibility` 的证据，必须有 `pub`。若外部调用点
  通过类型推断、字段访问或方法调用即可消费返回值，无需写出该声明或类型的名字，则声明保持文件
  私有；返回私有类型并由调用方以推断类型持有是正常形状，不要求为了能写出类型名而补 `pub`。
  同样，不得为了给 `pub-visibility` 门制造引用证据而在调用方补写显式类型标注（例如把
  `const x = owner.make()` 写成 `const x: Owner.PrivateType = owner.make()`）：推断类型足够
  就说明没有外部命名需求，正确修复是去掉声明的 `pub` 并保留推断，而不是用标注把多余的公开面
  钉住。门无法解析推断路径时按工具盲区处理（见上），不得通过加 `pub`、补类型标注或改调用形状
  来迁就工具。
- **工具是活的。** 补视野（多解析一种类型、多跟一条逃逸路径、多认一个调用形状）比在代码里绕
  更便宜，且修一次对所有后续代码生效；绕法只对当下这一处生效，并且会随下一次重命名或重构再次
  暴露。判断成本时按“同类形状还会出现几次”估，而不是只算这一次的改动量。

**真正的约束**：上游 ABI、`z-spec.md` 的语义与公开 z 语法是契约，不属于本条所说的外围；它们
变化时走各自的决策与兼容面。本条拒绝的是让派生记录反向约束代码，不是拒绝遵守 spec 与上游接口。

### 7.3 分类与分派：优先穷尽 switch，否则收敛到单点

**适用范围**：一段代码在回答“这个值属于哪一类、该走哪条路”，且类别来自一个编译期可知、
成员集合不随运行期增长的封闭定义域。单个条件判断、开放集合的成员查询不属于本节。

**首选：穷尽 switch。** 定义域是 enum、`union(enum)` 或由 enum 成员构成的集合时，默认写成
列出全部成员的 `switch`（谓词则让每个成员都出现在一个 `true` 或 `false` 的臂里，可分组）。
不要写 `x == .a or x == .b or ...` 这样的比较链，也不要写一个只列子集的数组再 `contains`：
它们没有完整性检查，新增成员会静默落入 `false`/`else`。穷尽 `switch` 把“新增成员后必须
重新决策”变成编译错误，并把每个成员的理由放在对应臂上（同组成员可以共用一个带注释的臂）。
`BodyKind.isColdLabelTarget` 是这条规则的样本：它按全部 `BodyKind` 分支，新增 body kind
会在这里编译失败，而不是静默落到 `false`。子集很大、或由数据推导而逐项臂不可维护时，按下面
的退化形状处理，并用审计补回完整性。

**`else` 的准入规则。** 本节只约束 `switch` 的 `else` 臂（`if`/`while` 的 `else` 不在此列）。
`else` 不是“省列几个成员”的语法糖：它放弃该 `switch` 对未列出成员的完整性检查，
所以能否使用只由定义域和剩余集合的语义决定，不由剩余成员当前多少决定。

1. **必须逐成员列全、禁止 `else`：本仓定义的闭集。** 条件类型是本仓定义的 `enum`、
   `union(enum)` 或其他带标签联合，成员全集由类型声明完整给出时（`BodyKind`、`RetLocation`、
   `LoadAnchorKind`、`State`、`CondBrHint` 这些都是），必须写成列出全部成员的 `switch`：同处理
   的成员可以合并到一个臂里，但要把成员名逐个写出，并在臂上写理由。即使剩余成员当前全部是
   `false`、`return`、`{}`、`null` 或 `abortCompilation`，也要逐项列出，不得用 `else` 兜底：
   新增成员必须让这里变成编译错误，迫使作者重新决策；`else => abortCompilation` 仍把“新增
   成员”从编译期错误降成运行期崩溃，同样禁止。谓词也必须让每个成员出现在一个 `true` 或
   `false` 的臂里（可分组）。上游定义的闭集 enum/union 若在本处做逐成员完整分派，同样按本条
   列全；只有第 2 条的“外部大表子集查询”才允许 `else`。

2. **允许 `else`：外部大表或开放域上的“剩余集合就是一条规则”。** 条件类型由外部定义或由
   外部事实推导、成员集合可达数百且不是本文件的逐项决策对象——例如 `Air.Inst.Tag`、
   `Zir.Inst.Tag`、`std.zig.Ast.Node.Tag`、`Token.Tag`、`InternPool.Key`、`ZigTypeTag`、
   `@typeInfo` 的 tag union，或 `anyerror`/推断错误集、整数、字符串、位集合等开放域——并且
   该 switch 只做子集查询/扫描，未列出的所有成员确实共享同一条语义（例如“所有非目标 tag
   一律忽略/返回 `false`/返回 `null`”“其余错误原样传播”“其余全部 fail-closed 为 `.escape`”）。
   允许 `else` 时必须同时满足：
   - **剩余集合本身是规则，不是默认值**：不得把某个合法特例藏进 `else`；`else` 不得把非法或
     未知输入接到一个有效动作（反例：`else => .loop_body`、`else => setBlockBody`）；
   - **注释写明剩余集合与理由**（紧邻 `switch` 或所在函数 doc）：未列出的成员是什么、
     为什么共享该处理、失败方向为何安全；若剩余成员中存在不能共享该处理的成员，必须单列；
   - **新增成员有覆盖保证或失败方向安全**：新成员不应静默沿用危险默认。优先把成员关系收敛到
     具名谓词/静态表（见下方“退化：单点收纳”）并用现有覆盖门、计数断言或全集单测保证新
     成员会变红；纯 fail-closed 的剩余规则（如未分类 tag 归 `.escape`）可以保留，但 fail-open
     地把未知 tag 当作安全/有效默认值的 `else` 不允许。

3. **错误 switch。** 条件类型是封闭错误集时按第 1 条逐项列出；是开放错误集
   （`anyerror`、推断错误集、`catch |err| switch`）时可用 `else => |err| return err` 一类
   剩余转发臂，但仍须保证剩余错误确实只有“原样传播/失败”这一种处理。

4. **`inline else`。** `inline else => |x|` 是编译器对全部剩余成员的穷尽捕获，不是静默默认臂：
   只要处理只由捕获到的成员按同一规则决定（如 `@sizeOf(@FieldType(...))`），就可以使用，
   不需要逐项列出；需要逐成员给出不同处理时仍按第 1 条列全。

5. **禁止的 `else` 形状（总结）。** 第 1 条闭集上的 `else`；逐成员决策或谓词上的 `else`；
   把未知/非法成员默认成有效行为的 `else`（fail-open）；未写明剩余集合与理由的 `else`；
   需要靠“以后新增的成员大概也适用”才能成立的 `else`。`unreachable` 不是合规的 `else`
   替代品：`src/z_lowering` 禁用它，其他 fork 代码也不得用它掩盖本应逐项列出的成员。

**退化：单点收纳。** 定义域不是 enum（整数、位集合、字符串、外部 tag 表、多维组合），或成员
集由外部事实推导（上游枚举、ABI/tag 表、探测结果）、逐个列举不可维护时，穷尽 `switch` 无法
承担完整性检查。此时把成员关系收敛到一个具名谓词或一张静态表（数组、
`std.StaticBitSet`、查找表），所有调用点只通过这一个来源回答成员关系。调用点可以取反使用
同一个谓词，但不得为同一分类另维护一份“非 X”的列表或第二个反向谓词。

**单点的义务。** 定义与理由放在同一处：表/谓词旁写清集合边界、排除项和来源（手写快照只能是
对账用的派生记录，不能代替推导）。尽量把可检查性补回来：对 enum 定义域，优先让完整性成为
编译期检查——按成员全集逐项分类，或用覆盖全集的 `comptime` 断言确认每个成员的期望分类；
子集表至少检查成员唯一且都在定义域内。不能编译期检查时，用遍历定义域全集的单测确认每个
成员的期望分类。定义域本身不能编译期枚举（如任意字符串）时，用代表性边界用例加来源对账，
不要求不存在的“全集单测”。

**不适用。** 单个布尔条件、真正的数值区间/前缀判断、集合内容在运行时才确定且编译期不可
枚举的查询，不强行改写成 `switch` 或表。判据是“成员关系是否只有一个所有者，以及新增成员
是否会让这个所有者显式重新决策”，不是把所有 `if` 都换成 `switch`；两个分支的互斥判断本身
不是比较链。

### 7.4 重入调用与互斥锁

**背景**：`Zcu.comp.mutex` 保护 Zcu 的跨函数表，而 `pt.ensureFuncBodyUpToDate` 会重入 Sema。
调用方必须在不持锁的状态下进入它，它返回时也不持锁。持锁的调用方若还要调用它，必须在调用前
解锁，并在调用后立即无条件重新加锁，再检查结果。

**写法**：

```zig
zcu.comp.mutex.lock();
defer zcu.comp.mutex.unlock();
// 持锁读取第一张表 ...
zcu.comp.mutex.unlock();
const ensure_result = pt.ensureFuncBodyUpToDate(callee);
zcu.comp.mutex.lock();
ensure_result catch |err| switch (err) {
    error.AnalysisFail => return err,
    error.OutOfMemory => return error.OutOfMemory,
};
// 继续在锁下读取或发布表
```

- 先把调用结果存进局部变量，再重新加锁，最后统一 `catch`／检查；不得把重新加锁只放进 `catch`
  或某条成功路径，也不得让 `try` 在未重新加锁时提前返回。`defer unlock` 覆盖所有出口，所以每条
  出口都必须处于持锁状态。
- 只需要在重入调用之后读表的调用方不要提前持锁（如 `CallSite.decode`）：直接调用，再在读取表的
  短临界区内 `lock`/`defer unlock`。先持锁读取、再解锁调用只用于首次查找确实需要锁的路径
  （如 `TaskSpawn.resolveRootRegistration`）。
- 重入调用前取得的表切片或 `AirView` 不得跨过调用继续使用，与 §7.1 的借用纪律同源；重新加锁后
  必须重新查表取切片。

### 7.5 可失败初始化与清理注册顺序

**警惕形状（第一步，只判形状）**：声明或字段的初始化表达式不是 `const x = try f();` 这种
“初始化表达式本身就是一次 `try`”的 one-by-one 形态，而是**在更外层复合表达式内部嵌入了
`try`**：`.{ ... }`、`T{ ... }`、`[_]T{ ... }`、函数调用实参、`@as`、算术／分支等任意复合
表达式内出现 `try`——不管出现了几个，**只有一个也算**。单个 `try` 也被列为警惕形状，是因为
在同一初始化表达式里很容易下意识再加一个 `try`；一旦前面字段已经获取资源，后一个 `try` 失败
时初始化还没有完成，声明后面的 `defer`／`errdefer` 都尚未注册，资源就泄漏了。

**所有权判定（第二步）**：命中警惕形状后，按求值顺序判断是否真有所有权风险：

- 在某个 `try` 之前，是否已经获取了需要清理的所有权资源（`alloc`/`dupe` 的结果、文件／句柄、
  需要 `deinit`/`close` 的值等）？
- 若没有（字段都是 interned index/ref、arena 内指针、纯值、参数 tuple 等），当前不泄漏，可以
  保留，但下次新增字段或新增 `try` 时要重新判断。
- 若前面已经获取资源、后面还有可能失败的求值，而清理尚未注册，则必须改写。注意 `defer` 在正常
  返回和错误返回时都会执行，但它和 `errdefer` 一样只在**注册之后**生效；字面量内部的错误发生在
  声明完成之前，所以两者都保护不了。

**安全写法**：先建立处于合法空状态的变量并立即注册清理，再用 one-by-one 的 `try` 填充：

```zig
var x: X = .{};
errdefer x.deinit(gpa); // 局部作用域清理用 defer，失败回滚用 errdefer，提前注册相同
x.left = try gpa.alloc(...);
x.right = try gpa.alloc(...);
```

- 默认状态必须是 `deinit` 可安全处理的空状态（空切片、`.empty` 等）；清理注册紧随声明之后，
  位于任何 `try` 或资源获取之前。
- 多个独立资源用 one-by-one：每次 `try` 成功后立即为该资源注册清理，再执行下一次可能失败的
  获取。
- 仅持有无所有权值（interned index/ref、纯值、arena 内指针、参数 tuple）的复合表达式可以继续
  按字面量初始化；判据是所有权，不是命中形状本身。
- 初始化完成后的多步骤构建、所有权转移或容器发布，另按 §7.8 的“失败点前置、发布后无失败点”排布。

### 7.6 Decl literal（声明字面量）

**定义**：decl literal 是 Zig 按**期望类型**解析命名空间的字面量写法。期望类型为具名容器类型
`T`（struct／union／enum）时，`.name` 引用 `T` 命名空间中的声明 `T.name`，`.name(args...)`
调用 `T.name(args...)`；结果类型仍由期望类型 `T` 决定。它只省略已经由类型确定的作用域前缀，
不改变声明的可见性、所有权或运行期行为。

与相近写法区分：

- enum literal `.member` 从期望类型（enum）的成员集合中取值；decl literal 把同一套“期望类型
  提供命名空间”的规则推广到类型的**声明命名空间**（函数、常量等）。枚举成员本身也是声明，
  因此 `.member` 与 `.fn_name(...)` 共享同一条按期望类型解析的原则。
- 匿名复合字面量 `.{ .field = ... }` 由字段名构造值，不查找声明，不属于 decl literal。
- 没有期望类型的上下文里 `.name` 无法解析，必须写完整的 `T.name`。

**规则**：

1. **构造器与归属明确的 helper 收进返回类型的命名空间。** 返回具名类型 `T` 的构造函数与
   分类 helper（例如产生 `Failure` 的函数）声明在 `T` 内；调用点在期望类型为 `T` 的位置写
   `.name(args...)`。不再把它写成文件级自由函数，再由调用点重复类型名或重复已经由命名空间
   表达的限定词（例如 `Failure` 词根）。例如 `sink.fail(...)` 的形参类型是 `Failure`，因此：

   ```zig
   pub const Failure = union(enum) {
       // ...
       pub fn decodeAir(comptime origin: []const u8) Failure { ... }
   };

   return sink.fail(.decodeAir("body-walk-br-join"));
   ```

   不写成 `return sink.fail(Failure.decodeAir("body-walk-br-join"));`：期望类型已经给出
   `Failure` 命名空间，调用点不必重复 `Failure.`，声明名也不再带 `Failure` 词根。

2. **命名空间承担类型名，声明名只表达动作或分类。** `T.name` 的 `name` 不重复 `T` 的名字或
   其词根；确有不同参数形态时保留实际的区分后缀（如 `decodeAir` 与 `decodeAirFmt`），不为
   缩短名称牺牲可读性。

3. **只在期望类型明确时使用 `.name`。** 调用点必须能从函数参数、返回类型、显式局部量标注或
   `@as` 等位置唯一读出期望类型；契约处的显式类型标注应当保留（如
   `const failure: Failure = .decodeAir("...");`）。期望类型不存在或不明显时写 `T.name(...)`；
   `anytype` 参数、无标注的 `const x = ...`、需要把函数声明本身作为值转交等位置不提供期望类型，
   不得靠删除类型标注或改宽参数类型来强推 decl literal。

4. **只收真正属于该类型命名空间的声明。** 判据是声明负责构造、分类或操作该类型；不要把无关
   工具函数塞进 `T` 只为缩短调用。跨文件调用要求 `T.name` 是 `pub`（仅靠类型推断消费、无需外部显式命名时不因此新增 `pub`，见 §7.2）；decl literal 不扩大可见性，
   也不绕过 `pub` 要求（`pub-visibility` 门把 `.name(...)` 调用视为对应 `T.name` 的使用）。

5. **可读性优先。** 省略前缀后，读者必须能就近看出 `.name` 属于哪个类型；若期望类型只能靠远处
   的控制流或调用链推断，写完整 `T.name(...)`。不要为了让 decl literal 成立而把清楚的原生类型
   契约改成 `anytype`，也不要用它隐藏跨模块归属。

**判据**：调用点能否只读“期望类型 + `.name(args...)`”就唯一确定被调声明，并让声明名不再重复
类型名或重复词根？两者都成立才用；否则保留显式 `T.name` 或在声明处说明归属。

### 7.7 深层嵌套类型路径的本地别名

类型路径层级过深且在同一文件反复出现时，在文件头或使用处附近建立私有类型别名，避免函数签名
与实现被长限定链淹没：

```zig
const LoweredAirViolation = Failure.Internal.Check.LoweredAirViolation;
```

- 判据是**可读性与重复次数**：路径跨越三个及以上层段（如
  `Failure.Internal.Check.LoweredAirViolation`）或在同一文件多次出现时，使用本地别名；单次出现、
  短路径（如 `ValueRequests.RetLocation`）保持完整限定。
- 别名只服务本文件，默认不写 `pub`；仅当跨文件契约要求外部显式命名它时才公开（§7.2）。别名名使用路径末段的
  完整语义名，不做进一步缩写；出现同名冲突时保留完整路径或加真实区分词，不为缩短而改名。
- 别名右侧保留完整路径作为唯一来源，让读者能直接回到定义；不得用别名隐藏跨模块归属或制造第二个概念名。

### 7.8 失败点前置与副作用发布顺序

**背景**：一个清理作用域（函数体、循环迭代、事务步骤）内可能有多个可失败操作，而局部
`errdefer` 或外层事务只按错误退出时的实际状态清理。若所有权转移或状态发布发生在更晚的失败点
之前，后一个失败会触发仍以旧状态为前提的清理：已交给容器的资源被局部 `errdefer` 再次释放
（悬垂/double free）、多个容器只发布了一部分、旧值丢失或已经对外可观察的状态无法撤销。
可失败不限于 `OutOfMemory`：解码、校验、`sink.fail`/拒绝返回、以及任何以错误离开作用域的操作
都是失败点。

**本质**：把作用域看作状态机。每个失败点都只能把状态带到两种合法后继之一：保持/回滚到操作前
的稳定态，或进入完全由清理契约覆盖的中间态；不能停在“新值已发布、旧清理仍生效”或“一半发布、
一半未发布”的中间损坏态，否则状态最终会不一致。把全部失败点前置到发布之前，就是让最后一个
失败点到正常退出之间不存在错误边。

**定义**：

- **失败点（failure point）**：在当前作用域内可能以错误退出的调用或分支，包括 `try` 传播的
  错误、`return error`、转为 `sink.fail` 的拒绝路径，以及可能失败的重入/锁操作等。
- **发布（publication）**：使新状态对清理路径、拥有者或外部变得可观察的写入：把资源所有权交给
  容器或另一个 owner（`map.put`、`list.append`、切片登记）、提交字段或替换/销毁旧值、登记
  全局表/索引/缓存、置完成标记、写日志或输出等。仅由当前事务及其子 owner 持有、失败时由
  owner `deinit` 或外层事务回滚完整释放/清空的写入（见下文“事务私有暂存”）不算发布。判据是
  错误退出时清理路径和外部看到的实际状态，而不是赋值语句的字面形式。
- **提交点（commit point）**：当前作用域内最后一个失败点。提交点之后直到正常离开该作用域，
  不得再出现任何可失败步骤。
- **事务私有暂存（transaction-private staging）**：只由当前事务及其子 owner 持有、尚未交给
  其他 owner/阶段或对外可见的状态；任一条目失败时，已写入的全部条目与半填容器由 owner
  `deinit` 或外层事务回滚统一释放/清空，无需逐条补偿，且条目内部不含另由局部 `errdefer`
  或其他 owner 负责的资源。对这类状态的逐项写入不构成发布。

**规则（先失败、后发布）**：

以下规则约束“发布”；事务私有暂存不是发布，逐项写入按本节的边界处理。

1. 进入作用域后的所有校验、解码、构造、分配、容量预留和其他可失败操作，都必须在任何发布
   之前完成。失败时状态必须仍处于前一稳定态，或完全由已注册清理覆盖的中间态。
2. 所有失败点通过后，用不可失败原语集中发布：先 `ensureUnusedCapacity` 再
   `putAssumeCapacity`/`putAssumeCapacityNoClobber`/`appendAssumeCapacity`，或普通赋值、
   swap。提交之后不得再 `try`，也不得调用可能失败的 helper。
3. 若某个操作本身既可失败又完成所有权转移或发布，它必须成为提交点（该清理作用域内的最后
   一个可失败步骤）；或者在此之前为这项发布登记显式补偿回滚。不得在它之后再执行可失败步骤，
   否则仍生效的局部 `errdefer` 会按旧状态清理已经发布的值。`errdefer` 绑定到声明所在的词法
   块：块内任意后续错误退出都会触发它，单独套一层块只有在块内不再有后续失败点时才有作用。
4. 所有权不变量：每个可能的错误出口都必须满足“每个资源恰好有一个仍对其负责的 owner”。
   资源进入容器后，原局部清理必须已随作用域正常结束解除（或显式转交），不能让容器拥有值而
   局部 `errdefer` 仍可在后续失败时释放它；局部仍拥有资源时，容器也不能留下指向它的条目。
5. 观测性副作用（日志、指标、对外输出、全局/索引表登记、完成标志等）放在所有可失败步骤
   之后，因为它们通常不能靠 `errdefer` 撤销。若外层事务（如 `AirSnapshot`）覆盖某类写入，
   仍须保证该写入在事务回滚范围内，且清理按发布后的状态执行。

**边界：事务私有暂存不是发布。** 判据是错误退出时清理路径、其他 owner/阶段与外部实际看到的
状态，而不是代码是否两阶段或某次写入之后是否还有 `try`。符合“事务私有暂存”定义的写入不是
发布：可在循环内逐项 `try append`/`try put`/`try appendLocalSlot` 后继续执行其他可失败步骤，
不要求为了形式改造成两阶段，也不要求为此新增整批 `ensureUnusedCapacity`。容量预留只看后续
接口或借用规则的契约，不看暂存写入是否“看起来需要原子性”：只有后续消费方确实要求不可失败
写入（例如已借出的 `air_extra` 切片须先整体预留，或 `Session.publish` 要把两张 Zcu 表一次
提交）时才在前一阶段预留；写入本身是当前阶段的 `try append`/`try put` 时，无需提前整批预留。
出错时由所有者 `deinit` 释放半填表、由外层事务回滚恢复 AIR 并撤销发布（例如 `Session.deinit`
+ `Session.rollback`）。

这条边界不适用于以下情况，它们仍构成发布，必须按规则 1–5 前置失败点或登记补偿回滚：

- 资源已交给比当前作用域活得更久的 owner/容器，而局部 `errdefer` 仍会释放它，或清理逻辑
  仍按旧状态运行；
- 多个配套表/字段中任一写入已对外可见、被其它阶段读取，或失败后所有者仍存活且不整组丢弃；
- 覆盖/销毁旧值、登记全局或跨函数表、写日志/指标/对外输出等无法由该作用域清理撤销的副作用；
- 清理本身不能安全释放半填状态（例如容器已接管指针，局部清理仍会释放同一资源）。

两阶段写法是**发布阶段**的操作纪律，不是对所有循环写入的默认要求：只有当状态已经或将要对
其他 owner/阶段或外部可见时，才要求把配套发布的全部失败点前置，并按固定顺序用不可失败原语
提交。外层事务回滚只在它确实覆盖该 owner 与该表、且失败路径必然执行 `deinit`/回滚时成立；
若失败后所有者仍存活并会被复用，或已写入内容会被下一阶段读取，则不适用本边界。

**典型陷阱模式**：

- **所有权转移后仍有失败点**：`try map.put(gpa, key, value);` 成功后 `value` 已归 map 所有，
  但随后同一个带 `errdefer value.deinit(gpa)` 的作用域里又执行 `try list.append(gpa, key);`；
  后者失败时局部 `errdefer` 释放 map 中的值，map 留下悬垂记录并在最终清理时再次释放。
- **多容器/多字段只发布一半**：向主表 `put` 成功后，向索引表 `append` 或写下一个字段时失败，
  主表已有记录而索引/配套字段没有；失败回滚只看到一个半发布状态。
- **先销毁/覆盖旧值再执行可失败步骤**：`old.deinit(); self.current = try build();`，或先
  覆盖 owner 的字段再执行后续可失败登记；失败后旧值已丢失，或新值被局部清理与 owner 清理
  双重释放。
- **先标记/输出后验证**：先置 `published` 标记、写日志/输出、登记全局表或追加对调用方可见的
  结果，再执行可能拒绝的校验或分配；拒绝路径无法撤销这些副作用。
- **复合初始化内嵌多个 `try`**：`const x = .{ .a = try alloc(), .b = try alloc() };` 尚未注册
  清理，第二个失败泄漏第一个；见 §7.5。
- **批量循环中逐项转移后在同一个清理作用域内继续失败**：前一项的所有权已移入容器，局部
  `errdefer` 仍在后续失败时生效；或前一项未转移而外层容器清理不知道它。
- **只按 OOM 检查失败路径**：拒绝/校验失败同样触发 `errdefer`；任何错误出口都要按发布后的
  实际状态检查所有权。

**正确做法**：

```zig
// 1. 准备与预留：所有可失败步骤；局部资源仍由 errdefer 保护，目标容器尚未改动
var record = try decodeRecord(...);
errdefer record.deinit(gpa);
if (needs_index) try index.ensureUnusedCapacity(gpa, 1);
try table.ensureUnusedCapacity(gpa, 1);

// 2. 提交：全部不可失败；所有权在 put 时交给容器，随后作用域正常结束
table.putAssumeCapacityNoClobber(key, record);
if (needs_index) index.appendAssumeCapacity(key);
```

- 对发布优先“两阶段”：第一阶段只做可失败操作和容量预留，第二阶段只做不可失败的发布。发布
  多个互相配套的结构时，全部预留完成后按固定顺序发布，不在两次发布之间插入 `try`。
- 无法预留或拆出不可失败接口时，让可失败的发布调用成为该 `errdefer` 作用域的最后一步，并
  立即正常离开作用域；后续可失败步骤只能由外层负责清理已发布容器的 owner 承担。或者在发布
  前登记精确的补偿回滚，使失败时先撤销发布、再释放局部资源，且两者不重复清理同一资源。
- 每次新增 `try` 或新增一个 owner/容器时，按“所有错误出口上每个资源由谁负责”复查一遍；
  成功路径与失败路径都必须恰好清理一次。

## 8. 命名规范（术语 · 表示法 · 失败通道）

**判据**：名字是读者唯一的接口说明——只读名字就要能选对类型、选对分支、知道失败走哪条路。
按名字得出错误结论是缺陷，不是风格偏好；反过来，为“整齐”给不歧义的名字加限定词，或为“简短”
把读者需要解码的词压掉，是同一个错误的两个方向。

三条纲领：

1. **名要副实**：名字说它是什么，它就得是什么（类型、角色、失败通道）。
2. **一个概念一个词**：同一个词不指两个概念，同一个概念不换三个拼法。
3. **限定词只为消除歧义**：结构名已经限定角色时不重复（`TaskAbi.Head.result_ty`，不是 `task_result_ty`）；
   同一作用域里真有两个角色时才加（`callee_result_ty`、`resolved`）。

### 8.1 一个概念一个词

| 概念 | 用 | 不要用 |
|---|---|---|
| 识别期/解码期的记录 | `site`（`CallSite`、`SpawnSite`；`z_yield` 位置见 `BodyTree.yieldInsts`） | `station`；用 `site` 指运行期 |
| 运行期挂起位置 | `suspend point`（挂起点）/ `suspend_ordinal`（序号）/ `resume`（恢复） | 用其他词重开一套 |
| 块参数（源 block/inline join、合成 loop-switch head 与 stack 参数 merge） | `block_param` / `BlockParams` / `z_label(T)` / `z_br(label, arg)` | 已退役的值容器概念不再作为术语 |
| z 方言的 AIR 指令 | `z instruction`；代码局部量用 `z_inst` | 用 `pseudo` 指 fork 的具体 z 指令；`pseudo` 只留给上游/汇编伪操作与历史记录 |
| 未展开的 z 指令 | 集合 = `frontend z tag`（`Air.isZFrontendTag`）；实例 = `unlowered z instruction` | 用 `z instruction` 概括 inserted `z_label`/`z_br` |
| `.alloc` 指令 | `alloc`（`alloc_insts`、`alloc_stack`、`alloc_frame_requests`、`alloc_frame_slots`、`ValueRequests.classifyAllocs`） | 用 `local`／`locals` 指它：`locals` 是帧里的组（六个 `FrameSlotSource` 之和），`.alloc` 只是其中一个成员 |
| `alloc` 局部进帧 | `promotion`（`PointerFlow.PromotionReason`、`alloc-promotion:`） | `demote`（本仓退役；LLVM 里它是 register→stack）；也不与值级 `spill` 混用 |
| 跨挂起值经帧槽传递 | `spill`（`SpillAnalysis.analyze`、`SpillRecord`；一个寄存器值跨挂起停车）。协程 lowering 的原义，与 LLVM `coro.outside.frame` / GCC `coroutines.cc` 同源 | 把它当成一种 `placement` 取值（没槽的值不构成放置）；`ssa`（AIR 不是 SSA） |
| 寄存器值放置 | `register-value-placement:`（`total` / `direct` / `frame` / `*_bytes`；`direct` = 读者直接读产生它的指令，`frame` = 跨挂起停车在 `locals` 槽；没有 `stack`，与 `resume-value-placement` 同形）；分母是**有运行期位**的寄存器值定义 | `register-values`（比率形不是放置形，家族里其余五个都叫 `-placement`）；用 `spilled` 当档名（它是动作，档名要说放哪） |
| 帧内局部存储组 | `locals`（帧组名、`appendLocalSlot`；含 promotion 进来的 `var`、编译器生成的局部与被 spill 的寄存器值） | 与保住栈籍的 `alloc_stack` 混为一谈；另设 `spills` 帧组（同一类存储按“为什么进帧”分组，而版本是放置的属性不是版式的属性） |
| 帧槽的来源 | `FrameSlotSource`（`alloc` / `call_result` / `resume_value` / `block_param` / `register_value` / `ret_slot`；一个槽一个来源，组内字段数 = 六者之和） | `Kind`／`Reason`（成员答的是“谁的存储”，不是“判据是什么”；判据名只有 `crosses_suspend`）；`loop_switch`（head 是 `BlockParams` 里的合成块参数，`block-param-placement` 报 `direct`，不占帧槽也永不进 `FrameSlotSource`；stack 参数 merge 同理） |
| 函数的输入参数集合 | `input: XxxInput`（类型名、参数名与局部量均用单数；字段名直接说明各输入） | `inputs`／`XxxInputs`；多个同类型位置参数并列 |
| 失败账本的引用 | 局部量／参数 `sink`；per-body 对象字段 `failure_sink`（与类型 `FailureSink` 同名）；写入口 `FailureSink.fail` | `failures`；把账本叫 `failure`／`error`；字段与局部量混用同一名字导致遮蔽 |
| 帧内存储槽 | `slot`（`alloc_frame_slots`、`spill`、`child_slot`、`param slot`） | 用 `slot` 指出参（出参叫 `out`） |
| 值在生产者与消费者之间放在哪 | `placement`（`<kind>-placement:`、`PlacementAudit.report`；取值 `direct` / `stack` / `frame`，每类值只拥有其子集；日志总数 `total`、放置计数 `direct` / `stack` / `frame`、字节 `*_bytes`；源码变量仍按 §8.3 用 `*_count`） | `tier`（等级词，且本仓曾指按需提升）、`ladder`（隐喻）、`off_frame`（不是放置）；`location` 只指放置解析出的地址 |
| `ret_ptr` 的返回位置决策 | `ValueRequests.RetLocation` / `ValueRequests.ret_location` 是 tagged union：`none` 无 payload、`direct: Type`、`frame: Type`；布局槽为 `ValueRequests.ret_frame_slot`（`Storage.retFrameSlot()` 查询），prologue 填写的字段指针为 `FlatBody.ret_frame_slot_ptr`，槽来源为 `FrameSlotSource.ret_slot` | `result_location` / `ResultLocation`；不要与 ABI `result_ptr`、`callResultLocation` 混用 |
| 跨作用域的容器名 | 三种含义各带限定词：**body container**（控制流 tag 与子 body）用 `TagSets.body_container`／`isBodyContainer`／`bodyContainerToken`；**cycle container**（preheader load 锚点）用 `cycleContainer`／`LoadAnchorKind.cycle_container`／`anchor_kind=cycle_container`。两者定义见 `glossary.md` | 类型名、enum field、函数名／API 和日志 token 里用裸 `container`；唯一豁免是无歧义短作用域内的局部变量 |
| 帧槽的读取者（操作数读该槽的指令） | `reader`（`groupReaders`、`isEmittedRead`；日志计数 `readers`） | 用 `load` 指读取者；代码里把 reader 另叫 `consumer` 一套 |
| 帧槽的读回指令 | `load`（`LoadAnchor`、`LoadAnchorKind`、`LoadSummary`、`insertSlotLoads`、`*-load` 事件；一条 load 可服务多个 reader） | 用 `read` 指 load 指令；把 `readers` 叫 `loads`，或把 `readers` 叫 `uses`（那是操作数出现次数，不是 reader 数）；把 `.direct`／zero-width 的读也叫 load（它们没有 load） |
| 值存活的执行段 | `segment`（发射序 CFG 上不穿挂起点的一段执行；`SuspendCrossing.none` 就是“读与定义同段”） | `run`（已退役：太泛，且与 `run-*.sh` 和普通动词冲突）；`segment number`（退役的线性近似，`seg_of`） |
| def 与 use 之间的挂起关系 | `SuspendCrossing`（`classifyCrossing` 的 `.crossing` 四态：`none` / `forward` / `back_edge` / `unknown`；`none` 是保住栈籍的那一档，也是 spec 的“同 segment”）；同一对指令两问时不叫 `crossesSuspendBothWays`，叫 `isSameSegment`（对称二元关系，用 `is*` 而非动词族，`true` 就是“可留栈”） | `Separation`（与 separation logic 撞名，且把一次分类说成分析对象）、`separatedBySuspend`（同一概念的第二拼法）、`noSegmentHoldsBoth`／`bothWays`（把对称关系说成状态描述，且暗示 `or`，与实现的合取相反）、`AcrossSuspend`／`LiveAcrossSuspend`（介词短语不是名词，喂不出四态；`across` 是上游谓词位，`live` 会假指 liveness） |
| per-zfn lowering 事务 | `Session`（局部量 `session`：持有 transaction snapshot、发布标记、`plan/call_sites/value_requests/spawn_allocs/param_fact/frame_layout/storage/flat_body` 与 scope facts） | `BodyPipeline`、`Context` |
| 规划层状态容器 | `Plan`（`session.plan`：持有 `body_tree`、`label_tables`、`block_params`、`emission_order`、`spill_record`、`graph`、`lowered_try_of`、`missed_refs`） | `PlanSession`、`PlanRun`、`run`、`segment` |
| 标签与续点表 | `LabelTables`（`plan.label_tables`） | `FlatPlan` |
| 存储查询视图 | `Storage`（`session.storage`；借用 `frame_layout: FrameLayout` 与各值族 owner 的只读门面；`Storage.build` 只负责布局槽分配；只暴露最终存储/帧形状查询，不返回 owner 指针、策略表或独立审计来源） | `SlotLayout`；把该对象叫 `layout`；把集合放回视图当数据 owner |
| 跨阶段 call 策略 | `CallSites`（`session.call_sites`：解码站点、stack merge 站点、child/StackParams 摘要、call-result/取消/零宽调用策略） | `PlanTables`、裸 `Tables`、`SessionTables`（已退役） |
| body 派生放置请求与判决 | `ValueRequests`（`session.value_requests`：`alloc_insts`/`ret_ptr_insts`/`resume_value_requests`/`resume_value_zero_width` 与 `alloc_stack`/`alloc_anchor`/`alloc_frame_requests`/`alloc_frame_slots`/`resume_value_direct`/`resume_value_frame_requests`/`resume_value_frame_slots`/`ret_location`/`RetLocation`/`ret_frame_slot`；`build` 一次收集，判决在 emission 表后） | `PlacementTables`、裸 `Requests` |
| spawn 追加栈分配 | `SpawnAllocs`（`session.spawn_allocs`：spawn 展开登记的 per-site `StackParams` `.alloc` 集合） | 放进 `ValueRequests.alloc_insts`／`Plan` 派生表或放入 `Storage` 视图 |
| 发射态 | `FlatBody`（`session.flat_body`：emitted_body/writer/marks/splices/frame access/prologue→emitter maps/`ret_frame_slot_ptr`/entry-zone storage handles） | `EmissionState`、`BodyEmission` |
| 发射序及其坐标表 | `EmissionOrder`（`order` 是序本身；`pos_of` / `body_of_node` / `first_of` / `next_in_body` 按它编号，`users` / `branches_of` 以同一批指令为键） | `OrderWalk`（把记录与构造动作混成一个词） |
| 子调用一侧 | `child`（只指子帧与 `frame.child` 槽）、`callee`（被调函数）；`child frame` 是布局关系，不创建新 task | 两者混用；用 `child` 指结果或被调函数；`子任务`/`child task`（task 之间没有父子关系） |
| 调度实体 | `task`（整块分配：head + root frame；`@Task()` 只是 head 类型） | `子任务`/`subtask`；用 `Task` 指整块而非 head 类型 |
| 源语义返回类型 / 结果位置 | `user_ret` / `result_ty`（zcall 与 spawn 两侧都用 `callee_result_ty`；帧类型用 `CallSite.frame_ty` / `SpawnSite.frame_ty`） | 单字母 `R` |
| 调用侧实参 / callee 侧形参 | `user_args`（`CallSite` 的 `[]UserArg` 元数据、`SpawnSite` 的 `[]CallArg` 带值 ref）/ `user_param_insts`（`.arg` 序列） | 用 `user_args` 指 callee 的 `.arg` 序列 |
| 发射器正在拼的平坦输出体（未提交前的那条指令序列） | `emitted_body` | `z_main`（pass 自己的输出不挂方言前缀）；也不用 `lowered_body` 称呼它 |
| 提交（`setMainBody`）后的整份 AIR（main block ＋派生的体表） | `lowered_air` | `lowered_body`（把两者当同义写法，会让一个拼法指两个对象） |

`Air.hasZTag` 回答“还有任何 z tag”，frontend z tag 用 `Air.isZFrontendTag`，inserted 用 `Air.isZInsertedTag`，
待展开族用 `needsExpansionTag`；不要让一个谓词同时承担这三种问题。跨结构复用同一个概念必须同名：
`user_args` 是调用侧的实参记录，callee 侧的 `.arg` 序列叫 `user_param_insts`（形参槽的来源，
不是实参记录）；`UserArg.param_ty`/`CallArg.param_ty` 是 callee 声明的类型，`CallArg.ref` 是发射
时从 live AIR 取的值引用。换名只有一种正当理由：角色真的不同。

**同一个量一个名字**：一个值在同一文件被两处读取时不得两个拼法（`state_ptr` 与 `state_ptr_idx`
并存，迟早只改一处）。save/restore 写 `prev_<field>`（`prev_z_defer_depth`）；token 局部量按
关键字命名（`zcall_token`，同 `comptime_token`）。

### 8.2 名要副实

按三类事实核对：

- **类型**：`_ty` 是 `Type`，`_ty_ref` 是承载类型的 Ref，`_ref` 是值 Ref，`_inst` 是 `Air.Inst.Index`，
  `_pos` 是列表位置，`_count` 是计数、`_len` 是长度。索引槽不要写成过去分词（`z_ctx_validated`
  读起来像布尔；布尔才用 `is_`/`_failed` 形态）。
- **动作**：`find*` 只查、`locate*` 返回 `InstLoc`（body + 位置）、`emit*` 追加 AIR、`expand*` 把 z 指令
  展开成普通 AIR、`rewrite*`/`redirect*` 原位改操作数；`arm` 只给 CFG 分支臂（`emitCondBrArm`／`emitTryArm`），
  控制流路径的注释用 **path**。定位族服务任意 AIR 指令（spawn 的 alloc、
  inner `.call`、用户实参也走 `locateBody`），所以 `InstLoc`/`locateBody`/`spliceAtLoc` 不挂
  `z`/`pseudo`；只有确实只接收 z 指令的参数/局部量才叫 `z_inst`。动词与动作不符，读者就会在错的地方找代码。
- **角色**：名字里的名词要与实际角色一致。判据是把它读回代码：只靠名字能不能选对字段、类型、分支。

新代码不得出现的四种形状：

| 错误形状 | 正确形状 |
|---|---|
| 名字写 `_pos`/`_idx`/`_count`，实际是另一种量 | 按实际量选后缀：位置 / 序号 / 计数 |
| 名字写 `_ty`，值是 `Air.Inst.Ref` | `_ty_ref` |
| 用隐喻或形容代替对象（`casted` 一类） | 直接写对象与动作（`frame_ptr_inst`） |
| 谓词写成名词，或把 `Is` 夹在中间 | `is*`/`has*`/`needs*`，`Is` 在词首 |

### 8.3 后缀速查

| 后缀 | 含义 | 例 |
|---|---|---|
| `_ty` | `Type` | `frame_ty`、`declared_ty` |
| `_ty_ref` | 承载类型的 `Air.Inst.Ref` | `ptr_ty_ref` |
| `_ref` | 值 `Air.Inst.Ref` | `task_ref`、`null_opt_anyopaque_ref` |
| `_inst` | `Air.Inst.Index`（指令值） | `pc_ptr_inst`、`store_target_inst` |
| `_idx` | 偏移/序号/InternPool 索引/循环下标 | `case_idx`、`inst_idx`、`param_idx` |
| `_label` | 标签号 | `then_label`、`continuation_label` |
| `_slot` | 单个帧/存储槽（版式单元） | `child_slot`、`param slot`、`appendLocalSlot` |
| `_stack` | 放置的栈档（集合；或映射到入口区 alloca 的指令） | `alloc_stack`；`call_result_stack` |
| `_frame_requests` / `_frame_slots` | 放置的帧档请求列表 / 对应的帧槽映射（值是槽号） | `alloc_frame_requests`/`alloc_frame_slots`、`call_result_frame_requests`/`call_result_frame_slots`、`resume_value_frame_requests`/`resume_value_frame_slots` |
| `_direct` | 放置的就地档（集合；值不占存储，读者就地读产生它的指令） | `resume_value_direct` |
| `_pos` | 指令列表中的位置 | `first_call_pos`、`slot_pos` |
| `_loc` | 指令位置记录（`InstLoc`：body + pos） | `inst_loc`、`spawn_inst_loc` |
| `_body` | body 种类/编号 | `then_body`、`body_id` |
| `_count` / `_len` | 计数 / 长度 | `param_slot_count`、`args_len` |
| `_of` | 以容器键（指令 / body id / node id）查值的表或数组；`_of` 前是被查出的值 | `pos_of`、`body_of_node`、`first_of`、`lowered_try_of`、`branches_of`、`suspend_ordinal_of` |

`_inst` 与 `_idx` 按语义二分：指令值用 `_inst`，偏移、序号与池索引用 `_idx`（上游同构：
`block_inst` 对 `field_idx`）。上游已有的 `*_index` 拼法（`func_index`、`interned_index`）保持
原样：它们是上游 API 的名字，不是本文件另造的第二套后缀。标签号用 `_label`，不用 `_id`；`_id`
只给真正的主体标识（`body_id`、`tid`）。后缀用来**区分相近概念**，不是仪式：声明处已写死类型、
上下文没有同类词竞争时不必强加（`const store_target: Air.Inst.Ref` 就叫 `store_target`）。
`_loc` 是位置记录，不是单个位置；只有位置本身才用 `_pos`。

`_ty` 是字段与局部量的后缀；函数名返回 `Type` 时写全 `Type`（`driveStatusType`、`pcSlotType`），
不缩成 `Ty`：函数名没有声明类型可以兜底，缩写只能靠读者解码。

### 8.4 动词与失败通道

| 动词 | 语义 | 失败通道 |
|---|---|---|
| `alwaysAssert` | 断言原语：always-on 布尔不变量 | 失败走 `abortCompilation` |
| `require*` | 值位置必有值的解包（目前只有 `requirePresent`：查表想必命中的 optional） | 缺失走 `abortCompilation`；它是 `.?` 的唯一替代，`.?` 本 pass 禁用 |
| `assert*` | 高层具名断言（结构上用户形状不可能使其为假） | panic，经 `abortCompilation` |
| `check*` | 判定 | 返回 bool/原因；检查自身拥有已分类失败时 `return sink.fail(failure)`（产出 `error.ZLoweringFail`），由调用方传播或回滚 |
| `fail*` | 已知失败点的 fail-fast（写诊断/返回错误） | 返回错误/诊断；不再继续 |
| `failIf*` | 条件型失败（函数自己检查条件） | 返回错误/诊断；条件在函数内 |
| `report*` | 只出诊断/日志 | 不改状态 |
| `note*` | 把一次观察记入分析状态（判定表/理由表） | 不写用户可见诊断、不改 AIR、无返回值 |
| `place<值>` | 决定并记录一个值的放置 | 不写诊断；放置决定进表 |
| `settle*` | 在发射表就绪后把 owner 的放置/策略表一次定稿（`ValueRequests.settle`、`CallSites.settle`） | 不写用户诊断；判决进 owner 表；失败只传播分析/OOM |
| `serve<reader>Reads` | 把每个 reader 接到它该读的值上：铺 load，或（zero-width）指向类型唯一值 | 不写诊断；`insertSlotLoads` 是其中的共享插入，不产生 load 的回退也用此动词 |
| `log*` | 只写一行调试 transcript（`log.debug`） | 不改状态；用户可见诊断与度量报告走 `report*`；可把它记录的那个值原样返回（`AirChecks.logViolation`），让调用点一行写完日志与结论，不得借返回值计算新结论 |
| `.decodeAir` / `.decodeAirFmt` / `.decodeCallee` / `.operandWalk` / `.decodeDrive` / `.emittedBody` / `spawnRefusal` | 记录失败原点并返回 `Failure` | 返回值；日志与原因同源。前六个是 `Failure` 命名空间内的 `pub` 声明，调用点在期望类型为 `Failure` 处按 decl literal 写成 `sink.fail(.decodeAir(...))`（§7.6），直接返回 `Failure`；`spawnRefusal` 把它交给 `sink.fail` 并返回 tag。第一个失败的记账只在 body 边界的 `FailureSink.first`。前两个写 `.decode.air`（读不动拿到的体），`.decodeCallee` 写 `.decode.callee`，`.operandWalk` 写 `.check.operand_walk`（走查自己的覆盖检查），`spawnRefusal` 只有带尺寸或对齐的那两档进 `shape`（第三个参数 `?Failure.Shape.SpawnLimit` 就是分类开关，不是可选载荷） |

`report*` 与 `log*` 的分界是**读者**，不是日志级别：`report*` 产出的是人或工具当作证据读的东西
（`errMsg`/diagnostic note、门与仪器解析的 `*-placement:` 度量行、`frame-padding` 统计），
`log*` 只写调试 transcript（如 `air-check`），删掉它不改变任何消费者。
`note*` 与两者的区别是它改变后续决策：观察进了判定状态，但既不产出诊断，也不改 AIR。

- **同一失败语义只有一个通道**：形状不支持走 `error.ZLoweringFail` + `sink.fail(failure)`；编译器自检走 `check*` + 回滚，
  拒绝同样经 `fail`；内部不变量或门后不可能走 `abortCompilation`。
  `Zcu.SemaError!bool` 里 `error` 是分析失败（OOM/AnalysisFail）、`false` 是普通判定，语义不同，可以并存。
- 拒绝不是值：`Failure` 只作为 `fail` 的实参和一个 `?Failure` 槽（`FailureSink.first`）；真正的 absence
  用 `?T`，不要让 null 兼表拒绝，也不要为 spawn 另开一套结果联合（旧的 `FailureOr(T)` 已退役：
  值返回会让 `errdefer` 失效）。
- `abortCompilation` 是唯一的 always-on、`noreturn` 内部失败出口；值位置（`orelse`、`catch`、
  `else =>`、`return`）直接用它。`alwaysAssert` 只负责布尔不变量，失败时转给它；两者与
  `requirePresent`（optional 解包的值位置形态）的报文都接受 fmt 与 args（无参数写 `.{}`），所以一条
  不变量能在崩溃现场印出对不上的那两个值。
- `.?` 与 `unreachable` 同禁：`x.?` 就是 `x orelse unreachable`，release 构建下同样是 UB。查表站位的
  解包写 `requirePresent(x, "...", .{})`，其余写 `abortCompilation`。门 `unwrap` 钉住这两条，并拒绝 pass 内绕过 Sema 路径的 eager `abiSize`/`abiAlignment` 调用（延迟解析类型会命中其中的 `unreachable`）。
- `assert*` 不得用于用户可触发的拒绝：合法程序不该以编译器 panic 收场。
- `fail*` 只用于本人已经确定要失败的站点，失败原因由函数写出；`failIf*` 才表示“函数自己检查条件”。
  调用点已经判定 z 指令未被降时用 `failZUnlowered`，不要写成 `failIfZUnlowered`。
- `verify*` 不再开新名字：后置验证若 panic 就是 `assert*`，若返回判定就是 `check*`；旧名随文件
  演进收敛，不为改名而改名。

### 8.5 谓词

`is*` / `has*` / `needs*` / `wants*`，名字直接回答一个真假问题（`TaskSpawn.isExpansionInst`、`hasChild`、
`paramNeedsSlot`、`needsExpansionTag`）。不写名词短语（`containerTag`），不把 `Is` 放中间
（`fieldIsNamedContainer`）。

允许主语加谓词的命题名（`staysOnStack`、`readsStayInSegment`、`sameBody`），也允许明确的比较/查询名
（`fits`、`contains`、`typeMentions`）；不要为了统一给每个返回 bool 的函数加 `is`：`isSameBody`
和 `isFits` 反而比原名难读。判据仍是“读名字知道真假问题是什么”，不是前缀仪式。

### 8.6 缩写

- **直接用**：上游已用的 `ty`/`ref`/`idx`/`inst`/`ptr`/`len`/`off`，以及领域词
  `ABI`/`AIR`/`ZIR`/`IES`/`LLVM`/`OOM`/`IR`/`PC`。
- **写全**：`CFG`/`BB`/`TCB`（control flow graph / basic block / context type）：省三五个字母，
  换读者一次解码。
- **不造**：自造双字母前缀（`sa_*` 指 `spawn_alloc`）、把“真概念”压成单字母（`l` 指 liveness；
  不要用 `R` 作返回类型记号；spec 的 `S`/`R` 数据流记号是唯一例外，定义处已注明）。
- **领域缩写**：`seg` 这个缩写不新造，`segment` 写全词（它是活的放置单位，见 §8.1）；退役的是
  `seg_of`／`segment number` 这条**线性近似**（段号 = 一条指令之前有几个挂起点），代码里没有它。
  `arity` 只作为代码规则名保留
  （`checkZCallArity`），注释与用户报文写 `argument count` / `parameter count`；测试文件名沿
  既有的连字符 token（`arg-count` / `arg-type` / `arg-missing`），不写 `arity`，也不为了统一
  把 `arg-*` 展开成 `argument-*`。
- 判据是**读者是否需要解码**，不是字数：`result_ty` 不必改成 `task_result_ty`，`nested`
  也不必缩成 `nst`。

### 8.7 禁不透明代号、行话与自检

1. **禁新造代号**：不得引入 `item N` / `G1` / `D3` / `T5` / `slice ③` / `L2d` / `S1` / `R7`
   这类“字母＋序号”标签，也不得给同一个字母开新家。
2. **写事情的名字，不写编号**：写“cancel 回卷跳过用户 defer”、
   “只加两个惰性 ZIR tag 就崩的命名空间扫描崩溃”、“统一发射器的跨挂起 spill 路由”，
   而不是写 `G6` / `item 18` / `L2b`。**症状＋机理＋用例文件名**就是天然标识。
3. **交叉引用用节名**：确需回指旧条目时，**先实名、后括号节名**；台账编号已全部退役，不再引用编号。
4. **文件名、提交信息、分支名、对话同样适用**。
5. **讨论档与代码同一批改**：`docs/discussions/**` 不是冻结快照——机制、术语、路径、代码引用在
   源码/机制变更的同一批改动里同步更新；旧名字不留在讨论档里当“证据”（过程归 git；以改名为
   主题的审查档例外，见 §8.9）。测量读数保留各自的水线日期，不把旧读数改写成今天的数字。
6. **不设解码表**：旧代号不维护对照表，含义查 git log；讨论档与活文档一样用实名。
7. **回写前自检**：提交前 grep 自己新写的文本
   （`grep -nE '\b(item [0-9]+|[A-Z][0-9][a-z]?)\b|\[[A-Za-z][0-9][A-Za-z0-9]*[ :]|坑 ?[0-9]+|pit ?[0-9]+'`），
   命中即改实名；本条对 agent 与人都适用。方括号那一条抓的是测试头部 `[b1 …]`／`[G6 …]` 这类标注
   代号（首字母小写也抓）；它要求代号后跟空格或冒号，`u8`／`i32`／`[u8; 4]` 这类真标识符与上游
   asm 字符串不在此列，所以这条自检照旧只看**自己新写的**那几行。
8. **不借英文行话，不生造混合词**：能说清就别用英文行话（写“对照自检（新旧两套实现各答一遍
   并逐项比对）”，不写 `oracle`；写“基线快照”不写 `golden`；写“跑套件的脚本”不写 `harness`）；
   “中文＋英文行话”的生造混合词尤其要避免。**例外**：术语表收录的项目自有术语保留英文原形
   （pass / spill / z instruction）。自检时一并 grep（`grep -niE '\b(oracle|golden|harness)\b'`）。
9. **禁事故序号**：不写 `坑 14` / `pit 14` / `bug #7` 这类事故编号。编号只对维护计数器的人有意义，
   后来的人解码不了；而计数器的那张清单本身就是 git 保管的历史。按事故的样子引用它
   （症状＋机理），读者不必查表——就像 `R_X86_64_PC64` 那次“.sframe 链接失败”一样。

### 8.8 命名复审的复发模式

下面这些不是一次性的“选词偏好”，而是命名审查里反复出现的误读来源。新名字提交前逐条对照；
命中就改，改不出具体误读就不改。

| 复发模式 | 典型错误 | 判据与改法 |
|---|---|---|
| 失败原因借用成功谓词 | `if (!fits(...)) reason = .fits_block`；失败枚举成员叫 `fits_*` | 失败名写失败：`block_overflow` / `nest_too_deep`。成功谓词只做 guard；若失败属于自检，把它迁到自检族（`BodyTree.Audit`），不要留在形状原因里。 |
| 同一概念多套拼法 | `suspend_sites` / `resume_rank` / `yields` 同指挂起点；`user_args` 同时指三类载荷 | 先列概念表，再决定一个词。只有角色真的不同时才分层（调用侧 `user_args` 对 callee 侧 `user_param_insts`），并在声明处写明。 |
| 动词只叙述动作，不说明通道 | `markWalkStep` 只说明“标记”，没说标记是为了拒降、日志还是覆盖；`verify*` 一会儿 panic、一会儿返回 bool | 按失败通道选动词（§8.4）；`verify*` 不再开新名字。 |
| 同一件事两种命名方式 | 失败助手大多按**类**命名（`Failure.decodeAir` 写 `internal.decode.air`），而 `spawnRefusal` 按**它写的日志事件**命名 | 命名跟着读者能看见的那一面：助手的返回决定用户读到哪族措辞，所以按类命名；`spawnRefusal` 拥有自己的事件（`spawn-refusal: <origin>`，一个 writer 一条日志），按事件命名才能与那行日志对得上，而“refusal”对 shape 与 internal 两档都成立。不要把它“统一”成 `spawnFailure`；它现在携带两种 head-field 上限（`frame_too_large`／`alignment_too_large`），但仍是同一个 class switch（head 字段装不下 ⇒ shape，否则 decode），所以不按 payload 拆。若哪天出现不是 head-field 上限的第二种 shape 原因，才应改成按类拆。 |
| 后缀或角色不副实 | `pc_inst` 装的是 load 值；`isSpawnExpansionTag` 的参数是指令索引；`block_inst` 指向 loop/inline 容器 | 名字里的类型/角色必须能读回代码：`pc_load_inst`、`TaskSpawn.isExpansionInst`、`container_inst`。`_inst` / `_idx` / `_pos` / `_count` / `_len` 只在确实表达该量时使用。 |
| 角色名借用实现阶段 | `PseudoLoc` 实际定位普通 alloc/call；`PseudoTarget` 实际是 call result 投递目标 | 按角色命名：`InstLoc`/`locateBody`、`call_result_delegated`/`CallSites.isCallResultOnStack`；`pseudo`/`unlowered` 只描述未展开状态，不描述定位或投递。 |
| 一个谓词覆盖三个 z tag 问题 | 用 `Air.hasZTag` 判断是否有未降 z 指令，连 inserted `z_label`/`z_br` 一起算进来 | 分开 `Air.hasZTag`（任意 z tag）、`Air.isZFrontendTag`（frontend 发出的）、`Air.isZInsertedTag`（留给后端）；搜索待展开族用 `needsExpansionTag`。 |
| 局部量沿用改名前的词 | `checkPlan` 遍历 `suspend_points` 却叫 `site` / `rank`；cleanup 检查把 suspend point 叫 `owner` | 局部量也受“一个概念一个词”约束。改名要扫声明、字段、循环变量、错误串和注释；`br.block_inst` 这类上游字段名除外。 |
| 工具/测试名描述旧实现或旧 setup | 门名、测试名写成触发 setup 或旧 helper 的名字（如把失败门叫成旧理由门） | 工具名写**属性**（它检查什么），测试名写**断言**（它钉什么），不是写触发 setup 或旧 helper。改名与断言不符时，先改名字，不要把断言改成迎合名字。 |
| 边界词滞后于代码 | 旧 helper 名、旧字段名仍在门名、文档、注释里流通 | 代码、日志 key、门/工具、测试名、活文档、`docs/discussions/**` 同一批改。 |
| 同一个词借给不同层 | 运行期挂起位置叫 `site`；`ZContract` 与 `ZTypes` 被当成同义词；`Air.ZSpawn` 与 `Zir.Inst.ZSpawn` 被误读成同一 payload | 同层一个词一个概念；跨层同名只有在所有者/阶段已限定且两边注释互相指认时才允许。`call site` / `spawn site` / `suspend point` 分开。 |

**改名的证明责任**：每个改名都要能回答“读者现在会误读成什么？改名后误读为什么消失？”如果答不出，保留原名，最多补 glossary/注释。

### 8.9 不要矫枉过正

命名审查的失败模式不只有“词不统一”，还有“为了统一把有用的词改掉”。以下边界必须保留：

- **领域词不等于行话**：`decode`、`site`、`spawn`、`drive`、`segment`（以及已退役的 `segment number`）、编译器规则名里的 `arity`，先查 glossary/上游用法；能定义就定义，不为了“更直白”全量替换。
- **上下文已限定角色时不加限定词**：`TaskAbi.Head.result_ty` 不写成 `task_result_ty`；`Key.TypeTuple.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 各自的所有者已经说明角色，不要合并成一套新词。
- **家族规则可以是有意的例外**：`FrameLayout` 的 append 单位是 slot，所以 `appendPcSlot` / `appendParamSlot` / `appendLocalSlot` / `appendChildSlot` 整族带 `Slot`；这是消除“append 的是 slot 还是 frame/body”的角色歧义，不是为对称而对称。除此之外仍按“限定词只为消除歧义”，不要因为这一族就机械扩散。
- **公开/上游名字不内改**：公开 z 语法、`std.co` ABI、上游已有标识符和 ZIR/AIR tag 的拼法，不因内部风格偏好而改；`zcall` 与 `z_call` 的分层是例子。
- **名字分工以 README 为准**：`README.md` §命名契约按职责列出 `zig-co` / `std.co` / `+co` / `task` / `z` 前缀 / `async` / `ztask` / `zio`，这里适用其中的公开名字不内改规则。
- **不要按词替换测试名**：`arity` 从测试名/注释退场（文件名用既有的 `arg-count` token，用户报文用 `argument count`），不是允许把 `rej-spawn-arity` 机械改成 `...arg-count` 而不看断言。测试名必须描述断言；断言与名字冲突时先停手。
- **读数不随改名重写**：讨论档里的测量读数保留各自的水线；改名只动名字、路径与机制描述，
  不把旧读数“更新”成今天复测的数字（要复测就整段替换并标新水线）。以改名为主题的审查档
  可以保留 old→new 映射（那是它的内容），`--verify-sweep` 用精确文件前缀 `--except`，
  不要整目录豁免。

### 8.10 命名审查的最小流程

1. **列概念**：先写“概念 → 现有拼法 → 声明/字段/局部量/日志 key/文件名”的表，不先打开编辑器替换。
2. **分角色**：对每个候选问它是 key、输入、输出、局部量、日志还是用户文本；不同角色允许分层，但必须写清。
3. **定映射**：每个 old→new 写明消除的误读；保留项也写明理由（§8.9）。
4. **同一批改边界**：源码标识符、日志 key、门/工具、测试名、活文档、讨论档一起改；需要动 `failure:`/`spawn-refusal:`、`emit-verify-*`、counts 正则时先改 gate/工具。
5. **用工具证明**：批量标识符改名走 `work/rename-identifiers.py`；完成跑 `--verify-sweep`。**收口只需 `git diff` 自审（第 6 步）+ `work/build.sh` + 按改动面选 keyword 的抽样测试**（如 `./work/run-tests.sh <kw>`），不跑单测、四套矩阵与 `gates.sh`（用户裁定 2026-11-20）。这只适用于纯改名：改名之外还动了语义、发射序或诊断文本时，按常规四条水线全跑。
6. **读 diff 反查**：逐 hunk 确认没有把上游词、公开 ABI、测量读数或“其实不歧义”的名字一起改掉；把不确定项留在审查档，不混进同一批。

### 8.11 z 方言专名

- **`z` 是方言限定词**，挂在被限定的名词上，动词仍在最前：`getZContract`、`recordZUserRetType`、
  `recordZCallEdge`、`noteZYield`、`expandZCall`、`TaskAbi.publishedType`、`is_zfn`、lowering pass。
- 无动词的纯名词短语可以直接以 `z<名词>` 开头：`zCallExpr`、`zReservedFieldName`、`ZSpawn`、
  `z_label_blocks`。
- **带标记的判据是主语是不是方言概念**，不是“这段代码属不属于 fork”：主题是 z 构造的带标记
  （`writeZSpawn`、`cloneZDefers`、`airZCondBr`、`zAbiHiddenStart`），语义与 z 无关的通用 helper
  不带（`wantSafetyByMode`、`fgIsUnused`、`currentBlockTerminated`）。上游文件里的 fork 构造天然带
  `z`（`zCallExpr`、`ZFnScope`），所以 `grep -E '\bz[A-Z]'` 仍是侵入面清单。
- **tag handler 按上游 1:1 拼法**：`zir<Tag>`／`air<Tag>`／`write<Tag>`，`Z` 只出现在 tag 名词的位置
  （`zirZYield`、`airZCondBr`、`writeZSpawn`）。不是 tag handler 的 helper 不得套用这套拼法，
  否则“`zir` 前缀 ⇒ 有同名 tag”的读者与工具会落空（反例见 `zirZCallFromField` 的档注）。
  tag 名里的 `ty`（`z_task_ty`）因此让 handler 保留 `Ty` 拼法（`zirZTaskTy`），不受 §8.3 函数名写全
  `Type` 的规则约束：1:1 拼法优先，改了 handler 名就丢了“有同名 tag”这条线索。
- **源级与 tag 分层**：关键字是 `zfn`／`zcall`／`zfor`；AST/ZIR/AIR tag 用 `z_*` 下划线形式（`.z_yield`、`.z_call`）。
  只有 tag 及其数据字段用 `z_call_*`（`z_call_count`、`z_call_inst`），源级调用图仍用 `zcall_edges`。
- **tag 声明顺序按作用域分组**：`z_spawn`／`z_resume`／`z_cancel`（`Air.isZAnyBodyTag`，任何 body）与
  `z_yield`／`z_call`／`z_field_call`／`z_task`（`Air.isZFnOnlyTag`，仅限 zfn body）各成一段，组间顺序不承载语义
  （`Air.Inst.Tag` 的现有声明序是 zfn-only 段在前）；ZIR 辅助类型随后
  （`z_task_ty`／`z_resume_arg_ty`／`z_ctx_init_args_ty`）；pass 生成的
  `z_label`／`z_br`／`z_cond_br`／`z_switch_br` 最后（`Air.isZInsertedTag`）。新 tag 放进自己那一段内部，
  不插到别组中间；按 payload/打印器分组的 switch 臂保持组内序。
- **常量跨文件单源**：`z_hidden_param_count` 定义在生产者 `AstGen.zig`（`pub`），其余文件从
  `std.zig.AstGen` 读取，同名字面量不得复写；`Type.isZFn`／`FuncType.is_zfn` 是唯一判别位，不另建旁表。

> 本节是判据。逐条的实测反例已并入各条；命名审查的过程记录按“被推翻/完成的记录直接删除”退役，
> 原文查 git 历史；与本节冲突时以本节为准。

## 9. 编译器源码不变式（ZIR 载荷表必须锁步）

**背景**：`lib/std/zig/Zir.zig` 的 `Inst.Data` 是**无标签联合**，Debug 下自带**隐式安全标签**；
该标签**不落盘**，ZIR 缓存回读时由 `src/Zcu.zig` 的
`loadZirCacheBody` 用 `Inst.Tag.data_tags[tag]` **重建**。Zig 的隐式标签是**按联合字段位置**取值，
所以 `Data` 的字段表与 `Data.FieldEnum` 成员表必须**同序同数**。上游没有写下这条约定，也没有检查；
本仓把它做成门与运行期自检。字段偏移与宽度可用 `work/instruments/zir-union-layout.zig` 实测。

**配方（改 `Zir.Inst.Data` 时）**：
1. 新 ZIR tag **优先映射到已存在的** `FieldEnum` 成员；
2. 确需新载荷时，`Data` 与 `FieldEnum` 必须**同序号同位置**添加，
   **一律追加到末尾，禁止插入中部**；
3. 改完跑 `work/gates/check-zir-data-lockstep.py`（已接入 `work/gates.sh`），
   并让编译器源码编译一次 —— `Zir.zig` 里的 `comptime` 断言会在**编译期**拦下失步；
4. 布局前提由 `src/Zcu.zig` 的 `assertSafetyTagLayout` 在运行期自检。

## 10. 文件只写现状与理由，不写变更史

一条判据：**把这句话删掉，读者还能不能做对事？** 能 ⇒ 那是历史，归 git；不能 ⇒ 那是现状或理由，留下。

**该写的**：现在是什么（规则、不变量、契约、当前结构）；为什么是这样（让规则成立的那个约束——
编译器行为、上游接口、性能实测、语义决定）。没有理由的规则，下一个人会按自己的理解“简化”掉。

**不该写的**：

- **何时改的、改了几处、在哪个提交、谁先做过什么**。`git log` / `git blame` / `git log -S` 就是干这个的；
  文件里再抄一份，就是一本手工维护的第二本账，下次编辑就开始过期。
- **相对时间**：“昨晚”“上次”“目前这版”——比日期更糟，一周后完全无法还原。
- **变更叙述**：“2026-09-22 重测，`.rejected` 通道退役，最后 5 个 `unreachable` 改成 `abortCompilation`”
  ⇒ 它们是 git log 的条目，不该写进任何文件。

**三种日期例外（只有这三种）**：

1. **测量口径**——“处数是 2026-10-20 的调用点数”。数字没有年份就没人敢信，也没法判断该不该重测。
2. **决策归属**——“用户裁定，2026-10-20”。git 记的是提交，记不了“谁批准的”。归属不是经过。
3. **防误读的更正**——“2026-09-19 取代：旧形状是 X”。删了它，读者会照旧规则实现。

**同一内容的两种写法（对照）**：

| 历史（删） | 现状＋理由（留） |
|---|---|
| 这条规则 2026-09-22 加进来，之前有 5 处 `unreachable` | release 构建下 `unreachable` 是 UB，守卫会被优化掉 ⇒ 本 pass 禁用 |
| “坑 14”：gcc 16 的 crt1.o 带 `.sframe` | `.sframe` 链接失败：stub ELF linker 不认得 `R_X86_64_PC64`（详见 `docs/discussions/…`） |
| “坑 47”的哨兵写法 | 哨兵：链表尾部指向自身的节点，让删除不必判空 |

**改名与搬家同样不写进文件**：旧路径留一行指针（“见 `open-issues.md`”）即可；
“为什么改名、谁在引用旧名”属 commit message。

**不引用移动中的上游**：不写“`master` 的某函数”“`Upstream counterpart: …`”“`pitfall 1`”，
也不写“(isomorphic with master `getZLabelBlock`)”这类自查同名句；写它**现在的语义**
（`Same semantics as .label`）。上游是实现来源，不是读者能解引用的判据。
