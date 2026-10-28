# 协程内存布局与运行期开销评估

> **落档（2026-10-28）**：只读评估。探针实测，**未改编译器源码**；探针已入库到
> `tests-probe/coroutine-cost/`，单入口与折算脚本在 `work/tools/`（见 §2.2、§2.4）。
> **性质**：参考记录，不作判据；可执行项若要转正，按 `docs/README.md` 的层级**只改
> `docs/open-issues.md`**，语义/契约改动以 `docs/z-spec.md` 为准。本文的“建议”不改变
> `open-issues.md` §0 的现行范围纪律（本轮只优化 `z_lower.zig` 内部实现，语义与 actor ABI 不动）。
>
> **2026-10-28 追加**：目标口径、u16-only 复核、u16 上限与大 buffer 的结论见 **§10**；
> 与前文冲突时以 §10 为准。
>
> **基线**：源码 HEAD `59935c70`（`work/zig-src/src/z_lower.zig` 与 `work/zig-src/lib/std/ztask.zig`
> 相对 `027d1f71` 无差异），
> stage3 指纹 `0.15.2+ztask.50508c6d68015151964bbf2bfdf8fb5095a487ad46e007c84ee4e583ff2d6dae`。
> 机器：WSL2 / x86-64。语料：全量 `tests/` **563/563** 通过；带 `--debug-log z_lower` 的一轮
> census 落在 `work/log/run-tests-1027-233019`（**558 例出帧、999 帧**；日志产物 gitignore，
> 读数只在本档）。

---

## 1. 结论

1. **运行期机制接近“免费”**。优化构建下每次 `@resume` 约 **1–2 ns**（本次同进程配对读数
   1.10–1.19 ns；同一二进制在不同时段的重复运行会漂到 1.5–1.8 ns），与手写 `switch` 状态机同量级；
   一次完整任务生命周期（`@spawn` 首驱 ＋ resume 到终态 ＋ `Task.free`）
   比同尺寸裸 `alloc/free` 只多 **≈1 ns**（libc）。`z_call` 链每层 ≈ **+0.19 ns**，因为 4 层链在优化后
   IR 里**只剩一个函数**（子 actor 全部内联）。
2. **内存的大头不是帧，而是“头 ＋ 分配器 size-class”**。全语料均帧 **15.7 B**（复跑同值），但
   “头＋帧”按每例的 `Result` 折算后均值 **47.6 B/任务**；再按分配器 size-class 取整是
   **71.5 B/任务**（二次幂类）或 **60.8 B/任务**（glibc）。现有基线只统计帧，
   **低报了每任务真实占用的约 3–4.5 倍**。
3. **头 32→24 B**：**只把 `alloc_align` 收窄到 `u16`**，`state`/`canceling` 的声明顺序保持不动
   （复核见 §10.2：u16 单独就够，`canceling` 前移对尺寸无影响）。模拟布局实测：void **24→16**、
   u32 **32→24**、u64 **40→32**；语料折算均值 71.5→**53.6 B**（二次幂类）、60.8→**55.2 B**（glibc）。
   但 −25% 集中在 **502/999 个 ≤8 B 帧**的 minimal 任务；单线程 c/glibc 的边际只有 **5.4 B**（§10.4）。
   drive 侧 ALU **不增加**；这是 spec 级改动，需用户拍板，不属于本轮“语义不动”的范围。
4. **大 `Result`/`ResumeArg` 按 size-class 直接翻倍**：64 B 载荷让头 32→96，任务从 64 类跳到
   128 类；每个任务都付，哪怕它永远不 `done`。设计上是有意内联（`state.done` / `state.resuming`），
   代价应写进使用指南（小 `Result`、胖载荷用指针/box）。
5. **`use_shape` 的保守面可见**：提升判据只把 `load` 与“目标为本地的 `store`”算普通访问；
   任何下标/字段/取址都会把整个聚合局部量钉进帧。实测一个**只在首个挂起之前使用**的 1 KB buffer
   仍进帧（`alloc_size=1068`，二次幂分配器 2048 B/任务）。语料里影响很小
   （带 `use_shape` 降级行的用例中，帧内 locals 合计 1442 B / 90 帧，均 16 B/帧；是上界），
   但这是**新程序上的真实成本**。**用户已确认这是目标优化**：现行 `stayOnStack` 规则太保守、太死板，
   要按 segment 活跃性针对性地放宽（§10.6）。
6. **Debug 构建与 `GeneralPurposeAllocator` 会严重误导观感**：Debug 下 `@resume` ≈7.2–7.6 ns
   （ReleaseFast 1.1–1.2）；`DebugAllocator` 在 Debug 下每次 alloc/free ≈ **26 µs**、最小任务 RSS
   **163 B**（`stack_trace_frames=6` 的栈回溯＋safety 元数据），一次一个的 spawn/free 循环在
   ReleaseFast 下也要 **10.5 µs/对**（空 bucket 归还页 ⇒ 反复 mmap/munmap）。这些是分配器的成本，
   不是协程的成本；文档/示例目前都推荐 GPA，应加口径提醒。分配器的单线程/多线程口径见 §10.5；
   池化不是本仓/std 的职责。
7. **帧版式不需要重做**：复跑 padding 地板 2.8 B/帧、可回收 0.6 B/帧（18.7%），与
   `docs/perf-baseline.md` §2.5 的结论一致；一次 resume 的内存操作约“4 load ＋ 3 store ＋ 1 间接调用”，
   已无结构性的浪费可挖。优化应投向头与分配器，而不是帧。

---

## 2. 口径与方法

### 2.1 基线与环境

* 编译器：`work/zig-src/build/stage3`，指纹见档头；`./zig` 版本串同指纹。
* 构建档：`Debug` / `ReleaseSafe` / `ReleaseFast` / `ReleaseSmall`（表中注明）。
* 计时：`std.time.Timer`（`clock_gettime`），best-of-N（3–5 次）取最小值；单次运行 5M–10M 次 resume，
  以把计时器开销摊到 <1%。
* 内存：`/proc/self/statm` 的 RSS 差值；每轮一个**新进程**、先触碰句柄数组再取 before，避免把
  指针数组的页算进任务开销；200k–300k 个任务同时存活（全部处于 `.yielded`）时取差值。
* 分配器：`std.heap.c_allocator`（glibc）、`std.heap.smp_allocator`、`std.heap.GeneralPurposeAllocator(.{})`
  （即 `DebugAllocator`，ReleaseFast 下 `safety=false`/`traces=0`，Debug 下 `safety=true`/`traces=6`）。
* 噪声：WSL2 的 run-to-run 波动约 ±20–30%；文中数值是“同一台机器、同一构建、best-of-N”的读数，
  跨机器/跨构建不可混比。

### 2.2 探针清单

下表路径省略 `tests-probe/coroutine-cost/` 前缀；`work/tools/` 行另行注明。

| 探针/脚本 | 量什么 |
|---|---|
| `bench-resume.zig` | 单任务 N 次 yield/resume，对手写 `switch` 状态机（同工作量、`noinline` 驱动）；`z` / `native` / `pair`（同进程配对）三种模式 |
| `bench-spawn.zig` | `spawn→首驱→resume 到终态→free` vs 同尺寸裸 `alloc/free`；分配器 c/smp/arena/GPA |
| `bench-round-robin.zig` | 10–100k 任务轮转驱动（工作集效应） |
| `bench-wide-dispatch.zig` | 64 个顺序站点的派发（jump table）vs 64 case 手写状态机 |
| `chain-depth-1/2/4/8/16.zig` | `z_call` 链深对单次 resume 的影响 |
| `mem-shapes.zig` | `/proc` RSS/任务，三种帧形状 × c/smp/GPA |
| `task-sizes.zig` | `@Task()` 头尺寸/字段偏移；三种形状的 `alloc_size`/`alloc_align` |
| `head-result-{void,u32,u64,array,resume-arg,big-payload}.zig` / `head-offsets.zig` | 头尺寸随 `Result`/`ResumeArg` 的台阶；主流配置的字段偏移 |
| `head-ctx-growth.zig` | `ctx` 0–32 B 的头增长台阶 |
| `head-layout-proposal.zig` | “头 −8 B”提案的布局模拟（普通 struct，非真 `@Task()`） |
| `promotion-tier-buffer.zig` / `promotion-tier-aggregates.zig` | 按需提升阶梯：标量 / 结构体 / 数组，同 run vs 跨挂起 |
| `spawn-arg-copy.zig` | 1 KB 参数是否经临时副本；顺带确认头的真实偏移 |
| `cpp/ztask-size.cpp` / `cpp/ztask-nest.cpp` | C++ 原型 `~/ztask` 的 `sizeof` 与嵌套台阶 |
| `work/tools/run-coroutine-cost-probes.sh` | 单入口：按每行的优化档 / `-lc` / 参数构建并运行上述探针 |
| `work/tools/frame-bytes-census.py` | 全量语料帧分解（与仓库同仪器） |
| `work/tools/corpus-footprint.py` | 把帧普查折算成“头＋帧＋size-class”的每任务均值（§2.3 的实现） |

### 2.3 语料级“每任务占用”的折算算法与误差

帧普查只给帧字节，不含头，也不含 size-class 取整。折算步骤：

1. 从 `work/log/run-tests-1027-233019` 的 `frame bytes:` 行取每帧 `total`（999 帧）。
2. 按每个用例的 `ZTaskContext.Result` 折算头大小：`void`/`error…!void`/≤2 B 载荷（`u8`/`u16`/`bool`）→24；
   4–8 B 的 4 字节对齐载荷（`u32`/`i32`/`?u32`/`error…!u32`/本语料的 `Pair`）→32；
   8 字节对齐载荷（`u64`/`i64`/`usize`/`f64`/指针）→40；
   16 B 载荷（`[]u32` 切片）→48（本语料无“`!u64`”形状；`error…!u64` 会是 48）。**ctx 非空的用例只有 11 个**，忽略。
3. 每帧请求字节 = 头 ＋ 帧；头/帧对齐浪费实测均值 **0.14 B/任务**，忽略。
4. 类大小：二次幂（`smp_allocator` / `DebugAllocator` 实测行为，代码是 `1 << class`）与 glibc
   （`max(32, align16(请求+8))`，实测 33→48、48→64、1064→1072 吻合）。
5. 对 999 帧取均值。

误差来源与量级：ctx（0–32 B，11 例）、`Result` 为结构体时的实际大小（本语料里 `Pair`=8 B→32，
一致）、以及“头 −8”提案对 8 B `ResumeArg` 的例外（原型实测 32→32，不减）。折算均值误差约 ±2 B。

### 2.4 复现

```bash
# 全量语料 + 帧普查（本轮读数：run-tests-1027-233019）
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh -j16
python3 work/tools/frame-bytes-census.py "$(ls -td work/log/run-tests-* | head -1)"
python3 work/tools/corpus-footprint.py "$(ls -td work/log/run-tests-* | head -1)"

# 运行期/内存探针：单入口（--slow 追加 GPA/Debug 行；关键字可过滤）
./work/tools/run-coroutine-cost-probes.sh
./work/tools/run-coroutine-cost-probes.sh --slow
./work/tools/run-coroutine-cost-probes.sh bench-resume chain-depth

# C++ 原型对照由 runner 在 ~/ztask/src（或 $ZTASK_SRC）存在时自动执行；
# 需要优化后 IR / 汇编时，用 runner 的缓存目录直接构建：
./zig build-exe tests-probe/coroutine-cost/chain-depth-4.zig -OReleaseFast \
  --cache-dir work/tmp/coroutine-cost/cache --global-cache-dir work/tmp/coroutine-cost/gcache \
  -femit-llvm-ir=work/tmp/chain4.opt.ll -fno-emit-bin
./zig build-exe tests-probe/coroutine-cost/bench-wide-dispatch.zig -OReleaseFast \
  --cache-dir work/tmp/coroutine-cost/cache --global-cache-dir work/tmp/coroutine-cost/gcache \
  -femit-asm=work/tmp/wide.s -fno-emit-bin
```

---

## 3. 内存布局

### 3.1 Task 头

`@Task()` 是普通 Zig struct，物理偏移由自动布局决定（**不是 ABI**；`docs/z-spec.md` §1 §2 明确
“索引 ≠ 内存偏移”）。本构建、主流配置（`Result=u32`、`ResumeArg=struct{}`）的实测布局：

| 字段 | 偏移 | 大小 | 说明 |
|---|---|---|---|
| `entry` | 0 | 8 | drive 每次 load 一次 |
| `alloc_align` | 8 | 4 | drive 用于派生帧偏移；free 逐位回传 |
| `alloc_size` | 12 | 4 | free 用 |
| `state` | 16 | 8 | payload 4 B ＋ tag 1 B ＋ 3 B padding（tag 在本构建落在 +20） |
| `canceling` | 24 | 1 | `@cancel` 写、site done 路读 |
| `ctx` | 24 | 0 | **零尺寸**上下文落在 padding 里；非零时按 8 B 台阶增长 |
| 尾部 padding | 25 | 7 | 头 32 B 的余量 |

头尺寸随载荷（实测）：

| `Result` / `ResumeArg` | 头大小 | 语料中的帧数 |
|---|---|---|
| `void` / `{}` | **24** | 40 |
| `u32` / `{}` | **32** | **936** |
| `u64` / `{}` | **40** | 20 |
| `[]u32` / `{}` | **48** | 3 |
| `u32` / 8 B struct | **32** | — |
| `[64]u8` / `{}`（align 1） | **88** | — |
| 64 B struct / 64 B struct（align 8） | **96** | — |

即：32 B 头里有 **10 B 是 padding**（union 内 3 B ＋ 尾部 7 B）；936/999（94%）的语料帧落在
32 B 头这一档。
这与 `docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md` §2.1/§2.2 记录的
“`Result` 换 64 B 结构 ⇒ head 32 → 96”一致。

### 3.2 帧

`docs/z-spec.md` §1 §3.1 的版式不变式复跑成立：`pc` 恒 field 0、`params → locals → spills → child`
组秩递增、每槽按自身自然对齐声明、`pc` 位宽自适应。全量普查（999 帧）：

| 组 | 字节 | 每帧 | 份额 |
|---|---|---|---|
| `pc` | 1,000 | 1.0 | 8.2% |
| `params` | 3,294 | 3.3 | 26.9% |
| `locals` | 3,769 | 3.8 | 30.7% |
| `spills` | 1,268 | 1.3 | 10.3% |
| `child` | 2,930 | 2.9 | 23.9% |
| 组和 | 12,261 | 12.3 | — |
| padding | 3,426 | 3.4 | — |
| **合计** | — | **15.7** | — |

* 与 `docs/perf-baseline.md` §2.0/§2.2 的水线（12,207 B / 993 帧）同口径；本轮全量 563 例
  （其中 558 例出帧）、999 帧，组和 12,261 B，一致。
* **padding 地板 2,784 B（2.8/帧）**，可回收 **642 B（0.6/帧 = 观测 padding 的 18.7%）** ⇒
  “自由重排最多省 4% 均帧”，与本仓已做的否决记录一致。**不建议重开帧版式**。
* 按需提升（`docs/discussions/2026-10-26-alloc-promotion-on-demand.md` §6 复跑）：locals 候选 933、进帧 540（57.9%）、
  留栈 393（42.1%）；spills 候选 8,415、进帧 208（**2.5%**）、留寄存器 8,207（97.5%）。
  槽位复用上界仍是 **942 B / 1.89 B per body**，80.7% 的 body 只有 0–1 个 local 槽 ⇒ 共享无意义。
* 最大帧：320 B（`frame-align-child-mixed`，child=208）、264/260 B（`manyarg-64-cross`）、
  152 B（`bigstruct-param-cross`，params=144，ABI 传参不可动）。

### 3.3 一次分配、对齐与释放

* 每次 `@spawn` **恰好一次分配**：`alloc_size = alignForward(@sizeOf(@Task()), A) + frame_size`，
  `A = max(@alignOf(@Task()), frame_align(f))`；帧基址 = `alignForward(head, A)`。
* 帧内槽位地址因此天然对齐；`alloc_align` 与 `alloc_size` 都存在头里，`Task.free` 逐位回传
  （`docs/z-spec.md` §1 §2 的分配与释放契约）。
* **对齐浪费**实测：按每例 `Result` 折算头大小后，`alignForward(head, align) - head` 在 999 帧上合计
  **136 B，均值 0.14 B/任务**（align 分布：1→258、2→3、4→578、8→147、16→8、32→1、64→4）。
* `@spawn` 的参数按帧内 params 槽**逐字段落位**；优化后 IR 里看不到中间聚合副本
  （`store i8 9, ptr <task+33>` 直接写帧），1 KB 参数也一样。

### 3.4 嵌套、cache line 与工作集

* **child 单槽**（`maxUnionTy` 按 `abiSize` 取最大，对齐另取 max）⇒ 顺序 `z_call` 只付“最大子帧”，
  不是求和。
* **嵌套成本**：`stress-deep-chain` 的 12 层链，帧依次 1,1,2,3,…,13 B ⇒ **每层约 +1 B**
  （`pc` 的 u8 宽度）。对照 C++ 原型（`z_fields` 每层带 `_z_subtask_deinit` 8 B ＋ `_z_resume_point`
  4 B）：1 层嵌套 4 B、2 层 16 B、3 层 32 B、4 层 48 B、5 层 64 B ⇒ **+16 B/层**。
* **cache line**：头 ≤ 56 B 且 `A ≤ 8` 时 `alignForward(head, A) < 64`，`pc` 与头在第一条线上；
  均值 48 B 的请求在 64 B 类（`smp_allocator`
  的 slot 是 `slab + k*slotSize`，`slotSize = 1 << (class + 3)` ⇒ 64 B 槽按 64 B 对齐）下整个任务占一条线。
  glibc 的 48 B chunk 是 16 B 对齐，理论上约一半会跨线；运行期信号在 WSL2 噪声内，未单独定量。
* **工作集**：轮转驱动 10/100/1k/10k/100k 个任务，单次 resume 2.38/2.41/2.44/2.53/2.99 ns ⇒
  100k 任务（约 6.4 MB 任务区 ＋ 0.8 MB 句柄数组）也只比一级 cache 热态贵 ~0.6 ns。“头＋帧同块”的
  局部性收益是实测的。

### 3.5 对照：C++ 原型与有栈协程

| 方案 | 每任务固定开销 | 每嵌套层 |
|---|---|---|
| 本设计（`Result=u32`，空 ctx） | 头 **32 B** ＋ 帧 | **≈1 B** |
| 本设计（＋16 B 用户 ctx） | ≈48 B ＋ 帧 | ≈1 B |
| C++ `z_Task`（实测 `sizeof`） | base **80 B**（vptr 8＋waiter 24＋timer 32＋计数/flags/event 8＋event_ctx 8）；含 16 B body 的 root **128 B** | **16 B** |
| 有栈协程（ucontext/fiber） | 8–64 KB 栈 ＋ 控制块（参考值，未在本仓实测） | — |

注意：C++ 的 80 B 里内建了 waiter/timer（反应堆集成），本设计把这部分留给用户 `ctx`；
即便用户放 16–24 B 的 fd/timer 指针进 `ctx`，本设计仍只有 C++ 原型的一半左右。

---

## 4. 每任务内存开销（实测）

### 4.1 RSS/任务

`/proc/self/statm` 差值，300k–200k 任务同时存活（全部 `.yielded`），每轮新进程：

| 形状（请求字节） | c_allocator | smp_allocator | GPA-ReleaseFast | GPA-Debug |
|---|---|---|---|---|
| minimal：头 32＋帧 1 = **33** | **47** | **64** | 64 | **163** |
| medium：头 32＋帧 16 = **48** | **64** | **64** | 64 | 163 |
| big：头 32＋帧 1032 = **1064** | **1071** | **2048** | 2114 | 2148 |

读法：

* 框架自身只占“头＋帧”；**二次幂 size-class 把 33 抬到 64、把 1064 抬到 2048**，这是设计外但真实
  发生的 1.3–1.9×（`smp_allocator` 与 `DebugAllocator` 都是 `1 << class`；glibc 的 chunk 规则更细）。
* `DebugAllocator` 在 Debug 下每任务 **163 B**：64 B 类 ＋ ≈100 B 的 safety/栈回溯元数据
  （每槽 6 帧回溯 48 B ＋ bucket 头/位图/对齐表），是框架自身 33 B 的 ~5 倍。
* glibc 的 1064→1071 与公式 `align16(1064+8)=1072` 吻合（RSS 的页打包差 1 B）。

### 4.2 语料级每任务占用（估算）

按 §2.3 的折算，999 帧逐帧取类大小：

| 口径 | 请求字节 | 二次幂类均值 | glibc chunk 均值 |
|---|---|---|---|
| 现状（头 24/32/40/48） | **47.6** | **71.5** | **60.8** |
| 头 −8 B（16/24/32/40） | 39.6 | **53.6（−25%）** | **55.2（−9%）** |

* 头分布：32 B → 936 帧、24 B → 40 帧、40 B → 20 帧、48 B → 3 帧。
* **524/999 帧 ≤ 8 B**、760/999 帧 ≤ 16 B ⇒ 对多数任务，“头”就是任务的全部内容；32 B 头把它们
  全推进 64 B 类，缩到 24 B 后一半以上落回 32 B 类，这是 −25% 的来源。
* 结论：**现有基线（均帧 15.7 B）不是每任务成本**；引用时必须写“头＋帧＋分配器类”，
  否则会把 47.6–71.5 B 的任务说成 15.7 B。

### 4.3 头增长台阶

`ctx`（实测 `u8` 字段，`Result=u32`、空 `ResumeArg`）：

| ctx 大小 | 0–4 B | 8–12 B | 16 B | 24 B | 32 B |
|---|---|---|---|---|---|
| 头 | 32 | 40 | 48 | 56 | 64 |

`Result`/`ResumeArg` 是 `state` 的 payload，直接进头预算：64 B 的 8 字节对齐载荷 ⇒ 头 96
（`state` 72 B）；`[64]u8`（align 1）⇒ 88。**头每涨 8 B，在 33–64 的边界上就可能把任务从一个
size-class 推到下一个**（实测：头 32＋帧 32 = 64 是 64 类；头 40＋帧 32 = 72 是 128 类）。

### 4.4 分配器 size-class：二次幂与 glibc

* 二次幂：`smp_allocator` 的 `slotSize(class) = 1 << (class + 3)`、`DebugAllocator` 的
  `size_class_index = max(bitSize(len-1), align)` ⇒ 33→64、48→64、1064→2048。
* glibc：`max(32, align16(request+8))` ⇒ 33→48、48→64、1064→1072。
* 因此在**同一份帧/头**下，“换分配器”能改的内存幅度与“改头”同量级；对持有 1 KB 级 buffer 的任务，
  分配器选择的收益大于任何帧版式优化。

---

## 5. 运行期开销（实测）

### 5.1 单次 resume

单任务、5M 次 resume。为了消掉跨进程的频率漂移，这里给的是**同进程配对**读数：同一进程里 z 与手写
状态机各测 5 次、各取最小值，`ps/resume`：

| 构建 | z | 同进程对照：手写状态机 | 备注 |
|---|---|---|---|
| ReleaseSafe | 1,100–1,187 | 878–898 | 有 `.yielded` 守卫；panic 路径在冷端 |
| ReleaseFast | **1,096–1,176** | 1,492–1,549 | 对照是 `noinline` 的 drive；z 的 `@resume` 展开内联、只付一次擦除签名的入口调用 |
| Debug | **7,154–7,647** | 1,947–2,094 | 未优化 ＋ safety，**不要用它测吞吐** |

口径警告：

* 两边的“驱动形状”不同。z 的 `@resume` 是内联展开，唯一的调用是擦除签名的 actor 入口
  （actor 内的站点体再被 LLVM 内联）；对照把状态机放进 `noinline` 的 `drive` 函数，模拟事件循环
  “每条事件调一次 drive”。因此**比值不是“框架额外开销”的精确值**；可稳定复现的是
  **z 的绝对成本 ≈1.1 ns（优化构建）**，以及 Debug 的 **3–4×** 差距。
* 同一份二进制在不同分钟的单模式重复会漂到 1.5–1.8 ns（WSL2 的频率/热状态），
  所以不要把 1.1 与 1.5 的差当成设计结论；配对读数才可比。
* 结论：协程驱动（门卫 + tag/payload 写 + 帧基址派生 + 入口间接调用 + `pc` 派发）在优化构建里
  是**亚纳秒到 1 ns 量级**的固定成本；Debug 的 3–4× 来自未优化代码与安全检查，不是设计缺陷。

### 5.2 每次 resume 的 IR / 内存操作

以 `bench-resume` 的优化后 IR 为例（`Result=u64`、`ResumeArg={ev:u32}`、帧 32 B）：

* drive：`load state.tag`（门卫）、`store tag=resuming`、`store resuming.payload`、
  `load alloc_align`（u32）、`zext`、`sub/or/GEP-add`（帧基址）、`load entry`、**间接 call**；
* actor：`load frame.pc`、`jmp [table]`（站点少时是 `cmp`）；站点体是用户代码；
* `@yield`：`store frame.pc`、`ret .yielded`；
* drive 收尾：`store tag=yielded|done`。

合计约 **4 条 load ＋ 3 条 store ＋ 1 次间接调用**，外加用户代码自己的帧访问。`alloc_align` 的派生是
`load(u32) + zext + sub/or/add`（`docs/z-spec.md` §1 §2 记的“2 条 ALU”是 `(S-1)|(A-1)` 本体；
GEP 的 `+1` 与 `zext` 另算，量级仍是噪声）。

### 5.3 `z_call` 链

| 深度 | 1 | 2 | 4 | 8 | 16 |
|---|---|---|---|---|---|
| ps/resume（best-of-3） | 1,380 | 1,618 | 1,868 | 2,982 | 4,223 |

每层 ≈ **+0.19 ns**（绝对基数随机器状态漂移，斜率是结论）。`chain-depth-4.zig` 的优化后 IR 里**只剩 `level4` 一个函数**
（`leaf`/`level1..3` 全部内联，0 条该链的 `call`）⇒ 链成本是“每层一次 `pc` load/switch ＋ 一次
`canceling` 检查”，没有调用开销。

### 5.4 宽体派发

64 个顺序站点的 actor 编成 **jump table**（优化后汇编）：

```asm
movzx eax, byte ptr [rsi]        ; frame.pc
jmp   qword ptr [8*rax + .LJTI2_0]
```

20,000 个任务轮转、128 万次 resume：**1.83 ns/resume**（同批 64-case 手写状态机 2.2 ns）。
即站点数只把间接跳转的目标集合变大，不改变单次 resume 的复杂度；分支预测难度随 yield 模式变化，
与 C++ 的 computed goto 同类。

### 5.5 轮转与工作集

见 §3.4：2.38–2.99 ns/resume（10→100k 任务）。这是事件循环的真实形状：每次 resume 一条 cache line，
工作集到 100k 任务仍只贵 ~0.6 ns。

### 5.6 任务生命周期与分配器

一次一个的 spawn→首驱→resume 到 done→free（best-of-3）：

| 分配器（构建） | z（ns/任务） | 同尺寸裸 alloc/free（ns） |
|---|---|---|
| libc（ReleaseFast） | **9** | 8 |
| `smp_allocator`（ReleaseFast） | **25** | 23 |
| GPA（`DebugAllocator`，ReleaseFast） | **10,517** | 10,239 |
| GPA（`DebugAllocator`，Debug） | **25,746** | 26,655 |

Debug 下同一形状的分配器对比（100k 次，z/裸 alloc）：libc 52/61 ns、smp 106/117 ns、
GPA **25.7/26.7 µs**（alloc/free 各 6 帧栈回溯）。

批量 200k（spawn→首驱→free，`/usr/bin/time`）：libc **0.01 s**、GPA-Debug **3.10 s**
（15.5 µs/任务；峰值 RSS 35 MB vs libc 12.8 MB）。

机制（源码核对）：`DebugAllocator.free` 在 bucket 的最后一个槽释放后、`never_unmap=false` 时把整页
`rawFree` 还给 backing allocator（`work/zig-src/lib/std/heap/debug_allocator.zig` 的
`freed_count == allocated_count` 分支）⇒
“一次一个”的 spawn/free 循环每轮两次 syscall；批量分配时页被复用，成本摊薄。Debug 下另有
`stack_trace_frames=6` 的 alloc/free 栈回溯。

**结论：协程驱动只多 ~1 ns；任务生命周期的成本几乎全部在分配器。**

### 5.7 内联与派发的形状（证据链）

* **首驱**：`@spawn` 直接调用 actor；优化后 IR 里 worker 的首驱路径被内联进 spawn 点
  （`store i8 1, ptr <frame.pc>` 带 `inlinedAt`），所以首驱不需要走 `entry` 的间接调用。
* **`z_call` 子帧**：站点是**直接调用**已知 actor，优化后子 actor 内联进父函数（§5.3）；
  只有根任务的 resume 经 `entry` 间接调用。
* **派发**：稠密 `pc` ⇒ `switch` 折成 jump table（§5.4）；`blockaddress`/`indirectbr` 仍为 0
  （`docs/perf-baseline.md` §2.4 的记录）。
* **取消**：每个站点 done 路读一次 `canceling` 字节（同一 cache line），成本已包含在 §5.3 的
  0.19 ns/层里。

---

## 6. 发现与处置建议

### 6.1 基线只量帧，低报每任务占用（建议先做）

症状：`frame-bytes-census.py` 报“均帧 15.7 B”，读者会把它当成每任务内存；实测“头＋帧”均值
**47.6 B**，二次幂类 **71.5 B**，glibc **60.8 B**。

建议：在 `@spawn` 解码处加一条诊断（例如 `head={d} frame={d} alloc={d} alloc_align={d}`），
让 census 能汇总“每任务请求字节 ＋ size-class 分布”；本档的 `work/tools/corpus-footprint.py`
可作为对照自检：同一批帧用“头＋帧＋类”重算一遍，两个读数应一致。
这是纯仪器/文档改动，不碰语义。

### 6.2 头 32→24 B（spec 决定；收益重算见 §10.4）

做法（**布局模拟**，不是已实现）：**只把 `alloc_align` 改 `u16`**（字节对齐；`A` 超过 32768 时
响亮拒绝，那是 u16 能表示的最大 2 的幂）。**不需要把 `canceling` 挪到 `state` 之前**：Zig 的
自动布局会重排字段，u16 单独就把 head 收到 24/16/32（§10.2 的 `u16-only` 与 `u16-move` 同尺寸；
`canceling` 前移只改声明索引/偏移，不改 size）。模拟布局（`head-layout-proposal.zig`）：

| 配置 | 现在 | 提案 |
|---|---|---|
| `void` / `{}` | 24 | **16** |
| `u32` / `{}` | 32 | **24** |
| `u64` / `{}` | 40 | **32** |
| `u32` / 8 B `ResumeArg` | 32 | 32（不减） |
| `u32` / 4 B `ctx` | 32 | 32（不减） |

* 语料折算：请求 47.6→39.6；二次幂 **71.5→53.6**（−25% 集中在 **502/999 个 ≤8 B 帧**，见 §10.4）；
  glibc 60.8→55.2（−9%）。
* drive 的 `alloc_align` 读取由 u32 变 u16（zero-extend），ALU **不增**；`Task.free` 同值回传。
* 代价：`TaskHead.resolve` 的 `alloc_align` 类型、`docs/z-spec.md` §1 §2 的字段表、
  `tests/task-head-layout.zig`（void 配置 24→16）都要改；`state`/`canceling` 的声明索引**不变**
  （不搬字段）。**这是 std↔pass 契约面的改动，属 spec 决定**，不落在本轮“语义不动”的范围里。
  若不做，应把“32 B 头是当前预算”写进基线，避免读者按 15.7 B 估容量。
* 现有读 `alloc_align` 的钉子（`tests/spawn-align-request.zig` 把它与 allocator 的字节对齐比较，
  `tests/frame-align-zero-sized-cross.zig` 比 64）在 u16 下仍成立：字段当 `usize` 用时自动扩展；
  1 KB 级帧的 `A` 也远在 32768 以内；64 KiB/2 MiB 对齐的帧内 buffer 是例外，见 §10.3。
* 风险点：`u16` 能表示的 2 的幂上限是 **32768**（不是 65535；65536 才是第一个失败的 2 的幂）。
  正常帧的 `A` 是 8/16/32/64，32768 足够；64 KiB/2 MiB 对齐的**帧内** buffer 会让每任务 ≥64 KiB/
  ≥2 MiB（实测 64 KiB 对齐的 u32 局部量 ⇒ `alloc_size=196608`，§10.3），应把这类 buffer 移出帧。
  需要一条**编译期**拒绝路径；若要求无上限，改用 u8 log2（§10.3）。
* `ctx` 的增长台阶并非完全不受影响：`ctx=4` 32→32（不省），`ctx=8` 40→32，`ctx=16` 48→40；
  `u32`＋8 B `ResumeArg` 32→32（§10.2）。

### 6.3 分配器口径：GPA/Debug 的数字不是协程开销（建议先做）

* 明确“任务密集/基准测试不要用 `GeneralPurposeAllocator` 的 Debug 配置”：实测 163 B/任务、
  26 µs/对（alloc+free）。分配器口径按线程模型拆（§10.5）：**单线程 c/glibc 或池**；
  **多线程每线程独立 loop** 用 smp 的 per-thread slab 或每线程 c；不要跨线程共享任务。
* **池化不是本仓/std 的职责**：`@spawn` 已经接受任意 `Allocator`，框架可以用 `std.heap` 的
  object pool 或自己的 size-class 池；33→64、1064→2048 的跳档由池自己决定，不需要新的编译器机制。
* 基准文档里凡引用 Debug 数字处标注“未优化”，避免把 7 ns 级当协程开销。

### 6.4 大帧 × 二次幂 size-class（文档化）

帧 1064 → 2048（smp），1.9×；对持有 1 KB 级 buffer 的任务，选分配器的收益大于任何帧版式优化。
建议在 `docs/z-guide.md` 的运行期注意与 `docs/perf-baseline.md` 的口径里各加一句，或由池分配器
按 64 B 粒度兜住。

### 6.5 `use_shape` 的保守面：同 run 的聚合局部量仍进帧（目标优化）

判据只承认 `load` / `dbg_var_ptr` / `dbg_var_val` / “目标为本地的 `store`”
（`work/zig-src/src/z_lower.zig` 的 `allocUseIsPlainAccess`）；`elem_ptr` / `struct_field_ptr` / 取址一律 `use_shape` ⇒ 整个聚合进帧
（`docs/discussions/2026-10-26-alloc-promotion-on-demand.md` §3 ⑦）。实测（都只在首个挂起前使用）：

| 形状 | frame locals | alloc_size | 二次幂类 |
|---|---|---|---|
| 标量 | 0（留栈） | 44 | 64 |
| 32 B struct（字段访问） | 32 | 80 | 128 |
| 1 KB buffer（下标访问） | 1024 | 1068 | **2048** |

语料里带 `use_shape` 降级行的用例共 90 帧，这些帧的 locals 合计 1442 B（均 16 B/帧；
这是上界，同帧可能还有别的降级原因），**语料里影响小，但新程序里的“临时大 buffer”会直接变成
每任务内存**——用户已确认这是典型情形，且现行 `stayOnStack` 规则**太保守、太死板**，要针对性
优化（§10.6）。目标：按 **segment 的局部活跃性**——派生指针的全部使用者都在同一 segment、且
从未发布（不进 call、不落内存）⇒ 留栈；跨挂起才进帧。z_lower 内部改动，不改 spec；先做
1 KB buffer 的探针/测试。优先级高于 head−8 的 8 B（对 buffer 重的程序），低于 6.1/6.6 的
仪器/钉子。短期 workaround：临时 buffer 放普通 `fn`、或从 arena 取、或帧内只放指针/slice。

### 6.6 头预算钉子只覆盖 `void` 配置（小项）

`tests/task-head-layout.zig` 钉的是 24 B（`Result=void`），而语料 94% 是 `u32`（32 B）。
建议用 `tests-probe/` 的多 root 探针矩阵（每个 root 一份 `ZTaskContext`）分别钉 24/32/40 与
`ctx` 增长台阶；否则头预算的 tripwire 抓不到主导形状的漂移（也抓不到 6.2 这类改动的实际效果）。

### 6.7 已核对、不建议动的项

* **帧版式重排**：地板 2.8 B/帧、可回收 0.6 B/帧（18.7% padding），实测否决；复跑同值，不应重开。
* **`alloc_align` vs 帧偏移**：存偏移与存对齐同为 4 B，派生式只多 `sub/or/GEP`；现状等价，换不来净收益。
* **`canceling` 前移**：u16 后 head 尺寸不变（§10.2），只改声明索引/偏移；不要为了“符合文档”
  去搬字段。
* **首驱入口**：`@spawn` 的首驱已被 LLVM 内联进 spawn 点，省 `switch(pc=0)` 的第二入口没有可测收益。
* **`canceling` 的站点检查**：一次字节读＋分支，已含在 0.19 ns/层内。
* **`state` 的 tag 存取**：本构建是 1 字节 load/store（`cmp byte ptr [...]`），无掩码开销。
* **头＋帧同块 vs 分开两次分配**：同块省一次 alloc、且让头与 `pc` 同线；分开只会更差。

---

## 7. 与现有活文档的核对与漂移

| 活文档 | 本轮核对 |
|---|---|
| `docs/perf-baseline.md` §2.2/§2.5 | 帧分解 15.7 B、padding 3.4、地板 2.8、可回收 0.6，**复跑同值**；但该档的索引仍写 993 帧，当前语料是 999 帧（**键名从 `locals` 改为 `body_slots`**，语义未变；旧 census 需要兼容解析，见 §10.7）。 |
| `docs/z-spec.md` §1 §3.1 “成本上界” | 结论仍成立（重排 ≤4%），本轮 999 帧复算一致。 |
| `docs/z-spec.md` §1 §2 头表 | `alloc_align: u32` 是 32 B 头的来源；改 `u16` 后是 24/16/32（§10.2），`canceling` 不需要前移；`tests/task-head-layout.zig` 只钉了 `void`，要补矩阵（§6.6）。 |
| `docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md` §2.1/§2.2 | “64 B `Result` ⇒ head 96”实测成立（8 字节对齐载荷）；`[64]u8` 是 88。 |
| `docs/discussions/2026-10-26-alloc-promotion-on-demand.md` §3 ⑦/§6 | `use_shape` 的判据与分布复跑一致；本档补了“按字节看”的可见例子。 |
| `docs/z-guide.md` §6 | 已有 refcount/free 的注意事项；**缺**“分配器选择”与“大载荷/大帧的 size-class”两句。 |
| `work/zig-src/lib/std/ztask.zig` 头注释 | “alignment 32 bits：永远碰不到上限”在 `u32` 下成立；若采纳 §10.2 的 `u16`，注释要改成 32768 上限/编译期拒绝（§10.3）。 |

---

## 8. 诚实边界

* **语料测得，不是证明**：999 帧的折算与所有运行期读数只覆盖当前语料与这台机器；跨语料/跨机器
  不可直接比较。
* **噪声**：WSL2 的 ±20–30%（同一二进制跨分钟可漂 10–20%）；文中给的是 best-of-N，不是统计学分布。
  尤其是“z vs 手写状态机”的比值：z 的驱动内联、对照的 drive 是 `noinline`，两者形状不同，
  比值只能读作“同一量级”，不能读成精确开销。
* **配对读数的边界**：`bench-resume` 的配对是 z 先跑、状态机后跑；同轮内频率也会小幅变化。
  绝对 z 成本的重复性（1.1–1.2 ns）好于比值的重复性。
* **折算误差**：§2.3 的“头”按 `Result` 类型推导；`head_for` 对 `anyerror!u32`/`?u32`/`[64]u8`/
  ctx 会低估，误差不是 ±2 B 能覆盖的。§6.1 的实际头诊断优先（§10.7）。
* **RSS 粒度**：页级、含分配器元数据与页打包；`/proc/self/statm` 不含未触碰页的细账。
* **头偏移不是 ABI**：§3.1 的偏移是本构建的自动布局读数；`docs/z-spec.md` 明确用户不得依赖偏移，
  只有字段的**声明索引**是 pass 的契约。
* **未测**：二进制尺寸、跨线程驱动、NUMA/PMU 计数、`@cancel` 的时延分布、DebugAllocator 之外的
  自定义分配器。**目标口径**是每线程独立 loop、无窃取（§10.1），false sharing 不适用；
  跨线程迁移仍不测。
* **C++ 对照是 `sizeof`**，不是运行期对比；有栈协程的 8–64 KB 是参考区间，未在本仓实测。
* **Debug 读数不代表 Release**：Debug 的 ≈7.2–7.6 ns 与 26 µs alloc 是未优化 + safety + 栈回溯的合成，
  不能拿来评价协程设计。

---

## 9. 建议顺序与归属

1. **观测/文档（无需 spec 决定）**：6.1 的每任务字节仪器；6.3 的分配器口径与池化建议；
   6.4/6.5 的指南补句；6.6 的头预算钉子。落到 `docs/perf-baseline.md` / `docs/z-guide.md` /
   `tests-probe/` 即可。
2. **spec 决定（用户）**：6.2 的头 −8 B。它是本档唯一能再动“每任务真实占用”两位数的改动，
   但会改 `docs/z-spec.md` §1 §2 的字段表与 std↔pass 契约面，必须先裁定再动手。
3. **不改**：6.7 列出的项（帧重排、偏移 vs 对齐、首驱入口、canceling 检查）都已实测无净收益或
   已由 LLVM 内联覆盖；不要为了“看起来更优”重开。

本轮**没有**任何源码改动；探针与单入口已入库（`tests-probe/coroutine-cost/`、`work/tools/`），
复现命令与读数见 §2.2/§2.4。

> **2026-10-28 追加**：目标口径、u16-only、u16 上限与大 buffer 的最终顺序见 **§10.8**；
> 本节 1–3 的顺序被 §10.8 取代。

---

## 10. 目标口径复核与结论（2026-10-28 追加）

本节记录落档后的复核与用户裁定。它**修正** §1 第 3 条、§6.2、§6.3、§6.5、§7、§8 的若干表述；
与前文冲突时以本节为准。

### 10.1 目标：单线程事件循环，每线程独立任务

* 主线是**单线程 event loop**；允许每个线程有自己的循环和任务，**不做 work stealing、任务不跨线程**。
  因此此前关于 head−8 的 **false sharing 反对理由撤回**：同一 64 B 行上的两个 32 B 任务只被本线程访问，
  不会出现两核互相弹行；§3.4 的“一任务一线”不再是硬约束，head−8 的 32 B 类可以放心用。
* 分配器口径按线程模型拆开（§10.5）：单线程用 c/glibc 或池；多线程每线程独立 loop 用 smp 的
  per-thread slab 或每线程 c；不跨线程共享任务。
* **池化不是本仓/std 的职责**：`@spawn` 已经接受任意 `Allocator`，框架可以用 `std.heap` 的
  object pool 或自己的 size-class 池；本文只留“框架可做”的备注，不再建议 std 新增 task 池。

### 10.2 头 −8 B：u16 单独就够，canceling 前移不必要

* `head-layout-proposal.zig` 现在并列三种写法（与 `@Task()` 同字段顺序的普通 struct）：
  - `u16-only`：只把 `alloc_align` 改 `u16`，`canceling` 仍在 `state` 之后；
  - `u16-move`：再把 `canceling` 挪到 `state` 之前；
  - `proposal`：`alloc_size`/`alloc_align`/`canceling`/`state` 的重排写法。
  实测三者 **void 16 / u32 24 / u64 32 / u32+8 B RA 32**，完全同尺寸；u32 的偏移（u16-only）：
  `entry=0, alloc_size=8, state=12, alloc_align=20, canceling=22`，head 24。
* 原因：Zig 的自动布局会重排字段；`u32` 头的 10 B padding 被 `u16` 腾出的空间和 1 B 的
  `canceling` 填掉，`canceling` 在源码里声明在 `state` 前后都不影响 **size**（只影响它在
  void 配置里的偏移，14/15 对调）。
* 因此 §1 第 3 条/§6.2 的“把 canceling 挪到 state 之前”改为**可选、对尺寸无影响**；最小改动是
  **只改 `alloc_align: u16`**。`TaskHead.resolve` 只需改 `alloc_align` 的期望类型；
  `state`/`canceling` 的声明索引不变。spec §1/§2 字段表、`tests/task-head-layout.zig`、
  stage3 指纹仍要跟，但比“搬字段”少一圈。
* 例外（必须写进表）：`ctx=4` 32→**32**（不省；4 B 正好吃掉空洞），`ctx=8` 40→32，
  `ctx=16` 48→40；`u32`＋8 B `ResumeArg` 32→32；`A≥16` 的 13 帧被 `alignForward` 吃掉，
  实际请求按对齐修正后是 47.73→39.81（与 47.59→39.59 差约 0.2 B）。

### 10.3 u16 的上限：32768，不是 65535；65536 才是第一个失败值

* `alloc_align` 是 `A = max(@alignOf(@Task()), @alignOf(frame))`，**一定是 2 的幂**；
  `u16` 能表示的最大 2 的幂是 **32768**。65535 本身不是合法对齐值，所以“达到 65535”这个问法
  应改成“达到 65536”：**65536 是第一个装不进 u16 的 2 的幂**。
* 达到 65536 的条件：`z_fn` 的某个局部量/字段类型显式 `align(65536)`（或更大），frame_align
  被抬到 65536。实测 `head-align-cap.zig`（`smp_allocator`，`Result=u32`，局部量
  `struct { x: u32 align(65536) }`）：
  `head=32 alloc_align=65536 alloc_size=196608 frame_off=65536 frame=131072`
  ⇒ 一个 64 KiB 对齐的 u32 让**每任务 192 KiB**（3×64 KiB），其中帧 128 KiB。
  这不是“多 8 B”的问题，而是**帧内大对齐 buffer 本身**的代价；`u16` 在这里只是拒绝一个
  已经很不划算的布局。
* 正常程序的对齐：1/2/4/8/16/32/64（标量、SIMD、cache line）、4096（页）；32768/65536 极少；
  2 MiB/1 GiB hugepage 若放进帧更贵（每任务 ≥2 MiB），通常应把 buffer 放帧外，帧内只放
  指针/slice（16 B），此时 `A` 回到 8/16，u16 完全够。
* 方案：
  - **u16 字节 + spawn 处编译期 `@compileError`**（`A > 32768`）：语义不变，热路径零成本；
    `A` 在 `@spawn` 点是 comptime 已知，拒绝可以发生在 lowering，而不是运行期 `@intCast` 陷阱。
  - **u8 log2**：同样 16/24/32，无实际上限（`A` 到 2^63 级）；代价是每次 resume/free 多一条
    `1 << log2` 的 `shl`；字段语义从“字节”变“log2”，`spawn-align-request` 等测试要解码。
  - **u32 + cancel 高位**：不省 void 的 8 B，且每次读 `canceling`/`alloc_align` 多一条 `and`；
    不推荐。
* 建议：本目标（单线程、无窃取、帧内通常 ≤64 B 对齐）选 **u16 字节 + 编译期拒绝**；若框架确实
  需要 64 KiB/2 MiB 对齐的**帧内** buffer，选 **u8 log2**，或先把该 buffer 移出帧（与 §10.6
  的 `use_shape` 一起解决）。

### 10.4 头 −8 B 的收益重算（单线程目标）

* 语料 999 帧：**502 帧 64→32**、27 帧 128→64、1 帧 256→128，其余 469 帧不变；smp 71.5→53.6，
  glibc 60.8→55.2。−25% 的真实含义是“502 个 ≤8 B 帧的 minimal 任务掉一个类”，不是每任务都省 25%。
* 分配器对比：c/glibc 现状 **60.8 B** 已经优于 smp 现状 **71.5 B**；head−8 后 c **55.2 B**、
  smp **53.6 B**。单线程主线优先 c/glibc，head−8 的边际是 **5.4 B/任务（−9%）**；只有 smp 才是
  **17.9 B（−25%）**。
* false sharing 撤回（§10.1）：32 B 类两条任务同线只被本线程访问；head−8 可以按内存收益算，
  不需要再为 cache line 隔离保留 64 B 类。
* 结论：head−8 值得做，但在单线程 c/glibc 上要按 **5.4 B** 而不是 25% 评估 spec 成本；
  若最终用 smp，则 17.9 B。

### 10.5 分配器：单线程 c/glibc，多线程每线程独立

| 分配器 | RSS minimal/medium/big | 生命周期 z / 裸 alloc |
|---|---|---|
| libc（c） | 47 / 64 / 1071 | 9 / 8 ns |
| smp | 64 / 64 / 2048 | 25 / 23 ns |
| GPA-RF | 64 / 64 / 2114 | 10,517 / 10,239 ns |
| GPA-Debug | 163 / 163 / 2148 | 25,746 / 26,655 ns |

* 单线程：c/glibc 在内存和生命周期上都优于 smp；§6.3 的“推荐 smp_allocator”改为条件式。
* 多线程（每线程独立 loop、任务不跨线程）：smp 的 per-thread slab 或每线程 c/池，避免全局 malloc
  争用；不要跨线程共享任务。
* 池化：不是本仓/std 的职责；框架可以用 `std.heap` 的 object pool 或自己的 size-class 池
  （33→64、1064→2048 的跳档由池自己决定）；`spawn_alloc` 的 raw 接口不需要改。
* GPA-Debug 的 163 B/26 µs 只作为“测量工具”记录，不能拿来评价协程。

### 10.6 栈上大 buffer：确定为目标优化（不是可选项）

* 1 KB buffer（`promotion-tier-buffer.zig`）：frame locals 1024、alloc_size 1068、smp 2048；
  它只在首个挂起前使用，却因 `elem_ptr` 被整块提升。这是真实程序里**比 head−8 更大**的每任务
  内存项（head−8 对它是 0）。
* 现状判据 `allocUseIsPlainAccess` 只认 `load`/`dbg_var_ptr`/`dbg_var_val`/目标为本地的 `store`；
  `elem_ptr`/`struct_field_ptr`/取址一律 `use_shape`。
* 目标优化：按 **segment 的局部活跃性**——聚合的所有使用都在首个可能挂起之前、且从未发布
  （不进 call、不落内存）⇒ 留栈；跨挂起才进帧。z_lower 内部改动，不改 spec；先做探针/测试：
  1 KB buffer 的 `frame bytes` 应为 0；跨挂起版本仍应进帧；`alloc_size`/RSS 对照。
* 短期 workaround（`z-guide`）：临时 buffer 放普通 `fn`、从 arena 取，或帧内只放指针/slice。
* 优先级：高于 head−8 的 8 B（对 buffer 重的程序），低于 §6.1/§6.6 的仪器/钉子。

### 10.7 其他复核

* **旧 census 键名**：`run-tests-1027-233019` 的日志是 `locals=`（旧编译器）；当前
  `frame-bytes-census.py`/`corpus-footprint.py` 只认 `body_slots=`（槽位角色重命名之后）。
  两个脚本已改为兼容 `(?:body_slots|locals)`；§7 的“脚本口径未变”修正为“键名改了，语义未变”。
* **`head_for` 是启发式**：只按 `Result` 估头；`anyerror!u32`/`?u32`/`[64]u8`/`Pair`/12 个带
  ctx 的用例会低估；本次旧 census 还有 8 个测试名在 `tests/` 里找不到。§6.1 的 spawn 诊断
  （head/frame/alloc/align）优先；之后用实际头重算，不要继续把 47.6/53.6 当成精确值。
* `perf-baseline.md` §2.0 索引 993→999；`tests/task-head-layout.zig` 只钉 `void` 24，
  补 `u32`/`u64`/`ctx` 矩阵（§6.6）。
* `head-align-cap.zig` 入库；它把“64 KiB 帧内对齐 = 192 KiB/任务”固定成可复跑的读数。

### 10.8 顺序与结论

1. **先做无 spec**：§6.1 仪器；§10.7 的 parser/`head_for`/`perf-baseline`；§6.6 的钉子；
   §10.5 的分配器口径；§10.6 的 1 KB buffer 探针与 segment 活跃性。
2. **spec**：§10.2 的 **u16-only**（不要搬 `canceling`）；§10.3 的 cap 选择（u16+编译期拒绝，
   或 u8 log2）；§10.4 的收益按 **5.4 B（c）/ 17.9 B（smp）** 算；false sharing 已撤回。
3. **不做**：§6.7 的帧重排/偏移/首驱/cancel 检查/state tag/同块；§10.2 的 `canceling` 前移
   （对尺寸无影响，只改声明索引）。
4. 目标单线程：head−8 值得做，但**先做分配器与大 buffer**；池化不是本仓职责，框架自便。
