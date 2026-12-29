# 工作区与运行环境

本文约定文件存放、缓存、日志、临时目录、脚本编写规则与 `ZIG_CO_*` 环境变量。工具清单见 `work/README.md`。

## 1. 文件存放规则

**禁止使用 `/tmp` 或项目目录之外的任何位置存放工作文件**，包括源码探针、测试用例、取证脚本、日志与二进制产物。

所有文件都放在项目目录内并按性质归位。仓库根目录是上游 0.15.2 源码树，fork 就地增量修改；本仓文件分为三类：上游目录内的新文件、下表的根条目，以及 `work/`。

| 位置 | 性质 | 版本控制 |
|---|---|---|
| `docs/` | 文档；索引与权威层级见 `docs/README.md` | ✅ git |
| `tests/` | 转正正例，必须带严格断言（结果不符用 `@panic` 或返回错误）；`tests/lib/` 只放用例共享的 import 模块（批量根 `batch.zig`、泄露检查堆 `Heap.zig`、任务清理 `task.zig`、断言 `assert.zig`、跨文件 helper `counter.zig`） | ✅ git |
| `tests-reject/` | 期望编译期拒绝的用例，必须优雅拒绝且不得崩溃；`tests-reject/lib/` 只放 helper | ✅ git |
| `tests-bug/` | 在账 bug 的最小复现；`run-tests.sh` 不扫描，修复后转正并移除 | ✅ git |
| `tests-probe/` | 探针暂存区；长期套件可按 `<suite>/` 保留语料（`cross-targets/`、`coroutine-cost/`），入口为 `work/run-<suite>.sh`；`lib` 是指向 `../tests/lib` 的符号链接 | ✅ git |
| `tests-shape/` | 形状矩阵的派生数据；生成器为 `work/shape-matrix.py`，由 `run-shape.sh` 驱动 | ❌ gitignore |
| `research/` | 第三方源码摘录与文档快照，不作规范判据 | ✅ git |
| `work/` | 入口与工具树：`build.sh`、`gates.sh`、`gates-tests.sh`、`run-*.sh`（其中 `run-cross-targets.sh`、`run-coroutine-cost.sh` 的语料在 `tests-probe/<name>/`）、引擎 `run.sh`；`gates/`（每个 gate 一个文件，另含 `testdata/` 与 allowlist）、`gates-tests/`、`lib/`（被 source 或 import 的共享件，永不直接执行）、`source-ast/`（上游 AST 索引桥）、`instruments/`（只读仪器）与根上的手工工具；清单见 `work/README.md` | ✅ git |
| `work/tmp/` | 临时区，规则见 §3.3 | ❌ gitignore |
| `work/log/` | 构建日志与运行目录，规则见 §3.2 | ❌ gitignore（保留 `.gitkeep`） |
| `work/cache/` | 编译器缓存，按失效事件分组；`{local,global}` 是手跑默认对，规则见 §2 | ❌ gitignore |
| `.git-upstream/` | 上游基线裸克隆，由 `work/fetch-upstream-baseline.sh` 再生；与 `.git` 同级，两者都是用于对照的仓库 | ❌ gitignore |
| `build/` | 编译器构建产物与自举链中间件；产物为 `build/stage3/bin/zig` | ❌ 上游 `.gitignore` + fork 段 |
| `.zig-cache/` | 手跑命令的合法访客（`zig fmt`、`ast-check` 会建立空的 `.zig-cache/tmp`）；构建与测试缓存一律放在 `work/cache/`。`o/`、`h/`、`z/` 下出现条目有两个来源：脚本未传递两个 cache 变量，或编辑器／LSP 以默认 cache 目录并在树根运行。gate 与 `build.sh` 不据此判定，因为无法从产物判断来源；脚本漏传由 `work-tree` gate 的静态检查拦截。需要消除噪音时，为该进程设置 `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 或关闭对应功能 | ❌ 上游 `.gitignore` + fork 段 |

**顶层条目与上游对应**：`src/`、`lib/`、`test/`、`doc/`、`tools/`、`ci/`、`cmake/`、`stage1/`、`build.zig`、`build.zig.zon`、`CMakeLists.txt`、`bootstrap.c`、`LICENSE`、`.mailmap`、`.gitattributes` 都是上游条目，就地修改。同名冲突的处理规则如下：

1. **让位**：上游条目与本仓同名时，本仓保留原名，上游原件加 `-upstream` 后缀（`.github/` 与 `.github-upstream/`，`README.md` 与 `README-upstream.md`）。后缀统一为 `-upstream`：`_` 已用于 locale 后缀（如 `README_<locale>.md`），`.` 是扩展名分隔符，`origin` 在 git 中指向本仓自身且方向相反。原件内容不得改动，`git diff` 必须为纯重命名（R100）。
2. **例外**：根 `.gitignore` 不能让位，因为 git 只读取它。它是上游 18 条根条目中唯一发生内容追加的：上游原有 22 行逐字保留，其后追加 fork 段。
3. **派生副本**：上游基线克隆 `.git-upstream/` 是本地派生目录，与 `.git` 同级并加入 gitignore。

`work/gates/check-repo-layout.py` 检查这些约束：每个 `*-upstream` 副本与基线逐字节、逐模式相等；不存在无法对应上游的孤儿副本；`.gitignore` 以上游字节为前缀；`work/zig-src/` 下没有受版本控制的文件；基线缺失时返回 rc=2（fail-closed）。上游已有条目的就地修改属于 `docs/fork-divergence.md` 的职责。

- 编译用例的缓存使用项目内路径：缓存变量由 `work/lib/dir.sh` 的 `zig_co_use_cache` 导出（见 §2 与 §5）；`femit-bin` 落在 `work/tmp` 或本次运行目录。
- `work/build.sh` 与 `run-*.sh` 的 `TMPDIR` 统一为 `work/tmp/transient/`，2 小时老化只作用于该子目录。
- 运行目录、锁与日志保留见 §3.2，`work/tmp` 形状见 §3.3；本节只规定存放位置。

## 2. 缓存树（`work/cache/`）

**一个目录对应一个失效事件**。分组依据是使条目失效的事件，与读取它的代码路径无关。

| 组 | 目录 | 预算 | 写者 | 整删条件 |
|---|---|---|---|---|
| `local` | `work/cache/local/` | 1024M | 手跑命令（`./zig ast-check`、一次性 `build-exe` 等） | 超出预算 |
| `global` | `work/cache/global/` | 1024M | 所有 stage3 消费者 | 编译器内容变化（`run.sh` 的版本戳）、超出预算 |
| `build` | `work/cache/build/{local,global}/` | 1024M | `build.sh`（zig1 → zig2 → stage3） | `build.sh --full`、超出预算 |
| `tests` | `work/cache/tests/local/` | 128M | `run-*.sh` 引擎 | 编译器变化、超出预算 |
| `unit` | `work/cache/unit/local/` | 768M | `run-unit.sh` | 源码变化、超出预算 |
| `gates` | `work/cache/gates/<gate>/{local,global}/` | 384M | 会启动编译器的 gate 与 `gates-tests.sh` | `gates.sh` 启动前、超出预算 |
| `cross` | `work/cache/cross/{local,global}/` | 128M | 交叉矩阵 | 超出预算 |
| `probes` | `work/cache/probes/local/` | 128M | 协程成本探针 | 超出预算 |
| `source-ast` | `work/cache/source-ast/{local,global}/` | 256M | AST 索引桥（本树构建的 stage3） | 超出预算 |

- **默认对只供手跑**：`work/cache/{local,global}` 是唯一不按角色命名的两个目录。手跑命令的 local 条目落入 `local`，global 条目复用共享的 `global`。脚本必须用 `zig_co_use_cache` 指定自己的角色组（如 `zig_co_use_cache tests/local`）；卫生 gate 静态检查脚本引用默认对即报错。共享缓存会让脏缓存导致错误判定，而清理事件都按角色绑定。
- **每个编译器代独立一份 global**：stage3 消费者共享 `global`，因为编译产物相同（`compiler_rt`、C 头文件）。自举链与 AST 索引桥各有一份：自举链的版本串相同但产物不同代；AST 索引桥使用本树构建的编译器、延续相同版本串，但其条目（工具自身目标文件与依赖）不属于 stage3 工作集。缓存裁剪与清空按组整删，共用目录会让任一方的清理丢弃全部条目；内容寻址保证正确性，代价是反复冷启动。
- **local 按消费者各一份**：不同消费者的清理事件不同，且每次清理都整目录删除。
- **预算取该组一次冷构建实测值的 2 倍并向上取整**，推导见 `dir.sh` 的注释。默认对没有单一 owner 且工作集小，两个目录共用 1024M 上限，避免排查途中被误清。预算是失控保护，低于工作集会导致每次运行都清理。`tests` 较小，是因为显式 `femit-bin` 让单次编译不经过对象缓存（上游行为），该组只保存依赖的 ZIR。`ZIG_CO_CACHE_KEEP=1` 是单次运行的豁免开关，不用于调参。
- **清理一律整删，只在开工前执行**：manifest 没有稳定的“对象 → 引用它的 manifest”反向映射，删除单条会留下悬垂引用；在编译期间抽走目录会导致崩溃。
- **每轮运行只裁剪一次，由所有者执行**：`gates.sh` 调用 `zig_co_trim_all` 裁剪整棵树并设置 `ZIG_CO_CACHE_TRIMMED`，其子进程（包括嵌套的引擎与 gate）看到标记后不再裁剪。否则某个 gate 可能在兄弟 gate 开工后清空共享组，删除其正在写入的目录。
- **每组缓存一把 `flock`**：`zig_co_cache_lock` 在 `work/tmp/locks/<group>.lock` 取独占锁。`zig_co_use_cache` 在导出路径前锁定 local/global 两组，`zig_co_trim_all` 锁定全部组。顶层入口先取得锁，再清理、裁剪或编译；嵌套进程通过 `ZIG_CO_CACHE_LOCKED_GROUPS` 继承已持有的组，不重复加锁，请求父进程未持有的组会直接报错。冲突时默认打印组名并等待，`ZIG_CO_CACHE_LOCK_WAIT=0` 改为立即失败。锁文件位于 `work/tmp` 而非 `work/cache`，整组 `rm -rf` 不会删除其他进程持有的锁；进程退出或被 kill 时 `flock` 自动释放。`gates.sh` 通过 `zig_co_trim_all` 持有全部组锁，池内子进程共享这些锁，池并发不变。
- **缓存不承担归档**：需要长期保留的测量值写入 `docs/`，不依赖缓存保存。

## 3. 日志与临时目录

### 3.1 写入边界

三棵树的写者与人工权限如下。这是判断文件位置和可执行操作的基本规则：

| 树 | 写者 | 人工可执行 | 人工不可执行 |
|---|---|---|---|
| `work/log` | 仅入口脚本（`run.sh`、`run-unit.sh`、`work/run-cross-targets.sh`、`gates.sh`、`build.sh`、`work/gates-tests.sh`） | 读取 transcript、逐例证据与 `run-reject` | 创建文件或目录、改名、写入实验产物 |
| `work/cache` | 编译器与工具 | 整组 `rm -rf`（§2 的整删操作，代价是冷启动） | 创建文件、删除单条（manifest 无反向索引，会留下悬垂引用） |
| `work/tmp` | `<tool>-<stamp>/`、`<tool>/`、`transient/`、`locks/` 由脚本管理；`scratch/` 无主 | 在 `scratch/` 内任意写入（脚本不读取也不清理，上限 1024M） | 写入他人的 `<tool>-<stamp>/`；删除正在运行的 tool 目录 |

手工运行脚本仍属于脚本写入，`work/log` 会记录这次运行。对 `work/log` 唯一允许的人工破坏性操作是整目录删除，并且必须同时处理 `run-<suite>` 指针：只删除 `run-tests-<stamp>/` 会留下悬空指针，触发 `work-tree` gate。正确做法是重新运行套件（由剪枝整体处理），或删除目录后用 `ln -sfn` 更新指针。

### 3.2 `work/log` 布局契约

`work/log` 是由入口脚本创建和裁剪的有主目录树。当前运行自行创建并裁剪：

- **一次运行对应一个目录** `work/log/run-<suite>-<stamp>/`：transcript 与逐例证据放在同一目录，裁剪时整体删除，因此 transcript 不会指向已删除的证据文件。每个套件另有符号链接 `work/log/run-<suite>` 指向最新一次运行（`work/log/run-reject` 是 gate 读取的对象）。**符号链接只创建在本次运行的根目录中**：gate 用 `ZIG_CO_RUN_ROOT` 将运行移动到私有根，`run-<suite>` 指针随之落在私有根，共享的 `work/log/run-<suite>` 不变，避免共享名称指向 `work/tmp` 中的临时目录或其他 gate 的运行根。
- **保留规则**：每个套件保留最新 `ZIG_CO_LOG_KEEP` 个目录（默认 1；交叉编译矩阵固定为 2，便于对照上一次证据），在该套件启动时裁剪。保留按**计数**判定：目录 mtime 会随写入刷新，按年龄裁剪会让连续运行始终被视为最新。当前运行按**路径**排除，时钟跳变不会误删它；只匹配目录，符号链接不会被当作目录删除。
- **实现唯一**：`work/lib/dir.sh` 的 `zig_co_run_dir` / `zig_co_run_prune`；`run.sh`、`run-unit.sh`、`work/run-cross-targets.sh`、`gates.sh`、`work/gates-tests.sh` 都 source 它。**新增入口必须接入**，不得自行 `mkdir`，旁路目录不会被裁剪。
- **锁统一经 `zig_co_lock`**：pid 文件放在其保护的运行目录旁，而非共享 `work/log`，以免 gate 使用私有 `ZIG_CO_RUN_ROOT` 运行时因同名 pid 文件互相拒绝。`run.sh` 的锁为 `$RUN_ROOT/run-<suite>.pid`（交叉矩阵为 `work/log/run-cross-targets.pid`；后台轮询用 `kill -0 $(cat …)`）；同一套件同时只允许一次矩阵：pid 指向存活进程时以 rc=2 退出，否则接管并覆盖。`gates.sh` 的锁为 `$RUN_ROOT/run-gates.pid`，保护同一 gates 运行系列：保留数为 1，第二个池启动后的裁剪会删除前一个仍在写入的目录，导致其 gate 报 `No such file or directory`，汇总读取空 meta 时因 `ms: unbound variable` 失败。嵌套池（例如 `cache-isolation` 用私有根启动只跑单个 gate 的池）使用各自的锁，不会互相拒绝。
  **创建目录与剪枝都在套件锁内**：`run.sh` 先加锁再创建目录；`gates.sh` 先加锁，再调用 `zig_co_trim_all`，最后创建目录。等待缓存组锁可能需要数分钟；先创建目录会让 `run-gates` 指针指向空目录并剪掉上一份完整证据，进程中断时还会留下空运行目录（`work-tree` gate 会报错）。
  **锁只互斥同系列的第二个入口，不证明目录中没有活跃写入者**：只向 owner 的 pid 发送 `kill <pid>`（而非整个进程组）时，gate 子进程会继续写入下一次将被裁剪的运行目录和自身的 local cache；`SIGKILL` 无法捕获，pid 文件残留，下一次运行会按上述规则接管。停止整个池应发送给进程组（`kill -- -<pgid>`，或 GNU `timeout` 的默认模式——终端发出的信号本来落在前台进程组上）。目录名不带 pid，时间戳已足够区分；不同套件可以并行启动，共享 `global` 的套件在 §2 的缓存组锁上排队。
- **`work/log/` 顶层允许的条目**：`run-<suite>-<stamp>/` 目录、`run-<suite>` 符号链接、状态戳（`.test-cache-stamp`、`.cross-target-cache-stamp`）、`*.pid`、`.gitkeep`、`build.log`（及其 `build-<stamp>.log` 副本）、gate 私有运行根 `gate-<name>/`。
- **手工实验写入 `work/tmp/scratch/`**（§3.3），不得散落在 `work/log` 顶层；顶层每项都是某次运行的产物。`work-tree` gate（`work/gates/check-work-tree-hygiene.sh`，统一管理 `work/log`、`work/tmp`、`work/cache`）断言上述允许清单、每套件保留数、`run-<suite>` 指向本套件仍存在的运行目录，以及 suite/gate 名称的闭集（名称从脚本自身推导，遗留的旧名目录会被报出）。改名时必须清理旧名运行根：gate 没有指针，直接删除 `work/log/gate-<旧名>/`；套件按前述规则同时处理 `run-<suite>` 指针。`gates.sh` 与 `run.sh` 不会裁剪不属于当前名称的目录，遗留目录会让 `work-tree` 每轮失败。
- **一次性的大体积输出**（如 `--verbose-llvm-ir`）只能写入会被裁剪的运行目录，不得落顶层：顶层不会自动裁剪，下一次同套件运行前会持续占用空间。
- **需要长期留证的测量值写入 `docs/` 或交接记录**，不留在 `work/log`。

### 3.3 `work/tmp` 契约

`work/tmp` 是可丢弃目录：任何内容消失都不应影响复现性；需要长期保留的形状在产生时写入 `tests-probe/` 或 `docs/`。顶层只有以下六种形状，全部由 `work/lib/dir.sh` 创建：

| 顶层条目 | 创建者 | 保留规则 |
|---|---|---|
| `transient/` | `zig_co_tmpdir`（`TMPDIR` 落点） | 内容超过 2 小时自动删除 |
| `scratch/` | 人工与 agent | 脚本不读取也不清理；超过 1024M 报错 |
| `<tool>-<stamp>/` | `zig_co_scratch_dir` | 每个工具保留最新 `ZIG_CO_SCRATCH_KEEP` 个（默认 1） |
| `<tool>`（符号链接） | 同上 | 指向该工具最新一次；悬空即报错 |
| `<tool>/`（固定名） | `zig_co_workdir` | 入口清空后重建；仅用于路径必须跨运行不变的场景（例如 `zig build` 以 build root 为键编译 build runner，路径变化会重新编译约 15 秒） |
| `locks/` | `zig_co_cache_lock` | 每个缓存组一个 `flock` 文件；不裁剪，进程退出自动释放 |

- 整棵树受 `ZIG_CO_SCRATCH_TOTAL_MB`（默认 2048）限制，`scratch/` 单独受 `ZIG_CO_SCRATCH_HAND_MB`（默认 1024）限制。
- **工具不直接向顶层写入**：`zig_co_workdir` 与 `zig_co_scratch_dir` 是仅有的两个目录工厂；自行 `mkdir work/tmp/xxx` 会产生无主目录。
- 用例二进制的相对写入落在本次运行的日志目录（引擎先 `cd "$RUN_DIR"` 再启动），不进入 `work/tmp`。
- `check-work-tree-hygiene.sh`（`work-tree` gate）按上表检查，固定目录名从 `zig_co_workdir` 的调用点推导。

## 4. 取证与调试

- **fn id 每次编译都会漂移**：缓存状态不同导致 InternPool 编号不同，跨构建对照日志会得到错误结论；日志对照必须使用同一次构建的输出。
- **编译器二进制按内容指纹判断陈旧，不按 mtime**：`build.zig` 的 `sourceFingerprint` 是唯一实现，同时产生 stage3 的版本 metadata 与陈旧判据。`work/build.sh` 构建成功后从二进制自身（`build/stage3/bin/zig version` 中 `+co.` 之后的部分）读取指纹并写入 `build/stage3/.source-stamp`；`work/run.sh` 在运行矩阵前通过 `zig build -Dprint-source-stamp` 重新计算并比对，不一致则拒绝（`ZIG_CO_ALLOW_STALE=1` 放行）。`work/lib/source-stamp.sh` 只封装这两条查询，不自行计算。指纹覆盖编译器的全部构建输入：`src/`（包含 CMake 链接的 `.cpp`/`.h`）、`lib/std/`、`lib/compiler/`、`build.zig`、`build.zig.zon`、`CMakeLists.txt`，不按文件类型过滤；相对路径按字节序排序后连同内容计算 SHA-256，因此重命名会改变指纹、移动 checkout 不会，且不依赖 locale，跨机器可比。行尾 CRLF 是独立因素。**构建输出必须出现 `BUILD OK` 行**；失败构建不会写入新戳，旧戳继续描述磁盘上的旧二进制。
- **zig 调试选项**（`zig build-exe --help` 可查）：`--verbose-air`、`--verbose-llvm-ir`、`--debug-log [scope]`（常用 scope：`liveness`、`z_lowering`）。
- **判断 LLVM 优化面（属性、循环结构、内联、转发）只使用 `-femit-llvm-ir=<path>`**：它输出优化后的模块。优化后的含义是该次编译所用优化级的流水线之后；矩阵默认编译 Debug，此时它与 `--verbose-llvm-ir` 同形，要测量真正的优化面必须叠加 `ZIG_CO_ZFLAGS='-OReleaseFast'`（手工编译时直接在命令行写 `-OReleaseFast`）。`--verbose-llvm-ir` 输出未优化的 IR（`--help` 原文为 “unoptimized LLVM IR”，实现走 `pre_ir_path`），后端推导的 `memory(argmem: …)`、`nocapture`、逐参 `readonly`／`writeonly` 与内联结果在那里不可见。
- **隔离 LLVM 实验使用系统 `opt`**（本仓不附带，版本与 stage3 同代，如 `opt-20`）：手工修改 `--verbose-llvm-ir` 的未优化 IR 副本，让实验组与对照组都通过 `opt -passes='default<O3>'`，差异只来自手改部分。`opt` 仅用于隔离实验，不参与编译路径；验证 fork 源码必须执行 `./work/build.sh`。
- 取证插桩统一使用环境变量开关，仅在变量开启时打印；收口前用 grep 确认残留为 0，并让清理插桩后的代码通过全量矩阵。临时调试打印在问题定位后删除；汇报时给出“症状 → 抓手”，不堆砌原始日志。
- 编译期崩溃先在 `tests-probe/` 中补充探针复现，再修根因。

## 5. 脚本公约

目录与锁的实现集中在 **`work/lib/dir.sh`**（shell）与 **`work/lib/repo.py`**（Python）。**每个目录概念只有一个实现**；入口不得自行 `mkdir`，也不得自行计算 `..` 层数：目录搬家后，手写相对路径会静默指向其他位置。

- 入口脚本首先 `source "$SCRIPT_DIR/lib/dir.sh"`（`work/` 下的根入口使用 `work/lib/dir.sh`，`work/gates/` 下一层的 gate 使用 `../lib/dir.sh`，两者指向同一实现）。该脚本设置 `PROJ_ROOT`（向上查找 `.git`）、`CACHE_ROOT`/`LOG_ROOT`/`TMP_ROOT`，导出 `PYTHONDONTWRITEBYTECODE=1` 并规定缓存预算。这个导出是阻止 Python 在源码旁写 `.pyc` 的唯一机制；遗漏会把 `work/**/__pycache__` 写进源码树，且这些文件被 gitignore、不随源文件删除，因此由 `work-tree` gate 检查。
- 路径一律基于 `PROJ_ROOT` 拼接，或使用 `repo.anchor()`；不得写 `../..`。
- 解释器固定为 `#!/bin/bash`（开发环境为 Linux 与 WSL，`/bin/bash` 为 5.x）。`set` 选项按脚本行为选择：读取 `grep`/`diff` 退出码的脚本使用 `set -uo pipefail`，不读取的脚本使用 `set -euo pipefail`。把可能很大的输出管进 `grep -q` 或 `| head` 的脚本不得开启 `pipefail`：上游进程收到 SIGPIPE 会返回 141，导致“匹配成功”被误判为失败（如 `run.sh` 的崩溃判定、`build.sh` 的 `| head`）。缺少 `-u` 会把拼错的变量名当作空字符串继续执行。
- 目录只通过 `dir.sh` 的工厂函数创建：`zig_co_cache <key>`（建立目录并裁剪缓存组）、`zig_co_run_dir`/`zig_co_run_prune`（运行目录与保留数）、`zig_co_scratch_dir`/`zig_co_workdir`（一次性与稳定工作目录）、`zig_co_tmpdir`（设置 `TMPDIR` 与 2 小时老化）。需要串行访问时使用 `zig_co_lock`，并在自己的 `EXIT` trap 中删除 pid 文件；每个脚本只设置一个 trap，使退出顺序集中可读。
- **临时编译同时指定 local 与 global**：`zig_co_use_cache <local key> [global key]` 导出 `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR`。只指定 local 会让 global 回落到 `~/.cache/zig`，脱离 §2 的预算与整组清理。默认 global 是 stage3 使用的那一份；只有另一个编译器代（自举链、AST 索引桥）需要显式指定。两个变量会被每个子命令读取（`build`、`build-exe`、`run`、`test`、`cc`，以及 `zig build` 传给 build runner 的 argv），因此导出一次即可覆盖脚本未显式指定的编译器；命令行 flag 仍然优先，只有单次调用需要同时使用多个缓存时才在命令前覆盖。
- **时长统一以秒为单位**（`ZIG_CO_RUN_COMPILE_TIMEOUT`、`ZIG_CO_CROSS_RUN_TIMEOUT`）：写 `timeout 60` 而非 `1m`；默认值写在使用处，并与 §6 的表一致。
- **新入口与新扇区要登记**：工具清单写入 `work/README.md`；新 suite 名称与 gate 名称由 `check-work-tree-hygiene.sh` 从脚本自身推导（`zig_co_run_dir <suite>`、`gate <name>` 行），不另维护清单。
- **Python 工具**：`sys.path` 指向 `work/lib`，通过 `repo.py` 的 `REPO_ROOT`/`anchor()` 定位仓库；默认路径不依赖调用者 cwd。临时文件写入 `zig_co_scratch_dir` 提供的目录，不写到 `work/tmp` 顶层。入口统一为 `sys.exit(main(sys.argv[1:]))`，`main` 标注 `-> int`，保证退出码只从这一处返回；解析器内部遇到文件形状不符合预期时使用 `sys.exit(msg)` 立即失败，不属于返回值。
- **测试用例的二进制在本次运行目录内执行**：引擎先 `cd "$RUN_DIR"` 再启动用例，用例的相对路径写入落在本次运行的证据目录（例如 `tests/zfn-fs-write.zig` 依赖这一行为），不会写入仓库或 `work/tmp` 顶层。
- **模式位表示文件的用途**：带 shebang 的可执行文件（入口、gate、手工工具）模式为 755；作为模块被导入的文件（`lib/`、`source-ast/` 与事实层）模式为 644。缺少可执行位会报 `Permission denied`，多出可执行位会让人误以为可以运行。`work-tree` gate 根据首两字节与模式位检查。临时文件原子替换默认产生 0600，批量改名若不保留原模式会将入口变为不可执行，因此该规则由 gate 强制。

### 5.1 工具实现语言

工具的编写语言按职责选择：

- **逻辑复杂的工具使用 `.py`**：解析、对账、清点、状态机、allowlist/pin 校验，以及任何超出“执行几条命令并比较退出码”的逻辑。这些逻辑依赖结构化数据（AST 事实、JSON、行号与字节偏移）；`awk`/`sed` 在这类数据上会静默截断（例如 `"[^"]+"` 无法处理转义引号、`sed -E` 无法提取跨行拼接的消息、`grep -c` 不能判断某条消息是否存在）。
- **`.sh` 负责环境与入口**：入口壳（`build.sh`、`run-*.sh`、`gates.sh`）、必须 `source "$SCRIPT_DIR/lib/dir.sh"` 的缓存／锁／`TMPDIR` 保护，以及“启动一个进程并判断退出码”的薄检查脚本（如 `check-c-opt-flags.sh`）。这些脚本的复杂度在于环境正确，不在数据处理。
- 判据：**需要遍历数据结构的写 `.py`，需要准备运行环境的写 `.sh`**。`.sh` 中出现 `awk` 状态机或多层嵌套 `while read` 校验循环时需要迁移为 `.py`。迁移语言时判定标准保持不变，测量值必须可逐条对账（说明集合增减及原因）；仅数量相同不能证明迁移正确。
- **手写白名单是待偿债务，能从规则推导的不要枚举。** 白名单少一项会让测量值少几条而 gate 仍通过。例如 `check-guard-coverage.py` 的 `FORWARDING_HELPERS` 由签名形状推导（函数把自己的 `[]const u8` 形参放进失败 helper 的消息位置即视为转发），`EXPECTED_FORWARDING_HELPERS` 仅是当前推导结果的快照，多一个或少一个都按名称报错。白名单应作为推导结果的断言快照。

## 6. `ZIG_CO_*` 环境变量

变量全集以 `grep -rhoE 'ZIG_CO_[A-Z0-9_]+' work --include='*.sh' --include='*.py' | sort -u` 为准。未列出的 `ZIG_*` 是 zig 自带变量（`ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 由 `dir.sh` 导出，见 §5）。

**目录与保留**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_RUN_ROOT` | `work/log` | 本次运行目录的根；gate 使用私有根，避免与共享日志和锁相互干扰（指针随之落在该根，见 §3.2） |
| `ZIG_CO_LOG_KEEP` | `1` | 每个套件保留的运行目录数（交叉矩阵固定为 2） |
| `ZIG_CO_SCRATCH_KEEP` | `1` | 每个工具的 `work/tmp/<tool>-<stamp>/` 保留数 |
| `ZIG_CO_SCRATCH_TOTAL_MB` | `2048` | `work/tmp` 总容量上限（MB） |
| `ZIG_CO_SCRATCH_HAND_MB` | `1024` | `work/tmp/scratch/` 容量上限（MB） |

**缓存**（目录与规则见 §2）

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_CACHE_KEEP` | 未设 | `=1` 时本次运行不裁剪任何缓存，也不在编译器换代时整组清空；属于单次运行豁免，嵌套运行的引擎必须设置 |
| `ZIG_CO_CACHE_TRIMMED` | 未设 | 内部变量：池所有者已完成整棵树裁剪，子进程不再裁剪 |
| `ZIG_CO_CACHE_LOCKED_GROUPS` | 未设 | 内部变量：当前进程继承的缓存组锁，子进程不得重复加锁 |
| `ZIG_CO_CACHE_LOCK_WAIT` | `1` | `0` 时缓存组锁冲突立即失败；默认等待并打印组名 |
| `ZIG_CO_LOCAL_CACHE_MB` | `1024` | `work/cache/local` 预算（MB） |
| `ZIG_CO_GLOBAL_CACHE_MB` | `1024` | `work/cache/global` 预算（MB） |
| `ZIG_CO_BUILD_CACHE_MB` | `1024` | `work/cache/build` 预算（MB） |
| `ZIG_CO_TESTS_CACHE_MB` | `128` | `work/cache/tests` 预算（MB） |
| `ZIG_CO_UNIT_CACHE_MB` | `768` | `work/cache/unit` 预算（MB） |
| `ZIG_CO_GATES_CACHE_MB` | `384` | `work/cache/gates` 预算（MB） |
| `ZIG_CO_CROSS_CACHE_MB` | `128` | `work/cache/cross` 预算（MB） |
| `ZIG_CO_PROBES_CACHE_MB` | `128` | `work/cache/probes` 预算（MB） |
| `ZIG_CO_SOURCE_AST_CACHE_MB` | `256` | `work/cache/source-ast` 预算（MB） |

**矩阵引擎**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_SUITE_DIR` / `ZIG_CO_SUITE_MODE` | 由薄壳设置 | 薄壳到引擎的契约：语料目录（`tests`、`tests-reject` 等）与模式（`forward`/`reverse`） |
| `ZIG_CO_SUITE_PLAN` | 未设 | 可选的 `case -> unit -> run_arg` TSV；设置时每个 unit 编译一次、每个 case 单独运行；未设置时不使用批量 plan，按一文件一用例编译运行 |
| `ZIG_CO_NO_BATCH` | 未设 | `=1` 时 `run-tests.sh` 让生成器输出逐例 plan（unit=case），不做批量分组；逐例日志仪器（frame-bytes、corpus-footprint、loop-census）与 keyword 隔离排障使用它。全量基线仍只跑批量一遍，见 `docs/workflow.md` §1 |
| `ZIG_CO_RUN_JOBS` | 半核，2..16 | 并发槽位数（`-jN` 同样修改它）；每个编译自身会开线程，默认不再占满核心 |
| `ZIG_CO_RUN_COMPILE_TIMEOUT` | `60`（Debug）／`120`（三档 Release） | 单次编译（一个 unit，可包含多个 case）的实际耗时上限，单位为秒；默认值由 `work/lib/optimize-mode.sh` 从 `ZIG_CO_ZFLAGS` 的 `-O` 推导，显式设置优先 |
| `ZIG_CO_RUN_TIMEOUT` | `10` | 单个 case 的运行上限，单位为秒；协程成本探针使用 300 |
| `ZIG_CO_ZFLAGS` | 空 | 透传给每次 `build-exe` 的额外 flag（如 `--debug-log z_lowering`） |
| `ZIG_CO_IR` | 未设 | `pre`/`opt`：将每个编译 unit 的模块保留在运行目录，供 `instruments/loop-census.py` 等语料级 IR 工具读取。`pre` 为 pass 产物，`opt` 为该次编译优化级的流水线之后；legacy unit 即一个 case，批量 unit 的 case 统计口径是 unit，逐例测量值需叠加 `ZIG_CO_NO_BATCH=1`。矩阵默认编译 Debug，此时 `opt` 与 `pre` 同形；测量优化面需叠加 `ZIG_CO_ZFLAGS='-OReleaseFast'`（见 §4）。该变量独立于 `ZIG_CO_ZFLAGS`，因为输出路径需要按 unit 命名 |
| `ZIG_CO_ZIG` | `build/stage3/bin/zig` | 受测编译器路径；交叉矩阵的交叉编译器也通过它更换 |
| `ZIG_CO_ALLOW_STALE` | 未设 | `=1` 时允许编译器与源码指纹不一致（默认拒绝运行） |

**构建**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_BUILD_JOBS` | `6` | C/C++ 自举段的 `-j` 并发数；stage3 的并行度由 zig 自行决定 |
| `ZIG_CO_NO_PREFLIGHT` | 未设 | `=1` 时跳过编译前的完整 preflight profile（等价于 `./work/build.sh --no-preflight`）；全量 gate 不受影响 |
| `ZIG_CO_EXTRA_BUILD_ARGS` | 空 | 额外的 stage3 构建参数（CMake cache entry，必须显式传递） |

**gate**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_GATES_TIMING` | 未设 | 非空时汇总行打印全部 gate 的耗时排序（默认只打印最慢的四道） |

**交叉矩阵**

| 变量 | 默认 | 作用 |
|---|---|---|
| `ZIG_CO_CROSS_ARTIFACT_KEEP` | `2` | 交叉矩阵 scratch 目录保留数；单次运行成本高，需保留上一次证据对照 |
| `ZIG_CO_CROSS_COMPILE_TIMEOUT` | `120` | 单目标编译时间上限，单位为秒 |
| `ZIG_CO_CROSS_RUN_TIMEOUT` | `15` | 单目标 qemu/Node 运行时间上限，单位为秒 |
| `ZIG_CO_CROSS_MIN_FREE_MB` | `2048` | 开工前的磁盘余量门槛（MB）；不足时在开工前拒绝，避免中途失败 |
