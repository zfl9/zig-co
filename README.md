# zig-co：给 zig 0.15.2 添加 co 语义（zfn / zcall / @yield / @spawn）

本仓是 zig 0.15.2 的 fork（vendor 基线 `15a2fd51`），在 **AIR 层自研状态机 lowering**，为语言加上
**co（coroutine）风格的协作式并发原语**：`zfn`（可挂起函数，值类型帧，零栈外分配；`@spawn` 时堆分配 `Task`）、
`@yield`（挂起点，返回事件）、`zcall`（同栈嵌套调用，子帧内联进父帧），
以及 `@spawn` / `@resume` / `@cancel` / `@Task` / `@task`。

**不是** async/await，**不是**生成器：帧是 Sema 构建的普通 struct（comptime 可知大小），
恢复点用**稠密序号 + `switch` 分发器**（不用 `indirectbr`/`blockaddress`），零 LLVM 版本耦合。

## 状态与判据

出厂判据 = spec 的 §5.1 第 7 条：**零拒绝（窄拒绝清单除外）+ Debug/ReleaseFast/ReleaseSmall 三档行为一致**。
当前水线与剩余工作维护在 `docs/open-issues.md`，“已评估、不做”的裁定与重开判据在 `docs/closed-issues.md`；
已关闭实现的判词写在 `docs/z-spec.md`、源码注释与测试里。
本文不复制数字，避免第二份会过期的状态。

后端：**仅 LLVM**（自研机器码后端已移除，C 后端只用于 bootstrap）。尚未打 tag；出厂判据见
`docs/z-spec.md` §5，当前水线见 `docs/open-issues.md`。

**诚实边界**：零拒绝是**语料测得**的，不是对任意合法程序的证明；语言本身有一份窄的**契约性拒绝清单**
（`defer`/`errdefer` 内挂起、comptime 内标记、递归等），见 spec §5.2 与 `docs/z-guide.md`。

## 快速开始

```sh
./work/build.sh              # 构建 stage3 编译器（自动全量/增量；首次需先按 docs/build-guide.md 备环境）
./work/run-tests.sh          # 跑正例语料（全量）
./work/run-tests.sh basic    # 按关键字跑单例
./work/run-reject.sh         # 跑期望拒绝矩阵（只跑这一套语料，不带门）
./work/run-shape.sh          # 跑形状矩阵：156 个合法程序全须通过（约 90 秒）
./work/gates.sh              # 跑结构门（源码形状/文档锚点/锁步/构建配置…）
./work/run-unit.sh           # 跑编译器源码内的单测
```

环境搭建见 `docs/build-guide.md`；**怎么写 z 代码**见 `docs/z-guide.md`（含全部会被拒绝的形状与钉子）。

## 设计结论（为什么是这条路）

1. **LLVM 协程路线结构性出局**：switched ABI 的 `coro.size` 要到 CoroSplit 之后才是常量，与“帧 comptime 可知大小”
   构成 sema/codegen 循环依赖（C++20 与 zig 0.4 因此只能运行时分配帧），retcon 还有静默堆回退陷阱。
2. **前端自建帧布局是行业收敛形态**：zig 0.5–0.10 的 stage1 自研状态机（`resume_index` 分发）在生产验证 4 年，
   GCC 10–16 也在前端自建帧布局。
3. **本仓路线**：AIR 层状态机 + **稠密恢复点序号**（帧 = 普通 struct，切段 + `switch` 分发器；
   不用 `indirectbr`/`blockaddress`，以免 LLVM 把被调方判为 never-inline），
   一份实现、零 LLVM 版本耦合；执行模型 = **嵌套执行权传递**（`zcall` 子帧内嵌父帧、
   `@yield` 沿调用栈同步传播、`@resume` 从根正向重放），无 awaiter 链、无原子协议、无级联唤醒。

设计依据见 `docs/z-spec.md`；fork 相对上游的差异与钉子在 `docs/fork-divergence.md` 与 `docs/port-checklist.md`；
备选路线（LLVM 协程）的 01–06 号 IR 原型与验证结论见 `research/llvm/proto/README.md`。

## 命名契约

名字按职责划分：**语言层按实现机制命名，上层库按问题域命名**。本节是这套分工的唯一完整来源；
`docs/glossary.md` 只收录 lowering pass 实际依赖的 `co` 命名空间一条，`docs/conventions.md` §8.9 只约束
“公开/上游名字不内改”并指回本节。

| 名字 | 精确含义 | 边界与归属 |
|---|---|---|
| `zig-co` | 本仓库与语言 fork 的名字：给 Zig 0.15.2 增加无栈协程等少量扩展 | 指语言层（语法、builtin、lowering），不是 I/O 库，也不是上层应用库 |
| `std.co` / `lib/std/co.zig` | 编译器与标准库之间的 ABI 命名空间，由 `lib/std/std.zig` 的 `pub const co` 导出。Sema 从中按名取 `Task` / `DriveStatus` / `DefaultContext` / `spawn_alloc`；lowering 按 `Task` 的字段名解析任务头并校验布局常量 | 是实现模板的锚点，不是用户可替换的钩子，也不是用户协程库；用户面只有 `@Task()` / `@task()` 与 `task.ctx`，不建 `const co = std.co` 之类的别名 |
| `+co` | 版本串里的 semver build metadata（`0.15.2+co.<fingerprint>`），标识本 fork 的产物并隔离缓存；不参与 semver 优先级比较 | 只写 `+co`，不写 `+ztask` 或 `+zco`；它不是 API 名，也不代表上层库 |
| `task` / `Task` / `@Task()` / `@task()` | 无栈协程的可驱动执行实体：一次 `@spawn` 的“任务头 + 尾随 root frame”整块分配；`@Task()` 取该头类型，`@task()` 在 `zfn` 内取当前任务的根指针，`zcall` 的子帧内联在调用方帧内、不另造任务 | 用裸名 `task` 描述该实体，不用 `ztask`；`std.co` 的 drive 是同步的，调度策略属于上层运行时而非本层 |
| `z` 前缀（`zfn` / `zcall` / `zfor` / `z_*` tag） | 方言语法与 ZIR/AIR tag 的标记，用于区分 fork 扩展与上游标识符；ZIR tag 的拼法按公开 ABI 处理 | 不用于上层库命名，也不替代 `co` 作为 ABI 命名 |
| `async` | 等待语义：一次调用返回时结果是否已就绪，与 `sync` 处在同一条轴上 | 与 coroutine（控制如何挂起/恢复）正交，不是它的同义词；本扩展不是 async/await，仓库中的 `async` 只出现在上游事实、否定划界或另一条轴的语境 |
| `ztask` | 外部 C++ 原型树的名字（`~/ztask`、`z_task.hpp`、`z_Task`），只用于 coroutine-cost 对照语料 | 不指本仓的 namespace，也不指 `@Task()`；与本仓命名不再共享词根 |
| `zio`（规划） | 基于 `zig-co` 的独立上层包：异步 I/O 与事件原语库（`epoll` / socket / timer / channel 等），按问题域命名 | 不叫 `zco`，不进入 `std`；`co` 只是它的实现机制，未来加入线程或回调风格接口也不与包名冲突 |

总纲：**`co` 是机制名，`io` 是问题域名**；语言层用机制名说明它加了什么，上层库用问题域名说明它解决什么。

## 与上游的差异：只做加法

* 语法层：`zfn` / `zcall` 两个关键字 + `@spawn` / `@yield` / `@resume` / `@cancel` / `@Task` / `@task` 六个原语，
  以及 `ZContext` 声明钩子（用户侧 `Task` 结构的形状契约）。
* **对上游零删除**：`async` 语法由上游自己在 0.15.0 整体删除；本仓的 `suspend` / `nosuspend` / `anyframe` /
  `@frame` / `@Frame` / `@frameAddress` 一律保持上游在册状态。对齐审计量出 D=0（没有删除任何上游文件），
  逐文件差异见 `docs/fork-divergence.md` §2。

## 仓库布局

顶层与上游 0.15.2 逐条对应：`src/ lib/ test/ doc/ tools/ ci/ cmake/ stage1/ build.zig CMakeLists.txt …`
就是上游那份树，本仓**就地**在其上做增量。与上游同名的条目，本仓占原名、上游原件加 `-upstream`
后缀（内容不动）；`.gitignore` 是唯一例外（git 只读根 `.gitignore`，故以上游为基追加 fork 段）。
规则与判据见 `docs/conventions.md` §1，逐文件差异见 `docs/fork-divergence.md`。

| 落点 | 是什么 |
|---|---|
| `src/`、`lib/`、`build.zig`、`CMakeLists.txt` | **上游 0.15.2 源码树**，就地修改；z 方言本体在 `src/z_lowering.zig` + `src/z_lowering/` 与 `lib/std/co.zig` |
| `build/` | 构建产物（stage3 编译器在 `build/stage3/bin/zig`；派生目录，不入 git） |
| `test/`、`doc/`、`tools/`、`ci/`、`cmake/`、`stage1/` | 上游自带（`test/` 是上游测试套件，与下面的 `tests*/` 无关；`tools/` 是上游构建工具） |
| `.github-upstream/`、`README-upstream.md` | 上游原件，已让位给本仓的 `.github/` 与 `README.md`；此处内容不改，GitHub 不加载 |
| `work/` | 本仓工作区：构建、矩阵运行器（`build.sh` / `run-tests.sh` / `run-reject.sh` / `run-probe.sh` / `run-bug.sh` / `run-shape.sh` / `run-unit.sh`）、结构门 `gates.sh`、产线外套件入口 `run-cross-targets.sh` / `run-coroutine-cost.sh`、门禁与工具（`gates/` / `lib/` / `source-ast/` / `instruments/` 及根层手跑工具）、日志与缓存 |
| `tests/` | 正例语料（语义化命名，必须带严格断言） |
| `tests-reject/` | 期望编译期拒绝组（矩阵由 `run-reject.sh` 跑，注解与守卫覆盖由 `gates.sh` 校验） |
| `tests-shape/` | 形状矩阵：12 种调用点形状 × 13 种结果类型的合法程序，断言“合法程序不得被拒”（派生数据，不入 git） |
| `tests-bug/`、`tests-probe/` | 分诊池：当前无在账 bug；探针按需保留，具体清单见各自 README |
| `docs/` | 文档；**全部索引与权威层级见 `docs/README.md`** |
| `research/` | 研究材料（非文档、不作判据）：stage1 自研 async（`zig-0.10.1/`）、GCC coroutines、LLVM 原型、Rust 协程布局、zig 考古 |
| `zig` | 符号链接 → `build/stage3/bin/zig`（日常主力编译器） |

注意：在仓库根直接跑 `zig build` 是**上游语义**（构建编译器本身，7–17 分钟）；本仓的开发循环是
`./work/build.sh`。

## 从这里去哪

| 想做什么 | 看哪 |
|---|---|
| 写 z 代码，或查哪些形状会被编译期拒绝 | `docs/z-guide.md` |
| 看语言与 ABI 的**定义**（最高判据） | `docs/z-spec.md` |
| 看**现在**的状态与剩余工作 | `docs/open-issues.md`（open）；已评估、不做的方向看 `docs/closed-issues.md` |
| 看 fork 相对上游的完整差异 | `docs/fork-divergence.md` |
| 参与开发前读纪律 | `docs/conventions.md` |
| 看性能数字（帧字节 / 指令数）与复现命令 | `docs/perf-baseline.md` |
| 找任何一份文档 | `docs/README.md`（含权威层级与收纳约定） |
