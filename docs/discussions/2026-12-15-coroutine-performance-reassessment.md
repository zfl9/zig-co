# 协程性能复测与发布窗口评估

> 性质：调研记录与测量快照，不作判据。语义与 ABI 以 `docs/z-spec.md` 为准，当前水线与待办以
> `docs/open-issues.md` 为准，现行读数口径见 `docs/perf-baseline.md` 与
> `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`。
>
> **测量水线**：2026-12-15；源码 HEAD `beccd73d`；stage3 指纹
> `d32025f673952a48ad69ef8b18a3b52e3d64e7ad7a59c1d5eea16fa6706c9b2d`（`build/stage3/.source-stamp`）。
> 环境：i7-12700H（10 核 20 线程）、WSL2 Linux 6.6、20 个逻辑 CPU、约 9 GiB 可用内存；
> 墙钟读数只在本机同一批内可比，跨机不可比。
>
> 口径更新（2026-12-19）：值容器槽机制退役并改由块参数 `z_label(T)` 承载；下文测量读数中的
> `value_container` / `value-container-*` 是当时事件与门名，数字保留原水线，现行账目为
> `block-param-placement` / `block-param-load`（见 `2026-12-18-block-params.md`）。
> 本文回答三个问题：当前编译器把每层协程开销压到了哪里、哪些优化在语料里实际覆盖到了什么程度、
> 代表性事件循环程序还剩下哪些可量化的成本。上一份成本评估记于 2026-10-28，本文不重复其推导；
> 它给出的目标口径（单线程事件循环、任务不跨线程、按头＋帧＋size-class 计内存）仍是本文的口径。

---

## 1. 结论摘要

1. **行为矩阵全绿，无本轮回归**（指纹 `d32025f6`）：
   - Debug 全量 `run-tests` 833/833 PASS；ReleaseSafe 833/833 PASS；ReleaseFast 830/830 PASS；
     ReleaseSmall 830/830 PASS（3 例 `mode-scope: safety-only` 被计划排除，非失败）。
   - `run-reject` 150/150 REJECT；`run-unit` 159/159 PASS；`run-shape` 156/156 PASS；
     `run-probe` 41/41 PASS；`gates.sh` 65/65 绿（pass=65 red=0 skip=0）。
   - `tests-bug/` 4 例按在账症状复现为编译期 CRASH（3 例 `@bitCast` 数组元素无布局断言、
     1 例普通函数零位 switch），与 `open-issues.md` 一致，不属于本轮引入的回归。
   - 交叉矩阵 122/132：剩余 10 例是工具侧对 `file` 文本的令牌假设失配（Windows x86 的
     `i386` 对 `Intel 80386`、aarch64 的 `ARM64` 对 `Aarch64`），实际 PE 产物正确；
     不是编译器或代码生成失败，详见 §8。
2. **单次 resume 成本仍约 1.3–1.6 ns（ReleaseFast），安全档 1.1–1.2 ns**：
   同进程配对 `bench-resume` 本轮 ReleaseFast z 1.349 ns / 手写 `noinline` 状态机 1.503 ns，
   ReleaseSafe z 1.095 / 本机 0.868 ns，Debug z 6.366 / 1.947 ns。驱动固定形状仍是
   “状态门卫、resume 载荷写、`alloc_align` 派生帧地址、间接 call、pc dispatch”，优化后 IR 的
   非末次 resume 约 5 load＋3 store＋1 间接分支；运行时成本没有新的结构性浪费可挖。
3. **内存大头仍是头＋size-class，而不是帧**：语料 1,513 帧均帧 14.9 B，但折算头与分配器取整后
   每任务请求 39.75 B、二次幂类 54.88 B、glibc chunk 55.38 B；均帧只占每任务真实占用约 27%。
   头分布 16 B×39、24 B×1,281、32 B×187、40 B×3、48 B×3，84.7% 落在 24 B 档。
4. **按需放置/load 共享覆盖率高，剩余回退基本是语义边界**：
   - 六类值的 locals 放置共 11,722 项：89.5% 不进帧（direct 83.5%＋stack 6.0%），仅 10.5% 进帧；
     寄存器值 96.3% direct、3.7% frame；yield 恢复值 85.7% direct；容器 76.1% stack；
     调用结果 80.2% direct+stack；`.alloc` 21.8% 留栈（其余 `crosses_suspend` 606、
     `address_escape` 99 为主因）。
   - 编译器插入的读回 load 共 2,280 条服务 2,972 个 reader（19.8%–47.3% 共享率），
     合计少铺 692 条静态 load（23.3%）；回退的 790/972 条形参行、225/401 条调用结果行等绝大多数
     是单 reader、互斥分支或跨 segment 的合法回退。
   - 多值用户参数 989 个中 349 个（35.3%）走 `stack` tuple，640 个（64.7%）因真实跨挂起读留在
     `frame.params`；17 个无 emitted reader 的参数也在 stack tuple 里但无 load。
5. **真正的优化余量集中在“站点级内联覆盖面”与少量结构项**：
   - 当前 `zcall` 站点内联只接受纯尾单站点形状。对 `tests/*.zig`＋`tests/lib/event_loop.zig`
     源码扫描得到 1,524 个 zfn、713 个 `zcall` 关键字站点，其中只有 47 个是单站点
     `return zcall` 形状（上限约 6.6%）；代表性事件循环程序 13 个 `zcall` 站点（9 个应用流＋
     4 个库 wrapper）全部不内联（0/13），因为 wrapper 都对结果做了字段处理或丢弃，且业务流
     有多个站点。这是最大的未覆盖优化面，但放宽需要处理取消切断与多站点联合决定，不是当前
     纯尾判据的局部改动。
   - loop-switch 的直接 re-dispatch（`open-issues.md` 候选）仍未实现；语料 24 个 zfn、26 个
     非零宽操作数使用 entry-zone stack 槽，`bench-loop-switch-dispatch` 本轮 z 2.138 ns /
     head 1.817 ns（约 17.6% 差距，同批内可比）。
   - 帧 padding 在普通语料里重排上界仍只有 894 B（占全部 22,526 B 的 4.0%）；但深层对齐帧会
     放大重复的 pc 对齐 padding：`chain-depth-16` 的 align-8 嵌套帧为 160 B，其中 41 B 内容、
     119 B padding（74.4%），每层花 8 B（1 B pc＋7 B 对齐）；align-1 的 `stress-deep-chain` 则
     每层只加 1 B。这修正了“每嵌套层约 +1 B”的适用条件，但不改变平均帧重排收益很小的结论。
6. **代表性事件循环（`event-loop-task-contract`）的计算**：
   - 头 64 B（ctx 24 B＋entry/state/对齐），9 个 zfn 帧合计 648 B；单任务请求字节：
     `session`/`probe` 152 B、`victim`/`watchdog` 144 B；glibc 每任务 160 B、二次幂类 256 B；
     4 个任务合计 glibc 640 B、二次幂 1,024 B。
   - 参数分类：13 个 `zcall` 站点、23 个多值参数（19 stack＋4 frame）；`request` 的 5 个参数全部
     stack，`connect/write/read/sleep` 的参数全部 stack；`session/probe/victim.loop` 与
     `watchdog.target` 因跨 `zcall` 读仍进帧。
   - ReleaseFast 优化后，LLVM 已把所有库 zfn 内联进四个业务流（模块中只剩 `victim/watchdog/
     session/probe/onComplete/on_finish`），`session/probe` 只剩一个 4-case 的 pc `switch`，
     `watchdog` 折成比较分支；但帧分配尺寸仍是原始 88/80 B，子帧 pc 字段与 `Req` 48 B 仍保留在
     任务帧内，说明 LLVM 内联消除了调用与内层 switch，不能消除已经定型的帧内存布局。

---

## 2. 口径与复现

### 2.1 本轮执行过的命令

| 面 | 命令 | 结果 |
|---|---|---|
| 构建 | `./work/build.sh` | BUILD OK；stage3 `0.15.2+co.d32025f6...` |
| Debug 全量 | `./work/run-tests.sh` | 833/833 PASS |
| ReleaseSafe 全量 | `ZIG_CO_ZFLAGS='-OReleaseSafe' ./work/run-tests.sh` | 833/833 PASS |
| ReleaseFast 全量 | `ZIG_CO_ZFLAGS='-OReleaseFast' ./work/run-tests.sh` | 830/830 PASS（3 例 safety-only 排除） |
| ReleaseSmall 全量 | `ZIG_CO_ZFLAGS='-OReleaseSmall' ./work/run-tests.sh` | 830/830 PASS |
| 拒绝矩阵 | `./work/run-reject.sh` | 150/150 REJECT |
| 单元测试 | `./work/run-unit.sh` | 159/159 PASS |
| 结构门 | `./work/gates.sh` | pass=65 red=0 skip=0 |
| 形状矩阵 | `./work/run-shape.sh`；`python3 work/shape-matrix.py metrics` | 156/156 PASS；frame_bytes/zfn_insts/zfn_blocks = 6654/10998/3584 |
| 探针矩阵 | `./work/run-probe.sh` | 41/41 PASS |
| 交叉矩阵 | `./work/run-cross-targets.sh` | 122/132；10 例为工具令牌失配，见 §8 |
| 在账 bug | `./work/run-bug.sh` | crash=4/4，与 `tests-bug/README.md` 一致 |
| 语料逐例日志 | `ZIG_CO_NO_BATCH=1 ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` | 833/833 PASS；供 §4–§6 统计 |
| 运行期探针 | `./work/run-coroutine-cost.sh`（快表）；另跑过 `--slow` | ran=45 failed=0（快表）；慢表见 §7 |

形状矩阵合计字段：`frame_bytes=6654`、`zfn_insts=10998`、`zfn_blocks=3584`，与
`perf-baseline.md` §2.0 的上一水线相同（源码变化只在后续参数/调试与 fuzz 覆盖路径，未改这些
形状）。

### 2.2 语料口径

- 逐例日志运行统计 833 个编译日志；其中 801 例有帧，1,513 个 lowered zfn 帧；帧字节合计
  22,526 B（四组 17,688 B＋padding 4,838 B），均帧 14.9 B。
- 语料较上一个 `perf-baseline.md` 水线新增用例（`zfn-coverage` 等），所以帧总数/总字节与旧水线
  不能直接相减；本文所有语料数都按本指纹重新汇总。
- 墙钟使用探针自带的 best-of-5（pair 模式）或单次运行；`run-coroutine-cost.sh` 的 fast 表与
  `--slow` 表是同一指纹下的两批运行。

---

## 3. 编译器内部实现评估

### 3.1 Sema 站点内联：判据、覆盖与上限

实现位置：`lib/std/zig/AstGen.zig` 的 `inline_candidate` 形状判定（纯尾、唯一挂起类 z 元素、
站点处无 live plain defer/errdefer、最终 ret 操作数/区间检查），`src/Sema.zig` 的
`z_inline_possible`/`z_inline`（直接 callee、非 `noinline`、非变参、非推断错误集、callee 与 caller
UserRet `.eql`）；内联复用现有 `inline fn` 的 `analyzeCall` 路径，不发射站点 `z_call`，不建 child
frame。

- 优点是判据确定、无新诊断、链式纯尾 wrapper 自动到不动点；不满足时零成本回退普通 `zcall`。
- 覆盖边界明确：多站点（即使都是尾站点）、对结果的后处理（字段读取、`+0`、`try/catch/orelse`）、
  live defer/errdefer、identity `@as` 包装、`noinline`、推断错误集都不内联。内联体中若还留一个
  未内联的尾站点，它的 continuation 是 inline merge 的 `br`，当前保留 cancel guard（`open-issues.md`
  已登记为保守漏省）。
- 本轮对语料的源码扫描（`work/source-ast/` 提供函数/函数体 span，`strip_comments` 后统计 token）：
  - `tests/*.zig`＋`tests/lib/*.zig`：1,524 个 `zfn` 声明、713 个 `zcall` 关键字；单站点 289 个，
    其中 `return zcall` 形状 47 个（最多约 6.6% 的站点）；其余 168 个多站点、1,067 个无 `zcall`
    （多为 leaf `@yield` 函数）。
  - 代表性事件循环：`tests/lib/event_loop.zig` 的 `request`（0 zcall）及 `connect/write/read/sleep`
    （各 1 zcall）＋应用的 `session`(3)、`probe`(3)、`victim`(2)、`watchdog`(1)，共 13 个站点；
    没有一个是纯尾形状（wrapper 都读取/组装结果或丢弃返回值，业务流多站点），ReleaseFast 前
    pre-opt IR 中 13 条直接 zfn 调用链全部保留。**内联覆盖率为 0/13**。

结论：内联本身不引入运行时成本，当前覆盖面集中在专用钉子（`zfn-inline*`）与少量纯尾 wrapper；
要覆盖真实库常见的“单站点但后处理结果”wrapper，必须在保留站点取消切断的前提下放宽判据，
并处理多站点的类约束/帧局部量合并，这是结构性工作，不是参数调优。

### 3.2 lowering pass 与 AIR 形状

流水线（`src/z_lowering/`，九个相位、只读规划先行、第一次增长后不再借用旧视图）本轮未改，
关键性能事实：

- **帧**：`pc` 固定 field 0、按挂起点数自适应 u8/u16/u32；`frame.params` 只含 `frame` 档参数；
  `locals` 聚合六类放置的帧槽；`child` 是顺序 `zcall` 的最大子帧 union 单槽。全语料帧分解：

  | 组 | 字节 | 每帧 | 占组和 |
  |---|---:|---:|---:|
  | `pc` | 1,514 | 1.0 | 8.6% |
  | `params` | 3,451 | 2.3 | 19.5% |
  | `locals` | 7,912 | 5.2 | 44.7% |
  | `child` | 4,811 | 3.2 | 27.2% |
  | 组和 | 17,688 | 11.7 | — |
  | padding | 4,838 | 3.2 | — |
  | 帧合计 | 22,526 | 14.9 | — |

  对齐 padding 地板 3,944 B（2.6 B/帧），理论可重排回收 894 B（0.6 B/帧，占全部帧字节 4.0%）。
  帧版式重排仍不值得做；但注意上界是“语料平均值”，不是任意形状的界：`chain-depth-16` 这类
  align-8 嵌套帧每层为 pc 多付 7 B padding，16 层 160 B 中 119 B 是 padding（内容仅 41 B）；
  `stress-deep-chain` 因整帧 align=1 才呈每层 +1 B。深层浅负载的对齐代价应作为使用/设计说明，
  不能把 4% 外推到所有程序。
- **任务头**：`alloc_align: u16` 上限 32768 已落地；`Result=u32` 空 ctx 为 24 B，
  `void` 为 16 B，`u64` 为 32 B，ctx 0/4/8/12/16/24/32 B 对应头 24/32/32/40/40/48/56 B。
  本轮语料 84.7% 头为 24 B。头仍是每任务主要常驻字节，不是帧版式。
- **按需跨挂起（`SuspensionGraph`/`PointerFlow`/`SpillAnalysis`）**：
  - 只对真正跨挂起定义/读、loop-carried 回边或地址逃逸的存储分配帧槽；`live-across-suspend`
    回边事件只出现 298 行/116 例（alloc 288、value_container 4、register_value 4、z_value 2），
    说明绝大多数判定由本地/同段规则直接落位，没有大面积保守提升。
  - `.alloc` 共 901 个：stack 196（21.8%）、frame 705（78.2%）；主理由 `crosses_suspend` 606、
    `address_escape` 99，同事件的 `also_reason=` 后续行追加 37 个 `crosses_suspend`。
    `address_escape` 的 tag 来源主要是普通 call（78）、z_call（52）、其余 store/ret/整数洗白等，
    属于无过程间分析时的 fail-closed 边界。
  - 值级放置：`call-result` 520 项 direct 89（17.1%）/stack 328（63.1%）/frame 103（19.8%）；
    `value-container` 201 项 stack 153（76.1%）/frame 48（23.9%）；`resume-value` 77 项 direct 66
    （85.7%）/frame 11（14.3%）；`register-value` 9,997 项 direct 9,630（96.3%）/frame 367
    （3.7%）；`loop-switch` 26 项全部 stack（entry-zone alloca，frame=0）。`locals-placement` 的
    1,234 个 frame 槽字节 7,912 B 与 `frame-bytes.locals` 逐字节对上。
- **参数传递两档**：`ParamFact.init` 用 emitted reader 与 `.arg` 的 `crossesSuspend` 分类，
  `unknown` fail-closed 进 frame；989 个多值参数中 stack 349（35.3%）/frame 640（64.7%）。
  stack 参数的字段 load 与 frame 参数共用 `SlotLoads.groupReaders`，但无 entry 回退；每站点
  共享一份 zcall `StackParams` 存储（size/align 独立取 max），merge 块参数 `z_label(?*const anyopaque)`
  直接传 `params`，无指针槽，空 tuple 零存储。
  这解释了 `params` 组降到 2.3 B/帧仍占组和 19.5%。
- **取消门卫**：`emitChildCall` 在非省列站点发 `load task.canceling`＋冷分支；纯尾站点通过
  `SessionTables.collectCallTails` 省掉该 load/branch。`emitCancelGuard` 的清理臂是普通 child body，
  cancel edge 是挂起点的远侧 successor，不再有独立 cleanup 域证明。
- **`-ffuzz` 覆盖点**：新水线把源码 `cond_br` 两臂与 `try` 错误臂的覆盖点随 `ZCondBr` 带到目标
  `z_label`；非 `-ffuzz` 构建不创建 fuzz table、不发 counter/blockaddress，因此不影响正常
  Release 形状与内联能力；带覆盖点的 zfn 与普通函数同受 LLVM 不再内联约束。

### 3.3 load 共享引擎（`SlotLoads`）

同一引擎服务参数、寄存器值、resume 值、call result 与 value container，按 `SlotWrite`
（`before_body`/`at`/`deliveries`）与 `SlotAvailability`（`at_entry`）分组，锚点集合为
`def_reader`/`continuation`/`body_first`/`cycle_container`/`entry`/`branch`/`delivery`。
本轮语料实测：

| 事件 | 行数 | reader | load | 节省（相对 reader） | 共享行占比 | 锚点分布 |
|---|---:|---:|---:|---:|---:|---|
| `param-load` | 972 | 1,412 | 1,132 | 280（19.8%） | 159/972（16.4%） | def_reader 790 / body_first 121 / cycle 27 / entry 30 / branch 4 |
| `register-value-load` | 361 | 463 | 413 | 50（10.8%） | 36/361（10.0%） | def_reader 325 / body_first 31 / cycle 3 / branch 2 |
| `resume-value-load` | 39 | 50 | 45 | 5（10.0%） | 5/39（12.8%） | def_reader 25 / body_first 2 / continuation 9 / delivery 1 / cycle 2 |
| `call-result-load` | 401 | 614 | 462 | 152（24.8%） | 85/401（21.2%） | def_reader 225 / body_first 79 / continuation 91 / cycle 4 / delivery 1 / branch 1 |
| `value-container-load` | 200 | 421 | 222 | 199（47.3%） | 52/200（26.0%） | def_reader 154 / body_first 43 / branch 2 / cycle 1 |
| `alloc-load` | 6 | 12 | 6 | 6（50.0%） | 6/6 | 单 store 前向替换 |

`param-load` 分档：stack 332 行（380→332，省 48；锚点 def_reader 289/body_first 33/cycle 8/branch 2，
无 entry）；frame 640 行（1,032→800，省 232；def_reader 501/body_first 88/cycle 19/entry 30/branch 2）。
17 个 stack 参数无 emitted reader，不产生 load 行。`param-load` 的 `reason` 只有
`admissible` 27 与 `anchor-crosses-suspend` 30（都是 preheader 不可达/被拒后的落点记录），没有
`root-not-before` 残留；stack 参数没有 entry 锚点。

剩余未共享的多数是 `def_reader` 且 `readers==loads`：单 reader、互斥分支两臂（`groupsReadTwice`
不成立的兄弟臂合并会亏 live range）或跨 segment（槽值可能被下一次投递覆盖）。`entry` 的 30 行是
frame 参数在环体的 fallback（每 drive 一次优于每迭代一次），不是可无条件拆掉的重复。引擎本身
（`SlotLoads.zig`）没有发现新的可证伪漏省；`alloc` 多 store 缺 reaching-def、跨 segment 容器缺
到达定值仍按 `closed-issues.md` 保持不做。

### 3.4 理论性能上限与可观测余量

以当前实现和 IR 逐项核对：

- **驱动固定成本**：每次 `@resume` = 状态门卫（state union load/tag/compare）＋`.resuming` tag
  store＋非零 ResumeArg 的 payload store＋`alloc_align` u16 load/zext＋帧偏移（`sub/or/add`）＋
  `entry` 字段 load＋间接 call＋返回状态比较；lowered zfn 入口再 load `frame.pc` 并 `switch`。
  `bench-resume` 优化后 worker 的前进路径约 5 load＋3 store（含 pc、i、acc、rounds、resume ev），
  其余是用户代码与分支。要实现明显下降只能改变语义/帧结构（例如免 pc 的单入口、把状态放进头或
  寄存器），没有免费项；当前 1.35 ns（ReleaseFast）已与一个 `noinline` 手写状态机（1.50 ns）同量级。
- **内存下限**：每任务至少是 `@Task()` 头＋帧（按分配器取整）；头由 `ctx`/`Result`/`ResumeArg`
  的用户类型决定，帧由跨挂起存储决定。当前语料均值 39.75 B 请求 vs 54.88/55.38 B 取整，帧本身
  仅 14.9 B；继续压帧字节最多回收 894 B/22,526 B（4.0%），而头/size-class 与用户类型选择是
  更大量级（例如 33 B 请求在二次幂类直接变 64 B，1,064 B 变 2,048 B）。
- **已经覆盖的优化面**（按语料命中率）：
  - `stack` 参数 35.3%（剩余 64.7% 为真实跨挂起 reader）；
  - locals 不进帧 89.5%；寄存器值 direct 96.3%；resume direct 85.7%；容器 stack 76.1%；
  - 插入 load 共享节省 23.3%（六事件合计 2,972→2,280）；
  - `alloc` 按需留栈 21.8%；
  - 纯尾站点内联实测仅覆盖 47 个静态候选上限中的一部分（`zfn-inline` 系列钉子），代表应用 0/13；
  - loop-switch 操作数全进 entry-zone stack（26/26），但 continue 仍需 store+跳回 head+load；
  - 无自然环损失：loop-census 1,510 个 lowered zfn 中 straight 1,349、natural 73、lost 88
    （66 例，3,772 条环内指令、347 条可 hoist 的纯指令）；`closed-issues.md` 判词仍是不做，
    本轮没有新的同机墙钟证据推翻它。

---

## 4. 用户程序 AIR / LLVM IR 互证

### 4.1 `bench-resume` 与 `bench-late-param`

`tests-probe/coroutine-cost/bench-resume.zig`（ReleaseFast pre/opt IR，`--verbose-llvm-ir`/
`-femit-llvm-ir`）：

- pre-opt worker 帧 32 B：pc 1＋align padding 7＋`rounds` 8＋`i` 8＋`acc` 8；`rounds` 被
  `zcall`/yield 切段后仍在 frame（`params` 组 8 B），i/acc 为 frame locals；`ResumeArg` 为 4 B
  的 payload，resume 时从 task `.resuming` 载荷读回，无额外帧槽。
- 优化后 worker 仅 43 行（含 dbg 元数据）：Entry 读 pc 后 `icmp eq 0` 分支；resume 路径加载
  `acc`、task 载荷 `ev`、`i`，合并后写入 `i`/`acc`、加载 `rounds`、比较循环终止；yield 路只
  `store pc=1`；终态写 result 并返回；**没有函数 call，只有间接入口调用发生在 drive 侧**。
- `bench-late-param` 优化后把 `late_value` 的 `load` 放在最终块（`ZLabel12`），不在 Entry 或
  loop 体；这与 `SlotLoads` 的 preheader/锚点决策一致，说明迟读形参不再每次 resume 付一次 load。
  配对时间 1.617 ns vs 手写 0.836 ns（差值包含驱动形状差异，不能当单条 load 的净收益）。

### 4.2 `chain-depth` 与嵌套帧

- `chain-depth-4` pre-IR：leaf 帧 32 B；`level1..4` 帧 40/48/56/64 B，优化后只剩 `level4` 一个
  zfn 函数（leaf 与 level1..3 被 LLVM 全部内联）；说明跨 zfn 的内联边界在 ReleaseFast 下可穿过
  全部层级，真实成本是每层保留的 pc/child 帧访问与状态检查，而不是 call 指令。
- 帧大小公式由“pc 1 B＋子帧对齐”决定：leaf align 8 时每层 8 B；`chain-depth-16` 为 160 B；
  `stress-deep-chain`（无 8 字节对齐字段）仍是 1 B/层，与旧文档的 +1 B 结论只在 align 1 成立。
- ReleaseFast 本轮链深 1/2/4/8/16 = 1.441/1.492/1.629/2.008/3.841 ns/resume，斜率约
  0.16–0.17 ns/层（与旧批约 0.13 ns/层同量级，受同批频率/热态影响）。

### 4.3 `zstack-param-opt` 与 merge 块参数

- pre-opt：`keep_leaf` 与 `inline_leaf` 都经 stack tuple 传参；`worker` 共享 `[8 x i8]` tuple
  存储，两个非空站点各以 merge `z_label(?*const anyopaque)` 的 `phi ptr`＋null 传递第四参，单 call 结构。
- 优化后：`inline_leaf` 被 LLVM 内联，函数消失；`keep_leaf` 仍 noinline，call 仍只有一条；
  merge 块参数直接保持为 `phi ptr`＋null，没有指针槽的内存读/写。
- 残留：`worker` 仍保留 `alloca [8 x i8]`（供 `keep_leaf` 的实参 tuple），且为已被内联的
  `inline_leaf` 站点写入的 tuple 字段 store 仍留在 IR 中（因为共享存储的地址已经逃逸给 noinline
  `keep_leaf`，LLVM 不能证明后续 store 死亡）。这是“共享存储 vs 每站点 alloca”的已知取舍；
  事件循环优化后 `session/probe` 仍各 9 个 alloca（含内联展开留下的 tuple/union 临时量），
  `victim` 6 个、`watchdog` 3 个。属低量级栈内 L1 操作，不影响任务帧尺寸，登记为可选的微优化面。

### 4.4 事件循环 `event-loop-task-contract`：真实形状的重点评估

源文件：`tests/event-loop-task-contract.zig`、`tests/lib/event_loop.zig`；`docs/event-loop-example.md`
描述其契约。本轮逐例日志＋pre/opt IR 复核：

| zfn | 帧字节（pc/params/locals/child） | 参数档 | 说明 |
|---|---:|---|---|
| `request` | 56（1/0/48/0） | 5 stack | Req 48 B 提升进 locals；唯一 `@yield` 在 `while` 内 |
| `connect` / `write` / `read` / `sleep` | 64（1/0/0/56） | 3/4/4/2 stack | 都是单 `zcall request`，但都对结果做字段处理或丢弃，不满足纯尾 |
| `victim` | 80（1/8/0/64） | 1 frame | `loop` 跨两次 zcall 读进 frame |
| `watchdog` | 80（1/8/0/64） | 1 frame＋1 stack | `target` 仅在 sleep zcall 之后 `@cancel` 时读，进 frame；`loop` stack |
| `session` | 88（1/8/8/64） | 1 frame | 3 个 zcall 站点；两个 call-result frame 槽共 8 B |
| `probe` | 88（1/8/8/64） | 1 frame | 3 个 zcall 站点，结构同 session |

- 9 个 zfn 帧合计 648 B；但每个任务只分配自己的 root 帧：`session/probe` frame 88（含嵌套 child
  64，内层 `request` 56）→ 头 64＋帧 88＝**152 B**；`victim/watchdog` frame 80 → **144 B**。
  4 个任务请求合计 592 B；glibc 每任务 160 B（合计 640 B），二次幂类每任务 256 B（合计 1,024 B）。
  任务头 64 B 来自 `ZContext` 24 B（allocator 16＋expected 8）、`ResumeArg` union 16 B 等；
  在本例中头占请求字节约 42–44%，与语料结论一致。
- 13 个源码 `zcall` 站点 0 个内联；ReleaseFast 优化前 13 条跨 zfn 直接调用全部存在；LLVM
  ReleaseFast 优化后把 `connect/read/write/sleep/request` 全部内联掉（模块只剩 6 个与用例相关
  的 zfn/普通函数），`session/probe` 只剩 1 个 4-case `switch i8`，`victim` 3 个 case，
  `watchdog` 折成比较分支；`on_finish` 仍被 `watchdog` 调用。
- 帧内存没有被 LLVM 消掉：优化后 `session` 仍从 frame 偏移 24/32 读写子帧 pc，`Req` 字段仍位于
  偏移 40..88；`alloca` 数 9/9/6/3。因此后续若要让该真实形状省帧，必须靠编译器的站点内联
  （放宽到后处理结果/多站点）或跨层布局优化，不能依赖 LLVM。
- `event-loop` 语料的局限：单测只创建 4 个任务、mock `Loop` 用 ticks 推进，不包含真实 poller、
  系统调用、长生命周期任务或高并发工作集；它验证的是调用链/取消/终态契约，不是绝对吞吐。
  但它的三层调用与 header/frame 比例是比专用放置钉子更真实的形状；结论是“无遗漏的基础机制、
  内联覆盖面不足、帧节省空间有限但可达”。

---

## 5. 语料级指标

- 帧与占用（`frame-bytes.py` / `corpus-footprint.py`，同一逐例日志运行）：
  - 801 例有帧 / 1,513 帧；组和 17,688 B，padding 4,838 B，总 22,526 B，均帧 14.9 B；
  - 头分布 16×39、24×1,281、32×187、40×3、48×3；
  - 每任务请求均值 **39.75 B**，二次幂类 **54.88 B**，glibc **55.38 B**（`corpus-footprint.py`
    按 `ZContext.Result` 启发式折算头，忽略非空 `ResumeArg`/ctx，误差约 ±2 B；本语料多数 ctx 为空）。
- 最大帧（测试极端形状，不是常态）：`frame-align-child-mixed` 320/208/128 B、`manyarg-64-cross`
  260 B（params 256）、`bigstruct-param-cross` 152 B（params 144）、`zfor-payload-shapes` 184 B、
  `zfn-inline` 160 B（locals 124＋child 24）。这些用例证明布局极端值，不代表普通程序。
- 形状矩阵 156 例：6654 B 帧 / 10998 zfn 指令 / 3584 块；与 `perf-baseline.md` §2.0 相同，
  说明本轮参数/调试/覆盖率改动未改变生成形状计数。
- slot-load 普查（pre-opt IR，833 模块 / 1,510 zfn / 6,585 条存储行）：8,510 load、7,578 use、
  8,818 store、1,628 个无读者 load；按存储来源：frame 3,833、alloca 1,616、other 3,061；
  dead 中 frame 0、alloca 65、other 1,563（other 多为指针参数/head/间接寻址等工具不归根的
  形状，不等于浪费，见 §8）。
- loop-census：1,349 straight / 73 natural / 88 lost；lost 分布在 66 例、3,772 条环内指令、
  347 条可提升的纯指令。`closed-issues.md` 的“不做单入口”仍未被新墙钟数据推翻。

---

## 6. 运行期与本机墙钟

### 6.1 同批 fast 表（`run-coroutine-cost.sh`，2026-12-15）

| 探针（ReleaseFast unless noted） | 本轮读数 | 读法 |
|---|---:|---|
| `bench-resume` ReleaseFast 配对 | z 1,349 ps / native 1,503 ps | z/手写 89%；绝对值与本机同批可比 |
| `bench-resume` ReleaseSafe 配对 | z 1,095 ps / native 868 ps | 126% |
| `bench-resume` Debug 配对 | z 6,366 ps / native 1,947 ps | 326%，未优化＋safety |
| `bench-late-param` ReleaseFast | z 1,617 ps / native 836 ps | 差值含驱动形状；优化 IR 已把 late load 放终态块 |
| `bench-late-param` Debug | z 5,993 ps / native 1,938 ps | — |
| `bench-spawn` ReleaseFast libc | z 10 ns/任务 / 裸 alloc/free 8 ns | 额外成本主要在分配器 |
| `bench-spawn` ReleaseFast `smp_allocator` | z 25 ns/任务 / 裸 24 ns | 同上 |
| `bench-round-robin` 10/100/1k/10k/100k | 2.919/2.526/2.601/2.511/3.475 ns/resume | 100k 任务比热态约 +1 ns；批次间波动 ±20% |
| `bench-wide-dispatch` | z 1.864 ns / native 2.203 ns | 64 顺序挂起点，jump table |
| `bench-loop-switch-dispatch` | z 2.138 ns/dispatch / head 1.817 ns | z 约慢 17.6%；直接 re-dispatch 候选的量化差 |
| `chain-depth` 1/2/4/8/16 | 1.441/1.492/1.629/2.008/3.841 ns | 斜率约 0.16–0.17 ns/层 |
| `mem-shapes` 二次幂类 minimal/medium/big | 32 / 64 / 2,048 B/任务 | 请求 25/36/1,049 B；size-class 放大幅度 1.4–2× |
| `mem-shapes` glibc minimal/medium/big | 47 / 47 / 1,071 B/任务 | — |

慢表（同指纹 `--slow`，单独批次）：`bench-spawn` Debug GPA 约 25,038 ns/任务；`mem-shapes`
Debug GPA minimal/medium/big = 131/163/2,148 B/任务；GPA 的 Debug 元数据与栈回溯仍是分配器
成本，不是协程框架成本。

### 6.2 头与布局探针

- `task-sizes`：Result=u32 主导配置头 24 B（空 ctx），32 B（非空字段或 Result=u64 等挡位）；
  `head-offsets`：u32 头 24 B，`entry=0`、`state=12`、`alloc_align=20`、`canceling=22`；
  `head-layout-proposal` 确认三种写法同尺寸（u16-only 无需搬 canceling）。
- `head-ctx-growth`：ctx=0/1/4/8/12/16/24/32 → 24/24/32/32/40/40/48/56 B。
- `head-align-cap`：32 KiB 对齐局部 `alloc_align=32768`、`alloc_size=98304`（可表示）；
  `rej-spawn-align-too-large` 在编译期拒绝 64 KiB。
- `local-placement-buffer/aggregates`：只在首个挂起前使用的 1 KB buffer 留栈（`alloc_size=26`），
  跨挂起版本进帧（`1049`）；`spawn-arg-copy` 1 KB 参数无临时聚合副本（`alloc_size=1056`）。
  这些与 `z-spec.md` §3.1 的 `PointerFlow.Flow`/segment 判据一致。

---

## 7. 发现的优化点与边界（按优先级）

1. **站点内联覆盖面（最大可量化余量）**：当前纯尾判据覆盖 47/713 个源码站点的上限（实际更少），
   代表事件循环 0/13。要覆盖真实库 wrapper，需要：
   - 支持单站点对结果的后处理（保留站点级 cancel guard，或证明后处理与取消切断可重排）；
   - 多站点联合决定（同 body 多尾站点，类约束/帧局部量合并）或改进 `@spawn`/`zcall` 的调用形态；
   - 不满足时零成本回退必须保持。收益是每层 child/pc/参数副本与一次调用；`event-loop` 当前每层
     align-8 帧多 8 B，且参数 tuple/装载成本可省。该项不进 release 窗口风险面，建议单独立项。
2. **loop-switch 直接 re-dispatch（已知 open 候选）**：语料 24 个 zfn/26 个操作数；当前
   `store -> z_br head -> load -> z_switch_br`，bench 慢约 17%。按 `open-issues.md` 的验收形状
   可在 dispatch 点直接发 `z_switch_br`、复用 jump table/权重、去掉 Case trampoline；收益是
   dispatch 级别的常数，不改帧字节。
3. **内联体尾 `zcall` 的 cancel guard 漏省（已知 open）**：保守保留一条 `canceling` load＋
   条件分支；只影响“内联 compositor 里还有未内联尾站点”的嵌套形状，不影响正确性。实现要点在
   `open-issues.md`：给 `BodyTree` 暴露 inline merge 归属，把 inline merge 的块参数 join
   受限地接成 continuation 递归，并保留既有 veto。
4. **嵌套帧对齐 padding**：深层 align-8 `zcall` 链每层 8 B（1 B pc＋7 B padding），`chain-depth-16`
   的 160 B 帧中 119 B 是 padding；语料均值只显示 4.0% 可回收，是因为极端形状占比小。若未来要
   优化，需要改变 pc/child 版式（spec 级）或通过内联消层；不建议在 release 窗口为平均 4% 重开。
5. **`StackParams` 共享存储的残余**：`zstack-param-opt` 优化后仍可见为已内联站点写入的 tuple
   stores；按站点拆 alloca 会把栈占用随站点数放大，当前共享取舍合理。可考虑在 LLVM 层给其他
   站点未逃逸的 tuple 片段做死 store 定位，或按“站点调用是否内联”信息拆分，收益是少量栈内
   指令，低优先。
6. **边界项（不做/保持）**：`noalias` 仍按 `research/llvm/alias/` 结论不加（帧地址经内存往返
   的自引用局部会使 `noalias` 变 UB）；`alloc` 多 store 共享需 reaching-def；跨 segment 容器
   共享需到达定值；自然环丢失按 `closed-issues.md` 以墙钟为准不做；`frame` 版式重排按均值
   4% 不做。`address_escape` 的 99 次提升是闭世界分析外的保守面，不是漏判。
7. **调试信息**：`debug-drop` 472 条（no-home 392、cross-suspend 54、no-param-pointer 17、
   cleanup-clone 9），是调试记录不逼迫帧槽/load 的代价；strip 模式不产生记录，运行时无影响。
   `zfn-debug-info` 与 `zfn-debug-info-strip` 门仍绿。

---

## 8. 工具与发布风险

- **`run-cross-targets.sh` 的 10 个 FAIL 是工具误报**：`inspect_artifact` 对 PE 只做
  `file -b` 文本子串匹配，脚本清单期望 x86 为 `i386`、aarch64 为 `ARM64`；本机 `file` 分别输出
  `PE32 executable (console) Intel 80386 ...` 和 `PE32+ executable (console) Aarch64 ...`。
  实际产物是正确 PE（`llvm-readobj` 也确认 `IMAGE_FILE_MACHINE_I386`）；建议把预期改为接受
  `Intel 80386|i386` 与 `Aarch64|ARM64`（或直接解析 PE machine 字段），不涉及编译器修复。
- **在账 bug 仍可复现**：`tests-bug/` 4 例 CRASH；其中 3 个 `@bitCast` 数组元素无布局是上游
  断言路径，1 个普通函数零位 switch 是上游后端 jump table 形状。按 `open-issues.md` 判词为
  已知、非本轮回归；若发布口径要求“任何输入都优雅拒绝”，这 4 个 exhibit 仍是当前两个编译器
  崩溃项（bitcast 为非法输入，void switch 为上游零位操作数形状）。
- **矩阵绿的含义**：`tests/` 是契约钉子，强调覆盖形状与硬断言，不按真实吞吐加权；
  `tests-probe/coroutine-cost/` 的探针也是合成长任务/微基准形状。本文的 event-loop 评估补充了
  真实库结构，但仍是 mock loop；
  绝对墙钟/RSS 不可跨机比较，运行时结论应以本机同批配对读数为准。
- **release 建议**：在 `d32025f6` 上除已知工具误报与在账 invalid-input crash 外，Debug/
  ReleaseSafe/ReleaseFast/ReleaseSmall、reject、unit、shape、probe、gates 全部通过；没有新的
  正确性或性能回归。可带 §7 的已知优化余量发布；建议发布前把 cross-targets 工具误报修掉，
  并在 release 说明中写明两项在账编译器 crash 与纯尾内联的边界。
