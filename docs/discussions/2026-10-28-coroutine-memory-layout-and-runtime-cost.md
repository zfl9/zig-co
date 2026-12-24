# 协程内存布局与运行期开销

> 性质：**参考记录，不作判据**。可执行的结论都有主：口径归 `perf-baseline.md`，决定归承载它的文档
> （“不做”的方向归 `closed-issues.md`），用户可读的运行期注意归 `z-guide.md`（逐条对应见 §6、§7）。探针在
> `tests-probe/coroutine-cost/`，单入口 `work/run-coroutine-cost.sh`，语料级折算在
> `work/instruments/`。测量不改编译器源码。
>
> **基线**：编译器指纹 `1853d5ab`（`build/stage3/.source-stamp`），语料 633 例。
>
> **后续变化**：局部地址放置已由 `PointerFlow.Flow` 取代旧的发布判据（2026-11-07）；本文引用的
> `address_escape` 保守面与帧字节是 `1853d5ab` 的读数，当前水线见 `perf-baseline.md` §2.19。
> **2026-12-06 复测**（指纹 `36f10d75`，i7-12700H ＋ WSL2）：§3–§5 的帧与墙钟读数仍是旧水线；
> 本轮同一批仪器与 ReleaseFast/Small 全量矩阵的新读数在 `perf-baseline.md` §2.62。发布档当前
> 不满足出厂条件：三条 `-fstrip` ＋ safety-off 批量根的形状错配进入 `tests-bug/`，判词见
> `open-issues.md` §1；§6.7 的“不建议动”清单本身未被这轮数据推翻。
>
> **环境**（墙钟与 RSS 跨机器不可比，按批记）：
> * **语料级**（帧字节、头尺寸、放置、每任务请求字节）：由编译器决定，与机器无关；语料运行是 Debug。
> * **运行期**（resume/lifecycle 墙钟、RSS）：**i5-12400 ＋ Arch（VMware 虚拟机）**，2026-11-05。
> * 另一台机器（**i7-12700H ＋ WSL2 Ubuntu 24.04**）上同一设计量到 1.10–1.19 ns/resume；与本文
>   1.30 ns 的差是机器与虚拟化，不是设计差异。绝对值只在本机同一批读数内可比。

---

## 1. 结论

1. **运行期机制接近“免费”**：ReleaseFast 同进程配对 **1.30 ns/resume**（手写 `noinline` 状态机
   1.76 ns）；ReleaseSafe 1.29 ns；Debug 7.44 ns 是未优化 ＋ safety 的合成。一次完整任务生命周期
   （`@spawn` 首驱 ＋ resume 到终态 ＋ `Task.free`）在 libc 下 **7 ns**，同尺寸裸 `alloc/free` 6 ns。
2. **内存的大头不是帧，而是“头 ＋ 分配器 size-class”**：语料均帧 **14.9 B**，但“头＋帧”请求字节均值
   **46.76 B**，二次幂类 **70.83 B**、glibc **60.04 B**。只统计帧会低报每任务真实占用约 3–4.5 倍。
3. **头 32→24 B**：只把 `alloc_align` 收窄到 `u16`（`canceling` 不需要前移）即可得 `void` 16 /
   `u32` 24 / `u64` 32；语料折算二次幂 **70.83 → 52.33（−18.5 B）**、glibc **60.04 → 54.64（−5.4 B）**。
   收益集中在 minimal 任务掉一个类。这是 spec 决定；u16 已落地，规则见 `z-spec.md` §2，读数见
   `perf-baseline.md` §2.18。
4. **大 `Result`/`ResumeArg` 按 size-class 直接翻倍**：64 B 载荷让头 32 → **96**，任务从 64 类跳到
   128 类；每个任务都付，哪怕它永远不 `done`。设计上是有意内联（`state.done` / `state.resuming`），
   代价应写进使用指南（小 `Result`、胖载荷用指针/box）。
5. **`address_escape` 的保守面（`1853d5ab` 旧读数，已被 2026-11-07 的 `PointerFlow.Flow` 取代）**：
   当时判据只把 `load` 与“目标为本地的 `store`”算普通访问，任何下标/字段/取址都把整个聚合
   钉进帧。实测只在首个挂起前用的 1 KB buffer 仍进帧（`alloc_size=1068`，二次幂类 2048 B/任务）。
   语料里影响小（locals 进帧 556/964），但新程序里的“临时大 buffer”会直接变成每任务内存。
   这些是旧水线，不是当前行为；现行判据见 `z-spec.md` §3.1。
6. **Debug 构建与 `GeneralPurposeAllocator` 的 Debug 配置会严重误导观感**：`@resume` 7.44 ns（RF 1.30）；
   GPA-Debug 每任务 **163 B**、生命周期 **21.9 µs/任务**（栈回溯 ＋ safety 元数据）。这些是分配器的成本，
   不是协程的成本。分配器选择见 `z-guide.md` §6。
7. **帧版式不需要重做**：语料 padding 3.3 B/帧，重排收益上界由 `perf-baseline.md` §2.5 的读数给出
   （≤4%）。一次 resume 的内存操作约“4 load ＋ 3 store ＋ 1 间接调用”，没有结构性的浪费可挖。
   优化应投向头与分配器，而不是帧。
8. **派发与内联的形状**：入口是 `load pc` ＋ dense `switch`，`zcall` 与 `@spawn` 首驱都是直接调用，
   同 module 内可被 LLVM 内联；`zfn` 里含挂起的循环会让 header 不支配 latch，是另一本账
   （`closed-issues.md` 的「含挂起点的 zfn 循环改单入口」）。

## 2. 口径与方法

### 2.1 目标口径

* **单线程事件循环**是主线；允许每个线程有自己的循环和任务，**不做 work stealing、任务不跨线程**
  （用户裁定 2026-10-28）。因此同一 64 B 行上的两个任务只被本线程访问，cache line 隔离不是硬约束。
* 分配器按线程模型拆：单线程用 libc 或池；多线程每线程独立 loop 用 `smp_allocator` 的 per-thread slab
  或每线程 libc/池；不跨线程共享任务。**池化不是本仓/std 的职责**：`@spawn` 接受任意 `Allocator`。
* 构建档：`Debug` / `ReleaseSafe` / `ReleaseFast` / `ReleaseSmall`，表中注明。计时用 `std.time.Timer`，
  best-of-N 取最小值；单次 2M–5M 次 resume，把计时器开销摊到 <1%。内存用 `/proc/self/statm` 的 RSS
  差值，每轮新进程、先触碰句柄数组再取 before。

### 2.2 探针清单

下表路径省略 `tests-probe/coroutine-cost/` 前缀；`work/` 与 `work/` 行另行注明。“读数节”
指本文的节号。

| 探针/脚本 | 量什么 | 读数节 |
|---|---|---|
| `bench-resume.zig` | 单任务 N 次 yield/resume，对手写 `switch` 状态机（同工作量、`noinline` 驱动）；`z` / `native` / `pair`（同进程配对） | §5.1, §5.2 |
| `bench-late-param.zig` | 迟读形参：`late_value` 只在最终块读，`rounds` 驱动循环；量序言每次 drive 的形参 load | §5.8 |
| `bench-spawn.zig` | `spawn→首驱→resume 到终态→free` vs 同尺寸裸 `alloc/free`；分配器 c/smp/GPA，参数 `count mode kind` | §5.6 |
| `bench-round-robin.zig` | 任务轮转驱动（工作集效应） | §3.4, §5.5 |
| `bench-wide-dispatch.zig` | 64 个顺序挂起点的派发（jump table）vs 64 case 手写状态机 | §5.4 |
| `chain-depth-{1,2,4,8,16}.zig` | `zcall` 链深对单次 resume 的影响 | §5.3 |
| `mem-shapes.zig` | `/proc` RSS/任务，三种帧形状 × c/smp/GPA，参数 `count kind shape` | §4.1 |
| `task-sizes.zig` | 头尺寸/字段偏移；三种形状的 `alloc_size`/`alloc_align` | §3.1, §3.3 |
| `head-result-{void,u32,u64,array,resume-arg,big-payload}.zig` / `head-offsets.zig` | 头尺寸随 `Result`/`ResumeArg` 的台阶；主流配置的字段偏移 | §3.1 |
| `head-ctx-growth.zig` | `ctx` 0–32 B 的头增长台阶 | §4.3 |
| `head-layout-proposal.zig` | `alloc_align: u16` 的布局模拟（普通 struct，非真 `@Task()`；`u16-only`/`u16-move`/重排三种写法） | §6.2 |
| `head-align-cap.zig` | 64 KiB 对齐局部量的头/`alloc_align`/`alloc_size`；`u16` 的上限阈值 | §6.2 |
| `local-placement-buffer.zig` / `local-placement-aggregates.zig` | 同 segment vs 跨挂起的标量/结构体/数组/buffer | §6.5 |
| `spawn-arg-copy.zig` | 1 KB 参数是否经临时副本；顺带确认头的真实偏移 | §3.3, §5.7 |
| `cpp/ztask-size.cpp` / `cpp/ztask-nest.cpp` | C++ 原型 `~/ztask` 的 `sizeof` 与嵌套台阶（外部树，缺省跳过） | §3.5, §3.4 |
| `work/run-coroutine-cost.sh` | 单入口：按每行的优化档 / `-lc` / 参数构建并运行上述探针；`--slow` 追加 GPA/Debug 行 | — |
| `work/instruments/frame-bytes.py` | 全量语料帧分解（与编译器日志同源） | §3.2 |
| `work/instruments/corpus-footprint.py` | 把帧普查折算成“头＋帧＋size-class”的每任务均值 | §2.3, §4.2 |
| `work/instruments/loop-census.py` | 逐 lowered zfn 的 CFG 环与 natural loop 分类 | `closed-issues.md` 的「含挂起点的 zfn 循环改单入口」 |

### 2.3 语料级“每任务占用”的折算算法与误差

帧普查只给帧字节，不含头，也不含 size-class 取整。折算步骤（`corpus-footprint.py`）：

1. 从运行目录的 `frame-bytes:` 行取每帧 `total`；
2. 按每个用例的 `ZContext.Result` 折算头大小：`void`/`error…!void`/≤2 B 载荷（`u8`/`u16`/`bool`）→24；
   4–8 B 的 4 字节对齐载荷（`u32`/`i32`/`?u32`/`error…!u32`/8 B struct）→32；8 字节对齐载荷
   （`u64`/`i64`/`usize`/`f64`/指针）→40；16 B 载荷（切片）→48；`ctx` 非空的用例忽略（11 例）；
3. 每帧请求字节 = 头 ＋ 帧；对齐浪费（`alignForward(head, A) - head`，`A` 以 4/8 为主）在噪声以下，折算不含；
4. 类大小：二次幂（`smp_allocator` / `DebugAllocator`，代码是 `1 << class`）与 glibc
   （`max(32, align16(请求+8))`，实测 33→48、48→64、1064→1072 吻合）；
5. 对全部帧取均值。

误差来源：`head_for` 是启发式（`anyerror!u32`/`?u32`/`[64]u8` 等形状会低估）、`ctx` 非空的用例被忽略、
`Result` 为结构体时的实际大小。折算均值的误差约 ±2 B；要精确值应改用 `@spawn` 处的头诊断，而不是继续
把折算值当精确值。

### 2.4 复现

```bash
# 运行期/内存探针：单入口（--slow 追加 GPA/Debug 行；关键字可过滤）
./work/run-coroutine-cost.sh
./work/run-coroutine-cost.sh --slow
./work/run-coroutine-cost.sh bench-resume chain-depth

# 语料级帧分解与每任务占用（同一份日志）
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
python3 work/instruments/frame-bytes.py        # 默认取最新 work/log/run-tests-*
python3 work/instruments/corpus-footprint.py

# 需要优化后 IR / 汇编时（取证例外，见 conventions §2.2）
./zig build-exe tests-probe/coroutine-cost/chain-depth-4.zig -OReleaseFast \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/chain4.opt.ll -fno-emit-bin
```

## 3. 内存布局

### 3.1 Task 头

`@Task()` 是普通 Zig struct，物理偏移由自动布局决定（**不是 ABI**；`docs/z-spec.md` §1 §2 明确
“索引 ≠ 内存偏移”）。主流配置（`Result=u32`、`ResumeArg=struct{}`）的实测布局：

| 字段 | 偏移 | 大小 | 说明 |
|---|---|---|---|
| `entry` | 0 | 8 | drive 每次 load 一次 |
| `alloc_align` | 8 | 4 | drive 用于派生帧偏移；free 逐位回传 |
| `alloc_size` | 12 | 4 | free 用 |
| `state` | 16 | 8 | payload 4 B ＋ tag 1 B ＋ 3 B padding（tag 落在 +20） |
| `canceling` | 24 | 1 | `@cancel` 写、有可观察尾巴的 `zcall` 调用点 done 路读 |
| `ctx` | 24 | 0 | **零尺寸**上下文落在 padding 里；非零时按 8 B 台阶增长 |
| 尾部 padding | 25 | 7 | 头 32 B 的余量 |

头尺寸随载荷（实测）：

| `Result` / `ResumeArg` | 头大小 | 语料中的帧数 |
|---|---|---|
| `void` / `{}` | **24** | 42 |
| `u32` / `{}` | **32** | **1,026** |
| `u64` / `{}` | **40** | 20 |
| `[]u32` / `{}` | **48** | 3 |
| `u32` / 8 B struct | 32 | — |
| `[64]u8` / `{}`（align 1） | 88 | — |
| 64 B struct / 64 B struct（align 8） | 96 | — |

即：32 B 头里有 **10 B 是 padding**（union 内 3 B ＋ 尾部 7 B）；1,026/1,091（94%）的语料帧落在
32 B 头这一档。`Result`/`ResumeArg` 是 `state` 的 payload，直接进头预算：64 B 的 8 字节对齐载荷 ⇒ 头 96
（`state` 72 B），`[64]u8`（align 1）⇒ 88。

### 3.2 帧

`docs/z-spec.md` §1 §3.1 的版式不变式：`pc` 恒 field 0、`params → locals → spills → child` 组秩递增、
每槽按自身自然对齐声明、`pc` 位宽自适应。全量普查（1,091 帧）：

| 组 | 字节 | 每帧 | 份额 |
|---|---|---|---|
| `pc` | 1,092 | 1.0 | 8.6% |
| `params` | 3,468 | 3.2 | 27.4% |
| `locals` | 3,801 | 3.5 | 30.0% |
| `spills` | 1,292 | 1.2 | 10.2% |
| `child` | 3,015 | 2.8 | 23.8% |
| 组和 | 12,668 | 11.6 | — |
| padding | 3,567 | 3.3 | — |
| **合计（均帧）** | — | **14.9** | — |

* **padding 地板/可回收**：`perf-baseline.md` §2.5 的读数给出重排上界 ≤4%（2.8 B/帧地板、0.6 B/帧可
  回收），本语料 padding 3.3 B/帧与之一致 ⇒ **不建议重开帧版式**。
* 按需提升（本语料）：locals 候选 964、进帧 556（**57.7%**）、留栈/直投 408（42.3%）；spills 候选
  8,647、进帧 211（**2.4%**）、留寄存器 8,436（97.6%）。槽位复用上界 946 B（1.80 B per body），
  81.6% 的 body 只有 0–1 个 local 槽 ⇒ 共享无意义。
* 最大帧：`frame-align-child-mixed`（child 主导）、`manyarg-64-cross`、`bigstruct-param-cross`
  （`params` 主导，ABI 传参不可动）。

### 3.3 一次分配、对齐与释放

* 每次 `@spawn` **恰好一次分配**：`alloc_size = alignForward(@sizeOf(@Task()), A) + frame_size`，
  `A = max(@alignOf(@Task()), frame_align(f))`；帧基址 = `alignForward(head, A)`。帧内槽位地址因此天然
  对齐；`alloc_align` 与 `alloc_size` 都存在头里，`Task.free` 逐位回传（`z-spec.md` §1 §2）。
* **对齐浪费**：帧基址是 `alignForward(head, A)`，语料的 `A` 以 4 与 8 为主，对齐浪费在噪声以下；
  §2.3 的折算不含这一项（`corpus-footprint.py` 只加头与 size-class）。
* `@spawn` 的参数按帧内 params 槽**逐字段落位**；优化后 IR 里看不到中间聚合副本（`store i8 9,
  ptr <task+33>` 直接写帧），1 KB 参数也一样（`spawn-arg-copy`：`alloc_size=1064`，没有 2 KB 峰值）。

### 3.4 嵌套、cache line 与工作集

* **child 单槽**（`CallSites.build` 汇总 `child_slot_summary`，内部 `collectChildSlotSummary` 按 `abiSize` 取最大，对齐另取 max）⇒ 顺序 `zcall` 只付“最大子帧”，
  不是求和。
* **嵌套成本**：`stress-deep-chain` 的 12 层链帧依次 1,1,2,3,…,13 B ⇒ **每层约 +1 B**（`pc` 的 u8
  宽度）。对照 C++ 原型（`z_fields` 每层带 8 B 的清理槽 ＋ 4 B 的 resume point）：
  1–5 层 4/16/32/48/64 B ⇒ **+16 B/层**。
* **cache line**：头 ≤ 56 B 且 `A ≤ 8` 时 `alignForward(head, A) < 64`，`pc` 与头在第一条线上；均值
  46.76 B 的请求在 64 B 类（`smp_allocator` 的 `slotSize = 1 << (class + 3)`，64 B 槽按 64 B 对齐）
  下整个任务占一条线。glibc 的 48 B chunk 是 16 B 对齐，理论上约一半会跨线；运行期信号在噪声内，
  未单独定量。
* **工作集**：轮转驱动 100/1k/10k/100k 个任务，单次 resume **2.81/2.98/2.89/3.91 ns** ⇒ 100k 任务
  （约 7 MB 任务区 ＋ 句柄数组）比一级 cache 热态贵约 1 ns。“头＋帧同块”的局部性收益是实测的。

### 3.5 对照：C++ 原型与有栈协程

| 方案 | 每任务固定开销 | 每嵌套层 |
|---|---|---|
| 本设计（`Result=u32`，空 ctx） | 头 **32 B** ＋ 帧 | **≈1 B** |
| 本设计（＋16 B 用户 ctx） | ≈48 B ＋ 帧 | ≈1 B |
| C++ `z_Task`（实测 `sizeof`） | base **80 B**（vptr 8＋waiter 24＋timer 32＋计数/flags/event 8＋event_ctx 8）；含 16 B body 的 root **128 B** | **16 B** |
| 有栈协程（ucontext/fiber） | 8–64 KB 栈 ＋ 控制块（参考值，未在本仓实测） | — |

注意：C++ 的 80 B 里内建了 waiter/timer（反应堆集成），本设计把这部分留给用户 `ctx`；即便用户放
16–24 B 的 fd/timer 指针进 `ctx`，本设计仍只有 C++ 原型的一半左右。

## 4. 每任务内存开销

### 4.1 RSS/任务

`/proc/self/statm` 差值，200k 任务同时存活（全部 `.yielded`），每轮新进程：

| 形状（请求字节） | libc | `smp_allocator` | GPA-ReleaseFast | GPA-Debug |
|---|---|---|---|---|
| minimal：头 32＋帧 1 = **33** | **48** | **64** | 64 | **163** |
| medium：头 32＋帧 16 = **48** | **64** | **64** | 64 | 163 |
| big：头 32＋帧 1032 = **1064** | **1072** | **2048** | 2114 | 2148 |

读法：

* 框架自身只占“头＋帧”；**二次幂 size-class 把 33 抬到 64、把 1064 抬到 2048**，这是设计外但真实
  发生的 1.3–1.9×（`smp_allocator` 与 `DebugAllocator` 都是 `1 << class`；glibc 的 chunk 规则更细）。
* `DebugAllocator` 在 Debug 下每任务 **163 B**：64 B 类 ＋ ≈100 B 的 safety/栈回溯元数据（每槽 6 帧
  回溯 48 B ＋ bucket 头/位图/对齐表），是框架自身 33 B 的 ~5 倍。
* RSS 是页级读数（含分配器元数据与页打包），±1 B 的差是页对齐差，不是分配器行为差异。

### 4.2 语料级每任务占用

按 §2.3 的折算，1,091 帧逐帧取类大小：

| 口径 | 请求字节 | 二次幂类均值 | glibc chunk 均值 |
|---|---|---|---|
| 现状（头 24/32/40/48） | **46.76** | **70.83** | **60.04** |
| 头 −8 B（16/24/32/40） | 38.76 | **52.33（−18.5 B）** | **54.64（−5.4 B）** |

* 头分布：32 B → 1,026 帧、24 B → 42、40 B → 20、48 B → 3。
* 每任务请求 ≤16 B 的帧占多数 ⇒ 对多数任务，“头”就是任务的全部内容；32 B 头把它们推进 64 B 类，
  缩到 24 B 后一半以上落回 32 B 类，这是二次幂 −26% 的来源。
* 结论：**均帧 14.9 B 不是每任务成本**；引用时必须写“头＋帧＋分配器类”。同一批读数在
  `perf-baseline.md` §2.14。

### 4.3 头增长台阶

`ctx`（实测 `u8` 字段，`Result=u32`、空 `ResumeArg`）：

| ctx 大小 | 0–4 B | 8–12 B | 16 B | 24 B | 32 B |
|---|---|---|---|---|---|
| 头 | 32 | 40 | 48 | 56 | 64 |

**头每涨 8 B，在 33–64 的边界上就可能把任务从一个 size-class 推到下一个**（实测：头 32＋帧 32 = 64
是 64 类；头 40＋帧 32 = 72 是 128 类）。`Result`/`ResumeArg` 的台阶见 §3.1。

### 4.4 分配器 size-class：二次幂与 glibc

* 二次幂：`smp_allocator` 的 `slotSize(class) = 1 << (class + 3)`、`DebugAllocator` 的
  `size_class_index = max(bitSize(len-1), align)` ⇒ 33→64、48→64、1064→2048。
* glibc：`max(32, align16(request+8))` ⇒ 33→48、48→64、1064→1072。
* 因此在**同一份帧/头**下，“换分配器”对内存的幅度与“改头”同量级；对持有 1 KB 级 buffer 的任务，
  分配器选择的收益大于任何帧版式优化。

## 5. 运行期开销

### 5.1 单次 resume

单任务、5M 次 resume。为消掉跨进程的频率漂移，这里给**同进程配对**读数：同一进程里 z 与手写状态机各测
5 次取最小值：

| 构建 | z（ns/resume） | 手写状态机（`noinline` drive） | 备注 |
|---|---|---|---|
| ReleaseFast | **1.299** | 1.760 | z 的 `@resume` 内联展开，只付一次擦除签名的入口调用 |
| ReleaseSafe | 1.293 | 1.029 | 有 `.yielded` 守卫；panic 路径在冷端 |
| Debug | **7.439** | 2.387 | 未优化 ＋ safety，**不要用它测吞吐** |

口径警告：

* 两边“驱动形状”不同（z 内联展开，对照是 `noinline` 的 drive），所以**比值不是“框架额外开销”的精确
  值**；可稳定复现的是 z 的绝对成本量级（本机 ~1.3 ns）与 Debug 的 5–6× 差距。
* 同一二进制的单模式重复运行会在 ±10–20% 内漂（虚拟机频率/热状态）；配对读数才可比，跨机读数不可比。
* 结论：协程驱动（门卫 ＋ tag/payload 写 ＋ 帧基址派生 ＋ 入口间接调用 ＋ `pc` 派发）在优化构建里是
  **1 ns 量级**的固定成本；Debug 的差距来自未优化代码与安全检查，不是设计缺陷。

### 5.2 每次 resume 的 IR / 内存操作

以 `bench-resume` 的优化后 IR 为例（`Result=u64`、`ResumeArg={ev:u32}`、帧 32 B）：

* drive：`load state.tag`（门卫）、`store tag=resuming`、`store resuming.payload`、
  `load alloc_align`（u32）、`zext`、`sub/or/GEP-add`（帧基址）、`load entry`、**间接 call**；
* lowered zfn：`load frame.pc`、`jmp [table]`（挂起点少时是 `cmp`）；之后是用户代码；
* `@yield`：`store frame.pc`、`ret .yielded`；
* drive 收尾：`store tag=yielded|done`。

合计约 **4 条 load ＋ 3 条 store ＋ 1 次间接调用**，外加用户代码自己的帧访问。`alloc_align` 的派生是
`load(u32) + zext + sub/or/add`（`z-spec.md` §1 §2 记的“2 条 ALU”是 `(S-1)|(A-1)` 本体；GEP 的 `+1`
与 `zext` 另算，量级仍是噪声）。

### 5.3 `zcall` 链

| 深度 | 1 | 2 | 4 | 8 | 16 |
|---|---|---|---|---|---|
| ps/resume（best-of-3） | 1,452 | 1,662 | 1,978 | 3,313 | 4,495 |

每层约 **+0.2 ns**（绝对基数随机器漂移，斜率是结论）。`chain-depth-4.zig` 的优化后 IR 里只剩 `level4`
一个函数（`leaf`/`level1..3` 全部内联，0 条该链的 `call`）⇒ 链成本是“每层一次 `pc` load/switch ＋
一次 `canceling` 检查”（纯 return 的 tail 层省略，见 `perf-baseline.md` §2.22），没有调用开销。

### 5.4 宽体派发

含 64 个顺序挂起点的 lowered zfn，其 dispatch 编成 **jump table**（优化后汇编）：

```asm
movzx eax, byte ptr [rsi]        ; frame.pc
jmp   qword ptr [8*rax + .LJTI2_0]
```

20,000 个任务轮转、128 万次 resume：**2.13 ns/resume**（同批 64-case 手写状态机 2.35 ns）。挂起点数只把
间接跳转的目标集合变大，不改变单次 resume 的复杂度；分支预测难度随 yield 模式变化，与 C++ 的 computed
goto 同类。

### 5.5 轮转与工作集

见 §3.4：2.81–3.91 ns/resume（100→100k 任务）。这是事件循环的真实形状：每次 resume 一条 cache line，
工作集到 100k 任务仍只贵约 1 ns。

### 5.6 任务生命周期与分配器

一次一个的 spawn→首驱→resume 到 done→free（best-of-3）：

| 分配器（构建） | z（ns/任务） | 同尺寸裸 alloc/free（ns） |
|---|---|---|
| libc（ReleaseFast） | **7** | 6 |
| `smp_allocator`（ReleaseFast） | **27–28** | 26 |
| GPA（`DebugAllocator`，ReleaseFast） | **10,318–10,384** | 9,919 |
| GPA（`DebugAllocator`，Debug） | **21,853** | 27,778 |

Debug 下同一形状（100k 次）：libc z 45 / 裸 66 ns、smp z 99 / 裸 129 ns。

机制（源码核对）：`DebugAllocator.free` 在 bucket 的最后一个槽释放后、`never_unmap=false` 时把整页
`rawFree` 还给 backing allocator（`lib/std/heap/debug_allocator.zig` 的 `freed_count == allocated_count`
分支）⇒“一次一个”的 spawn/free 循环每轮两次 syscall；批量分配时页被复用，成本摊薄。Debug 下另有
`stack_trace_frames=6` 的 alloc/free 栈回溯。

**结论：协程驱动只多 ~1 ns；任务生命周期的成本几乎全部在分配器。**

### 5.7 内联与派发的形状（证据链）

* **首驱**：`@spawn` 直接调用 lowered zfn（经擦除入口的 bitcast，opaque pointer 下折叠）；优化后 IR 里 `worker`
  的首驱路径被内联进 spawn 点，所以首驱不需要走 `entry` 的间接调用。
* **`zcall` 子帧**：`zcall` 的调用点是直接调用已知 lowered zfn，优化后子调用内联进父函数（§5.3）；只有根任务的
  resume 经 `entry` 间接调用。跨 `-M` module 的 `zcall` 在 ReleaseFast 下同样内联；保留 call 的读数是
  `-OReleaseFast` 落在最后一个 `-M` 之后的 Debug 编译产物（见 §5.7；命令与读数在
  `tests-probe/cross-module-inline/`）。
* **派发**：稠密 `pc` ⇒ `switch` 折成 jump table（§5.4）；`blockaddress`/`indirectbr` 仍为 0
  （门 `dispatch-shape` 按 lowered zfn body 断言）。
* **取消**：每个**带可观察尾巴或 live defer** 的 `zcall` 调用点 done 路读一次 `canceling` 字节（同一
  cache line），成本已包含在 §5.3 的 0.2 ns/层里；纯 return 且无 live defer 的 tail 站点省略这次读，
  终态翻译仍由 drive tail 完成。
* **形参读**：无环 reader 的形参在序言只留一条 `field_ptr`，每个 reader 前各发一条 `load`；有环
  reader 的形参仍保留序言一条 `load`（回边可能重入）；没有 reader 的形参不发 material。读数见 §5.8。

### 5.8 迟读形参的序言 load

`bench-late-param.zig` 把一个带槽形参 `late_value` 放在所有挂起之后才读，`rounds` 仍驱动循环。改动前的
lowering 在每次 drive 的序言都 load `late_value`，除最后一次外都是白付。用 post-opt IR
（`-femit-llvm-ir`）复制两份：控制组不动，reader 组把 Entry 的 GEP+load 移到最终 `ZLabel11`，其余不变；
两份都用 `llc-20 -O3 -filetype=obj` 编译，`zig cc -nostdlib` 链接。WSL2 的 `perf stat` 没有 PMU
（`cycles`/`instructions` 报 `<not supported>`），动态计数用 cachegrind。

1M 次 resume 的 cachegrind 读数：

| 版本 | D1 reads | I refs | D1 read misses | 说明 |
|---|---:|---:|---:|---|
| 控制组 | 10,000,445 | 32,002,477 | 41 | 每次 drive 一条 `load late_value` |
| reader | 9,000,446 | 30,002,477 | 41 | 只在最终块 load 一次 |

D1 read 恰好少 **1,000,000** 次（每次 resume 一条 L1 hit），D1 miss 不变；I refs 少 2,000,000：一条是
load，另一条是本编辑带来的布局省下的 `jmp`，不能都记在 load 账上。50 对交替 A/B（5M 次 resume、
`pair`）：控制组约 1,490 ps/resume，reader 约 1,435 ps/resume，中位差 ~45–55 ps（~3%）；同二进制的
control-vs-control null 约 25 ps，所以时间收益的置信度低于计数收益，但方向一致。真实 Zig 二进制的 worker
反汇编与 `llc` 控制组逐字节同形，paired 差约 0，说明 `llc` 控制组是可用的基线。

边界：一次只测一个迟读形参；多个迟读形参的 load 数线性相加，但时间收益受 load port 和最终布局影响，
不能直接乘。`rounds` 这类环内 reader 不走这条路径（per-reader 方案回退序言），本读数只覆盖“环外形参”。
实现后 `late_done` 的 load 已在最终块、`sparse_read` 的循环体内没有形参 load（IR 门
`param-load` 钉住两种形状，并加了 `loop_switch_br` 回边与 `both_mut` 两侧读者）。

## 6. 发现与归属

### 6.1 每任务占用的口径

`frame-bytes.py` 报“均帧 14.9 B”，读者会把它当成每任务内存；实测“头＋帧”均值 46.76 B、二次幂类
70.83 B、glibc 60.04 B。**口径已落在 `perf-baseline.md` §1（仪器表）与 §2.14（读数）**，引用容量时写
“头＋帧＋size-class”。

### 6.2 头 32→24 B

做法（**布局模拟**，不是已实现）：**只把 `alloc_align` 改 `u16`**（字节对齐）。**不需要把 `canceling`
挪到 `state` 之前**：Zig 的自动布局会重排字段，三种写法（`u16-only` / `u16-move` / 重排）实测同尺寸 ——
`void` **16** / `u32` **24** / `u64` **32** / `u32`＋8 B `ResumeArg` **32**（`head-layout-proposal.zig`）。
`u16` 下 `u32` 配置的偏移：`entry=0, alloc_size=8, state=12, alloc_align=20, canceling=22`。

* 语料折算（§4.2）：请求 46.76 → 38.76；二次幂 70.83 → 52.33（−18.5 B）；glibc 60.04 → 54.64（−5.4 B）。
* `u16` 能表示的最大 2 的幂是 **32768**（不是 65535；65536 才是第一个装不进的合法对齐值）。达到
  65536 的条件是帧里有显式 `align(65536)` 或更大的类型；实测 `head-align-cap.zig`
  （64 KiB 对齐的 `u32` 局部量）：`alloc_align=65536`、`frame=131072`、`alloc_size=196608`
  ⇒ 每任务 192 KiB，本身已是很不划算的布局。需要一条**编译期**拒绝路径（`A` 在 `@spawn` 点已知），
  别用运行期 `@intCast` 陷阱。
* 已评估的替代：`u8` log2（同样 16/24/32、无上限，代价是每次 resume/free 多一条 `shl`，字段语义从
  字节变 log2）；`u32` ＋ cancel 高位（不省 `void` 的 8 B，且每次读多一条 `and`）。
* **决定已关闭**：规则与上限见 `z-spec.md` §2，实施读数在 `perf-baseline.md` §2.18。

> **2026-11-06 落地注记**：`alloc_align: u16` 已实现（指纹 `56295c7a`）。本节“布局模拟/不是已实现”与
> 46.76 → 38.76 的折算保留为决定时的读数；现状、实际语料与 `bench-resume` 读数见 `perf-baseline.md`
> §2.18。`head-align-cap.zig` 已改成 32 KiB 正例，64 KiB 由 `rej-spawn-align-too-large` 编译期拒绝；
> 规则见 `z-spec.md` §2。

### 6.3 分配器口径

GPA/Debug 的数字不是协程开销：163 B/任务、21.9 µs/任务是 safety/栈回溯与逐页归还的合成。用户向的建议
（单线程用 libc/池、多线程每线程独立 loop、基准不要用 GPA 的 Debug 配置、池化不属于 std）落在
`z-guide.md` §6；本档只保留读数（§4.1、§5.6）。

### 6.4 大帧 × 二次幂 size-class

帧 1064 → 2048（smp），1.9×；对持有 1 KB 级 buffer 的任务，选分配器的收益大于任何帧版式优化。池按
64 B 粒度兜住即可，不需要新的编译器机制。

### 6.5 `address_escape` 的保守面（`1853d5ab` 旧读数，已由 `PointerFlow.Flow` 取代）

以下表格是 `1853d5ab` 上旧判据的读数，不是当前编译器的行为。2026-11-07 的
`PointerFlow.Flow` 已把同 segment 的字段/下标/切片派生访问改为可留栈；2026-11-09 的 CFG 判据又把
`different_segment`／`loop_carried` 合并为 `crosses_suspend`。旧读数保留作水线，现行判据见
`z-spec.md` §3.1。

当时判据只承认 `load` / `dbg_var_ptr` / `dbg_var_val` / “目标为本地的 `store`”（`src/z_lowering/` 的
`localUseIsPlainAccess`，已删除）；`elem_ptr` / `struct_field_ptr` / 取址一律算发布 ⇒ 整个聚合进帧。实测
（都只在首个挂起前使用）：

| 形状 | frame locals | alloc_size | 二次幂类 |
|---|---|---|---|
| 标量 | 0（留栈） | 44 | 64 |
| 32 B struct（字段访问） | 32 | 80 | 128 |
| 1 KB buffer（下标访问） | 1024 | 1068 | **2048** |
| 同 1 KB buffer，跨挂起 | 1024 | 1064 | 2048 |

语料里影响很小（locals 进帧 556/964），但新程序里的“临时大 buffer”在旧判据下会直接变成每任务
内存。旧读数与验收保留在 `perf-baseline.md` §2.19 与
`docs/discussions/2026-11-07-alloc-storage-escape-analysis.md`；当时建议的
workaround 是临时 buffer 放普通 `fn`、从 arena 取、或帧内只放指针/slice。

### 6.6 头预算的钉子只覆盖 `void` 配置

`tests/task-head-layout.zig` 钉的是 24 B（`Result=void`），而语料 94% 是 `u32`（32 B）。补 `u32`/`u64`/
`ctx` 台阶的钉子已落在 `tests/task-head-layout-{u32,u64,u8,ctx}.zig`；否则头预算的 tripwire 抓不到主导形状的漂移。

> **2026-11-06 落地注记**：u16 头落地后 `void` 是 **16 B**、`u32` 是 **24 B**；`u32`/`u64`/`ctx` 台阶已由
> `tests/task-head-layout-{u32,u64,ctx}.zig` 钉住，另加 `u8` 的 24 B 钉子；本条“24 B/32 B”是修前读数。

### 6.7 已核对、不建议动的项

* **帧版式重排**：地板 2.8 B/帧、可回收 0.6 B/帧（18.7% padding），实测收益 ≤4%（`perf-baseline.md`
  §2.5）；不建议重开。
* **`alloc_align` vs 帧偏移**：u16 落地后存对齐是 2 B（偏移若存至少 4 B），且偏移可由 `S`/`A` 派生；
  旧“同为 4 B”的等价结论随 u16 失效，不再考虑存偏移。
* **`canceling` 前移**：u16 后头尺寸不变（§6.2），只改声明索引/偏移；不要为了“符合文档”搬字段。
* **首驱入口**：首驱已被 LLVM 内联进 spawn 点，省 `switch(pc=0)` 的第二入口没有可测收益。
* **`canceling` 的 `zcall` 调用点检查**：一次字节读 ＋ 分支，已含在 0.2 ns/层内。
* **`state` 的 tag 存取**：本构建是 1 字节 load/store（`cmp byte ptr [...]`），无掩码开销。
* **头＋帧同块 vs 分开两次分配**：同块省一次 alloc、且让头与 `pc` 同线；分开只会更差。

## 7. 与活文档的对应

| 活文档 | 对应内容 |
|---|---|
| `perf-baseline.md` §1/§2.18 | 帧分解与每任务请求字节的**口径与当前读数**（均帧 ≠ 每任务成本） |
| `closed-issues.md`（「含挂起点的 zfn 循环改单入口」） | `zfn` 里含挂起的循环为何丢环、判“不做”的理由与重开判据（详细读数在 git 历史） |
| `z-spec.md` §1.1 | 形参 load 按 reader 位置分档的规则（判据与回退见 `docs/maintenance.md` 的形参 load 条目） |
| `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` §5.7 ＋ `tests-probe/cross-module-inline/` | 跨 `-M` 内联是 flag 顺序的测量假象：`-M` 不是代码生成边界 |
| `z-spec.md` §2 | 任务头 `alloc_align` 的 u16 契约与 32768 上限；读数见 `perf-baseline.md` §2.18 |
| `z-guide.md` §6 | 用户向的运行期注意：分配器选择、size-class、`&local` 的存活边界 |
| `z-spec.md` §1 §2 | 头的字段表与分配/释放契约（`alloc_align: u16`，上限 32768） |
| `z-spec.md` §1.3 | 隐藏参数的 `noalias` 判为“不做”（跨调用转发靠内联，不靠别名属性） |

## 8. 诚实边界

* **语料测得，不是证明**：帧与占用覆盖当前语料；墙钟与 RSS 还只覆盖这台机器。跨语料不可直接比较。
* **跨机不可比**：墙钟与 RSS 的绝对值只在本机同一批读数内可比（本文只报本机 2026-11-05 的一批）。
  同一二进制的 run-to-run 漂移在 ±10–20%（虚拟机频率/热状态）；文中给的是 best-of-N，不是分布。
* **配对读数的边界**：`bench-resume` 的配对是 z 先跑、状态机后跑；同轮内频率也会小幅变化。绝对成本
  的重复性好于比值。
* **折算误差**：§2.3 的“头”按 `Result` 类型推导，`ctx` 非空与结构体载荷会低估；误差约 ±2 B。
* **RSS 粒度**：页级，含分配器元数据与页打包；`/proc/self/statm` 不含未触碰页的细账。
* **头偏移不是 ABI**：§3.1 的偏移是本构建的自动布局读数；`z-spec.md` 明确用户不得依赖偏移，只有字段
  的**声明索引**是 pass 的契约。
* **未测**：二进制尺寸、跨线程驱动、NUMA/PMU 计数、`@cancel` 的时延分布、DebugAllocator 之外的
  自定义分配器。跨线程迁移不在目标口径内（§2.1）。
* **C++ 对照是 `sizeof`**，不是运行期对比；有栈协程的 8–64 KB 是参考区间，未在本仓实测。
* **Debug 读数不代表 Release**：7.44 ns 与 21.9 µs 是未优化 ＋ safety ＋ 栈回溯的合成。
