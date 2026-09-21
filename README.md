# zig-co：给 zig 0.15.2 添加 ztask 语义（z_fn / z_call / @yield / @spawn）

本仓是 zig 0.15.2 的 fork（vendor 基线 `15a2fd51`），在 **AIR 层自研状态机 lowering**，为语言加上
**ztask 风格的协作式并发原语**：`z_fn`（可挂起函数，值类型帧，零栈外分配；`@spawn` 时堆分配 `Task`）、
`@yield`（挂起点，返回事件）、`z_call`（同栈嵌套调用，子帧内联进父帧），
以及 `@spawn` / `@resume` / `@cancel` / `@Task` / `@task`。

**不是** async/await，**不是**生成器：帧是 Sema 构建的普通 struct（comptime 可知大小），
恢复点用**稠密序号 + `switch` 分发器**（不用 `indirectbr`/`blockaddress`），零 LLVM 版本耦合。

## 现状（2026-09-21：phase-1 收官，出厂判据已在本机干净树复验）

出厂判据 = spec 的 §5.1 第 7 条（**零拒绝 + Debug/ReleaseFast 行为一致**），已在当前树上成立：

| 项 | 数字 |
|---|---|
| 正例语料 `tests/` | **501 / 501**（Debug 与 ReleaseFast 各跑一遍） |
| 期望拒绝 `tests-reject/` | **49 / 49** + 八道结构门（注解、守卫覆盖、借用审计、ZIR 锁步、术语表锚点、投递阶梯、派发形状、载体可达） |
| 编译器源码单测 | **60 / 60**（`./work/run-unit.sh`，含上游自带用例） |
| 生成器形状矩阵 `tests-gen/` | **156 / 156** |

后端：**仅 LLVM**（自研机器码后端已移除，C 后端只用于 bootstrap）。尚未打 tag，发布口径待定（见台账）。

**诚实边界**：零拒绝是**语料测得**的（501 正例 + 156 形状 + 一次真实程序 dogfood），**不是**对任意合法程序的证明；
语言本身有一份窄的**契约性拒绝清单**（`defer`/`errdefer` 内挂起、comptime 内标记、递归等），
见 spec §5.2 与 `docs/z-guide.md`。

## 快速开始

```sh
./work/build.sh              # 构建 stage3 编译器（自动全量/增量；首次需先按 docs/build-guide.md 备环境）
./work/run-tests.sh          # 跑正例语料（501）
./work/run-tests.sh basic    # 按关键字跑单例
./work/run-reject.sh         # 跑期望拒绝（49）+ 八道结构门
./work/run-unit.sh           # 跑编译器源码内的单测（60）
```

环境搭建见 `docs/build-guide.md`；**怎么写 z 代码**见 `docs/z-guide.md`（含全部会被拒绝的形状与钉子）。

## 设计结论（为什么是这条路）

1. **LLVM 协程路线结构性出局**：switched ABI 的 `coro.size` 要到 CoroSplit 之后才是常量，与“帧 comptime 可知大小”
   构成 sema/codegen 循环依赖（C++20 与 zig 0.4 因此只能运行时分配帧），retcon 还有静默堆回退陷阱。
2. **前端自建帧布局是行业收敛形态**：zig 0.5–0.10 的 stage1 自研状态机（`resume_index` 分发）在生产验证 4 年，
   GCC 10–16 也在前端自建帧布局。
3. **本仓路线**：AIR 层状态机 + **稠密恢复点序号**（帧 = 普通 struct，切段 + `switch` 分发器；
   不用 `indirectbr`/`blockaddress`，以免 LLVM 把被调方判为 never-inline），
   一份实现、零 LLVM 版本耦合；执行模型 = **嵌套执行权传递**（`z_call` 子帧内嵌父帧、
   `@yield` 沿调用栈同步传播、`@resume` 从根正向重放），无 awaiter 链、无原子协议、无级联唤醒。

设计图纸见 `docs/archive/2026-08-13-design.md` 与 `docs/archive/2026-08-13-execution-model.md`；
备选路线（LLVM 协程）的 01–06 号 IR 原型与验证结论见 `ref/llvm/proto/README.md`。

## 与上游的差异：只做加法

* 语法层：`z_fn` / `z_call` 两个关键字 + `@spawn` / `@yield` / `@resume` / `@cancel` / `@Task` / `@task` 六个原语，
  以及 `ztask_traits` 声明钩子（用户侧 `Task` 结构的形状契约）。
* **对上游零删除**：`async` 语法由上游自己在 0.15.0 整体删除；本仓的 `suspend` / `nosuspend` / `anyframe` /
  `@frame` / `@Frame` / `@frameAddress` 一律保持上游在册状态。对齐审计量出 D=0，
  见 `docs/sessions/2026-09-11-port-diff-audit.md`。

## 仓库布局

| 落点 | 是什么 |
|---|---|
| `work/zig-src/` | fork 的 zig 0.15.2 源码树（stage3 产物在 `build/stage3/`） |
| `work/` | 构建与运行入口（`build.sh` / `run-tests.sh` / `run-reject.sh` / `run-gen.sh` / `run-unit.sh` …） |
| `tests*/` | 四类桶：正例语料 `tests/`（501，语义化命名）；`tests-reject/`（期望拒绝 49）；`tests-gen/`（生成器形状矩阵 156） |
| `tests-bug/`、`tests-probe/` | 分诊池（在账 bug 与临时探针）；**必须保持为空** |
| `docs/` | 文档；**全部索引与权威层级见 `docs/README.md`** |
| `ref/` | 研究材料：stage1 自研 async（`zig-0.10.1/`）、GCC coroutines、LLVM 原型、Rust 协程布局、zig 考古 |
| `zig` | 符号链接 → `work/zig-src/build/stage3/bin/zig`（日常主力编译器） |

## 从这里去哪

| 想做什么 | 看哪 |
|---|---|
| 写 z 代码，或查哪些形状会被编译期拒绝 | `docs/z-guide.md` |
| 看语言与 ABI 的**定义**（最高判据） | `docs/zpass-final.md` |
| 看**现在**的状态、剩余工作与离出厂对账 | `docs/zpass-open-issues.md`（活台账）+ `docs/zpass-roadmap.md` §17 |
| 参与开发前读纪律 | `docs/conventions.md`、`docs/agent-discipline.md` |
| 看性能数字（帧字节 / 指令数）与复现命令 | `docs/zpass-perf-baseline.md` |
| 找任何一份文档 | `docs/README.md`（含权威层级与收纳约定） |
