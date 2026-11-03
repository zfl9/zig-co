# 工作规范（活文档 · 强制纪律）

> 违反即返工。Agent 照此直接执行，除方案选择、方向讨论外无需请示；必要时记档方便回溯。

## 1. 文件收纳纪律（禁用 /tmp）

**禁止使用 /tmp 及项目目录之外的任何位置存放工作文件**（源码探针、
测试用例、取证脚本、日志、二进制产物——一律不许）。

所有文件必须落在项目目录内，按性质归位。**根目录就是上游 0.15.2 源码树**（fork 就地做增量），
所以本仓自己的东西只有三类落点：上游目录内的新文件、下面这些根条目、以及 `work/`。

| 位置 | 性质 | 版本控制 |
|---|---|---|
| `docs/` | 文档（含索引与权威层级：`docs/README.md`） | ✅ git |
| `tests/` | 转正正例（必须带严格断言：结果不对 `@panic`） | ✅ git |
| `tests-reject/` | 期望编译期拒绝组（优雅拒绝，不得崩溃） | ✅ git |
| `tests-bug/` | 在账 bug 铁证（run-tests 不扫描；修复后转正并移除） | ✅ git |
| `tests-probe/` | 探针暂存区（分拣完成即转正/删除，不留存量） | ✅ git |
| `tests-shape/` | 形状矩阵（派生数据，生成器是 `work/tools/shape-matrix.py`，由 `run-shape.sh` 驱动） | ❌ gitignore |
| `research/` | 研究材料：第三方源码摘录与文档快照（非文档、不作判据） | ✅ git |
| `work/tools/` | 工具树：`gates/`（`gates.sh` 调的门，一门一文件）、`lib/`（被 source/import 的共享件，永不执行）、`source-ast/`（上游 AST 索引桥）、`census/`（只读仪器），根上是手跑工具（基线抓取、改名器、两个语料生成器）；清单见 `work/tools/README.md` | ✅ git |
| `work/suites/` | 产线之外套件的**入口**（交叉矩阵、协程成本探针），语料在 `tests-probe/<name>/`；与 `work/run-*.sh` 同属入口层，清单见 `work/suites/README.md` | ✅ git |
| `work/tmp/` | 临时区：脚本与人工共用，形状由 §4.2 规定（顶层只允许 `transient/`、`scratch/`、`locks/`、`<tool>-<stamp>/`、`<tool>`、`<tool>/`） | ❌ gitignore |
| `work/tmp/transient/` | `TMPDIR` 落点（`zig_co_tmpdir`；超 2h 自动删） | ❌ gitignore |
| `work/tmp/scratch/` | 人工/agent 实验区与一次性清单（脚本**不读取也不清理**；>512M 报红） | ❌ gitignore |
| `work/log/` | 构建日志与矩阵运行目录（脚本自治落盘 + **自治裁剪**；`build.log` 与 `run-<suite>` 符号链接指向最新） | ❌ gitignore（.gitkeep 保留） |
| `work/log/run-<suite>-<stamp>/` | 单次矩阵产物：`matrix.log`（原控制台全文）+ 每 case 证据 | ❌ gitignore |
| `work/cache/` | 编译器 cache 树：按**什么使它失效**分组；`{local,global}` 是手跑默认对，见 §1.1 | ❌ gitignore |
| `.git-upstream/` | 上游基线裸克隆（`work/tools/fetch-upstream-baseline.sh` 可再生）；放在根上与 `.git` 对仗——两者都是拿来对照的仓库 | ❌ gitignore |
| （树根）`build/` | 编译器构建产物与自举链的中间件（产物 `build/stage3/bin/zig`） | ❌ 上游 `.gitignore` + fork 段 |
| （树根）`.zig-cache/`、`.zig-global-cache/` | 手跑命令的合法访客（`zig fmt`、`ast-check` 会建一个空的 `.zig-cache/tmp`）；**构建与测试的 cache 不许落在这里**——它们一律在 `work/cache/`（§1.1），根上出现内容说明两个 cache 变量没传到编译器，`build.sh` 结尾会警告 | ❌ 上游 `.gitignore` + fork 段 |

**顶层与上游逐条对应**——`src/ lib/ test/ doc/ tools/ ci/ cmake/ stage1/ build.zig build.zig.zon
CMakeLists.txt bootstrap.c LICENSE .mailmap .gitattributes` 全是上游条目，就地修改。同名冲突只有一条规则：

1. **让位**：上游条目与本仓同名时，**本仓占原名，上游原件加 `-upstream` 后缀**（`.github/` ← 本仓，
   `.github-upstream/` ← 上游原样；`README.md` ← 本仓，`README-upstream.md` ← 上游原样）。后缀名是
   `-upstream`，不是 `_` 也不是 `.`，更不是 `origin`：`origin` 在 git 里指本仓自己，方向正好相反；
   `_` 已经是 locale 后缀的位置（社区惯例 `README_<locale>.md`）；`.` 在本仓是扩展名分隔符。内容不改，`git diff` 必须是纯 rename（R100）。
2. **例外**：`.gitignore` 不能让位——git 只读根 `.gitignore`。它是上游 18 条中**唯一发生内容追加**的
   （上游原 22 行逐字不动，其后接 fork 段）。
3. **派生件**：上游基线克隆是本地派生副本、不是让位，落根 `.git-upstream/`（gitignore，与 `.git` 同级）。

判据由 `work/tools/gates/check-repo-layout.py` 守（挂在 `work/gates.sh`）：每个 `*-upstream` 副本与基线
**逐字节、逐 mode** 相等；没有名字对不上上游的孤儿副本；`.gitignore` 以上游字节为前缀；
`work/zig-src/` 下无 tracked 文件；基线克隆不在场时 fail-closed（rc=2，不静默变绿）。
“上游条目就地修改”（代码面）不归它管：那是 `fork-divergence.md` 的账。

- 编译用例的 cache 一律用项目内路径：缓存变量由 `lib/dir.sh` 的 `zig_co_use_cache` 导出（见 §1.1 与 §2.6），
  `femit-bin` 同理落 `work/tmp` 或运行目录。
- `work/build.sh` / `run-*.sh` 的 TMPDIR 统一为 **`work/tmp/transient/`**，2h TTL 只作用于
  该子目录。`work/tmp/` 顶层其余形状见 §4.2。
- **矩阵产物与 transcript 同目录**：一次运行一个目录
  `work/log/run-<suite>-<stamp>/`（含 `matrix.log` 与证据），同生共死、一起裁剪。
- **每 suite 串行**：同一 suite 同时只允许一个矩阵在跑。`run.sh` 启动时若
  `$RUN_ROOT/run-<suite>.pid` 指向**存活**进程则直接报错退出（rc=2），否则接管并覆盖。
  锁在**运行根**上而不是 `work/log`：门用私有 `ZIG_CO_RUN_ROOT` 跑矩阵，锁在 `work/log` 会让它们
  为同一个文件名相互拒绝。目录名里不带 pid，时间戳已足够。不同的 suite 可以各自启动，但共享
  `global` 的 suite 会在 §1.1 的 cache 组锁上排队，不再同时清/用同一份 cache。
- **work/log 自治裁剪**：每个脚本只清理**自己写的**日志，各自只留最新
  `ZIG_CO_LOG_KEEP` 份（默认 1）。**按计数裁剪而非按龄**；当前正在写的那份显式排除。

### 1.1 缓存树（`work/cache/`）

**一个目录 = 一个失效事件**，而不是一条代码路径。分组依据是什么会使之失效，而不是谁去读它：

| 组 | 目录 | 预算 | 谁写 | 何时整删 |
|---|---|---|---|---|
| `local` | `work/cache/local/` | 1024M | **手跑命令**（`./zig ast-check`、一次性 `build-exe` 等） | 超预算 |
| `global` | `work/cache/global/` | 1024M | 所有 stage3 消费者 | 编译器内容变化（`run.sh` 的版本戳）、超预算 |
| `build` | `work/cache/build/{local,global}/` | 768M | `build.sh`（zig1 → zig2 → stage3） | `build.sh --full`、超预算 |
| `tests` | `work/cache/tests/local/` | 128M | `run-*.sh` 引擎 | 编译器变化、超预算 |
| `unit` | `work/cache/unit/local/` | 768M | `run-unit.sh` | 源码变化、超预算 |
| `gates` | `work/cache/gates/<gate>/{local,global}/` | 384M | 会 spawn 编译器的门 | `gates.sh` 开跑前、超预算 |
| `cross` | `work/cache/cross/{local,global}/` | 128M | 交叉矩阵 | 超预算 |
| `probes` | `work/cache/probes/local/` | 128M | 协程成本探针 | 超预算 |
| `source-ast` | `work/cache/source-ast/{local,global}/` | 256M | AST 索引桥（stock 0.15.2） | 超预算 |

- **默认对只给手跑**：`work/cache/{local,global}` 是整棵树里唯一不表示角色的两个目录——手跑命令的 local
  条目落 `local`，global 条目复用共享的 `global`。脚本必须点名自己的角色组（`zig_co_use_cache tests/local`
  这类），这在卫生门里是**静态检查**：脚本引用默认对即红。理由不是洁癖——两个消费者共用一个 cache 会让
  "脏缓存"重新变成假绿/假红的来源，而下面的清理事件都是按角色绑定的。
- **一个编译代一个 global**：stage3 的消费者共享 `global`（它们编译的确实是同一批产物：compiler_rt、C 头文件），
  自举链与 AST 桥各有一份，因为三者报**同一个版本串**，而 cache manifest 以版本串为键——共享会让一代的条目
  被另一代当成命中。
- **local 按消费者各一份**：它们的清理事件不同，且每次都是整删（见下）。
- **预算取该组一次冷构建实测 ×2 并向上取整**（`dir.sh` 的实现注释给出推导）；默认对例外：它没有 owner、
  工作集又小，所以两个目录共用 1024M 这一个宽上限——排查途中被清掉比多留一点更糟。预算是跑飞护栏而不是工作上限：
  低于工作集就会几乎每次运行都清、比不清更差。表里的数字是现行值；2026-10-30 一次全量运行后的实测占用为
  `build` 319M、`unit` 168M、`gates` 112M、`source-ast` 64M、`global` 53M、`tests` 4M。`tests` 偏小有原因：
  显式 `femit-bin` 让单次编译不走对象缓存（上游行为），该组只装依赖的 ZIR。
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
./work/run-tests.sh [kw...]       # tests/ 全量矩阵（恒走 LLVM；并发默认 -j16）
./work/run-reject.sh [kw...]      # tests-reject/ 期望拒绝组（reverse 模式）
./work/gates.sh                   # 结构门全跑（默认并行 -j3；读 work/log/run-reject 的 transcript）
./work/gates.sh --list            # 列出全部门名（声明顺序；数量以 grep -cE '^[[:space:]]*gate ' work/gates.sh 为准）
./work/gates.sh --only layout,zir-lockstep   # 只跑这几道（迭代单个门时用）
./work/run-tests.sh anytype       # 关键字过滤（basename 子串匹配）
```

- **编辑后三连**：`git diff` 自审（确认代码逻辑 OK）→ `./zig ast-check <单文件>`（排低级问题）
  → 再 build。批量标识符重命名走 `work/tools/rename-identifiers.py`，见 §2.5。
- **`work/run-<suite>.sh` 是该套件的入口，证据落在 `work/log/run-<suite>-<stamp>/`**——这是文件名的
  承诺，与用哪个引擎无关。`run.sh` 是引擎本身，不属于这一族（直接调用会报错退出）。
  引擎这一层有三种：`run-tests` / `run-reject` / `run-probe` / `run-bug` 是薄壳（只声明
  `ZIG_CO_SUITE_DIR`＋`ZIG_CO_SUITE_MODE` 后 exec 引擎）；`run-shape` 在引擎前后各加一步
  （`gen` 派生语料、`report` 读回结论）；`run-unit` 根本不走该引擎——编译器自身单测由
  `zig build test-unit` 驱动，用法是 `[filter]`，**没有 `-jN` 与 keyword**，它共享的是运行目录、
  锁、缓存与裁剪这套契约，不是引擎。前五个统一 CLI（`[-jN] [keyword...]`）、统一 verdict 词表与
  summary 格式。**不要手传 `-j16`**：`-j16` 就是默认值，显式传参只是噪声；`-jN` 只在确需改变并发度时使用。
- **门与矩阵是两条命令、两种口径**：`gates.sh` 并行跑（默认 `nproc/4` 且不超过 4；各门自己的编译也并行），
  每门一行 `pass/red <名字> <耗时>`、红门附全文，日志落
  `work/log/run-gates-<stamp>/gate-<name>.log`。默认并发是实测值而非猜测：12 核上 `-j3`、20 核上 `-j4`
  既快又不丢判决，再宽只会让各门互相拖慢。**没有"快速档"**：`--only` 是迭代单门用的显式点名，
  不是默认少跑——一道从不在关闸时跑的门等于不存在。
- 脚本均自治落盘 `work/log/`，退出时自动展示摘要——**不要**再 `| grep`、`> file` 手动
  重定向（会丢错误摘要行）。
- **一次 bash 调用只做一种任务**：`build` / `run-*` / `ast-check` / `git` / 文件操作**不得串联或并联**
  在同一条命令里。理由：① 各类动作判定口径不同（构建看 rc + `BUILD OK`，矩阵看六词 verdict，
  检查看自身输出），混在一起无法逐项判读；② **管道会吃掉退出码**，`&&` 守卫**静默失效**。
  `| tail` 只能在**已看过脚本自身摘要**后用于收窄输出，不得当唯一判据。
- **判成败只认脚本自身的摘要**（`BUILD OK` / `==== <suite> summary ====` 的六词 verdict）；要看历史
  就去 `work/log/`，**禁止**把输出管进 `tail/grep/head` 取“最后几行”当结论。
- **默认前台阻塞运行**：`./work/build.sh`、`./work/run-*.sh` 就直接跑，等它返回。**不要** `nohup ... &`
  后轮询，也**不要**在命令里套 `timeout N ./work/...`——外层超时会把脚本自杀在半路，
  `BUILD OK` / `==== <suite> summary ====` 这些**唯一判据**随之中断，剩下的只有半截日志。
  超时预算交给调用方：agent 侧用工具的 timeout 参数，人工侧看终端。
  脚本内部已有各自的时间预算（`ZIG_CO_CC_T`、`ZIG_CO_RUN_T`、全量构建 7–17m），不需要第二层。
- 后台运行只在**调用方没有超时控制**时才用（人盯终端时的长构建）：`nohup ./work/build.sh > /dev/null 2>&1 &`，
  轮询 `work/log/build.pid`（单入口单 pid，模式写在日志首行）。这是备选姿势，不是默认姿势。
- 判定语义（统一六词，绿集随 MODE 变化）：`PASS` 编译+运行成功；`REJECT` 编译期优雅拒绝；
  `COMPILED` reverse 模式下不该编过却编过；`RUNFAIL` 运行失败/运行超时/无 verdict；
  `TIMEOUT` 编译超时；`CRASH` 编译器崩溃（128+signal，含 OOM killer 的 SIGKILL；0 容忍）。
  forward（tests/probe/bug）绿=PASS；reverse（tests-reject）绿=REJECT。
  收尾有会计不变量：各桶之和 == total 且 `other==0`，
  否则报 `SUITE-ACCOUNTING-ERROR` 并 exit 1。
- **结构门是另一条命令，另有自己的判决词**（`./work/gates.sh`）：`pass` 跑了并接受这棵树；
  `red` 跑了并拒绝（各门自己印原因，汇总行后列出名字）；`skip` 跑不了（今天只有读 reject
transcript 的三门会，缺 transcript 时）。退出码 **0 全绿 / 1 有 red / 2 无 red 但有 skip**（无法认证）。
  汇总行：`pass=N red=N skip=N (total=N)`；会计不变量是“每个 `gate` 行要么跑了要么被 skip”，
  不成立即 `GATES-ACCOUNTING-ERROR`。**矩阵的 0 与门的 0 是两件事**，报水线必须分别写。
- **矩阵规模按改动面匹配**：纯注释/单用例改动（含新增/修改用例文件）用 keyword 过滤子集即可
  （如 `./work/run-tests.sh <kw>`）；**全量矩阵只留给编译器源码（`src/`、`lib/std/`）改动收口 / 里程碑**；
  **“想拿一个新的总数报数”不是理由**——报数口径 = **上一轮全量 + 本轮 keyword 子集**。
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

## 1.7 编译源码内单测

* 入口：**`./work/run-unit.sh [filter]`** —— 跑到的是 `src/**`、`lib/std/**` 里的 `test` 块
  （只跑关心的用例用 `-Dtest-filter=<子串>`）。
* **何时必跑**：凡改动编译器源码（`src/`、`lib/std/`）—— 与“全量语料的唯一正当理由”同策；
  **不进 `gates.sh` 关闸**（单测只在源码改动时才有意义，避免拉长关闸）。
* **单测的定位（与语料互补，不是替代）**：语料只能回答“**运行结果对不对**” —— 它看不见“**layering 决定对不对**”
  （曾发生：用例照旧绿的静默 UB）；单测拿来钉：**纯逻辑 + 边界形状**（空组 / rank 不回退 /
  “哪些指令算写者”）。反之，AIR 遍历 / 发射 / 运行期语义仍归语料管。

## 2.5 脚本复用纪律（禁止重复造轮子）

**禁止自造新 run 脚本/矩阵脚本**；禁止手动拼 `./zig build-exe ...` 跑探针。
现有设施已覆盖 99% 场景，重复造轮子 = 维护负担 + 判定口径漂移：

| 需求 | 唯一正确工具 |
|---|---|
| 构建编译器 | `./work/build.sh`（自动全量/增量；日志自治落盘） |
| tests/ 全量矩阵 | `./work/run-tests.sh [kw...]`（默认 -j16） |
| tests-reject/ 期望拒绝矩阵 | `./work/run-reject.sh [kw...]`（默认 -j16） |
| 结构门全跑（源码形状 / 文档锚点 / 锁步 / 构建配置 / workspace 树 / 跑用例的门） | `./work/gates.sh [logdir]`（缺 reject transcript 时退 2 并标 SKIP；`--list` 看全集） |
| 守卫覆盖清点（“有守卫无钉子”） | `./work/tools/gates/check-guard-coverage.sh [-v]`（已接入 `gates.sh`） |
| 拒绝注解与实际首错对账（`// error:`／`// note:` 漂移检测） | `./work/tools/gates/check-reject-annotations.sh [-v] [logdir]`（`gates.sh` 自动附带调用，读 `work/log/run-reject`） |
| 失败原点的日志与返回值同源（`failure: <origin>` 由失败助手写，助手必须返回 `Failure`；`first_failure` 只在 body 边界和 drive/spawn 循环本地保留） | `./work/tools/gates/check-failure-origins.py`（门 `failure-origins`，已接入 `gates.sh`） |
| 日志事件/字段 schema（事件名 kebab-case、字段 snake_case、失败记录用 `failure:`/`spawn-refusal:`、无 `getenv`/`ZIG_CO_*` 调试开关） | `./work/tools/gates/check-log-schema.py`（门 `log-schema`，已接入 `gates.sh`） |
| cache 组锁（互斥、释放后重取、嵌套只继承父锁） | `./work/tools/gates/check-cache-lock.sh`（门 `cache-lock`，已接入 `gates.sh`） |
| tests-probe/ 探针矩阵（六态） | `./work/run-probe.sh [kw...]`（默认 -j16） |
| tests-bug/ 在账 bug 矩阵 | `./work/run-bug.sh [kw...]`（默认 -j16） |
| 标识符批量重命名（大规模改名） | `./work/tools/rename-identifiers.py --file F --map old=new[,old=new...]`（词边界＋双向字节等价证明＋原子写），全部改完后跑 `--verify-sweep old[,old...] [--except PREFIX]` 断言旧名已从全仓消失（**禁止** `sed -i`／随手脚本替换） |
| 文件收纳 | 按 §1 表：tests*/ 与 work/tmp、work/log 各司其职 |

- 探针/用例一律进 `tests-probe/`（git 跟踪），禁止放 `work/tmp/` 后手拼命令行循环。
  **scratch 不随 git 走**：只留在 `work/tmp/` 的形状，换机器或换会话就没了（Pass D 的探针与 D22 的
  探针都这样丢过）⇒ 任何还想留着复现或转正的形状，落笔当时就进 `tests-probe/`（哪怕先 staged、无断言）。
- 工具清单与状态（门 / 库 / 一次性）见 `work/tools/README.md`（新增工具时一并登记）。
- 五个走引擎的入口默认并行**恒为 16**（`ZIG_CO_RUN_JOBS` 可覆写），统一由 `work/run.sh` 承载
  （`run-unit.sh` 不在此列，它的并行度属于 `zig build test-unit`）。
  依赖单向：引擎不反向依赖任何薄壳。**读矩阵产物做判断的东西不进薄壳**——注解对账、重复诊断、z 指令残留三门随
 `gates.sh` 跑（它读 `work/log/run-reject` 这份 transcript），所以 `run-*.sh` 只回答“这套语料过没过”。
- **例外（唯一允许手调 `./zig` 的场景）**：源码级诊断与单步取证——
  `./zig ast-check <file>`、`./zig build-exe -fllvm --verbose-air <file>`、
  `--debug-log <scope>`（如 `z_lowering`）、`--verbose-llvm-ir` 等，产物落
  `work/tmp|work/log`，cache 落 `work/cache/local`（global 用共享的 `work/cache/global`）；
  **不要**在 `work/tmp` 里自造 cache 目录。

## 2.6 脚本公约（新增或修改 `work/` 下的入口时）

目录与锁全部来自 **`work/tools/lib/dir.sh`**（shell）与 **`work/tools/lib/repo.py`**（Python）。**一个目录概念
只有一份实现**，入口不得自己 `mkdir` 一套，也不得教 `..` 层数：数层数的工具在树搬完家后会默默指向别处。

- 入口第一件事 `source "$SCRIPT_DIR/tools/lib/dir.sh"`（门在 `work/tools/gates/` 下一层、产线外套件在
  `work/suites/` 下一层，各写成 `../lib/dir.sh`、`../tools/lib/dir.sh` 这一跳）；它设定 `PROJ_ROOT`
  （向上找 `.git`）、`CACHE_ROOT`/`LOG_ROOT`/`TMP_ROOT`，盯住 `PYTHONDONTWRITEBYTECODE`，并规定 cache 预算。
  那条 export 是**唯一**阻止解释器把 `.pyc` 写在源码旁边的机制：漏了它的入口会把 `work/tools/**/__pycache__`
  写进源码树，而这种文件被 gitignore、不随源文件消失（清掉时曾发现一个早被删除的脚本的 `.pyc`），
  所以 `work-tree` 门替人盯着它。
- 路径一律从 `PROJ_ROOT` 拼，或用 `repo.anchor()`；绝对不写 `../..`。
- 解释器写死 `#!/bin/bash`（树在 Linux/WSL 上开发，`/bin/bash` 就是脚本假定的 5.x）。`set` 行按脚本实际
  行为选，不是模板：读 `grep`/`diff` 退出码的用 `set -uo pipefail`，不读的用 `set -euo pipefail`；但把**可能
  很大的输出**管进 `grep -q` 或 `| head` 的脚本不能开 `pipefail`——上游吃 SIGPIPE 得到 141，会把"匹配到了"
  读成"失败"（`run.sh` 的崩溃判定、`build.sh` 的 `| head` 就是这两类）。缺 `-u` 的脚本会把拼错的变量名
  当空串跑到底。
- 目录只用四个工厂：`zig_co_cache <key>`（建目录并裁组）、`zig_co_run_dir`/`zig_co_run_prune`（运行目录与其
  保留）、`zig_co_scratch_dir`/`zig_co_workdir`（一次性/稳定工作目录）、`zig_co_tmpdir`（`TMPDIR` 与 2h 老化）。
  需要串行就 `zig_co_lock`，并在自己的 `EXIT` trap 里删 pid 文件——一个 script 一个 trap，顺序才能一眼读完。
- **临时编译必须同时给 local 与 global**：`zig_co_use_cache <local key> [global key]` → 导出
  `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR`。只给 local 会把 global 落回 `~/.cache/zig`（曾因此涨到 11G）；
  默认 global 就是 stage3 那一份，只有另一个编译器代（自举链、stock 0.15.2 的 AST 桥）才显式另给。
  两个变量会被每个子命令读取（`build`/`build-exe`/`run`/`test`/`cc`，以及 `zig build` 转给 build runner 的 argv），
  所以 export 一个就够——它连脚本没点名的编译器也盖住；命令行 flag 仍然优先，需要同时用多个 cache 的单次调用
  才前置方式覆盖。
- **时长一律以秒计**（`ZIG_CO_RUN_COMPILE_TIMEOUT`、`ZIG_CO_CROSS_RUN_TIMEOUT`）：`timeout 60` 不用 `1m`，
  默认值写在使用处，与 §4.3 的表对齐。
- **新入口/新扇区要登记**：工具清单进 `work/tools/README.md`；新 suite 名与 gate 名由
  `check-work-tree-hygiene.sh` 从脚本自身推导（`zig_co_run_dir <suite>`、`gate <name>` 行），不另维护清单。
- **Python 工具**：`sys.path` 指向 `work/tools/lib`，用 `repo.py` 的 `REPO_ROOT`/`anchor()`；默认路径不依赖调用者的
  cwd。写到草稿树就放到 `zig_co_scratch_dir` 给你的目录里，不要往 `work/tmp` 顶层写。入口一律
  `sys.exit(main(sys.argv[1:]))`、`main` 标注 `-> int`（退出码只从这一条路出去，否则往里加 `return 1` 会被静默丢掉）；
  解析器深处"这个文件不是我以为的样子"的中止仍用 `sys.exit(msg)`，那是 fail-fast，不是返回值。
- **测试用例的二进制在自己的运行目录里跑**：引擎 `cd "$RUN_DIR"` 后才启动它，用例写相对路径就落在本次运行的证据
  目录里（`tests/zfn-fs-write.zig` 就是依赖这件事），不会滴到仓库或 `work/tmp` 顶层。
- **模式位说明文件的用法，不是口味**：有 shebang 的文件是**拿来跑**的（755，入口、门、手工工具），没有 shebang
  的模块是**拿来 import** 的（644，`lib/` 与 `source-ast/` 的事实层）。两边漏掉都安静到出错才显形：少了 x 是
  `Permission denied`，多了 x 是让人去跑一个 import 不进来的文件。`work-tree` 门按首两字节与模式位断言它——
  这条规则被写进门而不是写进注释，是因为**改模式位的从来是人以外的工具**（`rename-identifiers.py` 的 `mkstemp`
  + `os.replace` 曾在一次批量改名后把四个门剥成不可执行）。

## 3. 测试用例纪律

- **严格断言强制**：结果不对直接 `@panic`（或 `return error.X`），
  杜绝只 print 不判——run-all 只看 rc，无断言的用例 = 假绿。
- 转正模板见 `tests/zfn-generic-anytype-cross.zig`（头部注释写场景语义 +
  去重/帧槽/reload 覆盖点，main 内断言期望值）。
- 探针五态分拣：ok+值对→转 tests/；优雅拒→tests-reject/；错值/崩→
  tests-bug/（记根因与路线）；废案→直接删，不留无断言文件。
- **用例文件名必须自解释**：`rej-*` 的名字以**实际首错的主题**打头，变体形状在后
  （`rej-<area>-<subject>-<variant>.zig`）——不打开文件也要能判断“rej 的是什么”。
  **术语**：`area` 用被禁面的原语名——`call` = 普通调用语法/修饰符面，
  `zcall`/`zfn`/`spawn` = 对应 z 原语面；`variant` 写清触发形状。改名时
  同步更新两处 README 与账本引用，并跑一遍 `run-reject.sh` ＋ `gates.sh`（注解对账 mismatch=0）。
  按日期命名的历史文档是记录，不追改；活账本必须同步。
- **`tests-bug/` 不改名**：该目录的语义是“当前实现有 bug，待修”；**先 bugfix，修好实现后才能定性**，
  再分拣到 `tests/`（按覆盖点命名）或 `tests-reject/`（按上面的主题优先规则命名）。

## 4. 日志与取证纪律

**三棵树各有一个写者，互不越界**——这是本节其余规则的前提，也是"这个文件该放哪"的唯一判据：

| 树 | 写者 | 人/agent 可以做什么 | 不可以做什么 |
|---|---|---|---|
| `work/log` | 只有入口脚本（`run.sh`、`run-unit.sh`、`run-cross-targets.sh`、`gates.sh`、`build.sh`） | **读**（transcript、逐例证据、门读的 `run-reject` 都是它的用途） | 建文件、建目录、改名、把实验落盘在这里 |
| `work/cache` | 只有编译器与工具 | **整组** `rm -rf`（§1.1 的整删是合法操作，代价只是冷启动） | 建文件、删单条（manifest 没有反向索引，删单条留悬垂引用） |
| `work/tmp` | `<tool>-<stamp>/`、`<tool>/`、`transient/`、`locks/` 归脚本；`scratch/` 无主 | 在 `scratch/` 里任意写（脚本不读也不清理，只卡 512M） | 写进别人的 `<tool>-<stamp>/`；删正在运行的 tool 目录 |

两条容易走偏的口径：**"手工跑脚本"不算人工写入**（写者仍是脚本，`work/log` 替它记这次运行）；**对
`work/log` 唯一允许的人工破坏性操作是整目录删，并且连指向它的 `run-<suite>` 指针一起处理**——只删
`run-tests-<stamp>/` 会留下悬空指针，那正是 `work-tree` 门报红的形状，正确做法是让套件再跑一次
（它的剪枝整组处理），或删目录后 `ln -sfn` 改指。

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
- **实现只有一份**：`work/tools/lib/dir.sh` 的 `zig_co_run_dir` / `zig_co_run_prune`，
  `run.sh`、`run-unit.sh`、`run-cross-targets.sh`、`gates.sh` 都 source 它。**新增入口必须接它**，
  不许自己再 `mkdir` 一套：旁路入口没人剪，散文件会一路堆到没人认得它们是什么。
- **锁不强行统一，但都走 `zig_co_lock`**：pid 文件落在它保护的**那组运行目录旁边**——
  `run.sh` 的锁在 `$RUN_ROOT/run-<suite>.pid`（默认即 `work/log/run-<suite>.pid`，跨矩阵在
  `work/log/run-cross-targets.pid`；后台轮询读 `kill -0 $(cat …)`）。曾把锁固定在 `work/log` 下，
  四道门用私有 `ZIG_CO_RUN_ROOT` 并发跑矩阵时为同一个文件名互相拒绝。
- **`work/log/` 顶层只允许这几类**：`run-<suite>-<stamp>/` 目录、`run-<suite>` 软链、
  状态戳（`.test-cache-stamp`、`.cross-target-cache-stamp`）、`*.pid`、`.gitkeep`、`build.log`（＋它自己
  留一份 `build-<stamp>.log`）、门的私有运行根 `gate-<name>/`。
- **手工实验进 `work/tmp/scratch/`**（§4.2），不散落任何顶层：`work/log` 顶层没有留给散件的格子，
  它的每一条都是某次运行的产物。顶层条目数因此有界，“顶层干净”才敢写成判据：`work/gates.sh` 的
  `work-tree` 门（`work/tools/gates/check-work-tree-hygiene.sh`，一道门管 `work/log`、`work/tmp`、
  `work/cache` 三棵树）断言上面这份允许清单、每套件的保留数、`run-<suite>` 软链指向本套件自己
  仍存在的运行目录，以及 suite/gate 名字的**闭集**（名字从脚本自身推导：一次改名留下的旧运行目录
  会被点名，而不是当历史证据留着）。
- **一次性的大 dump**（`--verbose-llvm-ir` 之类）只能落在会被剪的运行目录里，不许落顶层：
  顶层没人剪，一次 2G 的取证会一直躺到下一次同套件运行。
- **要长期留证的读数写进 docs / 交接档**，不靠 `work/log`——它是缓存，不是档案。

- fn id 每次编译漂移（cache 状态不同 InternPool 编号不同）——跨构建
  对照日志必然得出假结论；日志对照必须同一次构建的输出。
- 编译器二进制陈旧检测：**按内容指纹，不按 mtime**。`work/build.sh` 构建成功时
  把源码树的 sha256 写入 `build/stage3/.source-stamp`，
  `work/run.sh` 在跑矩阵前重算并比对，不一致则拒绝（`ZIG_CO_ALLOW_STALE=1` 放行）。
  判定逻辑集中在 `work/tools/lib/source-stamp.sh`（两脚本 source 同一份）。指纹覆盖**编译器的全部
  构建输入**：`src/`（含 CMake 链接进去的 `.cpp`/`.h`）、`lib/std/`、`lib/compiler/`、`build.zig`、
  `build.zig.zon`、`CMakeLists.txt`，且**不按文件类型过滤**——只扫 `*.zig` 时 C++ 源、`aro` 模块与
  构建配置都在摘要之外，陈旧二进制会被判为可信。
  指纹按**字节序**计算（脚本内 `export LC_ALL=C`），跨机可比：曾出现同一份源码在宿主
  UTF-8 collation 下算出不同值（`sort` 按 locale 重排文件列表）；行尾 CRLF 是另一独立因素。
  **构建输出必须看到「构建成功」行**；失败构建不会写新戳，旧戳继续描述磁盘上那个旧二进制。
- **善用 zig debug 选项**（`zig build-exe --help` 可查）：`--verbose-air`、
  `--verbose-llvm-ir`、`--debug-log [scope]`（常用 scope：`liveness`、`z_lowering`）。
- 取证插桩统一 env 开关，仅 env 开启时打印，收口前 grep 确认 0 残留；
  插桩清理本身要过全量矩阵。TEMP 调试打印破案后必删；报案时贴“症状→抓手”而非原始 log 堆砌。
- 编译期 crash 先补探针（`tests-probe/`）复现再修根因，不许凭猜测下刀。

### 4.2 `work/tmp` 契约

`work/tmp` 是**可丢的**：任何东西消失都不应影响复现性（要留的形状当时就进 `tests-probe/` 或 `docs/`）。
它曾长到 970 项 / 2.3G，全部无主——顶层没有任何人能删的东西。现在只有六种形状，全部由 `lib/dir.sh` 产生：

| 顶层条目 | 谁建 | 保留 |
|---|---|---|
| `transient/` | `zig_co_tmpdir`（`TMPDIR` 落点） | 内容超 2h 自动删 |
| `scratch/` | 人 / agent | 脚本**不读取也不清理**；>512M 报红 |
| `<tool>-<stamp>/` | `zig_co_scratch_dir` | 每个工具只留最新 `ZIG_CO_SCRATCH_KEEP` 个（默认 1） |
| `<tool>`（软链） | 同上 | 指向该工具最新一次；悬空即报红 |
| `<tool>/`（固定名） | `zig_co_workdir` | 入口清空重建；只给“路径必须跨运行不变”的场景（`zig build` 以 build root 为键编 build runner，换路径就重编 15s） |
| `locks/` | `zig_co_cache_lock` | 每 cache 组一个 `flock` 文件；不裁剪，进程退出自动释放 |

- 整个树另受 `ZIG_CO_SCRATCH_TOTAL_MB`（默认 2048）管；`scratch/` 单独受 `ZIG_CO_SCRATCH_HAND_MB`（默认 512）。
- **工具不往顶层写**：`zig_co_workdir` 与 `zig_co_scratch_dir` 已经是唯一两个工厂，自己 `mkdir work/tmp/xxx` 就是下一个无主目录。
- 案例的二进制的相对写入落在**本次运行的日志目录**（引擎 `cd` 进 `$RUN_DIR` 后启动），不进 `work/tmp`。
- 判据：`check-work-tree-hygiene.sh`（`work-tree` 门）按上面这张表判，固定名从 `zig_co_workdir` 调用点推导。

### 4.3 `ZIG_CO_*` 环境变量全表

当前 **32 个**（以 `grep -rhoE 'ZIG_CO_[A-Z0-9_]+' work --include='*.sh' --include='*.py' | sort -u` 为准）。
未列的 `ZIG_*` 是 zig 自带的（`ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 由 `dir.sh` 导出，见 §2.6）。

**目录与保留**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_RUN_ROOT` | `work/log` | 本次运行目录落在哪（门用私有根，以免与共享日志/锁相互干扰；指针随之落在该根，见 §4.1） |
| `ZIG_CO_LOG_KEEP` | `1` | 每套件留多少个运行目录（交叉矩阵固定 2） |
| `ZIG_CO_SCRATCH_KEEP` | `1` | 每个工具的 `work/tmp/<tool>-<stamp>/` 保留数 |
| `ZIG_CO_SCRATCH_TOTAL_MB` | `2048` | `work/tmp` 总量上限 |
| `ZIG_CO_SCRATCH_HAND_MB` | `512` | `work/tmp/scratch/` 上限 |

**缓存**（树与规则见 §1.1）

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_CACHE_KEEP` | 未设 | `=1` 本次运行不裁剪任何 cache，也不做编译器换代时的整组清空（逃生口；嵌套跑的引擎必须设它） |
| `ZIG_CO_CACHE_TRIMMED` | 未设 | **内部**：池的所有者已裁完整棵树，子进程不再裁 |
| `ZIG_CO_CACHE_LOCKED_GROUPS` | 未设 | **内部**：当前进程继承的 cache 组锁；子进程不得再锁 |
| `ZIG_CO_CACHE_LOCK_WAIT` | `1` | `0` 时 cache 组冲突立即失败；默认等待并打印组名 |
| `ZIG_CO_LOCAL_CACHE_MB` | `1024` | `work/cache/local` |
| `ZIG_CO_GLOBAL_CACHE_MB` | `1024` | `work/cache/global` |
| `ZIG_CO_BUILD_CACHE_MB` | `768` | `work/cache/build` |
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
| `ZIG_CO_RUN_JOBS` | `16` | 并发槽位（`-jN` 同样改它；默认值就是 16，不必手传） |
| `ZIG_CO_RUN_COMPILE_TIMEOUT` | `60` | 单例编译墙钟上限（秒） |
| `ZIG_CO_RUN_TIMEOUT` | `10` | 单例运行上限（秒；协程成本探针用 300） |
| `ZIG_CO_ZFLAGS` | 空 | 透传给每次 `build-exe` 的额外 flag（如 `--debug-log z_lowering`） |
| `ZIG_CO_ZIG` | `build/stage3/bin/zig` | 受测编译器（交叉矩阵的交叉编译器也从这里换） |
| `ZIG_CO_ALLOW_STALE` | 未设 | `=1` 放行“编译器与源码指纹不一致”（默认拒跑） |

**构建**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_BUILD_JOBS` | `6` | C/C++ 自举段的 `-j`（stage3 的并行由 zig 自己定） |
| `ZIG_CO_NO_AST` | 未设 | `=1` 跳过构建前的 `ast-check` 预检 |
| `ZIG_CO_EXTRA_BUILD_ARGS` | 空 | 额外 stage3 构建参数（CMake cache entry，必须显式传） |

**门与探针**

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

- 每轮收口：`docs/sessions/` 交接档（写明 HEAD、矩阵数、在账清单、下一步精确坐标）+
  tests-bug/README 同步 + **全量矩阵全绿** → commit → push（`git push origin master`）。
  机制级确认的结论必须记档，避免重推重踩。
- **提交信息的引号与转义**：多段 message 用 heredoc 送到 `git commit -F -`，不要在双引号里
  `-m` 拼——message 里的反引号、`"`、`$` 会被 shell 解释，于是每个都变成一层转义，改一句话就要重数
  反斜杠（曾因此把 `` `emit-verify-*` `` 写成过一层 `\"`）。单引号 `-m '...'` 只适合没有撇号的
  单行；有撇号或换行就一律 heredoc：
  ```bash
  git commit -F - <<'MSG'
  fix(scope): subject

  Body keeps `backticks`, "quotes", $vars and apostrophes literally.
  MSG
  ```
- **`git commit --only` 与重命名**：`--only` 只提交被点名路径的差异。`git mv A B` 在索引里是
  "新增 B ＋ 删除 A"，只点名 B 会形成"新增 B、A 仍在"的半吊子提交——
  重命名提交必须**同时点名新旧两个路径**。
- **回退纪律**：`git checkout --` 只能回退**已提交**的树；对未提交改动一律用反向编辑。
  回退故障注入前，先确认落地代码已提交，否则会把未提交的改动一并抹掉。

## 6. 版本策略

**核心目标**：跟随上游 zig 版本，保持与现有 zig 代码库/项目兼容；
本 fork 是「最小侵入性增加 z 语义扩展」。

**版本格式**（semver build metadata，`+` 后不参与优先级比较）：

```
release：0.15.2+ztask
  zig2（bootstrap）：0.15.2+ztask.<commit_hash>
  stage3（测试对象）：0.15.2+ztask.<source_fingerprint>
```

- **patch 跟随上游**（不改上游版本号）：程序检查 `patch == 2`、
  `zig_version.order(上游) == .eq` 等均可通过——兼容性最优。
- **+ztask 标识 fork**：官方 dev 用 `-dev.N+hash`（pre-release，排序低于
  上游，可能被版本检查误拒）；我们用 `+ztask.<metadata>`（build metadata，
  与上游排序相等）——避免 pre-release 语义差异，兼容性更好。
- **metadata 随产物性质不同**：`+` 后参与缓存键，所以它必须跟随
  **该二进制自身的内容**而非仓库历史：zig2 只在 `--full` 时改变 → 用 commit
  hash；stage3 每次编辑编译器源码即改变 → 用源码指纹（`work/tools/lib/source-stamp.sh`
  的 `zig_co_source_fingerprint`，与陈旧检查同源）。
- **缓存隔离**：cache manifest 以版本串为键，+ztask 后缀与上游/自家旧版区分，防撞键复用旧缓存条目。
- **缓存位置**：全部落在项目内，且**按什么使之失效**分组（树、预算与裁剪规则见 §1.1）：
  构建（zig1 → zig2 → stage3）用 `work/cache/build`，stage3 的消费者共享 `work/cache/global`，
  矩阵、单测、门、交叉、探针、AST 桥各用自己的一份 local。分离的依据：构建缓存的失效点在 **zig2**
  变化，测试缓存在 **stage3** 变化，是两个不同事件；而 `run.sh` 的版本戳守卫生在 stage3 变化时**整删**
  自用缓存，两者同处会把增量构建缓存连带删掉。清理一律**整删**，旋钮是 §4.3 的那八行预算。
- **版本戳外置**：`run.sh` 的编译器指纹存 `work/log/.test-cache-stamp`，
  不放在缓存目录内——整删缓存会连戳一起删，下次运行便凭空触发一次无谓的双缓存全清。

**实施位置**（拼装只在 `build.zig` 一处，跑套件的脚本只提供 metadata）：

| 产物 | 位置 | 说明 |
|---|---|---|
| zig2（bootstrap） | `CMakeLists.txt` ZIG_VERSION_* 块 | `RESOLVED_ZIG_VERSION` 初始 `+ztask`；describe 失败追加 hash；CMake 比较前剥除 `+` 后缀 |
| stage3（默认） | `work/build.sh` → `-DZIG_STAGE3_VERSION_METADATA` / `-Dversion-metadata` | 值 = `zig_co_source_fingerprint`；cmake 侧只挂 stage3 target，**不进** `stage3.args` |
| stage3（脚本未提供 metadata） | `build.zig` version 逻辑 | 未提供 metadata 时维持上游行为 |
| 覆盖（特殊） | `-DZIG_VERSION` / `-Dversion-string` | 构建时完全覆盖整个版本串 |

**禁止**：把版本串硬编码进 work/build.sh；也禁止从 `build.zig` 反向解析版本串——那会造出第二个构造点。

## 7. 代码纪律（高内聚·低耦合·最小侵入）

**目标**：`z` 语义对上游 `zig 0.15.2` 最小侵入；变体逻辑收敛 `src/z_lowering.zig` 单 `pass`，各层仅留最小必要改动与门禁，
方便 `git diff --stat` 一键重放 `port` 到新版上游。

**禁魔术值／禁补丁式修复**：架构正确优雅，bug 根治；考虑 port 到新版本 zig
的 friendly 程度（逻辑收敛到 `z_lowering.zig` 内部，AstGen/ZIR/Sema/AIR/CodeGen 只做
最小必要改动）。

**命名**：
- `z` 是方言限定词，挂在**被限定的名词**上，动词仍在最前：`getZTaskInfo`、`recordZUserRetTy`、
  `recordZCallEdge`、`noteZYield`、`expandZCall`、`taskTypeOfZFn`、`is_zfn`、`z_lowering.zig`。
- 无动词的纯名词短语可以直接以 `z<名词>` 开头：`zCallExpr`、`zTaskReservedFieldName`、`ZSpawn`、
  `z_label_blocks`。
- 带标记的判据是**主语是不是方言概念**，不是"这段代码属不属于 fork"：
  主题是 z 构造的带标记（`writeZSpawn`、`emitZDeferDrain`、`airZCondBr`、`zAbiHiddenStart`），
  语义与 z 无关的通用 helper 不带（`wantSafetyByMode`、`fgIsUnused`、`currentBlockTerminated`）。
  上游文件里的 fork 构造天然带 `z`（`zCallExpr`、`ZFnScope`），所以 `grep -E '\bz[A-Z]'` 仍是侵入面清单。
- tag handler 按上游 1:1 拼法：`zir<Tag>` / `air<Tag>` / `write<Tag>`，`Z` 只出现在 tag 名词的位置
  （`zirZYield`、`airZCondBr`、`writeZSpawn`）。**不是 tag handler 的 helper 不得套用这套拼法**，
  否则 "`zir` 前缀 ⇒ 有同名 tag" 的读者与工具会落空（反例见 `zirZCallFromField` 的档注）。
- 关键字为 `zfn`/`zcall`；AST/ZIR/AIR tag 保持 `z_*` 下划线形式（如 `.z_yield`、`.z_call`）。
- `zcall` 是源级构造名；只有 tag 及其数据字段使用 `z_call_*`（如 `z_call_count`、`z_call_inst`），源级调用图仍用 `zcall_edges`。
- tag 列举与 enum 声明顺序：`z_yield`/`z_call`/`z_spawn`/`z_resume`/`z_cancel`/`z_task`；ZIR 辅助类型随后（`z_task_ty`/`z_resume_arg_ty`/`z_ctx_init_args_ty`/`z_defer_drain`）；pass 生成的 `z_label`/`z_br`/`z_cond_br` 最后。按 payload/打印器分组的 switch 臂保持组内序。
- 常量跨文件单源：`z_hidden_param_count` 定义在生产者 `AstGen.zig`（`pub`），其余文件从
  `std.zig.AstGen` 读取，同名字面量不得复写；
- `Type.isZFn`/`FuncType.is_zfn` 唯一判别位，不另建旁表。
- 通用命名规则（一个概念一个词、后缀表示法、动词与失败通道、缩写、谓词）见 §8；
  本组只列方言专名（z 标记、tag 拼法与顺序、常量单源）。

**注释**：
- 每处新增首行 `// z-dialect：` 或 `/// z-dialect：` 段注，写清职责/时序/守卫原因，无注释的新分支视为未完成；
- `Sema` 侧只留发射层——`Task` 合成/`R→DriveStatus` 边表/复用 `analyzeCall` 推导的 `zirZ*`，`port` 时整块 `cp` 即可；
- `AIR` 新 `tag` 即 `z_lowering.zig` 输入契约，其余层仅防御透传；`LLVM` 仅少量 `if(is_zfn)` 守卫 +
  `z_label`/`z_br`/`z_cond_br` lowering（入口派发 = 标准 `switch_br`）。

**分层**：
- `tokenizer/Parse/Ast` 仅注关键字/节点；`Zir` 加独立 `tag`；`InternPool/Type` 仅 `is_zfn` 位；
  `Zcu/PerThread` 仅登记表 + `analyzeFnBodyInner` 尾 `lowerFnBody` 单钩子；
- `z_lowering.zig` 为唯一 `pass` 闭环（帧 + `spill` + `dispatch` + `spawn/resume/cancel driver`），`Sema` 不展开控制流。

**瘦身铁律（编译期剔除，禁止删上游文件）**：删上游文件制造 git diff 噪音，上游更新 rebase 冲突爆炸。
一律：`dev.Env` 加环境分支 + `Feature` 开关 + 分发点 `dev.check`
（编译期失活）+ `Config` 静默强制 + CLI 忽略对应 `-fno-*`。

**Zig 语法坑**：块体 `for` 后禁 `;`；`zcall`/`zfn` 是关键字，作为枚举成员或标识符时必须写成
`@"zcall"`/`@"zfn"`；tag 名 `z_call` 不是关键字，`.z_call` 可以直接写。
Ref 编码 bit31＝1 即指令号（先算术解码，勿猜）。

**格式化**：一律用仓库根的 `./zig fmt`（符号链接到 stage3）。系统 `zig`（stock 0.15.2）不认识
`zcall`/`zfn` 这些 fork 关键字，可能把 `@"zcall"`/`@"zfn"` 的引号当成冗余去掉，随后 fork 直接
解析失败。`zig fmt` 只在同一编译器内幂等：fork 与 stock 的输出不同，且 stock 的输出**不能编译**。
同理，任何“拿系统 zig 试一下”的捷径在 fork 源码上都不成立。

### 7.1 `air_extra` 借用纪律

**背景**：`Sema.air_extra` 是 lowering 既**读**又**增**的单条数组，而 Zig 无借用检查。
**在增长之前取下的切片，增长之后即指向已释放内存**——即 use-after-free。
Release 下无填充无检查，body 里会静默留下任意残值，**miscompile 且难查**。

**规范性写法**：`z_lowering.zig`（以及任何新增的 `air_extra` 写入方）一律
**先算容量 → 一次性预留 → 再借用 → 全程 `Assume*`**：

```zig
// 1. 先用「值」把容量算出来（长度读出来即成值，无需借用）
const old_then_len: usize = cond_extra.data.then_body_len;
const new_then_len: usize = if (in_then) replacement.len else old_then_len;
const new_else_len: usize = if (in_then) old_else_len else replacement.len;
// 2. 一次性预留：header + 全部尾随项。此后不可能再增长，悬垂窗口为 0。
try sema.air_extra.ensureUnusedCapacity(gpa,
    @typeInfo(Air.CondBr).@"struct".fields.len + new_then_len + new_else_len);
// 3. 数组已定型，此刻才借用
const other_arm = bodyOf(sema.air_extra.items, ...);
// 4. 全程 AssumeCapacity，不得再出现可增长的 addExtra/append
const new_cond_extra = sema.addExtraAssumeCapacity(Air.CondBr{ ... });
sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
```

**持有规则**：body 一律经 `BodyRef`（offset 句柄，每次 `get()` 从 live 表重算 base）
或 `BodyCursor`（循环形，每次 `next()` 都重算 base）持有；禁止把 body 切片绑定在可能增长的语句两边。
完整借用规则与门（`work/tools/gates/check-borrow-lifetimes.py`）见 `docs/failure-handling.md`“借用纪律”节，
以该节为准，本节只保留写法范式。

## 8. 命名规范（术语 · 表示法 · 失败通道）

**判据**：名字是读者唯一的接口说明——只读名字就要能选对类型、选对分支、知道失败走哪条路。
按名字得出错误结论是缺陷，不是风格偏好；反过来，为“整齐”给不歧义的名字加限定词，或为“简短”
把读者需要解码的词压掉，是同一个错误的两个方向。

三条纲领：

1. **名要副实**：名字说它是什么，它就得是什么（类型、角色、失败通道）。
2. **一个概念一个词**：同一个词不指两个概念，同一个概念不换三个拼法。
3. **限定词只为消除歧义**：结构名已经限定角色时不重复（`TaskHead.result_ty`，不是 `task_result_ty`）；
   同一作用域里真有两个角色时才加（`child_result_ty`、`resolved`）。

### 8.1 一个概念一个词

| 概念 | 用 | 不要用 |
|---|---|---|
| 识别期/解码期的记录 | `site`（`CallSite`、`SpawnSite`、`YieldSite`） | `station`（已退役）；用 `site` 指运行期 |
| 运行期挂起位置 | `suspend point`（挂起点）/ `suspend_ordinal`（序号）/ `resume`（恢复） | 用其他词重开一套 |
| 值容器（block/loop/inline 的统一词） | `container`（`value_container*`） | 用 `block` 兼指非真 block |
| z 方言的 AIR 指令 | `z instruction`；代码局部量用 `z_inst` | 用 `pseudo` 指 fork 的具体 z 指令；`pseudo` 只留给上游/汇编伪操作与历史记录 |
| 未展开的 z 指令 | `residue`（`Air.isZResidueTag`） | 用 `z instruction` 概括 planted `z_label`/`z_br` |
| `.alloc` 指令与栈档 | `local`（`local_insts`、`local_stack`、`localStaysOnStack`） | 用 `local` 指帧槽组 |
| 帧内存储槽 | `slot`（`body_slot`、`spill`、`child_slot`、`param slot`） | 用 `slot` 指出参（出参叫 `out`） |
| 子调用一侧 | `child`（子帧/子结果）、`callee`（被调函数） | 两者混用 |
| 源语义返回类型 / 结果位置 | `user_ret` / `result_ty`（必要时 `child_result_ty`） | 单字母 `R` |
| 调用侧实参 / callee 侧形参 | `user_args`（`[]CallArg`）/ `user_param_insts`（`.arg` 序列） | 用 `user_args` 指 callee 的 `.arg` 序列 |
| 发射器正在拼的平坦输出体（未提交前的那条指令序列） | `emitted_body` | `z_main`（pass 自己的输出不挂方言前缀）；也不用 `lowered_body` 称呼它 |
| 提交（`setMainBody`）后的整份 AIR（main block ＋派生的体表） | `lowered_air` | `lowered_body`（把两者当同义写法，会让一个拼法指两个对象） |

`Air.hasZTag` 回答“还有任何 z tag”（residue + planted）；residue 用 `Air.isZResidueTag`，planted 用
`Air.isZPlantedTag`，待展开族用 `wantsExpansionTag`。不要把 `hasZTag` 当 residue 判定，也不要让
一个谓词同时承担这三种问题。

跨结构复用同一个概念必须同名。`user_args` 只给调用侧的 `[]CallArg`（`CallSite` / `SpawnSite`）；
callee 侧 `.arg` 指令序列叫 `user_param_insts`（`BodyParams` / `SlotLayout.init`），因为它是形参槽的来源，
不是实参记录。`CallArg` 的 `param_ty` 是 callee 声明的参数类型，不是实参自身的类型。换名只有一种正当理由：角色真的不同。

**同一个量一个名字**：一个值在同一文件被两处读取时不得两个拼法（`state_ptr` 与 `state_ptr_idx`
并存，迟早只改一处）；`Type.zAbiHiddenStart` 的返回值两处都叫 `hidden_start`。save/restore 写
`prev_<field>`（`prev_z_defer_depth`，同 `prev_within_fn`）；token 局部量按关键字命名
（`zcall_token`，同 `comptime_token`）。

### 8.2 名要副实

按三类事实核对：

- **类型**：`_ty` 是 `Type`，`_ty_ref` 是承载类型的 Ref，`_ref` 是值 Ref，`_inst` 是 `Air.Inst.Index`，
  `_pos` 是列表位置，`_count` 是计数、`_len` 是长度。索引槽不要写成过去分词（`z_ctx_validated`
  读起来像布尔；布尔才用 `is_`/`_failed` 形态）。
- **动作**：`find*` 只查、`locate*` 返回 `InstLoc`（body + 位置）、`emit*` 追加 AIR、`expand*` 把 z 指令
  展开成普通 AIR、`rewrite*`/`redirect*` 原位改操作数。定位族服务任意 AIR 指令（spawn 的 alloc、
  inner `.call`、用户实参也走 `locateInstBody`），所以 `InstLoc`/`locateInstBody`/`spliceAtLoc` 不挂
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
| `_slot` | 帧/存储槽 | `local_slot`、`child_slot`、`yield_slot` |
| `_pos` | 指令列表中的位置 | `first_call_pos`、`slot_pos` |
| `_loc` | 指令位置记录（`InstLoc`：body + pos） | `inst_loc`、`spawn_inst_loc` |
| `_body` | body 种类/编号 | `then_body`、`body_id` |
| `_count` / `_len` | 计数 / 长度 | `param_slot_count`、`args_len` |

`_inst` 与 `_idx` 按语义二分：指令值用 `_inst`，偏移、序号与池索引用 `_idx`（上游同构：
`block_inst` 对 `field_idx`）。标签号用 `_label`，不用 `_id`；`_id` 只给真正的主体标识
（`body_id`、`tid`）。后缀用来**区分相近概念**，不是仪式：声明处已写死类型、上下文没有
同类词竞争时不必强加（`const store_target: Air.Inst.Ref` 就叫 `store_target`）。`_loc` 是
位置记录，不是单个位置；只有位置本身才用 `_pos`。

### 8.4 动词与失败通道

| 动词 | 语义 | 失败通道 |
|---|---|---|
| `alwaysAssert` / `debugAssert` | 断言原语：前者 always-on，后者是 `std.debug.assert` 的别名 | `alwaysAssert` 失败走 `abortCompilation`；`debugAssert` 随构建模式消失 |
| `assert*` | 高层具名断言（结构上用户形状不可能使其为假） | panic，经 `abortCompilation` |
| `check*` | 判定 | 返回 bool/原因；检查自身拥有已分类失败时返回 `FailureOr`，由调用方传播或回滚 |
| `fail*` | 已知失败点的 fail-fast（写诊断/返回错误） | 返回错误/诊断；不再继续 |
| `failIf*` | 条件型失败（函数自己检查条件） | 返回错误/诊断；条件在函数内 |
| `report*` | 只出诊断/日志 | 不改状态 |
| `decodeFailure` / `decodeFailureFmt` / `decodeCalleeFailure` / `instructionFailure` / `driveFailure` / `checkFailure` / `spawnRefusal` | 记录失败原点并返回 `Failure` | 返回值；日志与原因同源；`first_failure` 只在 body 边界和 drive/spawn 循环本地保留。前两个写 `.decode.air`（读不动拿到的体），`decodeCalleeFailure` 写 `.decode.callee`，`spawnRefusal` 只有带尺寸的那一档进 `shape`（第三个参数 `?FrameTooLarge` 就是分类开关，不是可选载荷） |

- **同一失败语义只有一个通道**：形状不支持走 `FailureOr.failure`；编译器自检走 `check*` + 回滚，
  失败同样返回 `Failure`；内部不变量或门后不可能走 `abortCompilation`。
  `Zcu.SemaError!bool` 里 `error` 是分析失败（OOM/AnalysisFail）、`false` 是普通判定，语义不同，可以并存。
- 结果联合只有 `FailureOr(T)`：`.failure` 携带完整 `Failure`；真正的 absence 用 `?T`，不要在 decoder
  里让 null 兼表拒绝，也不为 spawn 另开一套结果联合。
- `abortCompilation` 是唯一的 always-on、`noreturn` 内部失败出口；值位置（`orelse`、`catch`、
  `else =>`、`return`）直接用它。`alwaysAssert` 只负责布尔不变量，失败时转给它。
- `debugAssert` 只用于编译期或明确测量过的热路径，且该不变量在 release 下必须有另一条 always-on
  守卫；它不得承担编译器安全网。`comptime` 块使用它是合法的，因为不生成运行期检查。
- `assert*` 不得用于用户可触发的拒绝：合法程序不该以编译器 panic 收场。
- `fail*` 只用于本人已经确定要失败的站点，失败原因由函数写出；`failIf*` 才表示“函数自己检查条件”。
  调用点已经判定 residue 时用 `failZResidue`，不要写成 `failIfZResidue`。
- `verify*` 不再开新名字：后置验证若 panic 就是 `assert*`，若返回判定就是 `check*`；旧名随文件
  演进收敛，不为改名而改名。

### 8.5 谓词

`is*` / `has*` / `needs*` / `wants*`，名字直接回答一个真假问题（`isSpawnExpansionInst`、`hasChild`、
`paramNeedsSlot`、`wantsExpansionTag`）。不写名词短语（`containerTag`），不把 `Is` 放中间
（`fieldIsNamedContainer`）。

允许主语加谓词的命题名（`staysOnStack`、`readsStayInRun`、`sameBody`），也允许明确的比较/查询名
（`fits`、`contains`、`mentions`）；不要为了统一给每个返回 bool 的函数加 `is`：`isSameBody`
和 `isFits` 反而比原名难读。判据仍是“读名字知道真假问题是什么”，不是前缀仪式。

### 8.6 缩写

- **直接用**：上游已用的 `ty`/`ref`/`idx`/`inst`/`ptr`/`len`/`off`，以及领域词
  `ABI`/`AIR`/`ZIR`/`IES`/`LLVM`/`OOM`/`IR`/`PC`。
- **写全**：`CFG`/`BB`/`TCB`（control flow graph / basic block / context type）：省三五个字母，
  换读者一次解码。
- **不造**：自造双字母前缀（`sa_*` 指 `spawn_alloc`）、把“真概念”压成单字母（`l` 指 liveness；
  `R` 作返回类型记号已退役，spec 的 `S`/`R` 数据流记号是唯一例外，定义处已注明）。
- **领域缩写**：`seg` = segment（帧槽组/段号语境，保留）；`arity` 只作为代码规则名保留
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
5. **不追溯改写 dated 快照**（`docs/sessions/**`、`docs/archive/**` 旧条目保持原样，
   只加 dated 更新行）；**活文档**新写内容一律实名。
6. **不设解码表**：历史代号不维护对照表；含义查 git log 与 `docs/sessions/`，活文档一律实名。
7. **回写前自检**：提交前 grep 自己新写的文本（`grep -nE '\b(item [0-9]+|[A-Z][0-9][a-z]?)\b|坑 ?[0-9]+|pit ?[0-9]+'`），
   命中即改实名；本条对 agent 与人都适用。
8. **不借英文行话，不生造混合词**：能说清的就别用英文行话（写“对照自检（同一问题用新旧两套
   实现各答一遍并逐项比对）”，不写 `oracle`；写“基线快照”不写 `golden`；写“跑套件的脚本”不写
   `harness`）。“中文＋英文行话”的生造混合词（如 `差分 oracle`）尤其要避免：它和代号一样，
   读者查不到、含义只在下笔人脑子里。**例外**：术语表收录的项目自有术语保留英文原形
   （pass / spill / z instruction 等）。自检时连云一起 grep
   （`grep -niE '\b(oracle|golden|harness)\b' <新写文件>`）。
9. **禁事故序号**：不写 `坑 14` / `pit 14` / `bug #7` 这类事故编号。编号只对维护计数器的人有意义，
   后来的人解码不了；而计数器的那张清单本身就是 git 保管的历史。按事故的样子引用它
   （症状＋机理），读者不必查表——就像 `R_X86_64_PC64` 那次“.sframe 链接失败”一样。

### 8.8 命名复审的复发模式

下面这些不是一次性的“选词偏好”，而是历次命名审查反复出现的误读来源。新名字提交前逐条对照；
命中就改，改不出具体误读就不改。

| 复发模式 | 典型错误 | 判据与改法 |
|---|---|---|
| 失败原因借用成功谓词 | `if (!fits(...)) reason = .fits_block`；失败枚举成员叫 `fits_*` | 失败名写失败：`block_overflow` / `nest_too_deep`。成功谓词只做 guard；若失败属于自检，把它迁到自检族（`Survey.Audit`），不要留在形状原因里。 |
| 同一概念多套拼法 | `suspend_sites` / `resume_rank` / `yields` 同指挂起点；`user_args` 同时指三类载荷 | 先列概念表，再决定一个词。只有角色真的不同时才分层（调用侧 `user_args` 对 callee 侧 `user_param_insts`），并在声明处写明。 |
| 动词只叙述动作，不说明通道 | `markWalkStep` 只说明“标记”，没说标记是为了拒降、日志还是覆盖；`verify*` 一会儿 panic、一会儿返回 bool | 按失败通道选动词：`assert*`（panic）、`check*`（返回判定）、`fail*`（已知失败点的 fail-fast）、`report*`（只诊断）、`decodeFailure`/`decodeFailureFmt`/`decodeCalleeFailure`/`instructionFailure`/`driveFailure`/`checkFailure`（返回已分类 `Failure`）；`verify*` 不再开新名字。 |
| 同一件事两种命名方式 | 失败助手大多按**类**命名（`decodeFailure` 写 `internal.decode`），而 `spawnRefusal` 按**它写的日志事件**命名 | 命名跟着读者能看见的那一面：助手的返回决定用户读到哪族措辞，所以按类命名；`spawnRefusal` 拥有自己的事件（`spawn-refusal: <origin>`，一个 writer 一条日志），按事件命名才能与那行日志对得上，而“refusal”对 shape 与 internal 两档都成立。不要把它“统一”成 `spawnFailure`；若哪天多出第二种结构化原因，“带尺寸进 shape”就不再是单条规则，那时才应改成按类拆。 |
| 后缀或角色不副实 | `pc_inst` 装的是 load 值；`isSpawnExpansionTag` 的参数是指令索引；`block_inst` 指向 loop/inline 容器 | 名字里的类型/角色必须能读回代码：`pc_load_inst`、`isSpawnExpansionInst`、`container_inst`。`_inst` / `_idx` / `_pos` / `_count` / `_len` 只在确实表达该量时使用。 |
| 角色名借用实现阶段 | `PseudoLoc` 实际定位普通 alloc/call；`PseudoTarget` 实际是 call result 投递目标 | 按角色命名：`InstLoc`/`locateInstBody`、`CallResultTarget`；`pseudo`/`residue` 只描述未展开状态，不描述定位或投递。 |
| 一个谓词覆盖三个 z tag 问题 | 用 `Air.hasZTag` 判断 residue，连 planted `z_label`/`z_br` 一起算进来 | 分开 `Air.hasZTag`（任意 z tag）、`Air.isZResidueTag`（未展开）、`Air.isZPlantedTag`（留给后端）；搜索待展开族用 `wantsExpansionTag`。 |
| 局部量沿用改名前的词 | `checkPlan` 遍历 `suspend_points` 却叫 `site` / `rank`；drain 检查把 suspend point 叫 `owner` | 局部量也受“一个概念一个词”约束。改名要扫声明、字段、循环变量、错误串和注释；`br.block_inst` 这类上游字段名除外。 |
| 工具/测试名描述旧实现或旧 setup | 门名、测试名写成触发 setup 或已退役 helper 的名字（如把失败门叫成旧理由门）；`rej-spawn-plain-arg-count` 实际测的是“target 不是 zfn” | 工具名写**属性**（它检查什么），测试名写**断言**（它钉什么），不是写触发 setup 或旧 helper。改名与断言不符时，先改名字，不要把断言改成迎合名字。 |
| 边界词滞后于代码 | `mark` 助手已消失，门名/文档/注释仍写 mark；`CallSite.args` 已改名，台账仍引用 | 代码、日志 key、门/工具、测试名、活文档同一批改；`docs/sessions/**`、`docs/archive/**` 等 dated 快照不追溯。 |
| 为整齐而过度统一 | 把 `checkZCallArity` 全改成 `checkZCallArgumentCount`；把 `Key.TypeTuple.aligns` / `TupleTypeInit.field_aligns` / `FrameLayout.aligns` 强并成 `field_aligns`；给不歧义的 `TaskHead.result_ty` 加 `task_` 前缀 | 改名的唯一理由是消除真实歧义。对称、字数统一、英文更“正式”都不是理由；见 §8.9。`FrameLayout` 的 `append*Slot` 是已声明的家族规则，不在此列。 |
| 同一个词借给不同层 | 运行期挂起位置叫 `site`；`ZTaskInfo` 与 `ZTaskTypes` 被当成同义词；`Air.ZSpawn` 与 `Zir.Inst.ZSpawn` 被误读成同一 payload | 同层一个词一个概念；跨层同名只有在所有者/阶段已限定且两边注释互相指认时才允许。`call site` / `spawn site` / `suspend point` 分开。 |

**改名的证明责任**：每个改名都要能回答“读者现在会误读成什么？改名后误读为什么消失？”如果答不出，保留原名，最多补 glossary/注释。

### 8.9 不要矫枉过正

命名审查的失败模式不只有“词不统一”，还有“为了统一把有用的词改掉”。以下边界必须保留：

- **领域词不等于行话**：`decode`、`site`、`spawn`、`drive`、`segment` 的 `seg`、编译器规则名里的 `arity`，先查 glossary/上游用法；能定义就定义，不为了“更直白”全量替换。
- **z 指令不叫 pseudo**：fork 的具体 AIR 指令叫 `z instruction`（局部量 `z_inst`）；`pseudo` 只保留给上游/汇编的 pseudo 操作和日期化历史记录。`residue` 是未展开状态，不是所有 `z_label`/`z_br` 的同义词。
- **定位/投递按角色命名**：`InstLoc`/`locateInstBody`/`spliceAtLoc` 定位任意 AIR 指令，`CallResultTarget` 描述结果投递目标；不要因为调用点常是 z 指令就把这些通用名改回 `PseudoLoc`/`ZInstLoc`/`PseudoTarget`。
- **上下文已限定角色时不加限定词**：`TaskHead.result_ty` 不写成 `task_result_ty`；`Key.TypeTuple.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 各自的所有者已经说明角色，不要合并成一套新词。
- **家族规则可以是有意的例外**：`FrameLayout` 的 append 单位是 slot，所以 `appendPcSlot` / `appendParamSlot` / `appendBodySlot` / `appendChildSlot` / `appendSpillSlot` 整族带 `Slot`；这是消除“append 的是 slot 还是 frame/body”的角色歧义，不是为对称而对称。除此之外仍按“限定词只为消除歧义”，不要因为这一族就机械扩散。
- **谓词前缀不是仪式**：`staysOnStack`、`readsStayInRun`、`sameBody`、`currentBlockTerminated` 可以直接回答命题；不要机械改成 `is*`。只有名词短语或 `Is` 夹在中间的名字需要改。
- **公开/上游名字不内改**：公开 z 语法、`std.ztask` ABI、上游已有标识符和 ZIR/AIR tag 的拼法，不因内部风格偏好而改；`zcall` 与 `z_call` 的分层是例子。
- **不要按词替换测试名**：`arity` 从测试名/注释退场（文件名用既有的 `arg-count` token，用户报文用 `argument count`），不是允许把 `rej-spawn-plain-arity` 机械改成 `...arg-count` 而不看断言。测试名必须描述断言；断言与名字冲突时先停手。
- **不要改 frozen 记录**：`docs/sessions/**`、`docs/archive/**`、历史 `docs/discussions/**` 的旧名是 dated 证据，保留；只改活代码、活工具、活规范和当前台账。

### 8.10 命名审查的最小流程

1. **列概念**：先写“概念 → 现有拼法 → 声明/字段/局部量/日志 key/文件名”的表，不先打开编辑器替换。
2. **分角色**：对每个候选问它是 key、输入、输出、局部量、日志还是用户文本；不同角色允许分层，但必须写清。
3. **定映射**：每个 old→new 写明消除的误读；保留项也写明理由（§8.9）。
4. **同一批改边界**：源码标识符、日志 key、门/工具、测试名、活文档一起改；需要动 `failure:`/`spawn-refusal:`、`emit-verify-*`、census 正则时先改 gate/工具。
5. **用工具证明**：批量标识符改名走 `work/tools/rename-identifiers.py`；完成跑 `--verify-sweep`，再按 `AGENTS.md` 跑格式化、单测、四套矩阵与 `gates.sh`。
6. **读 diff 反查**：逐 hunk 确认没有把上游词、公开 ABI、历史快照或“其实不歧义”的名字一起改掉；把不确定项留在审查档，不混进同一批。

> 本节是判据。逐条的实测反例与讨论记录在 `docs/discussions/2026-10-28-zlower-naming-review.md`
> （历史记录、不作判据；与本节冲突时以本节为准）。

## 9. 编译器源码不变式（ZIR 载荷表必须锁步）

**背景**：`lib/std/zig/Zir.zig` 的 `Inst.Data` 是**无标签联合**，Debug 下自带**隐式安全标签**；
该标签**不落盘**，ZIR 缓存回读时由 `src/Zcu.zig` 的
`loadZirCacheBody` 用 `Inst.Tag.data_tags[tag]` **重建**。Zig 的隐式标签是**按联合字段位置**取值，
所以 `Data` 的字段表与 `Data.FieldEnum` 成员表必须**同序同数**：这是上游的隐含约定，从未被写下来也没有检查。
标签的偏移与宽度可用 `work/tools/census/census-zir-union-layout.zig` 现场复测（写一个已知字段后转储整个
联合的字节，不必推断）。

**配方（改 `Zir.Inst.Data` 时）**：
1. 新 ZIR tag **优先映射到已存在的** `FieldEnum` 成员；
2. 确需新载荷时，`Data` 与 `FieldEnum` 必须**同序号同位置**添加，
   **一律追加到末尾，禁止插入中部**；
3. 改完跑 `work/tools/gates/check-zir-data-lockstep.py`（已接入 `work/gates.sh`），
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
  ⇒ 它们是 git log 的条目与 `docs/closed-issues.md` 的判词，不该穿过两份账。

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
