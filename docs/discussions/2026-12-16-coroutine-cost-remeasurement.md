# 协程成本复测（当前 HEAD，i5-12400 同机对比）

> 性质：调研记录与测量快照，不作判据。语义与 ABI 以 `docs/z-spec.md` 为准，现行读数口径见
> `docs/perf-baseline.md`。方法沿用
> `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`。
>
> **测量水线**：2026-12-16；源码 HEAD `d5c7ba31`；stage3 指纹
> `d32025f673952a48ad69ef8b18a3b52e3d64e7ad7a59c1d5eea16fa6706c9b2d`。
> HEAD 相对 `2026-12-15` 复测只多提交了文档，源码与其指纹 `d32025f6` 相同，因此语料级读数与该档一致；
> 本文补的是**同一台 i5-12400 机器**上与 2026-11-05 水线（指纹 `1853d5ab`）的直接对比。
>
> **修复后补记**：`3710c61b` 修复了 §3.1.1 记录的 ReleaseFast 退化（`inCycle` 改为结构环查询），
> 复测见 §3.1.2；§1–§5 其余读数仍属下面的 `d32025f6` 水线。
>
> **环境**：与 2026-12-15 档不同的这台 **i5-12400 ＋ Arch（VMware 虚拟机）**，Linux 7.1.5-arch1-2，
> 12 逻辑 CPU，约 11 GiB 内存。2026-10-28 文档的墙钟与 RSS 读数就是在这台机器上 2026-11-05 测的，
> 所以 §3–§5 的墙钟读数可以直接跨水线比较；2026-12-15 复测在 i7-12700H ＋ WSL2 上，墙钟不可跨机比较。
> 同批之内的 run-to-run 漂移仍按 ±10–20% 计，表中取多轮采样的最优值并给出范围。

---

## 1. 结论摘要

1. **结构内存项达到并略超旧水线的预期**：
   - 任务头 `u32` 配置由 **32 B → 24 B**，各载荷档位整体约 −8 B（`void` 16、`u32` 24、`u64` 32、
     `[64]u8` 80、64 B 大载荷 88），`ctx` 头增长台阶整体下移 8 B。
   - 语料每任务占用均值由 **46.76 / 70.83 / 60.04 B** 降到 **39.75 / 54.88 / 55.38 B**
     （请求／二次幂类／glibc），与旧档按头 −8 B 推出的 38.76 / 52.33 / 54.64 同量级；本轮语料由
     633 例增到 833 例，不能当同一语料的精确差，但方向与幅度一致。
   - `mem-shapes` RSS：minimal 在 `smp_allocator` 下 **64 → 32 B/任务**，medium 在 glibc 下 **64 → 48 B**，
     DebugAllocator minimal **163 → 131 B**；big 形状 2048/1072/2148 B 不变。
   - 局部放置：1 KB 临时 buffer 从旧判据的 `alloc_size=1068` 降到 **26**（留栈）；32 B 结构体聚合
     由 80 降到 **32**；跨挂起的 1 KB buffer 由 1064 降到 **1049**（头缩小带来的 −8 B 与帧内容）。
2. **帧均值稳定，`params` 组占比明显下降**：均帧仍是 **14.9 B**；`params` 组由 3.2 B/帧降到
   **2.3 B/帧**（占组和 19.5%），padding 3.2 B/帧，重排可回收上界仍是 0.6 B/帧（约 4.0%），
   帧版式重排“不做”的判据没有被推翻。语料由 633 例增到 833 例，帧总字节从 12,668 增到 22,526 B，
   总数不可直接相减。
3. **运行期出现一项需要留意的退化**：`bench-resume` ReleaseFast 同进程配对由 **1.299 ns 升到
   1.614–1.648 ns/resume（约 +25%）**，同批手写状态机对照仍为 1.70–1.71 ns（旧 1.76 ns），
   ReleaseSafe z 仍为 **1.276–1.287 ns**（旧 1.293 ns）；三轮重复稳定复现，Debug 反而由
   7.44 ns 降到 6.64–6.89 ns。同机父子提交 A/B 定位到 `4af0ce24`（参数 load 按同 drive 环与容器
   preheader 放置），worker 热路径因此多出一条无条件 `jmp`；机制见 §3.1.1。
4. **其余运行期面基本持平**：
   - `chain-depth` 1→16 的每层斜率仍约 **0.20 ns/层**（旧档同斜率）；depth 1 略高（1.55–1.59 ns，
     旧 1.45），depth 4 约 1.79 ns（旧 1.98），depth 16 约 4.51 ns（旧 4.50）。
   - wide-dispatch z 约 **2.10–2.13 ns/resume**（旧 2.13）；round-robin 100→100k 任务约
     2.79/2.89/3.16/3.94 ns（旧 2.81/2.98/2.89/3.91），工作集约 +1 ns 的台阶保持。
   - 新增的 loop-switch 探针：z 2.32 ns/dispatch 对 head 2.05 ns（约 +13%），旧 2026-10-28 档无此探针。
   - `bench-spawn` 的 libc/smp 行 z 与裸分配/free 同步漂移，差值仍约 2 ns；GPA Debug 25.4 µs/任务是
     分配器主导读数，不作为协程驱动成本回归判据。
5. **迟读形参的形状仍正确**：`bench-late-param` 的 ReleaseFast 优化后 IR 中，`late_value` 的 load
   只出现在最终块 `ZLabel12`，入口块只保留 `field_ptr` 的 GEP，循环/恢复路径不读它；
   `param-load` 的规则未被破坏。

---

## 2. 复现

本轮在当前树执行：

```bash
./work/build.sh
./work/run-coroutine-cost.sh          # 快速表，重复三轮取样
./work/run-coroutine-cost.sh --slow   # 追加 GPA/Debug 行
ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
python3 work/instruments/frame-bytes.py work/log/run-tests-1216-095156
python3 work/instruments/corpus-footprint.py work/log/run-tests-1216-095156
```

构建结果 `BUILD OK`，stage3 `0.15.2+co.d32025f6...`；快速表 `ran=45 failed=0`，慢表 `ran=49 failed=0`；
语料矩阵 `pass=833 reject=0 compiled=0 runfail=0 timeout=0 crash=0 (total=833)`。
对比基线取 2026-10-28 文档 §3–§5（指纹 `1853d5ab`，633 例，同一台 i5-12400 Arch VMware）。
IR 形状核对用单步取证命令落到 `work/tmp/`，不改变编译器源码。

---

## 3. 单次 resume 与运行期探针

### 3.1 `bench-resume` 同进程配对（ps/resume）

| 构建 | 旧水线 1853d5ab（z / native） | 本次 d32025f6（z / native） | 变化（z） |
|---|---:|---:|---:|
| ReleaseFast | 1,299 / 1,760 | **1,614 / 1,695**（三轮 z 1,614–1,648，native 1,695–1,708） | **+24% 左右** |
| ReleaseSafe | 1,293 / 1,029 | **1,276 / 1,020**（z 1,276–1,287） | −1% 左右，持平 |
| Debug | 7,439 / 2,387 | **6,637 / 2,296**（z 6,637–6,889） | −8%～−11% |

ReleaseFast z 的升高与同批 native 的持平同时出现，且三轮稳定，不是整机频率漂移；
ReleaseSafe 与 Debug 的 z 都没有同等退化。旧档 ReleaseFast/ReleaseSafe 的 z 基本相等（1.30/1.29），
当前 ReleaseFast 反而比 ReleaseSafe 慢约 26%。

#### 3.1.1 退化的提交定位与 IR/汇编机制

同一台机器上用 `6aa9028d`（0.15.2+ztask.1853d5ab，旧水线）、`f03d70f8`（0.15.2+ztask.ea9abd26，
`4af0ce24` 的父提交，已含 u16 任务头与早期 reader 放置）与 `4af0ce24`
（0.15.2+ztask.56785bdc）分别构建并跑同一个 `bench-resume`：

| 源码水线 | ReleaseFast z / native（ps/resume） | ReleaseSafe z | Debug z |
|---|---:|---:|---:|
| `6aa9028d`（1853d5ab） | **1,278 / 1,787** | 1,284 | 7,461 |
| `f03d70f8`（ea9abd26，父提交） | **1,283 / 1,794** | 1,285 | 7,199 |
| `4af0ce24`（56785bdc，参数放置改动） | **1,903 / 1,785** | 1,283 | 7,475 |
| 当前 HEAD（d32025f6） | 1,614 / 1,695 | 1,276 | 6,637 |

`f03d70f8` → `4af0ce24` 这一步把 ReleaseFast z 从 **1.283 升到 1.903 ns（约 +48%）**，同批 native
对照反而 1.794→1.785 ns 不变；后续提交把读数拉回约 1.61 ns，但仍比旧水线高约 25%。这一步的
代码改动是 `4af0ce24` 用同 drive 的 CFG 环判定替换旧的词法 `readerInLoop`（该函数现名
`SuspensionGraph.inCycle`，本次修复改为纯结构环）：当时的实现还在 DFS 里对 `@yield` 切断
出边（continuation 属于下一次 drive），于是 `bench-resume` 的 `while` 条件里读的 `rounds` 不再
被判为“同一 drive 内重复”，load 从 worker 入口迁到 reader 块。

两条水线的优化后 IR 与机器码直接对上：

- `f03d70f8` 的 worker `Entry` 先 `load i64, ptr %3`（`rounds`，帧偏移 8）再按 `pc` 分支；
  ReleaseFast 汇编入口是 `mov 0x8(%rsi),%rax`，resume 路径顺序落下、**没有无条件跳转**，
  每轮 resume 的 worker 约 19 条指令。
- `4af0ce24` 型 IR（当前 HEAD 同形）的 `Entry` 只算 `rounds` 的 GEP，load 下放到合并块
  `ZLabel5` 的 `i`/`acc` store 之后；LLVM 因此不再把热 resume 路径尾复制成落空块，汇编里
  resume 路径多出一条 **`jmp`** 跳过 first-drive 零初始化，`rounds` 的 load 也推迟到 store 之后
  （worker 约 21 条指令）。
- 此外当前驱动循环相对旧水线少了一句 3 参调用，当前 4 隐藏参 ABI（`0c898528`／`351c4dc0`）
  多一条 `xor %ecx,%ecx`（第 4 参 `params`）；驱动热循环由 12 条变 13 条指令。
- ReleaseSafe 的 worker 虽然同样把 `rounds` 的 load 从 Entry 移到了 reader 块，但其分块布局
  没有生成这条额外 `jmp`，所以 ReleaseSafe 读数保持 1.28 ns 不变。

补充观察：用 `-fstrip` 编译当前探针时，热循环和 worker 的机器码与不剥离版本逐字节相同，只是
代码地址不同，而读数从约 1.6 ns 变成约 1.9 ns；这说明该微基准对代码布局／分支预测别名高度敏感，
+25% 不是单纯多两条指令的线性成本，而是 `4af0ce24` 的 load 位置改变触发了 LLVM 块落位（热路径
不再尾复制落空）后表现出来的固定成本。

#### 3.1.2 修复后复测（新水线 `3710c61b`）

修复把 `SuspensionGraph.inCycle` 改为纯结构 CFG 环判定：移除 `@yield` 切边与 yield 节点的提前
返回，`@yield` 与 `zcall` 的 continuation 边都参与环判定；是否
同一 drive 能重复及能否挂 preheader 仍由 `driveRootsAtOrBefore` 与 `anchorReachesInSegment` 约束。
结构环上的参数组进入 `preheaderFor` 后被挂起证明拒绝，`at_entry` 触发 entry fallback；`is_yield`
仅保留给 `driveRootsAtOrBefore` 的硬 drive 边界。API 未迁往 `EmissionOrder`，因为发射序 CFG 边
（`offsets`/`succ`/`pred`）仍由 `SuspensionGraph.build` 单独拥有。

新水线 stage3 `0.15.2+co.3710c61bf16fff5386a9dcfea495716119dc3ea47a1b3829f6d95f3e285da12b` 上
三轮 `./work/run-coroutine-cost.sh bench-resume`：

| 构建 | 修复后 z（ps/resume） | native（ps/resume） | 修复前 d320 |
|---|---:|---:|---:|
| ReleaseFast | **1,342–1,355**（三轮 1,342 / 1,342 / 1,355） | 1,699–1,712 | 1,614–1,648 |
| ReleaseSafe | **1,282–1,294** | 1,020–1,024 | 1,276–1,287 |
| Debug | 7,467–7,513 | 2,362–2,555 | 6,637（旧水线 7,461） |

ReleaseFast z 回到 1.3 ns 量级，相对修复前约 −17%，native 对照持平，较旧水线 1.299 仍高约 3%–4%
（该微基准对布局敏感，旧同批为 1.278）；ReleaseSafe 维持约 1.28 ns 不退化；Debug 回到旧水线
7.46 ns 附近，比 d320 读数高约 13%，是本次策略取舍的代价。新增
`tests/zfn-param-yield-condition.zig` 后语料矩阵 **834/834 PASS**；`run-reject` **150/150 REJECT**、
`run-unit` **159/159 PASS**、`gates.sh` **pass=65 red=0 skip=0** 全绿。`param-load` 门同步把
`zfn-param-yield-tail` 与 `zfn-param-switch-dispatch-after-yield` 的 pin 从 reader 改为
`entry-anchor`，并新增 yield 循环条件形参的 entry pin。

### 3.2 `bench-late-param`

| 构建 | 本次 z | 本次 native |
|---|---:|---:|
| ReleaseFast | 1,786 ps | 976 ps |
| Debug | 6,155 ps | 2,300 ps |

旧 2026-10-28 文档 §5.8 用的是 `llc` 控制组/手改 IR 的 A/B（约 1.49 ns 对 1.435 ns），不是当前
`bench-late-param` 探针的对拍口径，故不直接相减。当前优化的 IR 仍把 `late_value` 的 load 留在最终块
`ZLabel12`，验证了按 reader 放置的规则在当前树成立。

### 3.3 `zcall` 链深（ps/resume）

| 深度 | 1 | 2 | 4 | 8 | 16 |
|---|---:|---:|---:|---:|---:|
| 旧水线 | 1,452 | 1,662 | 1,978 | 3,313 | 4,495 |
| 本次 | **1,554**（1,554–1,587） | **1,609**（1,609–1,648） | **1,794**（1,794–1,936） | **2,142**（2,142–2,179） | **4,510**（4,510–4,836） |

两端 1→16 的斜率旧约 0.20 ns/层、本次约 0.20 ns/层，链成本结构没有明显变化；depth 1 的小幅上升与
ReleaseFast resume 的读数一致，depth 8 的旧读数本身偏离线性插值，按斜率而非单点看。

### 3.4 宽派发、轮转与 loop-switch

| 探针 | 旧水线 | 本次 |
|---|---:|---:|
| `bench-wide-dispatch` z（64 个顺序挂起点） | 2,130 ps/resume | **2,100–2,125**（native 2,406–2,689；旧 2,350） |
| `bench-round-robin` 10 任务 | — | 2,804–2,915 ps/resume |
| 100 任务 | 2,810 ps/resume | **2,788–2,815** |
| 1,000 任务 | 2,980 ps/resume | **2,889–3,433** |
| 10,000 任务 | 2,890 ps/resume | **3,161–3,396** |
| 100,000 任务 | 3,910 ps/resume | **3,894–3,940**（单次 5,198 为离群） |
| `bench-loop-switch-dispatch` z / head | 旧档无此探针 | **2,322–2,501 / 2,050–2,288 ps/dispatch**（+13%～+22%） |

宽派发与轮转工作集都在同量级；10k 档略高（旧 2.89 ns，本轮 3.16–3.40 ns），单点波动不足以判回归，
但应记入下一轮同批复测。loop-switch 的 z/head 差距与 2026-12-15 档在 i7 上观察到的约 17% 一致。

### 3.5 任务生命周期（`bench-spawn`）

| 分配器/构建 | 旧水线（z / 裸 alloc/free） | 本次（z / 裸 alloc/free） |
|---|---:|---:|
| libc / ReleaseFast | 7 / 6 ns | **9 / 7 ns** |
| `smp_allocator` / ReleaseFast | 27–28 / 26 ns | **28 / 26 ns**（z 28–31，raw 26–27） |
| `DebugAllocator` / Debug | 21.9 µs / 27.8 µs | **25.4 µs**（本轮未重测 Debug raw） |

libc 行 z 与裸分配同步 +1～2 ns，z−raw 差值仍约 2 ns；smp 行 z−raw 约 2–5 ns，与旧档同量级。
DebugAllocator 的 25.4 µs/任务由 `free` 逐页归还与 6 帧栈回溯主导，旧档同位置 21.9 µs，波动范围
不足以单独归因于协程运行时；旧档 Debug 下 libc/smp 行不在当前套件的 fast/slow 表内，本轮未重跑。

---

## 4. 内存与布局

### 4.1 任务头与 RSS

| 配置 | 旧水线头 | 本次头 |
|---|---:|---:|
| `Result=void`，空 `ResumeArg` | 24 | **16** |
| `Result=u32`，空 `ResumeArg` | 32 | **24** |
| `Result=u64`，空 `ResumeArg` | 40 | **32** |
| `Result=[64]u8` | 88 | **80** |
| 64 B 大载荷（align 8） | 96 | **88** |
| `Result=u32` / 8 B `ResumeArg` | 32 | **32**（载荷决定，无变化） |

`u32` 头字段偏移由旧 `entry=0, alloc_align=8, alloc_size=12, state=16, canceling=24` 变为
`entry=0, alloc_size=8, state=12, alloc_align=20, canceling=22`，总长 24 B。
`ctx` 头增长台阶：`ctx=0/1 → 24`、`4/8 → 32`、`12/16 → 40`、`24 → 48`、`32 → 56`
（旧档 0–4 为 32、8–12 为 40、16 为 48、24 为 56、32 为 64）。

| `mem-shapes`（200k 任务 RSS） | 旧水线 | 本次 |
|---|---:|---:|
| minimal / libc | 48 | **48** |
| minimal / `smp_allocator` | 64 | **32** |
| minimal / DebugAllocator（Debug） | 163 | **131** |
| medium / libc | 64 | **48** |
| medium / `smp_allocator` | 64 | **64** |
| medium / DebugAllocator（Debug） | 163 | **163** |
| big / libc | 1,072 | **1,072** |
| big / `smp_allocator` | 2,048 | **2,048** |
| big / DebugAllocator（Debug） | 2,148 | **2,148** |

`alloc_size` 读数：minimal 25 B（旧 33）、medium 36 B（旧 48）、big 1049 B（旧 1064），
与头 −8 B 及参数/局部布局变化一致。GPA-ReleaseFast 列不在当前 `run-coroutine-cost.sh` 的行里，
本轮未重测。

### 4.2 局部放置与分配尺寸

| 探针 | 旧水线（旧判据） | 本次 |
|---|---:|---:|
| `local-placement-buffer` transient / crossing | 1068 / 1064 | **26 / 1049** |
| `local-placement-aggregates` scalar / aggregate / buffer / buffer_cross | 标量留栈（alloc 44）、聚合 80、buffer 1068、cross 1064 | **32 / 32 / 32 / 1049** |
| `spawn-arg-copy` 1 KB 参数 | 1064 | **1056** |

`transient` 的 1 KB buffer 只在首个挂起前使用，当前按同 segment 的 `AllocStorage.Flow` 留在栈上
（任务 `alloc_size=26`，不再撑大帧）；跨挂起的同形仍按帧计费（1049）。这验证了旧档 §6.5 把旧
`address_escape` 保守面标为“已被 `AllocStorage.Flow` 取代”后的实际收益。

### 4.3 语料级帧与每任务占用

| 指标 | 旧水线 1853d5ab（633 例） | 本次 d32025f6（833 例） |
|---|---:|---:|
| 语料例 / 帧数 | 633 例 / 1,091 帧 | **833 例 / 1,513 帧**（801 例有帧） |
| 均帧 | 14.9 B | **14.9 B** |
| 组和 | 12,668 B | **17,688 B** |
| `pc` / 帧 | 1.0 B | **1.0 B** |
| `params` / 帧 | 3.2 B | **2.3 B**（占组和 19.5%，旧 27.4%） |
| `locals`（含 spills）/ 帧 | 3.5＋1.2＝4.7 B | **5.2 B** |
| `child` / 帧 | 2.8 B | **3.2 B** |
| padding / 帧 | 3.3 B | **3.2 B** |
| 地板 / 可回收 padding | 2.8 / 0.6 B | **2.6 / 0.6 B**（可回收占观测 padding 18.5%） |
| 每任务请求字节 | 46.76 B | **39.75 B** |
| 二次幂类均值 | 70.83 B | **54.88 B** |
| glibc chunk 均值 | 60.04 B | **55.38 B** |
| 头分布 | 32:1,026、24:42、40:20、48:3 | **24:1,281、32:187、16:39、40:3、48:3** |

语料由 633 例增至 833 例（含 `zfn-coverage` 等新钉子），所以帧总字节与组总字节不能直接相减；
每帧均值和每帧组字节不受总数影响，仍显示帧均值稳定、`params` 每帧下降。每任务请求字节与分配类均值
的下降方向和旧档“头 −8 B”的投影（38.76 / 52.33 / 54.64）一致，但同样混入了语料增长，不能当严格差值。

`frame-bytes.py` 的本轮合并口径：六类值（allocs、call results、resume values、containers、switch
operands、spilled values）共 **11,722** 项，其中进帧 1,234（10.5%），direct＋stack 10,488（89.5%）；
复用上界 3,623 B（2.40 B/帧体），0–1 个本地槽的帧体 1,224/1,509（81.1%）。旧档的 locals/spills 分表
口径已改（spills 现并入 locals），这些数字与旧档不是同一分母，不能直接相减。

---

## 5. 与旧水线的主要差异来源

当前树相对 2026-11-05 水线的结构收益集中在：

- **任务头 `alloc_align: u16`**：`u32` 头 32→24、`u64` 40→32，语料每任务请求字节下降，minimal
  RSS 在 `smp_allocator` 下 64→32、medium 在 glibc 下 64→48；`spawn-arg-copy` 与 crossing buffer
  的 `alloc_size` 同步 −8 B。
- **局部地址 flow 分析取代旧的 `address_escape` 发布判据**：同 segment 的字段/下标/切片派生访问留栈，
  1 KB 临时 buffer 1068→26、32 B 聚合 80→32。
- **参数 load 放到 reader 锚点与 `params` tuple 传递**：`bench-late-param` 的最终块单 load 形状保持，
  `params` 组每帧 3.2→2.3 B；四隐藏参 ABI 下 worker 机器码维持约 2.1 ns 的 wide-dispatch 与约 0.2 ns/层
  的链斜率。
- **load 共享、zcall 的 pc 写移到 yielded 边与纯尾 cancel guard 省略**：depth 4/8 与单层较快场景有改善，但
  `4af0ce24` 的 same-drive 参数放置改动触发了 ReleaseFast `bench-resume` 的块布局退化（worker 热路径
  多一条 `jmp`，读数由 1.28 升到 1.61–1.90 ns），定位与机制见 §3.1.1。
- **loop-switch 操作数进 entry-zone stack 与单 switch 派发**：探针测得 z 对 head 约 +13%～+22%，
  与 2026-12-15 档 i7 上约 17% 的差距一致，说明该候选仍有可量化余量。

---

## 6. 诚实边界

- 墙钟与 RSS 只在本台 i5-12400 Arch VMware 上、同批读数内可比；2026-12-15 档的 i7-12700H WSL2 读数
  不能与本文直接相减，本文对比的是 2026-10-28 档中 2026-11-05 的 i5 水线。
- 语料从 633 例增到 833 例，语料级总量（帧字节、组和、帧数）不可直接相减；每帧均值可对照，
  每任务占用仍带 `corpus-footprint.py` 的 ±2 B 折算误差与 `ctx`/`ResumeArg` 近似。
- ReleaseFast `bench-resume` 的 +25% 三轮稳定，父子提交 A/B 定位到 `4af0ce24`；该探针对机器码布局
  敏感（`-fstrip` 后热循环/worker 机器码字节相同但读数变到约 1.9 ns），所以结论是“块布局触发 +
  驱动循环多一条 `xor`”，不能把它当作纯指令数线性回归。同批 ReleaseSafe/Debug 与 native 对照共同
  排除了整机频率漂移。
- `bench-spawn` 的 DebugAllocator 行受分配器逐页归还与栈回溯支配，25.4 µs 对旧 21.9 µs 的差
  不是协程驱动的量级；旧档的 Debug libc/smp 行不在当前套件的 fast/slow 表内，本轮未重跑。
- 所有读数都是 best-of-N 或单次运行的最小值/范围，不是分布；同一二进制重复运行仍有 ±10–20% 漂移。
