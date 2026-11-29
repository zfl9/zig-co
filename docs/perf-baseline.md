# z lowering pass 性能基线（帧字节 / 分配对齐 / 发射指令数）

> 性质 ✓：**可复现的基线记录** ✓。存在的理由 = 早先的架构评审判定本仓“**无质量度量**” ✗
> 的解药 ✓ —— 没有基线，任何“优化”都无法被证伪 ✓，也无法被回答“值不值” ✓。
> ⚠️ **`work/log/**` 是 gitignore ✗** ⇒ 度量产物不入库 ✓ ⇒ 数字**只能**活在本文档里 ✓ —— 这正是“基线必须记档”的原因 ✓。

---

## 1. 三个仪器 ✓（口径不同，**不可混比** ✗）

| 仪器 | 语料 | 量什么 | 复现命令（单入口 ✓） |
|---|---|---|---|
| `work/tools/shape-matrix.py metrics` | **156 形状矩阵**（`tests-shape/` ✓ 生成器产物 ✓） | 每例：`frame_bytes`（= 最后一次 `@ztask.spawn_alloc` 的第 1 个 `i64` ✓）、`alloc_align`（第 2 个 `i64` ✓）、`zfn_insts` / `zfn_blocks`（该例所有 lowered zfn 函数之和 ✓，**排除** `*.main` 驱动 ✓） | `python3 work/tools/shape-matrix.py metrics` ✓（读最新 `work/log/run-shape-*` ✓，输出表格 ✓，落该目录的 `metrics.tsv` ✓） |
| `work/tools/instruments/frame-bytes.py` | **全量 `tests/` 语料**（当时 **495 例**；当前 **685**，见 §2.27） | 每帧逐组分解：`pc` / `params` / `locals` / `child` / 尾部 padding ✓（§2.27 之前还有独立的 `spills` 组） | `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ✓ ⇒ `python3 work/tools/instruments/frame-bytes.py` ✓ |
| `work/tools/instruments/corpus-footprint.py` | **全量 `tests/` 语料**（读数时 **651 例 / 1,113 帧**） | 每任务**请求字节** = 头（按 `Result` 推；ctx/ResumeArg 近似）＋ 帧，再按分配器 size-class 取整（二次幂 / glibc 两条规则） | `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ⇒ `python3 work/tools/instruments/corpus-footprint.py` |
| 走查调用计数器（**临时探针** ✗，非常设 ✗） | 全量 `tests/` 语料（895 函数 ✓） | 每个被 lower 函数向 `flatCfgWalkUser` 要了多少次操作数走查 ✓ —— 即“逐值 × 全指令”那个形状的实际代价 ✓ | 插探针 ⇒ 同上全量命令 ⇒ `grep -h 'flat cfg walk calls:' t_*.c.log \| awk …` 求和 ✓（探针已回退 ✗，见 §2.5 ✓） |

* **IR 阶段口径 ✓（易错 ✗）**：矩阵仪器的指令数取自 `--verbose-llvm-ir` ✓ = **优化前** IR ✓（= **本 pass 的产物** ✓，与 LLVM 版本无关 ✓ ⇒ 才适合当基线 ✓）。
  ✗ **不可**用 `-femit-llvm-ir`（= 优化**后** ✓，`.post_ir_path` ✓）= LLVM 版本相关 ✗，同一份 AIR 会给出不同数字 ✓。
* 语料口径 ✓：156 形状是**极端形状扫描** ✓（帧天然偏大 ✓）；**当时的** 490 语料是**真实用例** ✓（当前 **633**）。两者的“均帧”**本来就不该相等** ✗（见 §2 ✓）。
* **逐例日志仪器要绕开批量**：`frame-bytes.py`、`corpus-footprint.py`、`loop-census.py` 的逐例读法用
  `ZIG_CO_NO_BATCH=1 ./work/run-tests.sh`；不加时一次编译的 log 覆盖整个 unit，case 口径会变成 unit。
* **均帧不等于每任务占用**：`frame-bytes.py` 只量尾帧，活任务还要付头与分配器的 size-class 取整。引用容量时写「头＋帧＋size-class」，用 `corpus-footprint.py` 的数（§2.14）；把均帧当每任务成本会低报 3–4 倍。

---

## 2. 基线快照（按时间追加；最新读数见 §2.0）

### 2.0 当前读数索引

| 问题 | 最新记录 | 说明 |
|---|---|---|
| 156 形状矩阵 `frame_bytes` / `zfn_insts` / `zfn_blocks` | **7272 / 13586 / 4215**（2026-11-06，`0f69431b`，Debug） | 最新矩阵读数；本项只改 load 位置，帧布局不变；总账含期间其它变化，不能单独归因 |
| 全量 `tests/` 帧分解 | **12,399 B / 1,128 帧**（2026-11-07，`9ea7b1d7`；语料 657，645 例有帧） | 仪器 `frame-bytes.py`，复现见 §1；新增 6 例带来的读数见 §2.19 |
| 每任务请求字节（头＋帧＋size-class） | **39.56 / 55.08（二次幂）/ 54.85（glibc）**（2026-11-06，`56295c7a`；647 例） | 仪器 `corpus-footprint.py`；头 u16 档见 §2.18 |
| pass 热点形状耗时 | 见 §2.11（2026-10-18） | 宽体 / 深层 / 挂起点密集三类 |
| 直接 `zcall` 的调用实参与 child frame | **caller AIR 60 条 / 540 B、优化前 IR 24 条**（2026-11-07，`9c1dcbeb`，Debug） | `tests/zcall-param-frame-transfer.zig`；修前对照见 §2.12，pc 槽指针复用序言那一条见 §2.20 |
| `zcall` 的 pc 死写与纯 tail cancel guard | **caller AIR 57 条 / 513 B；纯 tail 无 cancel load，保留 guard 权重 {1,2000}**（2026-11-08，`93edc616`，Debug） | `tests/zcall-param-frame-transfer.zig`、`tests/zcall-result-placement.zig`、三个 `zcall-tail-cancel-*` 钉子；读数见 §2.22 |
| `hasCycleWithinDrive` 的查询成本 | **1976 次查询 / 1362 个函数体，35,178 个节点访问，矩阵 744/744**（2026-11-29，`56685816`，Debug） | 每函数体 median 1 次、max 64；图规模 median 18 节点。不是编译热点，强连通分量表无收益；读数与方法见 §2.45 |
| 形参 load 的同 drive 环 / 容器 preheader / cleanup entry | **18 个 pin；cleanup 五例都落在 cleanup entry（单参数一条，双参数每参数一条）；非头 reader 走 preheaderFor 同一组位置证明，loop-switch 头 reader 两问豁免**（2026-11-29，`67b3d17c`，Debug） | 门 `zfn-param-load`；`param-load-placement` 只记非 cleanup 环 reader，`param-cleanup-load` 记 cleanup body 首成员共享 load；每个 pin 的每条形参 load 都必须有使用者；root 判据的独立证据在 `spill-load` 的 `zfn-spill-load-root-in-loop`；读数见 §2.48，形式沿革见 §2.44 |
| 直投 store 的常数地址目的 | **`call-result-placement direct=70 stack=208 frame=66`，帧字节 Δ0**（2026-11-13，`decce64a`，Debug） | `compileStoreDestination` 的常量支（interned 常量地址，`threadlocal` 除外）；两侧钉子与反向验证见 §2.26 |
| 直投 store 的形参目的 | **`call-result-placement total=355 direct=74 stack=213 frame=68`，帧字节 13,234 B / 均帧 14.1**（2026-11-15，`31826590`，Debug，691 例） | `compileStoreDestination` 的形参支：投放点在续点后重读 frame 的 param 槽，判据不再依赖放置阶段；八例钉子读数与仪器口径见 §2.28 |
| 直投 store 的目的地在投放点重新派生（`threadlocal` 可准入） | **`call-result-placement total=356 direct=77 stack=211 frame=68`**（2026-11-15，`9c8c86ea`，Debug，692 例） | `DeliveryPlace`：place 的纯计算在 label 之后按步骤重发；`derived-field` 与 `threadlocal-target` 转 `direct=1`，跨线程用例转正；读数与机制见 §2.29 |
| 线程契约写成 §6.9，`place`／`value` 成词 | **`call-result-placement total=357 direct=78 stack=211 frame=68`**（2026-11-15，`d43a1a45`，Debug，694 例） | `z-spec.md` §6.9 的 R1–R6、`glossary.md` 的 place／value 两条、两个 `*-threadlocal-frozen-arg.zig` 钉子；发射未变，读数只增一例；机制与偏差见 §2.30 |
| 直投 store 的投放点在重写后不再二次走查（步骤列表） | **`call-result-placement total=359 direct=80 stack=211 frame=68`**（2026-11-16，`ef756ea4`，Debug，696 例） | 准入编步骤、发射按位置重放，`StoreDestinationOrigin` 三个 tag；`derived-param-cast` 转正；读数与口径见 §2.31 |
| store 目的地的两条组合钉子（全局字段 / `threadlocal` 字段） | **`total=361 direct=82 stack=211 frame=68`**（2026-11-16，`ef756ea4`，Debug，698 例） | 只加语料、编译器未改；`global-field` 走 `.field` 递推的 `constant_or_abi_arg` 根，`threadlocal-field` 是 `nav` 根 + `field_ptr` 步骤；读数见 §2.32 |
| load 底 place 的准入（单写单元进帧 + `load` 步骤） | **`call-result-placement total=363 direct=85 stack=210 frame=68`**（2026-11-16，`8c2f1048`，Debug，699 例） | `singleWrittenCell` + `PromotionReason.delivery_cell` + `DeliveryStep.load`／`slice_elem_ptr`：`derived-param-field` 转 `direct=2`、`derived-index` 转 `direct=1`，反向对照 `rewritten-cell` 留 `stack=2`；帧代价与逐例读数见 §2.33；该机制已删除，见 §2.35 |
| 单写单元的挂起前置条件 + 运行期索引反向对照 | **`call-result-placement total=364 direct=85 stack=211 frame=68`**（2026-11-16，`f1ac2d59`，Debug，700 例） | `singleWrittenCell` 的写点还要早于每个挂起点（cleanup body 的位置比较看不见“读先于写”）；新钉 `derived-index-runtime` 留 `direct=0 stack=1`；其余十五条逐字段不变，见 §2.34；该机制已删除，见 §2.35 |
| 复现 | `python3 work/tools/shape-matrix.py metrics`；`ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ⇒ `python3 work/tools/instruments/frame-bytes.py` | 口径见 §1；逐例日志仪器必须绕开批量 unit |

> §2.1–§2.12 是**按时间追加的快照**，不是“当前值”；新测量追加到末尾，旧快照不改写。

### 2.1 156 形状矩阵 ✓（`run-gen-0919-120836/metrics.tsv` ✓）

⚠️ **已被 §3 的 `69948cd5` / `9899b7d4` 行取代 ✗**（pc 位宽 ✓）：最后一次矩阵 `frame_bytes` 合计 **8072** ✓，`zfn_insts` **14109** ✓，`zfn_blocks` **4201** ✓（复现 ✓：`run-gen-0919-224543/metrics.tsv` ✓）。下列数字保留为该提交的**历史快照** ✓。

| 量 | 合计 | 均/例 | 最大 |
|---|---|---|---|
| `frame_bytes` | **8604** | **55.15** | **112** |
| `zfn_insts` | **14449** | **92.62** | **136** |
| `zfn_blocks` | **3237** | **20.75** | **28** |

* `alloc_align` ✓：取值集合 **{8, 16}** ✓，最大 **16** ✓。
* 156 / 156 例**都有数值** ✓（无“无 spawn”的洞 ✓）；`frame_bytes` 无一例为 0 ✓。

### 2.2 语料帧分解 ✓（`run-tests-0919-182344` ✓，492 例 ✓）

⚠️ **已被 §3 的 ① / 清理行取代 ✗**（pc 位宽 ✓）：当前 counts ✓ —— `run-tests-0919-224746` ✓，489 例 / **880 帧** ✓，组和 **11.4** ✓ / 均帧 **14.5 B** ✓；`pc` **1.0 B/帧（8.7% ✓）** ✓ / `params` 3.0（26.1% ✓）/ `locals` 3.7（32.7% ✓）/ `spills` 1.1（9.8% ✓）/ `child` 2.6（22.8% ✓）；尾部 padding 3.0 ✓。下列数字保留为**历史快照** ✓。

* 有帧用例 **488 / 492** ✓；lowered zfn 帧总数 **879** ✓；**均帧 15.7 B** ✓（含尾部 padding ✓）。
* 逐组均值（每帧 ✓）：`pc` 4.0 ✓ / `params` 3.0 ✓ / `locals` 3.7 ✓ / `spills` 1.1 ✓ / `child` 3.1 ✓（组和 **14.9** ✓）＋ padding **0.9** ✓。
* 份额 ✓：`pc` **26.9%** ✓ / `locals` **25.0%** ✓ / `child` **20.5%** ✓ / `params` **20.1%** ✓ / `spills` **7.5%** ✓。
* 最大 10 帧 ✓（B ✓）：`bigstruct-param-cross` **152** ✓（`params=144` ✓，= ABI 传参不可动 ✓）、
  `stress-big-frame-3yields` 136 ✓、`methodchain-arena-cross` 136 ✓、`stress-big-frame` 124 ✓、
  `methodchain-wrap-cross` 120 ✓、`hashmap-param-cross` 112 ✓、`fmt-bufprint-cross` 96 ✓、
  `allocator-alloc-free-cross` 96 ✓、`slice-fill-cross-suspend` 88 ✓、`stress-bigframe-manylocals` 72 ✓。

### 2.3 yield 恢复值槽放置 ✓（2026-09-19 ✓，终态 = **direct / frame 两个放置** ✓）

* **156 矩阵：0 变化** ✗（`frame_bytes` 仍 **8604** ✓）—— 形状生成器**不用有值 `@yield`** ✓ ⇒ 矩阵测不到这个放置 ✓（= 仪器盲区 ✓，已记 §4 ✓）。
* **语料（492 例 / 879 帧 ✓）**：诊断行 `flat cfg yield slot:`（今 `resume-value-placement:`）合计 ✓ —— 有值 `@yield` 共 **40** 个 ✓ ⇒ **36 走 direct 放置**（**152 B 不进帧** ✓，且**连复制都省了** ✗：旧的栈档还要一条 `alloc` + head 的 load/store ✓）、**4 走帧槽**（16 B、需要 head 复制 ✓）✓。
* **放置演进** ✓：旧行为 = **全部无条件 `frame.appendLocalSlot`** ✗ ⇒ 先落地**栈/帧两个放置**（`70e57517` 后、`54a3b39b` ✓）⇒ 本轮把**栈放置换成 direct 放置** ✓（判据相同 ⇒ 栈放置被**取代** ✗、不是叠加 ✓）。
* **正确性前提** ✓（随本轮 spec 定稿 ✓）：`.resuming` 及其 payload **存留整个 drive** ✓ ⇒ “同一个 segment 内直读”才成立 ✓；`tests/resume-value-placement.zig` 的两个循环形状（同迭代安全 ✓ / 跨本次第二 yield 不安全 ✗）就是这条的钉子 ✓，`placement-reach` 门读其 counts（`direct=5 frame=2` ✓）。

### 2.4 内联与寄存器化实测 ✓（2026-09-20 ✓，公司机器 ✓）

* **口径警告** ✗：本节数字取自**优化后** IR（`-femit-llvm-ir` ✓）与**汇编**（`-femit-asm` ✓），**与 §2.1 / §2.2 的优化前口径不可混比** ✗。
* `tests/zcall-result-placement.zig` ✓（`-OReleaseFast` ✓）：
  * **栈放置投递槽的 `alloca` 消失** ✓（优化前 `%3 = alloca i32, align 4` ✓ ⇒ 优化后无 ✓，值走 SSA ✓）；
  * `multi_yield` **被内联** ✓（优化前 = 独立 `define` + 真 `call` ✓ ⇒ 优化后函数与调用点皆无 ✓）；
  * `r + r` 与子函数的 `v*10` **跨内联折叠为 `×20`** ✓（IR `mul i32 %.pre, 20` ✓；汇编 `shl ecx,2` + `lea ecx,[rcx+4*rcx]` ✓）；
  * `two_reads` 汇编**无 `sub rsp`、函数内无 `call`** ✓（唯一内存访问 = 必须跨挂起存活的帧字段 ✓）。
* **帧放置**（`crossing` ✓）仍是**真内存往返** ✗（帧 = 用户分配器给的**外部内存** ✓，无法 SROA ✓）—— 与 §4 的旧结论**一致** ✓（不矛盾：栈放置 ≠ 帧槽 ✓）。
* 模块级 ✓：`indirectbr` / `blockaddress` **0** ✓（`switch` **35** ✓）；三个 lowered zfn 区间 `alloca` **0** ✓ / `call` **0** ✓。
* **真实程序** ✓（`tests/dogfood-task-pool-deadline.zig` ✓）：`indirectbr`/`blockaddress` **0** ✓、`switch` **33** ✓；`worker` 体 `alloca` **0** ✓ / `call` **0** ✓ / 间接调用 **0** ✓（其 `zcall` 目标 `step` 已内联 ✓）；仍有 **2 处 `mmap`** ✓ ⇒ **分配未消除** ✗。
* ⇔ **对既有记录的更正** ✓：早先的硬化轮记录（git 历史）认定栈放置不可能被提升，该结论**已过时** ✓（该论证的前提 = 恢复点必用 `indirectbr` ✗，已由`稠密序号 + switch` 移除 ✓）⇒ 栈放置收益 = **帧字节 + 消除内存往返** ✓；而“**帧槽**不被提升 ✗ / 分配未消除 ✗”两条**仍成立** ✓。
* **未入指标** ✗：矩阵 `zfn_insts` / `zfn_blocks` 仍是**优化前**口径 ✓ ⇒ 上述收益**不体现在**它们里 ✓（当前仪器集**缺**“优化后指令数 / 栈帧字节”一档 ✓）。
* 详 ✓：内联实测记录与复现命令在 git 历史 ✓。

### 2.5 操作数走查调用量 + 帧版式地板 ✓（2026-09-22 ✓，公司机器 ✓）

* **仪器 A（临时 ✗）**：`flatCfgWalkUser`（唯一咽喉 ✓，15 处调用全经它 ✓）加**线程本地**计数器 ✓ + 每函数收尾打一行 ✓
  ⇒ 量的是“逐值 × 全指令”那个形状的真实代价 ✓（= use-index 要替换的东西 ✓）。
  * 命令 ✓（已回退 ✓，重测需重插探针 ✓）：插探针 ⇒ `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ⇒
    `grep -h 'flat cfg walk calls:' t_*.c.log | awk …` 求和 ✓。
  * **读数 ✓（`run-tests-0922-121456` ✓，探针构建 `994d1936…` ✓）**：**895 函数 ✓ / 199,307 次走查 ✓ / 55,891 指令 ✓
    ⇒ 比值 3.57** ✓；p50 **0.85** ✓、p90 4.07 ✓、p99 11.09 ✓、max **69.87** ✗（1 例 29,904/428 ✗；另两例 45.98 ✓ 28.41 ✓）。
  * **结论 ✗**：比值在中间带 ⇒ 由**绝对量级**定 ✓ —— ≈ 400 调用/用例 ✓ ≈ **数十毫秒/整轮** ✗ ⇒ **量过且不值** ✗；
    **p50 < 1** ✓ 说明该形状绝大多数函数**不咬** ✓；尾部（70× ✗）留作将来信号 ✓。**use-index 记账关闭** ✓。
* **仪器 B（恒常 ✓）**：`frame-bytes.py` 新增**帧版式地板** ✓ —— 帧表只报一个 `padding` 数 ✗，该档按
  **每帧自身 `abiAlignment`** 算“内容取整”的**地板** ✓（= 自由重排也去不掉的部分 ✓）。
  * 命令 ✓：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ⇒
    `python3 work/tools/instruments/frame-bytes.py` ✓
    （日志行新增 `align={d}` ✓ ⇒ counts 正则**锁步** ✓：老日志不再解析 ✗）。
  * **读数 ✓（`run-tests-0922-122909` ✓）**：地板 **2460 B（2.7/帧）** ✓、**可回收 518 B（0.6/帧 = 实测 padding 的 17.4%）** ✓
    ⇒ 均帧 15.2 → 14.6 ≈ **−4%** ✗（对照“padding 全清 = −22%” ✗ —— 后者是**全清** ✗ 而非可回收 ✓）。
  * **口径 ✓**：地板假设**自由重排** ⇒ 是**上限** ✓（`pc` 必留 field 0 ✓、组秩不变量 ✓ ⇒ 真实可回收更少 ✗）；
    counts 自校验 = **地板 ≤ 实测 padding** ✓（违反即 `sys.exit` ✓）+ 三档归属之和 == 帧表 padding ✓。
  * **结论 ✗**：帧版式**重设计不值当** ✗（−4% 且实际更少 ✗）；三档归属 ✓ 指明了真正的货币 ✓
    （`params` 后的过渡对齐 = 49% ✗）。

### 2.6 宽体 `zfn` 编译时间 ✓（2026-10-17 ✓，本机 WSL2 ✓，Debug ✓）

> 与前五节的仪器**不同类** ✓：这里量的是 **wall-clock 编译时间** ✗（§4 曾把 wall-clock 列为“未测” ✓ —— 自本节起有数 ✓，
> 但只限这两个形状 ✓）。

* **口径 ✓**：`build-exe … -fno-emit-bin` ✗（只跑前端 + 本 pass ✓，不出二进制 ✓）+ **每测一个全新 `--cache-dir`** ✓
  （缓存不跨测复用 ✓ —— 命中缓存会把读数变成 0 秒 ✗）；stage3 二进制自报指纹随构建变 ✓ ⇒ 数字必须与指纹同记 ✓。
  * 命令 ✓：`build/stage3/bin/zig build-exe tests-probe/perf-wide-arms-400.zig --cache-dir work/tmp/scratch/timing-cache-arms --global-cache-dir work/tmp/scratch/timing-gcache -fno-emit-bin`
    （手跑取证落 `work/tmp/scratch/`：`work/tmp` 顶层只允许工具自己的目录，见 `conventions.md` §4.2）
  * 探针 ✓（`tests-probe/perf-wide-*.zig` ✓，每个带同形 `-ordinary` 对照 ✓ —— 对照说明代价在 pass 而不在前端 ✓）：
    `-arms-400` = 400 臂共用同一条件（`switch_br` 宽容器 ✓，801 AIR bodies ✓）；
    `-sequence-400` = 400 段顺序聚合 + 挂起点、`zcall` 在内（801 bodies ✓）。
* **读数 ✓**（指纹 `f49c0853` → `a1edaac4` ✓；终态 `2f239bc2` 复测同值 ✓）：

| 形状（`tests-probe/`） | 修复前 ✗ | 修复后 ✓ | 倍数 ✓ | 同形 ordinary 对照 ✓ |
|---|---|---|---|---|
| `perf-wide-arms-400.zig` | **72.04s** | **5.03s** | 14.3× | 2.53s ✓（修前修后同值 ✓） |
| `perf-wide-sequence-400.zig` | **133.32s** | **5.71s** | 23.3× | 2.53s ✓ |

* **相位分解 ✓**（临时计时器 ✗，构建 `db915eaa` ✗，已删 ✓；仅 arms 形状）：`SpillAnalysis.analyze` **70.4s / 总计 72.0s** ✓
  （body-tree 2ms ✓、plan-build 1ms ✓、lower-tries 2ms ✓、emission-order 4ms ✓、promote 1ms ✓）⇒ 热点单一 ✓
  （`EmittedBody.check` 不在其中 ✓）。pair 计数 ✓：`defs=408 × insts=2824 ⇒ pairs=1 152 192` ✓，其中 99.8% 进
  `useIsLoopCarried` ✓ ⇒ 每对一次“整体扫描用户所在 body” ✓ ≈ 4.6×10⁸ 次哈希查找 ✓。
* **结论 ✓**：修法 = **求值顺序**（先问廉价半 ✓，布尔等价 ✓、pair 循环未动 ✓）+ **每体预计算的 loop-祖先链**（替代每对爬 owner 链 ✓）。
* **深层轴（挂起点埋深 vs 挂起点在顶层）✓**：同形同深、只移动挂起点位置；形状由 `work/tools/gen-perf-probe.py deep`
  生成 ✓（`gen-perf-probe.py deep LEVELS {buried,top,ordinary}` ✓，`ordinary` = 同形普通函数 ✓）。包线内（100 层 ✓）可直接测 ✓；
  包线外（400 层 ✓）需临时把 `max_body_nesting` 抬到 1e6 的构建 ✓（本档为此建了两个临时二进制 ✗，用完即回退 ✓）。
  * **包线内（100 层 ✓，shipped 二进制 `2f239bc2` ✓）**：埋入挂起点 **2.967s** ✓ / 顶层挂起点 **2.966s** ✓ / ordinary **2.534s** ✓
    ⇒ 挂起点位置差 **1ms** ✓（pass 自身 ≈0.43s ✓）。记录里同轴的旧对照是 120 层埋入挂起点 5.7s vs 顶层挂起点 4.9s（差 0.8s ✗，异构建 ✓）
    ⇒ 方向一致：深度因子已消失 ✓。
  * **包线外（400 层 ✓，临时抬包线 ✓）**：埋入挂起点 **78.15s → 5.82s** ✓、顶层挂起点 **105.98s → 5.69s** ✓、ordinary 2.66s ✓
    ⇒ 13.4× / 18.6× ✓，且两档**收拢到同一条线上** ✓（挂起点埋深不再有代价 ✓）。“前” = 修复前的 `z_lowering.zig` + 抬包线
    （构建 `8f97f4fa` ✓），“后” = 当前树 + 抬包线（构建 `29409612` ✓）✓。
  * **口径提醒 ✗**：记录里 2026-10-15 的 39.3s / 11.4s 来自**另一份已不在树内的形状** ✗ ⇒ 与上表**不可直接比较** ✓；
    可比较的是本节这对同机同形状读数 ✓。
* **残余（当时）✗**：pair 循环本身仍是 `defs × insts` ✓（2824 指令时 ≈1.2s ✓ = 5s 级读数的主体 ✓）；再往下压常数要动
  ②`body_of`/`pos_of` 稠密化与 ③挂起点子树最大位置。**其后两项均已处置** ✓：② 落地（`0cf73c9b` ⇒ 5.03→4.11s ✓）、
  ③ 按相位实测关闭 ✓（调用点 ≤2.5ms ⇒ 实测 nil ✗，非外推的 0.3s ✓，见 §2.10）；整个 pair 循环本身也随 ④ 删除 ✓（§2.9）。

---

### 2.7 溢出配对代价普查 ✓（2026-10-18 ✓，本机 WSL2 ✓，Debug ✓）

口径 ✓：临时构建（`SpillAnalysis.analyze` / `useIsLoopCarried` / `suspendPointRunsAfterUse` 内装计数器 + `std.time.nanoTimestamp`
相位计时 ✓，`ZIG_CO_AUDIT_SPILL_COST` 门控打印 ✓；构建 `faac9848` ✓，读数后回退、指纹复原到 `2f239bc2` ✓）；
每形状一个全新 cache ✓、`-fno-emit-bin` ✓。

| 形状 | pairs | loop_calls | suspend_point_iters | 配对循环总 | `useIsLoopCarried` | `suspendPointRunsAfterUse` |
|---|---|---|---|---|---|---|
| `perf-wide-arms-400`（1 个挂起点） | 1 152 192 | 1 149 748 | 1 149 748 | 1148ms | 945ms | 595ms |
| 挂起点密集（100 个）（scratch） | 258 324 | 130 680 | 4 737 942 | **24 142ms** | 24 027ms | 621ms |
| `perf-deep-100-buried` | 148 320 | 106 088 | 106 088 | 110ms | 77ms | 48ms |

* **常数**：一次 `AutoHashMapUnmanaged` 查找 ≈130–150ns（两次独立读数一致）；配对循环每对 7 次查找
  （`seg_of` 1 + `useIsLoopCarried` 2 + 重复的 use 2 + 每个挂起点（1 个）2）。
* **每对成本可拆**：arms-400 的 1148ms 里 `suspendPointRunsAfterUse` 595ms、`useIsLoopCarried` 自身 ≈350ms、
  其余 ≈200ms（每对 `seg_of` 查找 + 循环/调用开销，含 ≈50–90ms 计时开销）。
* **挂起点密集形状**：24 142ms 里 23 404ms 落在 `isValueRedefinedBefore`（`loop_ms` 24 027 − `suspend_point_ms` 621）
  ⇒ 主导项是屏障扫描（整 body 成员扫描），不是挂起点循环（早退）。
* **同类扫描还有两处**：发射期 `placeReads`（每个溢出 def 一趟）、`lowerZFnBodyInner` 的 `7918–7923`。
* **外推（按实测常数；其后均落地并复测 ✓）**：② 稠密化 ≈**1.0s**（实测 5.03→4.11s ✓）；④ 反向边索引 ≈**1.15s**
  ⇒ 与 ⑥ 合测 4.11→3.97s ✓（外推偏低：它是按 ② 之前的常数算的，见 §2.9）；⑥ 屏障 O(1) 把挂起点密集的 23.4s 归零 ✓
  （实测 5.68→2.89s ✓）；③ 实测 **nil** ✗（调用点 ≤2.5ms ✓，非外推的 0.3s ✓）。
* **包线**：抬到 1e6 的构建里 400 层形状 **rc=0**、5.79s；报文插值常量、无测试钉数字、三处 walker 共用常量；
  真正的笼子是两个 walker 里每次容器扫全体 body 的 `childBodyId`（合计 ~4N² ⇒ 千级取值）。
* 分析、方法与排序见 spill 代价普查记录（git 历史）。

### 2.8 溢出配对代价：② 稠密化落地 ✓（2026-10-18 ✓，本机 WSL2 ✓，Debug ✓）

口径同 §2.6 / §2.7（每个形状一个全新 cache ✓、`-fno-emit-bin` ✓）；形状均取自 `tests-probe/perf-*` ✓
（挂起点密集档由 `work/tools/gen-perf-probe.py suspend-point 100` 生成 ✓）。

| 形状 | ② 之前 | ② 之后 | 倍数 |
|---|---|---|---|
| `perf-wide-arms-400`（1 个挂起点） | 5.03s | **4.11s** | 1.22× |
| `perf-wide-sequence-400` | 5.71s | **4.00s** | 1.43× |
| `perf-deep-100-buried` | 2.967s | **2.864s** | 1.04× |
| `perf-suspend-point-dense-100`（100 个挂起点） | 26.84s | **5.68s** | **4.72×** |

* **改动**（`0cf73c9b` ✓）：`body_of`/`seg_of`/`pos_of` 从哈希表改为按 AIR 索引稠密数组 ✓
  （`InstTable` ✓：`no_value` = 无条目 ✓；越界查询 = 发射期 append 的指令 ✓ 同样答缺席 ✓）⇒ 每对 7 次哈希查找 →
  7 次数组读 ✓（一次查找实测 ≈130–150ns ✓ ⇒ ≈1s ✓，与 arms-400 的 5.03→4.11s 相符 ✓）。
* **剩余**：arms-400 的 4.11s 里 ordinary 对照 2.53s ✓ ⇒ pass ≈1.6s；配对循环的**迭代与调用开销**仍在 ✓
  （1.15M 对 ✓）⇒ ④ 反向边索引（真使用者只有 1628 对 ✓）；挂起点密集形状的屏障扫描仍是 O(成员数) ✓ ⇒ ⑥ ✓。

### 2.9 溢出配对代价：⑥ 屏障的 value 半边 + ④ 反向边索引 ✓（2026-10-18 ✓，本机 WSL2 ✓，Debug ✓）

口径同前（每个形状一个全新 cache ✓、`-fno-emit-bin` ✓）。

| 形状 | ①+② 之后 | ⑥ 之后 | ④ 之后 | 对 ① 之前 |
|---|---|---|---|---|
| `perf-wide-arms-400` | 4.11s | 4.08s | **3.97s** | 72.04s（18.1×） |
| `perf-wide-sequence-400` | 4.00s | 4.02s | **3.84s** | 133.32s（34.7×） |
| `perf-suspend-point-dense-100` | 5.68s | **2.89s** | **2.79s** | 26.84s（9.6×） |
| `perf-deep-100-buried` | 2.864s | 2.82s | 2.82s | 2.967s |

* **⑥（`6a21d857`，仅 `.value` 半边）**：`isValueRedefinedBefore` 对 value 主体从“扫全 body 找那一条定义”改为
  `body_of(def) == body_id and pos_of(def) < use_pos`（两个稠密数组读）。成员枚举“不含子孙 body”这条性质改由
  `InstTable.setOnce`（一条指令只能被一个 body 登记）在**登记处**把关 —— 覆盖面比原来的扫描断言更广。
  等价性用临时 `ZIG_CO_AUDIT_LOOP_BARRIER` 差分（旧扫描 vs 新答案）证明：538 语料 + 64 单测 + 四个热点形状
  零分歧，对照实现删净。挂起点密集形状**减半**（5.68→2.89s），宽体几乎不动 —— 它们的 barrier 代价本来就是查找，
  已随 ② 走掉。
* **④（`b047167e`）**：三处“每定义 × 每指令”扫描（`SpillAnalysis.analyze`、`placeReads`、`lowerZFnBodyInner` 的落 store 循环）
  合并为一趟反向边索引（`UsersIndex`，`OperandWalker` 新增 `collect` 模式）。索引按指令序建 ⇒ 每个定义的 user 列表
  顺序 = 旧循环顺序 ⇒ 落下的 load 及其顺序**逐位不变**。等价性用临时 `ZIG_CO_AUDIT_USERS_INDEX` 双向差分
  （枚举的边都在索引里、索引里的边都能被 `find` 走查证）证明：538 语料 + 三个热点形状零分歧，对照实现删净。
  收益小于普查外推（那是在 ② 之前的常数上算的；外推 5.03→2.9s 里的“迭代开销”实际很小），但**结构性代价消失**：
  pass 不再含 O(defs × insts) 项 ⇒ 宽度轴只剩发射本身的线性开销（arms-400：pass ≈1.4s / ordinary 2.53s）。
* **仍开放**：无（⑥ 的 `.local` 半边、③、包线取值均已在 §2.10 按实测处置 ✓）。

### 2.10 pass 余量普查与包线取值 ✓（2026-10-18 ✓，本机 WSL2 ✓，Debug ✓）

口径同前（每个形状一个全新 cache ✓、`-fno-emit-bin` ✓）；方法、相位边界与完整读数见
2026-10-18 的 pass 余量记录（git 历史）✓。

* **相位分解**：arms-400 的 pass 总 **907ms**，其中 `EmittedBody.check` **884ms**（97% ✓）；其余八段合计
  ≈11ms ✓（plan 1.7 / prep 1.4 / tries 0.3 / order 2.5 / spill 0.7 / frame 1.0 / wire 1.1 / emit 2.6 ✓）。
  seq-400 同形（1042/1052ms ✓）；挂起点密集 15.1ms（verify 12.8 ✓）、deep-100 66.5ms（64.5 ✓）。
  同形 ordinary 对照的 hook 总时长 16.3ms ⇒ arms-400 的 pass 自身 ≈0.91s ✓（墙上差 1.44s 余下的 ≈0.5s 是前端 ✓）。
* **宽 × 深矩阵**（全在包线内 ✓，pass 总时长）：`32×4` 17ms / `64×4` 64ms / `100×0` 65ms / `100×4` 146ms /
  `100×16` 366ms / `128×4` 236ms（均以 verify 为主 ✓；墙上 2.8–3.3s 全是前端 ✓）⇒ 包线内无二次项 ✓。
* **包线**：换算比 **2 体层/源级**（256 档：128 源级 rc=0、129 rc=1 ✓）⇒ `max_body_nesting` 256 → **1024**
  （≈512 源级 ✓），常量理由按实测重写（前端递归才是实际上限 ✓；pass 除 verify 外对指令线性 ✓；旧注释引用的
  pair loop 与 body-count 死网都不存在了 ✓）。冒烟：129/400 源级 rc=0（400 层跑通输出 `ok 7` ✓，与既有
  100 层探针逐字相同 ✓）、520 干净拒绝（`deeper than 1024 levels` ✓）。
* **按实测关闭**：③ 挂起点子树最大位置（≤2.5ms ✓）、⑥ 的 `.local` 半边（≤1.0ms ✓）、提升扫描（≤1.0ms ✓）。
* **新开项（已落地）**：`EmittedBody.check` 的支配检查 O(块数 × 指令数) 是 pass 里唯一的超线性项
  （arms 884ms ✓、seq 1042ms ✓），已改为「边表一次 + 一次支配树（CHK）+ 前序区间 + 可见性谓词」✓，
  见 §2.11 ✓。

### 2.11 验证器支配检查重写 ✓（2026-10-18 ✓，本机 WSL2 ✓，Debug ✓）

口径同 §2.10 ✓（fresh cache ✓、`-fno-emit-bin` ✓、两次取样 ✓，单次噪声 ±0.15s ✓）；改法、等价性论证、
对照自检（含反转参照侧的阳性对照）与水线见 2026-10-18 的 pass 余量记录（git 历史）✓。

| 形状 | 重写前 | 重写后 |
|---|---|---|
| `perf-wide-arms-400` | 3.97s | **2.79 / 3.16s** |
| `perf-wide-sequence-400` | 3.84s | **2.82 / 2.88s** |
| `perf-suspend-point-dense-100` | 2.79s | 2.80 / 2.88s |
| `perf-deep-100-buried` | 2.82s | 2.81 / 2.82s |

arms / seq 各降 ≈0.8–1.0s ✓，与 §2.10 仪器给出的 verify 884ms / 1042ms 吻合 ✓；挂起点密集与 deep-100 的
verify 本就只有十几毫秒 ✓，落回噪声 ✓。水线 538 · 63 · 64 · 8 ✓，指纹 `1fc4a77b` ✓；包线常量 doc
里「verify 占 97%」那句也随本轮改成「两轴对 pass 都只有线性代价」✓（支配检查改由支配树回答），该注释
订正重建为 `f4984178`，水线复跑同绿 ✓。

### 2.12 直接 `zcall` 的调用实参与 child frame（2026-11-04，本机 WSL2，Debug）

**口径**：`tests/zcall-param-frame-transfer.zig`（3 个 `u32` 参数，callee 内一次 `@yield`）；修前读数
在同一形状的探针上取得（符号名不影响计数）。读数来自 `--verbose-air` 与 `--verbose-llvm-ir`（优化前 IR = pass
产物），只统计 `caller` 这一个 lowered zfn；指纹 `094f7d6d`。

| 量 | 修前 | 修后 | Δ |
|---|---|---|---|
| caller AIR 指令 / 字节 | 66 / 594 B | 61 / 549 B | −5 条 / −45 B |
| caller 优化前 LLVM IR 指令 | 30 | 24 | −6 条（3 GEP + 3 load；AIR 新增的 `bitcast` 在 opaque pointer 下折叠） |
| caller 从 child frame 读参数的 load | 3 | 0 | −3 |
| callee 从自身 frame 读参数的 load | 4 | 4 | Δ0（参数传递本体未动） |
| `call @callee` 的 LLVM 实参 | trace + task + frame + result | 同左 | Δ0 |

**读法**：修前的 3 条 load 已经是死值——backend 的 ABI 收窄从 `param_types.len - 3` 起走
（`iterateParamTypes`），user 实参根本不进 LLVM 原型，`-OReleaseFast` 下它们本来就被 DCE。所以收益在
**Debug 机器码 / AIR 体积**，Release 运行期 **Δ0**。`call` 的 LLVM 形态修前修后相同：这不是一次机器
ABI 改动，而是把 AIR 的 call 形状对齐到 spec §4 已声明的“恒 3 参数”。

**内联**：`-OReleaseFast` 的后处理 IR 函数体与修前**逐字节相同**（同一用例、同一优化级别；模块里只有
`DIFile` 的 std 安装路径不同，那是修前二进制从复制位置调用导致的调试元数据差异），`callee` 仍完整内联进
`caller`。直接调用、callee 符号、`fastcc`、调用点属性与原型都没变，内联判定没有可变的输入。

### 2.13 `@spawn` 首驱改走擦除入口（2026-11-04，本机 WSL2，Debug）

**口径**：`tests/spawn-param.zig`（1 个 `*u32` 参数），`--verbose-llvm-ir`（优化前 IR = pass 产物），
只读 `spawn-param.main` 与 `spawn-param.leaf`；指纹 `bcad9572`。

| 量 | C（carrier） | D（erased） |
|---|---|---|
| emitted AIR 的 call 实参 | user + hidden triple | hidden triple（3） |
| 优化前 IR call | trace + task + frame + result（4） | 同左（Δ0） |
| callee 取 user 参数 | 从自身 frame load | 同左（Δ0） |
| 运行期 | — | Δ0（LLVM 调用形状未变） |

D 的 IR 读数：
`%31 = call fastcc i1 @spawn-param.leaf(ptr %0, ptr align 1 nonnull %22, ptr align 1 nonnull %28, ptr align 1 null)`；
`%9 = load ptr`（`%2` 所指 frame 的 `out` 槽）→ `store i32 7, ptr %9`，user 参数不在实参表里。
**读法**：C 的 carrier 在 codegen 侧同样跳过 user 实参（`iterateParamTypes`），所以 D 不是机器 ABI 改动，
IR 与运行期 Δ0；收益是 emitted body 里不再有全参 zfn call，首驱与 direct `zcall` 共用
`AirWriter.appendCall` 的三参形状。carrier 仍留在 AIR 表里作为 orphan（与 source `zcall` 被剪掉的 inner call
同形），因此 AIR 表新增 1 条 erased call + 3 个实参词，**不是体积收益**；emitted body 的 call 指令数 Δ0。

### 2.14 全量语料：帧分解 ＋ 每任务请求字节（2026-11-05，本机 WSL2，Debug）

**口径**：`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（633 例，全 PASS；指纹
`1853d5ab`）；帧分解 `frame-bytes.py`，每任务占用 `corpus-footprint.py`（仪器与复现见 §1）。

| 量 | 读数 |
|---|---|
| 有帧用例 / 帧数 | 627 / **1,091** |
| 组和 / 均帧 | 12,668 B / **11.6 B**；均帧（含尾部 padding）**14.9 B** |
| 逐组（每帧） | `pc` 1.0 / `params` 3.2 / `locals` 3.5 / `spills` 1.2 / `child` 2.8；padding 3.3 |
| padding 归属（每帧） | `params` 1.6 / `locals` 0.9 / `spills` 0.2 |
| locals 放置 | total 964，frame 556（57.7%），off-frame 408（42.3%） |
| 槽位复用上界 | 946 B，1.80 B/body；81.6% 的 body 只有 0–1 个 local 槽 |
| spills 放置 | total 8,647，frame 211（**2.4%**） |
| 头尺寸分布 | 24 → 42 帧、32 → **1,026**、40 → 20、48 → 3（94% 在 32 B） |
| 每任务请求字节（头＋帧） | **46.76** |
| 按 size-class 取整 | 二次幂 **70.83**；glibc **60.04** |
| 头 −8 B（`alloc_align: u16`）折算 | 请求 38.76；二次幂 **52.33**（−18.5 B）；glibc **54.64**（−5.4 B） |

**读法**：均帧 14.9 B 不是每任务成本；头 −8 的收益在单线程 glibc 口径是 **5.4 B/任务**，在 smp 的二次幂类
才是 18.5 B —— spec 成本按前者评估；u16 已落地，规则见 `z-spec.md` §2，实际读数见 §2.18。相较 2026-10-27 的读数
（12,207 B / 993 帧，语料 558），组和 12,207 → 12,668、帧数 993 → 1,091，差来自语料增长（558 → 633 例）
与放置改动的累积；两个读数不可混比。

### 2.15 loop-switch 操作数出帧 ＋ head 共享 switch（2026-11-05，本机 WSL2，Debug）

**口径**：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（634 例，全 PASS；指纹
`31652f30`）；帧分解 `frame-bytes.py`，每任务占用 `corpus-footprint.py`（仪器与复现见 §1）。本轮比
§2.14 多 1 例（`tests/loop-switch-stack-placement.zig`），所以绝对值只作现状记录，不把差值当净收益。

| 量 | 读数 |
|---|---|
| 有帧用例 / 帧数 | 628 / **1,093** |
| 组和 / 均帧 | 12,671 B / **11.6 B**；均帧（含尾部 padding）**14.9 B** |
| 逐组（每帧） | `pc` 1.0 / `params` 3.2 / `locals` 3.5 / `spills` 1.2 / `child` 2.8；padding 3.3 |
| locals 放置 | total 970，frame 544（56.1%），off-frame 426（43.9%） |
| loop-switch 放置 | total 17，stack 17，frame 0，stack_bytes 23，frame_bytes 0（15 条日志行） |
| spills 放置 | total 8,708，frame 211（**2.4%**） |
| 头尺寸分布 | 24 → 42 帧、32 → **1,028**、40 → 20、48 → 3 |
| 每任务请求字节（头＋帧） | **46.74** |
| 按 size-class 取整 | 二次幂 **70.82**；glibc **60.05** |
| 头 −8 B（`alloc_align: u16`）折算 | 请求 38.74；二次幂 **52.35**；glibc **54.62** |

**读法**：loop-switch 的 17 个操作数 / 23 B 从 frame 组移到 entry-zone stack；`frame-bytes` 的
`locals` 组只包含仍进帧的局部。相对 §2.14，整树组和 +3 B、帧数 +2 落在新增用例的量级；本项的净效果就是
`loop-switch-placement` 的 `frame=0` / `stack=17` / `23 B`（零宽操作数不计入）。`corpus-footprint`
的请求字节在噪声内（46.76 → 46.74），因为 loop-switch 槽原本只占小类型。head 的 dispatch 换成共享
`switch_br` 是代码形状/编译期改动，不改帧字节；它的 IR 读数在 `tests/zfn-branch-hint.zig` 与手工工具
`check-branch-hint.py` 里。

### 2.16 loop-switch 的 dispatch 作为投递目的地（2026-11-05，本机 WSL2，Debug）

**口径**：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（638 例，全 PASS；指纹
`f92c641b`）；帧分解 `frame-bytes.py`，每任务占用 `corpus-footprint.py`（仪器与复现见 §1）。本轮比
§2.15 多 4 例（三个 `switch-continue-*` 钉子与 `zcall-try-after-later-call`），所以语料级绝对值只作现状
记录，不把差值当净收益；净效果按形状读，修前一列是 `31652f30` 行为上的同一用例。

| 量 | 读数 |
|---|---|
| 有帧用例 / 帧数 | 632 / **1,101** |
| 组和 / 均帧 | 12,398 B / **11.3 B**；均帧（含尾部 padding）**14.5 B** |
| 逐组（每帧） | `pc` 1.0 / `params` 3.2 / `locals` 3.2 / `spills` 1.2 / `child` 2.7；padding 3.2 |
| locals 放置 | total 979，frame 521（53.2%），off-frame 458（46.8%） |
| 调用结果放置 | total 318：direct 56（229 B）、stack 196（955 B）、frame 66（300 B） |
| resume 值放置 | total 62：direct 54（218 B）、frame 8（29 B） |
| loop-switch 放置 | total 20，stack 20，frame 0，stack_bytes 26，frame_bytes 0 |
| spills 放置 | total 8,743，frame 212（**2.4%**） |
| 头尺寸分布 | 24 → 42 帧、32 → **1,036**、40 → 20、48 → 3 |
| 每任务请求字节（头＋帧） | **46.37** |
| 按 size-class 取整 | 二次幂 **70.51**；glibc **59.65** |

| 用例（模式） | 修前 | 修后 |
|---|---|---|
| `switch-continue-call-result-operand.zig`（Debug） | `call-result-placement direct=0 stack=1`；AIR 92 条；callee 的 result pointer 是 caller 侧 call-result alloca | `direct=1`；AIR **89** 条；result pointer 就是 loop-switch 槽，dispatch 只剩 `z_br` |
| `switch-continue-call-result-operand.zig`（`-OReleaseFast`） | `frame=1`、`frame_bytes=1` | `direct=1`、`frame_bytes=0` |
| `continue :sw @yield()`（Debug） | `resume-value-placement frame=1`；帧 **12 B**（含 4 B resume 槽与一条 resume value save） | `direct=1`；帧 **8 B**，dispatch 从 `.resuming` payload 读一条 load 后写槽 |
| `switch-continue-*-operand-cross-suspend.zig`（Debug） | —（本轮新增的对照） | `frame=1`，dispatch 保留 store：槽每次 drive 重发，跨挂起时不能当结果存储 |

**读法**：收益是三项形状事实 —— caller 侧的 call-result 槽与 dispatch 的 load/store 对消失（Debug 少 3 条
AIR，ReleaseFast 少 1 B 帧）；resume 值不再需要帧槽与 save（−4 B 帧）；跨一步挂起的对照仍是 `frame`，
所以“同 segment”前提没被放宽。语料级 `locals` 组 3.2 B/帧与 §2.15 的 3.5 B/帧同量级：`continue` 的操作数是
`zcall` 结果的形状在语料里少，而本轮语料多了 4 例（三个带 loop switch），所以均值变化落在语料增长的
噪声内，不能当作语料面收益。

### 2.17 零位 local 的声明对齐成本（2026-11-05，本机 WSL2，Debug）

**口径**：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh zero-local-frame-size`
（指纹 `a75b0303`）；读数取每个 body 的 `frame-bytes:` 与 `frame-padding:` 行。三个 `zfn` 同文件、
各一个形状，只有 local 不同；`&e` 跨挂起比较，所以地址要活着，local 随之进帧。

| 形状 | `frame-bytes` | `frame-padding` |
|---|---|---|
| `zfn base(x: u32)` | `pc=1 params=4 total=8 align=4` | `tail=0` |
| `var e: Empty` ＋ 跨挂起比较 `&e` | `pc=1 params=4 spills=8 total=16 align=8` | `tail=0` |
| `var e: struct { u: u0 align(64) }` ＋ 同上 | `pc=1 params=4 spills=8 total=128 align=64` | `locals=56 tail=56` |

**读法**：`spills=8` 是跨挂起保存的地址（`p: usize`），零位 local 本身不贡献字节；它贡献的是
**声明对齐** —— `align(64)` 把帧对齐抬到 64，`total` 从 16 B 变成 128 B，多出的 112 B 全是 padding。
所以“零宽度 ⇒ 零成本”只对**不取地址**的零位值成立；取地址的零位 local 仍是一个槽，这是
`@intFromPtr(&e)` 跨 drive 稳定的语义要求，不是布局缺陷。复核判据：任何“零位 local 不留槽”的
提案必须先证明地址稳定性与声明对齐不被破坏。

### 2.18 任务头 `alloc_align` u32 → u16（2026-11-06，本机 WSL2，Debug）

**口径**：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（647 例，全 PASS；指纹
`56295c7a`）；帧/头仪器 `frame-bytes.py`、`corpus-footprint.py`；头尺寸/上限用
`./work/suites/run-coroutine-cost.sh task-sizes head-result head-align-cap`；resume 用
`./work/suites/run-coroutine-cost.sh bench-resume`（5M 次同进程配对）。

| 量 | 读数 |
|---|---|
| 头尺寸（空 ctx/ResumeArg） | `void` **16** / `u32` **24** / `u64` **32**；1 字节 `u8` **24**（不落 16） |
| ctx/ResumeArg 台阶 | 单 u32 ctx + u32 Result **32**；u32 Result + 8 B ResumeArg **32**；`[64]u8` Result **80** |
| 语料头档分布（仪器按 Result 推） | 16 → 37 帧、24 → **890**、32 → 176、40 → 3、48 → 3 |
| 有帧用例 / 帧数 | 635 / **1,109** |
| 组和 / 均帧 | 12,463 B / **11.2 B**；均帧（含尾 padding）**14.5 B** |
| 每任务请求字节（头＋帧） | **39.56** |
| 每任务 `alloc_size`（估算，含头-帧对齐） | **39.77**（同一 1,109 帧的旧头反事实 **46.46**；−6.69 B；中位 33 vs 40；p90 56 vs 64） |
| 按 size-class 取整 | 二次幂 **55.08**；glibc **54.85** |
| `alloc_align` 上限探针 | `A=32768` 正例：`alloc_size=98304`、`frame_off=32768`；`A=65536` 由 `rej-spawn-align-too-large` 拒绝 |

**读法**：主收益是 94% 的 u32 档从 32 B 降到 24 B；`void` 档到 16 B。`alloc_size` 行按
`alignForward(head, max(8, frame_align)) + frame` 估算，head 由 `Result` 映射；旧头列是同一 1,109 帧上的
反事实（不是旧语料读数），与上一行 39.56 的差是头-帧对齐 padding，不是 allocator size-class。
1 字节 Result 仍是 24 B，这是
u16 字节字段相对 u8 log2 的代价（后者可到 16），被 `bench-resume` 的读数否决。语料 647 例比上一轮
638/1,101 帧多，所以 39.56 与 §2.16 的 46.37 不是同一语料的净差；同一仪器下当前值只作现状，头档
分布与头 pin 是形状证据。按旧 head −8 投影（46.76 → 38.76 / 70.83 → 52.33 / 60.04 → 54.64）只作量级；
当前 39.56/55.08/54.85 在更大的语料上测得，不能与 46.76 的旧值直接相减；`error!u32`/`?u32` 等 32 B 档
并不缩，是实际收益小于“全头 −8”投影的原因之一（仪器的 ctx/ResumeArg 仍近似）。

**resume 硬门**（5M pair，同机；`z_ps`，native 1800/1020 量级）：

| 版本 | RF | RS |
|---|---:|---:|
| 基线 u32 字节（`37a1cf83`） | 1278 | 1288 |
| u16 对照（`533eab4e`，旧公式） | 1282 | 1282 |
| u8 log2 round（`b38fa22b`） | 1394（+9%） | 1540（+19%） |
| u8 log2 mask（`01cfa199`） | 1513（+18%） | 1953 |
| 本项 u16（`56295c7a`，三次） | 1300/1299/1291（中位 1299） | 1281/1283/1283 |

读法：u16 的 RF 中位比基线高 21 ps（约 1.6%），落在本机 `bench-resume` 的 run-to-run 漂移内；
RS 低于基线；u8 的 +9%/+18% RF 明确在噪声外，因此 u8 log2 被否决。`u16` 对照证明头尺寸与帧偏移
本身没有回退，回退来自 u8 的 variable shift。本轮 **全量 Debug**：tests **647/647**、reject **95/95**、
unit **76/76**、gates **35/35**；Release* 未在本指纹复跑。

**钉子**：`tests/task-head-layout{,-u32,-u64,-u8,-ctx}.zig`；`tests-reject/rej-spawn-align-too-large.zig`；
`rej-spawn-frame-too-large-ctx-none.zig`（头变 16 B 后调整帧尺寸仍越界）；`spawn-align-request.zig`、
`frame-align-zero-sized-cross.zig`（字节对齐/帧偏移不变式）。

### 2.19 局部地址闭包：同段派生留栈 ＋ drive 实参按本次 drive 放置（2026-11-07，本机 WSL2，Debug）

**语料**：`tests/` **657 例**（新增 6 例：同段/跨段/环回派生、spawn 实参同段/跨段、普通调用返回地址）；
`run-tests-1107-050108`，`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` 全量绿。
**提交**：编译器指纹 `9ea7b1d7`。

| 量 | 读数 | 说明 |
|---|---|---|
| 帧分解 | **12,399 B / 1,128 帧**，均帧 **14.2 B**（组和 11.0） | `frame-bytes.py`；645 例有帧 |
| 逐组 | `pc` 1.0 / `params` 3.1 / `locals` 3.0 / `spills` 1.3 / `child` 2.6 B/帧 | padding 3.2 B/帧 |
| `alloc-placement` | **total=494 stack=94 frame=400**；stack 667 B / frame 2,841 B | 旧判据 2026-11-04（631 例）为 `460/53/407`；两轮语料不同，绝对值只作现状 |
| promotion reasons | `different_segment` 247 行/161 例；`loop_carried` 111/70；`address_escape` 42/36 | 旧 `address_escape` 为 93 行/77 例（631 例） |
| locals placement | total 1,016；frame 508；off-frame 508 | 含 call result / container / alloc / resume value / loop switch |
| spills | total 9,132；frame 232（2.5%）；register 8,900 | 本轮不改 spill 判据 |

**读法**：相对于 `0f69431b`（651 例 / 1,113 帧 / 12,507 B），本轮新增 6 例、帧数 +15，
总帧字节 −108 B；语料已变，不能把差额全部归因于局部放置。可直接比较的是
`alloc-placement` 的 stack 面：53 → 94，`address_escape` 93 → 42 行（631 → 657 例）。
同段派生的 slice 形状经临时地址 cell 继续追；检查构建下带对齐检查的 `@ptrFromInt` 仍按
整数丢失来源进帧，因此 `tests/alloc-derived-address-same-segment.zig` 只覆盖直接 `@ptrCast`，
整数往返只在跨段用例里作进帧钉子。

**水线**：Debug tests **657/657**、ReleaseSafe **657/657**、reject **98/98**、unit **76/76**、
gates **37/37**；ReleaseFast tests **656/657**（唯一 `resume-after-done-panics` 仍是 safety-only 用例）。
新增门 `alloc-storage-reach` 读六个钉子的 `alloc-placement` 精确计数与 `loop_carried`/
`different_segment`/`address_escape` 理由行。


### 2.20 `zcall` 站点的 pc 槽指针复用序言那一条（2026-11-07，本机 WSL2，Debug）

**口径**：与 §2.12 同一个用例（`tests/zcall-param-frame-transfer.zig`）的 `caller` lowered zfn；
`--verbose-air` 读 pass 产物 AIR，`--verbose-llvm-ir` 读优化前 IR；编译器指纹 `9c1dcbeb`。
本项只把每个 `zcall` 站点重发的那条**本帧** pc `field_ptr` 换成序言那条（`FrameAccess.pc_ptr_inst`，
与 `emitYield` 同形）；child 帧自己的 pc 指针仍按站点从 child 槽派生，那是另一个对象。
帧版式与任何投递放置都不变。

| 量 | 换前（§2.12 的行） | 换后 | Δ |
|---|---|---|---|
| caller AIR 指令 / 字节 | 61 / 549 B | **60 / 540 B** | −1 条 / −9 B |
| caller 优化前 LLVM IR 指令 | 24 | **24** | Δ0：那条 GEP 本来就被 CSE，机器码与 `zfn_insts` 基线都不动 |

**读法**：收益只在 AIR 体积（Debug 的 AIR 转储与 pass 内部走查读的都是这张表），运行期 Δ0。
§2.12 那一行仍是它自己那次修复的快照，不改写；本行只记随后的去重。


### 2.21 lowered zfn 的 hidden 三参不带调试物化（2026-11-08，本机 WSL2，Debug）

**口径**：新旧两个编译器各编同一份探针，交替跑
`./work/suites/run-coroutine-cost.sh bench-resume|bench-late-param`（5M 次同进程配对，`best-of-5`）；
动态指令数用 `valgrind --tool=cachegrind` 跑 `z` 模式的 100k resume；IR 用 `--verbose-llvm-ir`
（`basic-params-yield`、`catch-min`）；机器码用 `objdump -d` 看 `bench-resume.worker` 的入口。
被测改动是 `airArg` 对 `is_zfn and !is_user_arg` 直接回 `arg_val`（对照构建 `9c1dcbeb` 为该参数建
`alloca`+`declare`，其它模式给 `dbg.value`；被测构建 `403f3866`）。

| 量 | 读数 |
|---|---|
| 入口调试物化（`basic-params-yield.counter` 预优化 IR） | 3×(`alloca` ＋ `store` ＋ `dbg.declare`) → **0**；`gep pc` / `load pc` / `switch` 不变 |
| 同模块普通函数的命名形参（正控） | Debug 仍有 `dbg.declare`，ReleaseSafe 仍有 `dbg.value` |
| 每次 resume 的指令数（cachegrind Ir，100k resume） | `bench-resume` 8,836,996 → **8,536,993**；`bench-late-param` 9,037,578 → **8,737,575**；两者都 **−3.00003 条/resume**（−3.3% / −3.4%） |
| Debug 栈帧（`bench-resume.worker`） | `sub $0x60` → `sub $0x50`（**−16 B**） |
| `bench-resume` Debug z_ps（11 对交替） | 旧中位 **7218** → 新中位 **6724**（−6.8%） |
| `bench-late-param` Debug z_ps（3 对交替） | 旧 6011/5644/6128、新 6027/6587/6919 ⇒ **方向相反** |
| ReleaseFast / ReleaseSafe | 两条路径都在发任何 IR 之前返回 `arg_val`，IR 等价；读数 Δ 落在漂移内 |

**读法**：确定项只有两项 —— 每次 drive 少 **3 条 store**（三个 hidden 参数各一条），Debug 栈帧小 16 B；
`alloca` 在 Debug 是静态栈槽，本身不产生逐 drive 指令。墙钟面落在噪声里：`bench-resume` 方向一致，
`bench-late-param` 相反，而两者的 Ir 差完全相同 ⇒ 差额来自代码布局，不是本项。两个探针没有 `zcall`
站点，所以同一对构建间的另一处改动（§2.20 的 pc 槽指针复用，只改 AIR 体积）不会进入这两份产物。
所以本项的定性是**删掉一个无信息的调试产物**（无名变量的 home），不报成性能优化。

**钉子**：手工工具 `check-zfn-hidden-debug.py`（两例 × Debug/ReleaseSafe；对旧编译器按 3 条 `dbg.declare` 报红）；
`tests/basic-params-yield.zig`（hidden 侧）、`tests/catch-min.zig` 的 `fallible`（正控）。本项不改 z 帧版式
（帧字节 Δ0），改的只是编译器 Debug 构建里 lowered zfn 的栈帧。


### 2.22 `zcall` 的 pc 死写与纯 tail cancel guard（2026-11-08，本机 WSL2，Debug）

**口径**：编译器指纹 `93edc616`；AIR 用 `--verbose-air`、优化前 IR 用 `--verbose-llvm-ir`、
优化面用 `-OReleaseFast -femit-llvm-ir`（不是 `--verbose-llvm-ir`）。本项做两件事：
① caller 的 `pc` store 从 yielded/done 分叉之前移到每个站点的 yielded edge 块（共享 yield/done
exit 不变）；② done 路是纯 return 且无 live plain defer 的站点省略 `task.canceling` load，其余站点
保留，并给保留的 guard 发 `.unlikely`/`.likely` 权重。

| 量 | 换前 | 换后 | Δ |
|---|---|---|---|
| `zcall-param-frame-transfer.caller` AIR 指令 / 字节 | 60 / 540 B（§2.20） | **57 / 513 B** | −3 条 / −27 B：纯 tail 的 cancel load+branch 消失，yielded edge 补一条 label+`z_br`；pc store 本身只搬家 |
| `zcall-result-placement.direct_return` 优化后 IR | done 路含 `task.canceling` load+branch | **无** cancel load | 纯 tail guard 省略 |
| `zcall-result-placement.two_reads` 优化后 IR | done 路含 guard | **仍有** `load i1, ptr (frame/task + 22)` 与分支 | 非纯 tail 正控保留 |
| 保留 guard 的分支权重 | 无 | **`branch_weights {1, 2000}`**（cancel prong `.unlikely`，continuation `.likely`） | 只影响布局提示，不改语义 |
| 纯 tail 形状 | guard 保留 | 省略 | `scalar ret`、聚合 `ret_load`（callee 直写 store）、零宽 `ret` 都过门 |

**读法**：确定项是静态形状 —— 每个纯 tail 站点少一条 `canceling` load 与一条条件分支，pc store 从
done 路消失；非纯 tail（`return zcall f() + 1`、读结果、live `defer`）原样保留 guard。墙钟收益**未
声称**：本项交付的构建没有与旧二进制做同机配对；`bench-resume` 是纯 yield、不经 zcall，按构造不受
这两项影响；`chain-depth-*` 的 `+1` 尾仍是非纯 tail，guard 保留，因此它的斜率也不被本项改变。
纯 tail 链的墙钟需要另加探针并按 `chain-depth-*` 的配对口径读数。

**钉子**：`tests/zcall-pc-store.zig`（tail + 非 tail 两个站点）；`tests/zcall-tail-cancel-pure.zig`
（标量/聚合/零宽三种纯 tail，`root_pure` 作正控）；`tests/zcall-tail-cancel-cleanup.zig`（defer）；
`tests/zcall-tail-effect.zig`（effectful tail）；门 `zcall-pc-store`、`zcall-tail-cancel`。纯 tail
的终态断言在各用例的取消分支里，`EmittedBody.check` 另钉住 lowered body 恰有两条 native `ret`，且
分别在 done/yield 标签之后。


### 2.23 形参 load 的同 drive 环与容器 preheader（2026-11-09，本机 WSL2，Debug）

**口径**：编译器指纹 `56ea529c`；矩阵 `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
留下逐例 `param-load-placement` 行（不叠 `ZIG_CO_NO_BATCH=1` 时按 unit 分组，reader 行数不变，但“例”无法按文件数出）；
落点读数来自门 `zfn-param-load` 的优化前 IR（`--verbose-llvm-ir`）。本节的 `cleanup-reader`
pin 与 12 个 pin 是该次水线的读数；同一形状在门里后来叫 `cleanup-entry`，pin 数与最新读数见
§2.44。
本项只移动有槽形参的 `load`：序言、reader 旁、或最外层 cycle 容器的 preheader；不改帧版式、
ABI 或 spill/container 的放置。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **673/673** Debug ＋ **673/673** ReleaseSafe ＋ **672/673** ReleaseFast（`resume-after-done-panics` safety-only）／**99/99**／**82/82**／**41/41** |
| `param-load-placement` 决策 | **35** 个有容器的环 reader：**17** preheader（3 个首驱根、14 个续点根）＋ **18** 多根退回序言；**10** 例命中 preheader |
| 门 `zfn-param-load` | **12** 个 pin，五种落点：reader、prologue、preheader（首驱根与 continuation-root）、switch-preheader、cleanup-reader |
| 新增钉子 | dispatch-after-yield、自然环（首驱跑完循环、两次 resume）、yield-before-loop（continuation-root preheader）、yield-tail、break、loop 内 zcall、cleanup 两侧 |

**读法**：收益是**静态 load 频率**：preheader 只在到达该容器的 drive 付一条，序言每个 drive 都付；
同一 drive 多根或根在容器内（resume 落在容器体内）无法保证 preheader 先执行，退回序言。没有做
墙钟配对；`tests-probe/param-load-natural-loop.zig` 仍是测量夹具，本项不为它声称墙钟收益。

**钉子**：`tests/zfn-param-{late-done,sparse-read,loop-switch,both-mut}.zig` 四个旧形状；
`tests/zfn-param-switch-dispatch-after-yield.zig`、`zfn-param-natural-loop.zig`、
`zfn-param-yield-before-loop.zig`、`zfn-param-yield-tail.zig`、`zfn-param-break-loop.zig`、`zfn-param-zcall-loop.zig`、
`zfn-param-cleanup-{outside,loop}.zig`；`SuspensionGraph` 的环与根集合单测。


### 2.24 cleanup body 的形参 load 按一次性入口放置（2026-11-10，本机 WSL2，Debug/Release*）

**口径**：编译器指纹 `e1b9750e`；矩阵 `./work/run-tests.sh`（全量 Debug，另叠
`ZIG_CO_ZFLAGS='-OReleaseSafe'`／`-OReleaseFast`／`-OReleaseSmall` 各跑一遍）；落点读数来自门
`zfn-param-load` 的优化前 IR（`--verbose-llvm-ir`）。本项只移动 cleanup body 的 load：普通
reader、容器 preheader 与序言三条路径不变；不改帧版式、ABI、spill/container 的放置。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **675/675** Debug ＋ **675/675** ReleaseSafe ＋ **674/675** ReleaseFast ＋ **674/675** ReleaseSmall（唯一 `resume-after-done-panics` 为 safety-only）／**99/99**／**82/82**／**41/41** |
| 门 `zfn-param-load` | **13** 个 pin，五种落点：reader、prologue、preheader（首驱根与 continuation-root）、switch-preheader、cleanup-entry；cleanup-entry 三角色 = owner 在环外、owner 在环内、cleanup 内部循环 |
| cleanup reader 落点 | 三个用例各 **1** 条 cleanup entry load：`zfn-param-cleanup-{outside,loop,inner-loop}`；cleanup 内部循环每轮只读这一条，owner 所在 loop 不再使它退回序言 |
| `param-load-placement` / `param-cleanup-load` | 前者只记非 cleanup 环形 reader；后者逐 cleanup body 记 `body_id`/`param_inst`/`first_inst`/`reader_count`/`placement=cleanup-entry`。§2.23 的 35 个环 reader census 是 cleanup reader 分离之前的普通 reader 水线，本项不把它改写成今天的数字 |
| 帧字节 | **Δ0**（本项只移动 load，不改帧版式；未重跑 `frame-bytes.py`，不以未测读数报通过） |

**读法**：cleanup body 每任务至多进入一次（cancel guard → `.canceled`），所以首成员一条 load
覆盖该 body 的全部 reader，包括 cleanup 内的循环；owning zcall 在不在环上都不再影响这个落点。
普通 reader 的收益与 §2.23 相同，仍是静态 load 频率，没有墙钟配对。

**钉子**：`tests/zfn-param-cleanup-{outside,loop,inner-loop}.zig`；门 `zfn-param-load` 的
`cleanup-entry` pin 与 `param-cleanup-load` 事件；机制与落点判据见 `docs/maintenance.md` 的
形参 load 条目。


### 2.25 cleanup entry 的 load 不被序言 sweep 覆盖（2026-11-10，本机 WSL2，Debug）

**口径**：编译器指纹 `93ce7543`；矩阵 `./work/run-tests.sh`（全量 Debug）；落点读数来自门
`zfn-param-load` 的优化前 IR（`--verbose-llvm-ir`），`param-load-placement`／`param-cleanup-load` 来自
`--debug-log z_lowering`。本项只改重定向顺序（序言 all-uses sweep 移到全部放置之后）与
`redirectRead` 的自检；不改帧版式、ABI、放置判据本身，也不改 spill/container 的放置。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **677/677** Debug（`zfn-param-cleanup-multi-root`、`zfn-param-cleanup-two-params` 已入语料）／**99/99**／**82/82**／**41/41**；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| 门 `zfn-param-load` | **15** 个 pin；每个 pin 的每条形参 load 都必须有使用者（`load_result_is_read`），死 load 即红 |
| 多参数 cleanup | 同一 cleanup body 读两个参数：入口处 `%17 = load i32, ptr %5`、`%18 = load i32, ptr %6` 两条，各喂自己的读者，事件两行同 `body_id=1`／`first_inst=9`、不同 `param_inst`；非 cancel 的 defer 路径仍每读者一条 |
| 混合形状 | 同一参数同时有“多根环 reader（退回序言）”与 cleanup reader：`param-root-set … roots=multiple … placement=prologue`（该指纹下的名字，今 `param-load-placement`） 与 `param-cleanup-load … reader_count=1 placement=cleanup-entry` 同时成立，修复前 cleanup reader 实际读的是序言 load（那条 cleanup load 无使用者），修复后两条 load 各服务各自的 reader |
| 帧字节 | **Δ0**（本项只改重定向顺序；未重跑 `frame-bytes.py`，不以未测读数报通过） |

**读法**：cleanup 每任务的静态成本是每个被读参数一条 load（单参数 cleanup 即一条，而不是每个
drive 一条序言 load）；`param-cleanup-load` 的 `reader_count` 与 `param-load-placement` 的 `placement`
与真实重定向一致。
这是**诊断与静态频率**的修正，没有墙钟配对读数。

**钉子**：`tests/zfn-param-cleanup-multi-root.zig`；门 `zfn-param-load` 的 `cleanup-entry` pin；
`redirectRead` 的 `alwaysAssert`（`UsersIndex` 报出的 reader 必须确实持有被重定向的值）；顺序契约见
`maintenance.md` 的 `rewriteStorage` 条目，机制见同文件的形参 load 条目。

### 2.26 直投 store 也接受链接期固定的目的地址（2026-11-13，本机，Debug）

**口径**：编译器指纹 `decce64a`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
（685 例）；帧分解与 placement 汇总 `frame-bytes.py`（仪器与复现见 §1）。本项只改一个准入谓词
（`compileStoreDestination` 多一支：前端 interned 成常量的目的地址），不改帧版式、ABI、
任何其它放置判据。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 / probe | **685/685** Debug／**100/100**／**84/84**／**42/42**／**11/12**（唯一 CRASH 是已登记的 `void-switch-probe/void-switch-ordinary.zig` 零位 loop-switch 对照）；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| `call-result-placement` 全量合计 | `total=344 direct=**70** stack=**208** frame=66`（同语料对照 `direct=69 stack=209 frame=66`）⇒ **恰好一个站点从 stack 迁移到 direct**，`frame` Δ0；迁移面正是新增钉子 `zcall-store-delivery-global-target`，反向对照 `…-threadlocal-target` 留在 stack |
| 帧字节（全量 1,197 帧） | **Δ0**：组和 13,030 B、均帧 14.1、`padding` 3,849、`locals` 组 3,509、`spills` 组 1,389 全部与本项之前一致。直投栈槽本来就不占帧，所以该迁移不进帧也不减帧 |
| `locals-placement` | `total=1,097 frame=540 off_frame=557` ⇒ **Δ0**（`off frame` 同时含 `direct` 与 `stack`，所以本条不移动它） |
| `spills-placement` | `total=9,084 frame=226 in_register=8,858` ⇒ **Δ0** |
| 指令数（单形状） | `g=zcall leaf(42)` 的 pre-opt IR：函数体 54 → 57 行是**反向**注入的读数；恢复后回到 54 行，写槽由「进 caller-side alloca 再 copy」变成「callee 直接写 @g」，少一条 `alloca` 与一条 `load` |

**读法**：收益是**少一条 `alloca` + 一条 `load`**（优化后 IR 里两者本来就会被抹掉，所以**墙钟收益≈0**，
与 §4 的「直投收益 = 帧字节，不是寄存器」同源），**帧字节 Δ0**。真正的价值在语义面：全局写入
destination 在取消路径上仍然成立（与 `direct` 摇摆前的行为一致）。设置置为 `false` 的方向仍然安全：任何
判不了的形状退回 caller-side slot，只多付字节。

**钉子**：`tests/zcall-store-delivery-global-target.zig`（放宽的 `direct=1`）与
`tests/zcall-store-delivery-threadlocal-target.zig`（收紧的 `direct=0 stack=1`），两侧的精确计数都
在 `check-placement-reach.py` 的 `EXACT_SHAPES` 里；值断言在两侧都能通过，所以**计数行是唯一
可观察**。已反向验证：把 constant-address 那支关掉后，矩阵 **6/6 仍绿**、门 **变红**
（`direct=0, want 1`）。

**未做**：有槽形参经 `rewriteStorage` 换成 load 后的目的地仍被拒，因为那条 load 的落点由放置阶段
决定而放置跑在准入之后；该面登记在 `open-issues.md`。


### 2.27 帧组收成一个 `locals` 组，spill 事件改为家族同形的 `register-value-placement`（2026-11-14，本机，Debug）

**口径**：全量 `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
（685 例）；帧分解与 placement 汇总 `frame-bytes.py`（仪器与复现见 §1）。本项只改**记账**：`FrameLayout`
的 `spills` 组并入 `locals`，`spills-placement` 事件改为与另外五类同形的
`register-value-placement`（`total` / `direct` / `frame` / `*_bytes`），`off_frame` 这个伪放置消失。
放置判据、字段的 append 顺序、帧版式、ABI 全部不动，所以帧字节逐例 Δ0 —— 这就是验收账。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **685/685** Debug、**685/685** ReleaseSafe、**684/685** ReleaseFast（`resume-after-done-panics` safety-only，与既登记一致）／**100/100**／**84/84**／**42/42** |
| 帧字节（全量 1,197 帧） | 组和 **13,030 B**、均帧 **14.1**、`padding` **3,849**、`locals` 组 **4,898** —— 与 §2.26 的 13,030 / 14.1 / 3,849 / （3,509 + 1,389）逐例相同。合并前的 `locals` 3,509 ＋ `spills` 1,389 ＝ 合并后的 `locals` 4,898 |
| `register-value-placement` | `total=7,039 direct=6,813 frame=226 direct_bytes=38,673 frame_bytes=1,389`，1,193 个 body。分母比旧的 `spills-placement.total` 小，因为零宽定义不再计入（它们永远拿不到槽） |
| `locals-placement` | `total=8,136 direct=6,937 stack=433 frame=766`。合并前是 `total=1,323 direct=124 stack=433 frame=766 off_frame=557`：`total` ＋6,813、`direct` ＋6,813，其余三档 Δ0 |
| `live-across-suspend` | `kind=` 的第四档由 `spill` 改名 `register_value`，计数不变（1 行 / 1 例） |
| 对账 | `locals-placement` 的每个字段都是成员的加和：`total` ＝ 六个 `total` 之和，`direct` ＝ 70 + 54 + 6,813，`stack` ＝ 104 + 208 + 99 + 22，`frame` ＝ 433 + 66 + 8 + 33 + 0 + 226；`register-value-placement.frame`（226）与 `frame-bytes: locals=` 的增量（1,389 B）分别是合并前后 `locals-placement.frame` 的增量和 `frame_bytes` 的增量；`total`／`align` 逐例 Δ0。这是本项唯一的验收判据 |

**读法**：合并的理由不是省字节（Δ0），而是让“帧里有哪些槽”只有一个所有者。合并后
`locals-placement.frame` 就是组内字段数 —— `frame` 数的是 `FrameLayout.local_sources`
（一个槽一条 `FrameSlotSource`），`assertLayout` 钉死它等于组内字段数 —— 而不是两个数各算一遍再
希望它们相等。代价是 `frame-bytes` 的分组不再能把“跨挂起停车花了多少字节”单独量出来，所以
`register-value-placement` 的 `frame_bytes` 补回这个读数。

`locals-placement.direct` 从 124 涨到 6,937 是本项最显眼的变化，它是**纠正而不是回归**：语料里
96.8% 的寄存器值定义从来不跨挂起，读者直接读产生它的那条指令 —— 这本来就是 `direct`，与
`call-result` / `resume-value` 的 `direct` 同一个意思。旧口径把这些值排除在表外，聚合因此少算了
家族里最大的一类。想知道某一类的账读它自己那行；聚合的职责是反映实际数据，不是让比率好看。

`direct_bytes` 远大于 `frame_bytes`（38,673 vs 1,389）是口径差异而不是错误：`*_bytes` 一直是
“承载值的类型字节和”（流量），`frame_bytes` 是帧里那些槽的实际字节（驻留）。

`FrameSlotSource` 只有五个成员：loop-switch 操作数的槽是 entry-zone alloca，也就是 `stack` 放置，
永不进帧。为它留一个成员会让“组内字段数 = 各来源之和”多一个恒为 0 的项，与 `off_frame` 是同一个
错误形状（一个不代表任何东西的计数），所以它不进词汇表。`loop-switch-placement: frame=` 仍照旧
从 `total - stack` 推导打印（不是硬编码 0），回归时读数会自己动，只是不再假装背后有个来源。

**钉子**：`frame layout numbers the slots in group order and reaches all four ranks`（四种组秩、
`local_sources` 逐条对齐）、`frame layout assert accepts the empty-group shapes and the full rank
order`（`@typeInfo(FrameSlotSource).@"enum".fields` 全枚举各一槽，增删成员而不补槽会失败）、
`frame layout accepts a repeated rank and refuses to move backwards`（同组多槽不移动组起点）；
门 `log-schema`（`register-value-placement` 进 `EVENTS`，`spills` / `off_frame` 退出
`FIELD_KEYS`）、`live-across-suspend-reach`（`COUNT_KINDS` 改名）。

## 3. 历史 ✓（每次动帧版式/投递必须在此追加一行 ✓）

| 里程碑 | `frame_bytes` 合计 | 均 | `zfn_insts` 均 | `zfn_blocks` 均 | Δ |
|---|---|---|---|---|---|
| 改名基线（放置前 ✓） | 8932 | 57.3 | 93.1 | 20.8 | — |
| `70e57517` 调用结果三个放置 ✓ | 8876 | 56.9 | 93.1 | 20.8 | −56 B ✓（指令不增 ✓） |
| `5f77662e` 值容器槽两个放置 ✓ | **8604** | **55.2** | **92.6** | 20.8 | **−272 B** ✓（且指令 −0.5 ✓） |
| `54a3b39b` yield 恢复值槽两个放置 ✓ | **8604**（矩阵不变 ✗） | 55.2 | 92.6 | 20.8 | 矩阵 **Δ0** ✓；语料 **−152 B** ✓（40 有值 yield ⇒ 36 走栈 ✓，§2.3 ✓） |
| `98338aae` yield **栈放置 ⇒ direct 放置** ✓（栈放置退役 ✓） | **8604**（矩阵不变 ✗） | 55.2 | 92.6 | 20.8 | 矩阵 **Δ0** ✓；语料帧字节 **Δ0** ✓，但 36 个同运行 yield **各少 1 条 `alloc` + 1 次 load/store** ✓（§2.3 ✓） |
| 2026-09-19 派发 ⇒ **稠密序号 + `switch`** ✓（`suspend_ordinal` ✓、pc 写点 4 条 → 1 条常量 store ✓） | **8604**（矩阵 Δ0 ✓） | 55.2 | **90.4**（合计 14449 → **14109**，**−340** 条 / 156 例 ✓） | **26.9**（合计 3245 → **4201**，+956 ✓：每 case 体一条平凡 `z_br` 块 + 每个 lowered zfn 一条 `unreachable` 块 ✓，LLVM 折叠 ✓） | 语料 **492/492**（Debug + ReleaseFast ✓）+ reject **42/42 + 七关** ✓；模块 `blockaddress` 28 → **12** ✓、`indirectbr` 8 → **4** ✓；真 pass 输出下 4 个 lowered zfn 的调用链折叠为 **1** ✓、跨 lowered zfn 调用 **0** ✓；帧字节 **Δ0**（pc 仍 u32 ⇒ ① 未做 ✓） |

⇒ 合计 **−328 B / 156 例** ✓（**−3.7%** ✓）；指令数**下降** ✓（容器不再需要帧 `field_ptr` ✓）。

---
| `f92c641b` **loop-switch 的 dispatch 作为投递目的地** ✓（调用结果唯一的交付形状是 dispatch 时落在 switch 的 entry-zone 槽，dispatch 只剩跳回；`continue :sw @yield()` 的 resume 值走 direct，不再占帧槽） | 矩阵未复跑（§2.0 的最后一次矩阵读数仍属 `69948cd5`） | — | 未复跑 | 未复跑 | 语料 **638/638**（Debug ✓）＋ reject **81/81** ✓ ＋ 单测 **76/76** ✓ ＋ 门 **35/35** ✓；语料组和 **12,398 B / 1,101 帧**（`frame-bytes.py`，比 §2.15 多 4 例 ⇒ 绝对值只作现状）；形状读数（AIR 92 → 89 条、Debug 的 zcall 结果槽与 dispatch 的 load/store 对消失、resume 值帧 −4 B、跨挂起对照仍 `frame`）见 §2.16 |
| `69948cd5` **① pc 位宽自适应** ✓（`pcSlotType` ✓：恢复点 ≤255 ⇒ `u8` ✓，≤65535 ⇒ `u16` ✓，否则 `u32` ✓；父子帧宽度一致由 `fieldType(pc)` 反查 ✓） | **8072**（**−532 B / −6.2%** ✓） | **51.7** | 14109 **Δ0** ✓ | 4201 **Δ0** ✓ | 语料 **493/493**（Debug + ReleaseFast ✓）+ reject **42/42 + 七关** ✓ + 单测 **58/58** ✓；counts `pc` 组 **4.0 → 1.0 B/帧** ✓（占均帧 **24.3% → 8.7%** ✓，padding 相应上升 ✓ —— −532 B 是**扣掉 padding 增长后**的净额 ✓）；**独占且唯一**到手的收益 = 帧字节 ✗（帧槽提升进寄存器（register promotion）/ 分配消除均未发生 ✗，证据见 switch 分发计划的 §10（git 历史）✓） |
| `69948cd5` **tuple 逐字段声明对齐** ✓（Route B ✓：`TupleTypeInit.field_aligns` ✓，让帧槽能声明**超过其类型自然对齐**的对齐 ✓） | **8072（Δ0 ✓）** | **51.7** | 14109 Δ0 ✓ | 4201 Δ0 ✓ | 矩阵 **版式中性** ✓（生成器不用 `align(N)` 局部 ⇒ Δ0 ✓）；新增 `tests/frame-align-32-cross.zig` ✓（`align(32)` 局部跨挂起 ⇒ 地址前后皆为 32 的倍数 ✓，修前 `before=1 after=1` ✗）；两条 `@alignCast` 用例由“**偶合**成立”（旧 pc=u32 让局部组从 4 对齐起 ✓）变“**保证**成立” ✓；`step=child-type-align` decline **退役** ✓（child 槽改挂**最严子帧对齐** ✓，子帧按自身类型 bitcast 重解释 ✓）；上游改动**默认关** ✓（`any_aligned_fields=false` ⇒ 既有 tuple 的 extra / key / hash **逐字节不变** ✓） |
| `9899b7d4` **tuple 声明对齐取“下界”** ✓ + **child 槽对齐钉子 ×2** ✓ | **8072（Δ0 ✓）** | **51.7** | 14109 Δ0 ✓ | 4201 Δ0 ✓ | ① 版式内改 `max(声明值, 自然对齐)` ✓（原为**替换** ✗）⇒ “声明 ≥ 自然”自证 ✓；`maxUnionTy` 删掉同尺寸比对齐的**残留** ✗（只比 `abiSize` ✓）；LLVM tuple 分支的 `packed` 保底变**死码** ✗ ⇒ 删 ✓。**新钉子**：`tests/frame-align-child-mixed.zig` ✓（存储类型选大帧 ✓、对齐只能靠声明通道 ✓）、`tests/frame-align-hostile-alloc.zig` ✓（敌意分配器 ⇒ 请求过弱就现形 ✓）；两条均经**反向**验证敏感 ✓（实测 `%64 = 16` ✗ / `before=8` ✗）。**语料 counts**（`run-tests-0920-002605` ✓，495 例 ✓）：491 例有帧 / **884 帧** ✓ / 组和 11.9 / 均帧 **15.3** ✓；逐组 ✓ `pc` 1.0（8.4% ✓）/ `params` 3.0（24.9% ✓）/ `locals` 4.0（33.3% ✓）/ `spills` 1.2（9.7% ✓）/ `child` 2.8（23.7% ✓）；padding 3.4 ✓（↑ 起于新增的超额对齐局部 ✓）。**水线** ✓ Debug **495/495** ✓ + ReleaseFast **495/495** ✓ + 单测 **58/58** ✓ + reject 42/42 + 七关 ✓。|
| `7e07d079` + `12d7ad90` + `f20f813b` **环回携带判据 ✓ + raw-word 兜底退役** ✗ | **8072（Δ0 ✓）** | **51.7** | **14105**（**−4** ✓） | 4201 Δ0 ✓ | 判据 = **线性段 ∨ 环回携带** ✓（读与某挂起点同环体且该挂起点在读之后 ⇒ 回边下一轮跑在挂起点后 ⇒ 必落帧/槽 ✓；**同体更早写** = 屏障 ✓，**子体内的写不算** ✗ —— 可能被跳过 ✓）；四类挂起点统一 ✓（alloc ✓ / 值溢出 ✓ / 溢出改写 ✓ / z 指令槽 ✓ / 容器槽 ✓）；**兜底退役** ✗：针是**裸下标** ⇒ 真引用（bit31 ✓）永不匹配 ⇒ 其全部命中皆为巧合 ✓（`net-poll-multi` 的 `stage` 全靠 `dbg_stmt` 行号 ✓），**删后全量仍绿** ✓ = 巧合从未承重 ✓；火线实测 ✓：溢出改写 **356 次 / 19 例** ✓（`control-loop-continue-label` 69 ✓、`net-poll-multi` 39 ✓）、容器槽 **6 例** ✓（真实用例 ✓）、z 指令槽 **0** ✗；新钉子 ✓ `tests/loop-carried-local.zig` ✓（209 ✓）/ `tests/loop-carried-value-read.zig` ✓（154 ✓，双臂 + 运行期值 ✓ —— 单臂块被 Sema 折叠 ⇒ 无槽 ✗；实际承重者是 alloc 判据 ✓，容器判据是第二票 ✓ ⇒ 名字因此修正 ✓）/ `tests/z-inst-slot-loop-carried.zig` ✓（z 指令槽判据的**见证** ✓：驱动**递增 resume** ⇒ 陈旧读落入和里 ✓，禁用判据后 yield 例**变红** ✗ ⇒ 想要 3 得 6 ✓）；**水线** ✓ Debug **501/501** ✓ + ReleaseFast **501/501** ✓ + 单测 58/58 ✓ + reject 49/49 + 七关 ✓（放置的钉子未位移 ✓）；counts（`run-tests-0920-205219` ✓）496 例 / **889 帧** ✓、组和 **11.8** ✓（`locals` 4.0 → **3.8** ✓、`spills` 1.3 ✓）；旧探针**退役** ✓；**counts 口径扩成** ✓：`frame-bytes.py` 新增 `live-across-suspend decisions` + `allocation promotion reasons` 两节 ✓（**行数 / 例数分开** ✓ —— 一个形状里火很多次 ≠ 覆盖很多形状 ✓）⇒ 全语料实测 ✓ spill **356 行 / 19 例** ✓、container **6 / 6** ✓、z_inst **2 / 1** ✓；理由 ✓ `different_segment` 163/94 ✓、`loop_carried` **97/59** ✓、`use_shape` 73/60 ✓、`no_segment` 26/24 ✓、`call_arg` 2/2 ✓；**屏障不变量入代码** ✓：`std.debug.assert(body_of(member) == body_id)` ✓ —— 本体枚举若伸进子体，屏障就会信任一个可能被跳过的写 ✗ ⇒ 现在是**响亮失败** ✓；全量 501 ✓ 通过 ⇒ 该性质在语料内成立 ✓；**新形状** ✓（`794861d9` ✓ + 后续 ✓）：`tests/loop-carried-local.zig` 四形状 ✓ + 25 ✓ + 7/1112 ✓；**第四形状 = alloc 判据的正向见证** ✓（同形双任务交替 ⇒ 原生帧同址 ⇒ B 的种子确定性覆写 A 的局部槽 ✓；禁用该子句后 A 读到 B 的种子 ⇒ `error: Want7` ✗ ✓）；第三形状对“砍祖先走链”注入**不敏感** ✗（原生槽残留仍为 3 ✓）⇒ 如实记为“钉值不钉判据” ✗（教训：**值不敏感 ≠ 判据不必要** ✓，要看见陈旧读必须让槽被确定性覆写 ✓）；刷新鲜读数（`run-tests-0920-223756` ✓）：497 例 / **895 帧** ✓、组和 **11.9** ✓。|
| `0f69431b` **形参 load 按 reader 分档** ✓（无环 reader ⇒ 序言 `field_ptr` + 每 reader 一条 `load`；有环 reader ⇒ 序言一条 `load`；无 reader ⇒ 不发 material） | **7272**（矩阵读数；本项不改帧布局，Δ0 ✓） | **46.6** | **13586**（矩阵读数；本项单 reader 少 load、多 reader 多 load，总账含期间其它变化 ⇒ 不单独归因） | **4215** | 矩阵 156/156 ✓；语料 **651/651**（Debug ✓）＋ 全量 ReleaseSafe **651/651** ✓、全量 ReleaseFast **650/651**（唯一 `resume-after-done-panics` 为 safety-only 用例）✓ ＋ reject **98/98** ✓ ＋ 单测 **76/76** ✓ ＋ 门 **36/36** ✓；新增 IR 门 `zfn-param-load`（`late_done` 读者块、`sparse_read`/`loop_switch` 序言、`both_mut` 两侧各一条，且无 param store）；`bench-resume` 30 对旧/新二进制 paired 中位 **0 ps** ✓；`bench-late-param` 改为真实 per-reader 后 z_ps 约 **1120**（旧 lowerer 约 **1455**，仅同机参考）；帧字节本项 Δ0 ✓ |
| `9ea7b1d7` **局部地址闭包**（`AllocStorage.State` 地址/载体/cell；access/borrow 过段与回边；escape 仍进帧） | 矩阵未复跑 | — | 未复跑 | 未复跑 | 语料 **657/657**（Debug）＋ ReleaseFast **656/657**（`resume-after-done-panics` safety-only）＋ reject **98/98** ＋ 单测 **76/76** ＋ 门 **37/37**；帧分解 **12,399 B / 1,128 帧**（`frame-bytes.py`，657 例，645 例有帧）；`alloc-placement total=494 stack=94 frame=400`；`address_escape` **42 行 / 36 例**（旧 93/77，语料 631）；新增门 `alloc-storage-reach` 与六个局部地址钉子，详见 §2.19 |
| `0f32ceac` **跨挂起判据 = 发射序 CFG 的一个 segment** ✓（`SuspensionGraph`：`pos_of` 的节点 + 成员链派生的边；五个站点共用 `classifyCrossing` 的一份答案（`crossesSuspend`／`liveAcrossSuspend`），`different_segment`／`loop_carried` 与其补丁函数退役 ✓） | **12,384**（组和；Δ **−127 B** / 1,142 帧 ✓） | **10.8**（均帧 14.0 ✓） | 未复跑（本项不动发射的指令数 ✓） | 未复跑（不改帧版式 ✓） | 逐组 ✓ `pc` 1,143 Δ0 ／ `params` 3,589 Δ0 ／ `locals` 3,305（**−27** ✓）／ `spills` 1,325（**−100** ✓）／ `child` 3,022 Δ0；padding 3,653（−26 ✓）；`locals` 放置 frame 502／1,024（前 508）；`alloc-placement` total=494 stack=**95** frame=**399**（前 94／400 ⇒ 只动一个局部，方向进帧→留栈 ✓）；`spills-placement` total **8,559**／frame **217**（前 9,132／232 ✓ —— `total` 的下降不是判据变严：cleanup 体此前被重复走查 ⇒ 同一函数报 372 个寄存器值定义，`entered_bodies` 表修好后分母才是真数）；提升理由 `crosses_suspend` 357/205 ＋ `address_escape` 42/36（前 `different_segment` 247/161 ＋ `loop_carried` 111/70 ＋ 同 42/36）；`live-across-suspend` 只记发射序看不出的那一种 ⇒ spill 1/1、container 4/4、z_inst 2/1、alloc 188；新钉加入后（**662 例**）650 例有帧 / 1,144 帧、组和 **12,406 B**、`alloc-placement` total=500 stack=97 frame=403；语料 **662/662**（Debug ＋ ReleaseSafe）＋ ReleaseFast **660/661**（`resume-after-done-panics` safety-only）＋ reject **98/98** ＋ 单测 **76/76** ＋ 门 **40/40**；新增钉子 `tests/alloc-loop-exit-not-carried.zig`（精确计数入 `alloc-storage-reach`）；机制与四条实现期修正见 `docs/discussions/2026-11-09-cfg-suspend-crossing.md` §4 |
| `38e917d2` **块结果是派生，不是地址发布** ✓（`classify` 的 `.br` 派生到 `br.block_inst`；`switch_dispatch`／`loop_switch_br`／`try_ptr`+`try_ptr_cold` 保持闭合，理由写进代码：switch 操作数不能承载地址，try 在 lowering 之后不是 body 成员 ⇒ 不以 user 身份出现） | **12,426**（组和；同语料 stash 对照 12,430 ⇒ **−4 B** ✓，逐例只动 `alloc-br-block-result` 36→32） | **10.8**（均帧 14.0 ✓） | 未复跑（本项不动发射的指令数 ✓） | 未复跑（不改帧版式 ✓） | 逐组 ✓ `pc` 1,147 ／ `params` 3,591 ／ `locals` 3,337 ／ `spills` 1,329 ／ `child` 3,022；padding 3,671；`locals` 放置 total 1,034 / frame **508**（前 509 ✓）；`spills-placement` total 8,617 / frame 218；提升理由 `crosses_suspend` 362/207 ＋ `address_escape` 42/36（Δ0 ✓ —— 这 42 个局部走调用／返回／未知目标存储／asm／整数运算，全是 A 类 fail-closed）；语料 **663/663**（Debug ＋ ReleaseSafe）＋ ReleaseFast **662/663**（`resume-after-done-panics` safety-only）＋ reject **98/98** ＋ 单测 **76/76** ＋ 门 **40/40**；新增钉子 `tests/alloc-br-block-result.zig`（一正一反，精确计数入 `alloc-storage-reach`）；逃逸普查与「42 行／36 例」预估被证伪的过程见 `docs/discussions/2026-11-09-cfg-suspend-crossing.md` §8 节点 3 与 §12 |
| `6628696b` **spawn 展开审计改读跨挂起** ✓（`assertMatches` 的后半块问 `crossesSuspend` 而不是比段号；`EmissionOrder.seg_of` 的最后读者随之消失，整张表退役 ✓） | **12,426（Δ0 ✓）** | **10.8（Δ0 ✓）** | 未复跑（本项不动发射的指令数 ✓） | 未复跑（不改帧版式 ✓） | 逐组 Δ0 ✓（`pc` 1,147 ／ `params` 3,591 ／ `locals` 3,337 ／ `spills` 1,329 ／ `child` 3,022；`locals` 放置 frame 508；`spills` frame 218；promotion reasons `crosses_suspend` 362/207 ＋ `address_escape` 42/36）——这一块只决定要不要 abort、不发射任何指令 ✓；语料 **663/663**（Debug ＋ ReleaseSafe）＋ ReleaseFast **662/663**（`resume-after-done-panics` safety-only）＋ reject **98/98** ＋ 单测 **76/76** ＋ 门 **40/40**；**可达性读数**：663 例里审计 **15 个**发生过展开的 body，展开新增指令读到的 off-frame 值 **0 个**（三个专门形状也是 0）⇒ 它是不可达后备，改判据不会让语料动一个字节 ✓，机制与普查见 `docs/discussions/2026-11-09-cfg-suspend-crossing.md` §8 节点 4 |

| `decce64a` **直投 store 也接受链接期固定的目的地址** ✓（`compileStoreDestination` 多一支：`nav`（非 threadlocal）与 `uav`，以及从它们出发的 `field`／`eu_payload`／`opt_payload` 投影；拒绝 `int`／`comptime_field`／`arr_elem`／`comptime_alloc`） | **13,030**（组和，**Δ0** ✓） | **10.9**（均帧 14.1，**Δ0** ✓） | 未复跑（本项不减少发射指令：少一条 `alloca` + 一条 `load`，单形状从 57 行回到 54 行，优化后两者本来就被抹掉） | 未复跑（不改帧版式 ✓） | 语料 **685/685**（Debug）＋ reject **100/100** ＋ 单测 **84/84** ＋ 门 **42/42** ＋ probe **11/12**（已登记的零位 loop-switch 对照）；`call-result-placement` 全量 `direct=70 stack=208 frame=66`（对照 `69/209/66`）⇒ **恰好一例 stack→direct**；`locals-placement` `total=1,097 frame=540 off_frame=557` **Δ0**；`spills-placement` `total=9,084 frame=226` **Δ0**；padding 3,849 **Δ0**；两侧钉子 `zcall-store-delivery-{global,threadlocal}-target`，已反向验证（关掉该支 ⇒ 矩阵 6/6 仍绿、门变红）；详见 §2.26 |
| 帧组收成 `locals` ＋ `register-value-placement`（§2.27） | **13,030（组和，Δ0 ✓）** | **10.9**（均帧 14.1，Δ0 ✓） | 未复跑（本项不动发射的指令数 ✓） | 未复跑（不改帧版式 ✓） | 记账项：`spills` 组并入 `locals`（合并后 `locals` 4,898 = 前 3,509 + 1,389），`frame-bytes` / `frame-padding` 少一列；`register-value-placement` `total=7,039 direct=6,813 frame=226`（旧口径只有 `spilled=226`）；`locals-placement` `total=8,136 direct=6,937 stack=433 frame=766`（前 1,323 / 124 / 433 / 766 —— `frame` 不动，`direct` 补齐了此前不在表里的 6,813 个就地读）；`FrameSlotSource` 五个成员（loop-switch 不进词汇表：它的槽是 entry-zone alloca）；`live-across-suspend` 第四档 `spill` → `register_value`；`total`／`align` 逐例 Δ0；语料 **685/685**（Debug）＋ **685/685**（ReleaseSafe）＋ **684/685**（ReleaseFast，`resume-after-done-panics` safety-only）＋ reject **100/100** ＋ 单测 **84/84** ＋ 门 **42/42**；详见 §2.27 |

## 4. 诚实边界 ✗

* **语料测得** ✓（156 + 当时的 490；当前 **633** ✓），对任意程序**无证明** ✗ —— 与“零拒绝”判据同性质 ✓（见 `docs/z-spec.md` §5.1 出厂判据 ✓）。
* **不含二进制尺寸** ✗（未测 ✓）；`zfn_insts` 是**静态计数** ✓ 不是执行成本 ✓；wall-clock 自 §2.6 起**只对两个宽体形状**有数 ✓（其余形状仍无 ✗）✓。
* 直投/栈槽/帧槽三个放置的收益 = **帧字节** ✓，**不是寄存器** ✗（已由优化后 IR 实测证伪 ✓，见硬化轮记录 §1-③，git 历史 ✓）。
* 均帧跨语料不可比 ✓（§2.1 55.15 ✗ vs §2.2 15.9 ✓）；引用数字时必须写清**仪器 + 语料 + 提交** ✓。
* **仪器盲区** ✗：156 矩阵的形状生成器**不使用**有值 `@yield` ✓ ⇒ yield 恢复值槽这个放置在矩阵上**恒 0 影响** ✗ ⇒ 它只能用语料行（§2.3 ✓）度量 ✓。

### 2.28 直投 store 也接受形参目的地，投放点在续点上重读 param 槽（2026-11-15，本机，Debug）

**口径**：指纹 `31826590`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（691 例，批量）
与逐例仪器遍 `ZIG_CO_NO_BATCH=1`（同 flags，691 例，目录 `run-tests-1115-121643`）；帧分解与 placement
汇总 `frame-bytes.py`（仪器与复现见 §1）。本项改准入的一条臂与投放点的取值：形参目的地在 continuation
上重读 frame 的 param 槽（`DeliveryRoot.param`），不改帧版式、ABI、其它放置判据。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **691/691** Debug／**100/100**／**41/41**（`run-unit z_lowering`）／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| 八例 store-delivery 钉子（`check-placement-reach.py` 单跑） | `param-target` **`direct=0 stack=1` → `direct=1 stack=0`**；`param-target-loop`（新钉）**`direct=1 stack=0`**；`derived-param-field`（新钉，两 zfn 合计）**`direct=0 stack=2`**；`prologue-stable`／`global-target` 仍 `direct=1`，`derived-index`／`derived-field`／`threadlocal-target` 仍 `direct=0 stack=1`。前后读数同语料、同 flag：改前 `run-probe-1115-113104`／`run-tests-1115-120707`，改后 `run-probe-1115-120640`／`run-tests-1115-121643` |
| `call-result-placement` 全量合计 | `total=355 direct=74 stack=213 frame=68`（691 例）。与 §2.26／§2.27 的 `344/70/208/66` 不可逐项相减：语料自那以后多了 6 例，其中两例是本项新增钉子 |
| 帧字节（679 例有帧 / 1,216 帧） | 组和 **13,234 B**、均帧 **14.1**、`padding` **3,926**、`pc` 1,217、`params` 3,847、`locals` 4,946、`child` 3,224。**本项 Δ0**：被准入的站点省掉的是 entry-zone 的 4 B alloca（不进帧），帧槽本来就没有 |
| 受影响的逐例帧 | 改前改后相同：`param-target` 的 caller `pc=1 params=8 locals=0 child=8 total=24`（callee `params=4`）；`param-target-loop` 的 caller `pc=1 params=12 locals=4 child=8 total=32`（`locals` 是循环计数器，与本项无关） |
| `locals-placement` / `register-value-placement` | `total=8,228 frame=774`（9.4%）／`total=7,115 frame=229`（3.2%，1,413 B）。直投站点在“非帧”一侧从 `stack` 挪到 `direct`，两档都在 off-frame，所以两项计数不变 |
| 单形状指令面 | `param-target` 的 caller 投递前 `field_ptr`+`load`（2 条）从 param 槽取值，callee 直接写 `p.*`；旧路径是 entry-zone `alloca`＋callee 写槽＋`load` 槽＋`store` 到 `p.*`（4 条，alloca 由序言发）。旧侧 AIR 行数未在本指纹重采，只记机制差 |

**读法**：收益是**少一条 4 B entry-zone alloca 与一次槽往返**（写槽＋读槽换成一次 param 槽 load），
优化级下两者本来就会被抹掉，墙钟≈0。真正的价值有两条：准入不再依赖放置阶段（形参 load 落在序言、
cleanup entry、容器 preheader 还是 reader 旁都不参与判断），以及形参与帧 `alloc`／链接期常量在取消
语义上统一——callee 的 `ret` 就是那次写，`@cancel` 不能收回（`tests/zcall-store-delivery-param-target.zig`
的 cancel 臂钉住这一相位）。

派生指针目的地（`p.f = zcall ...`）**不在**本项收益里，读数仍是 `direct=0 stack=2`：要救它得把整条
投影链搬到续点重派出，那是另一个机制，不是给 param 槽加一次重读能解决的。

### 2.29 直投 store 在投放点重新派生目的地，`threadlocal` 目的地因此可准入（2026-11-15，本机，Debug）

**口径**：指纹 `9c8c86ea`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（692 例，批量；
`run-tests-1115-192455`）、`./work/run-reject.sh`（100）、`./work/run-unit.sh z_lowering`（41）、
`./work/gates.sh`（43）。语料级 `call-result-placement` 由同一批量日志求和；逐例仪器遍
（`ZIG_CO_NO_BATCH=1` + `frame-bytes.py`）**未在本指纹重跑**，所以下面没有帧分解读数——本项改的是
一个站点的投递地址来源，帧版式的变化只落在被准入的那两个形状上，逐例帧字节需要时再取。

本项把准入从“目的地形状白名单”换成“place 能否在投放点重新派生”：`.rederived` 的 place 是纯计算
（`fieldPtrOf` 的投影、`bitcast`、`runtime_nav_ptr`）时，准入把 place 编成步骤，
`Emitter.replayDeliveryPlace` 在 continuation label 之后逐条重发；根只能是序言派生的帧槽指针、
形参槽、链接期常量或隐藏 `.arg`。底部是
load／call 结果／运行期算术的 place 仍退回 caller-side slot。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **692/692** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| store-delivery 钉子（`check-placement-reach.py` 单跑） | `derived-field` **`direct=0 stack=1` → `direct=1 stack=0`**；`threadlocal-target` **`direct=0 stack=1` → `direct=1 stack=0`**（cancel 臂随之翻成 `g == 42`：callee 的 `ret` 就是那次写）；`prologue-stable`／`global-target`／`param-target`／`param-target-loop` 仍 `direct=1 stack=0`；`derived-param-field` 仍 `direct=0 stack=2`，`derived-index` 仍 `direct=0 stack=1` |
| `call-result-placement` 全量合计 | `total=356 direct=77 stack=211 frame=68`（692 例）；上一水线 §2.28 是 `355/74/213/68`。差额 = 两个形状 `stack→direct`（各 −1 stack，+1 direct）＋ 新转正的跨线程用例（+1 total，+1 direct） |
| 单形状指令面 | 被准入的形状少一条 caller 侧 entry-zone `alloca`（结果槽）与一次槽往返（callee 写槽、caller 读槽写目的地）；多出的是 label 之后重发的 place 指令（`derived-field` 一对 `bitcast`+`field_ptr` 再加一层 `field_ptr`，`threadlocal` 一条 `runtime_nav_ptr`），它们在优化级下与前一次同类计算合并，净收益是那次往返 |
| 帧版式 | 准入不改帧：省掉的是 entry-zone 的 4 B alloca 与一条 spill（目的地不再跨挂起停车），帧槽本来就没有。逐例帧读数未在本指纹重取 |
| 跨线程行为 | `tests/zcall-store-delivery-threadlocal-cross-thread.zig`（本项转正）：A 线程驱动一次停住、B 线程驱动到完成，实测 `worker_g=42 main_g=0`；改前同形状是 `worker_g=0 main_g=42`（§2.28 水线上取得） |

**读法**：这一项的主要收益不是字节，而是**语义**：`threadlocal` 目的地的地址按线程稳定、不按 task
稳定，只有一个在该 drive 的执行上下文里**重新派生**的地址才指对实例；此前的 fallback 把首驱算出的
地址停车进帧，跨线程 drive 会写另一条线程的实例（`tests-bug/` 那条 exhibit 就是它）。收益为负的形状
是底部为 load 的 place（`a[i]`、形参经临时量投影的 `p.hits`）：重发一个 load 需要先回答“该槽在挂起
期间有没有被写”，那是别名问题，不属于本 pass 的判据；它们仍走 caller-side slot，读数不变。

用户自己把 per-thread 地址存进任务存储的形状（`zcall f(&g)` 的实参、写进局部槽的指针值）不在本项
范围内：实参与用户表达式只求值一次是 ABI 语义，重发 place 不重求值表达式。它是 `z-spec.md` §6.9 的
value 一侧，钉在 `tests/zcall-threadlocal-frozen-arg.zig` 与 `tests/spawn-threadlocal-frozen-arg.zig`；
前端把 `const` 初始化器下沉到使用点所引起的不一致登记在 `open-issues.md`。
### 2.30 线程契约写成 §6.9，place 与 value 各自成词（2026-11-15，本机，Debug）

**口径**：指纹 `d43a1a45`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（694 例，批量；
`run-tests-1115-224231`）、`./work/run-reject.sh`（100）、`./work/run-unit.sh z_lowering`（41）、
`./work/gates.sh`（43）。本项**不改发射**：lowering pass 的改动只有注释（“child”只留作子帧与
`frame.child` 槽，指被调函数一律写 callee），`lib/std/ztask.zig` 的头注释加了 drive/线程契约段。
语料 +3 例（两个 `*-threadlocal-frozen-arg.zig` 与 `zcall-threadlocal-folded-const.zig`），逐例帧字节未在本指纹重跑。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **695/695** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| `call-result-placement` 全量合计 | `total=358 direct=79 stack=211 frame=68`（695 例）；上一水线 §2.29 是 `356/77/211/68`，差额即新增的两个纯 return zcall 站点（`zcall-threadlocal-frozen-arg`、`zcall-threadlocal-folded-const`）各一例 `.result` 投递 |
| store-delivery 八例钉子 | 全部不变（`prologue-stable`／`global-target`／`param-target`／`param-target-loop`／`derived-field`／`threadlocal-target` `direct=1`，`derived-param-field` `stack=2`，`derived-index` `stack=1`） |
| 新钉子 | `tests/zcall-threadlocal-frozen-arg.zig` 与 `tests/spawn-threadlocal-frozen-arg.zig`：A 线程求值一次、B 线程把 task 驱动到完成，实测 `worker_g=0 main_g=42`（value 侧）；`zcall-store-delivery-threadlocal-cross-thread.zig` 与 `zcall-threadlocal-folded-const.zig` 是 `worker_g=42 main_g=0`（place 侧，后者钉的是折进使用点的 `const` 绑定）。成对存在，改一侧的答案必使另一侧失败 |
| 帧版式 | 未变（本项无代码改动；两个新用例各有一个 `*u32` 参数槽与一个 `u32` 参数槽，语料级帧统计未重取） |

**读法**：这一项买到的是**可引用的契约**，不是字节。`z-spec.md` §6.9 把“drive 同步、可换线程、线程上下文
只在求值点取样”写成 R1–R6；`docs/glossary.md` 新增 `place` 与 `value` 两条，并把它们与既有的 `placement`
（存储分类）、`location`（解析出的地址）切开。至此 `threadlocal` 的两条写法各有名字、各有一个钉子，
`open-issues.md` 只剩一条真正的偏差：前端把 `const` 初始化器下沉到使用点，使求值点被移动（§“frontend 的
const …”）。

### 2.31 投放点的目的地编成步骤列表，准入与发射合成一份（2026-11-16，本机，Debug）

**口径**：指纹 `ef756ea4`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（696 例，批量；
`run-tests-1116-111004`）、`./work/run-reject.sh`（100）、`./work/run-unit.sh z_lowering`（41）、
`./work/gates.sh`（43）。语料级 `call-result-placement` 由同一批量日志求和；逐例仪器遍
（`ZIG_CO_NO_BATCH=1` + `frame-bytes.py`）**未在本指纹重跑**，所以下面没有帧分解读数——本项不新增也不
删除帧槽，重放的步骤是入口区指令，不是帧存储。

本项把 `.rederived` 的两半合成一份：准入的 `compileDeliveryPlace` 把 place 编成“根 + `field_ptr`／
`bitcast` 步骤”，发射的 `Emitter.replayDeliveryPlace` 在 continuation label 之后只按列表 append，不再
二次解码 AIR。因此 `StoreDestinationOrigin` 折到三个 tag（`.undecided`／`.operand`／`.rederived`）：
形参目的地与 interned 常量目的地分别成为 `param` 根与 `constant_or_abi_arg` 根，`.param` 与常量那一半的
`.operand` 随之消失。根只有四种：`constant_or_abi_arg`（interned 常量或隐藏 `.arg`）、`local`（帧提升的
局部槽）、`param`（形参帧槽）、`nav`（`runtime_nav_ptr`）。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **696/696** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未在本指纹复跑，不隐含通过 |
| 十二例 store-delivery 钉子（`check-placement-reach.py` 单跑） | `derived-param-cast` 新增并 **`direct=1 stack=0`**（新用例，旧实现在这个形状上是 ICE，见上一行 exhibit）；`prologue-stable`／`global-target`／`param-target`／`param-target-loop`／`derived-field`／`threadlocal-target` 与三条线程投递仍 `direct=1 stack=0`；`derived-param-field` 仍 `direct=0 stack=2`，`derived-index` 仍 `direct=0 stack=1` |
| `call-result-placement` 全量合计 | `total=359 direct=80 stack=211 frame=68`（696 例）；上一水线 §2.29 是 `358/79/211/68`。差额 = 新转正的 `derived-param-cast`（+1 total，+1 direct），其余 282 条计数行逐字段未动 |
| 单形状指令面（`derived-field` 的 caller） | 投递前现在是两条：`field_ptr(frame, locals 槽)` + `field_ptr(那个槽, 0)`；旧的二次走查还自造一条 `bitcast(frame_arg)` 来重建 slot 指针，共三条。`derived-param-cast` 是 `field_ptr(param 槽)` + `load` + `bitcast`（三条），旧实现到不了这里 |
| 帧版式 | 机制上 Δ0：本项不新增也不删除帧槽，重放的步骤都是入口区指令；逐例帧读数未在本指纹重取 |

**读法**：这一项的主要产出不是字节，而是**两半只能有一种答案**：目的地在哪里取得，由准入时编译的
步骤确定，`rewriteStorage` 之后 AIR 的拼法（形参 `.arg` 变成帧槽 `load`、提升局部 `alloc` 变成 slot
指针）不再参与判断。上一行 exhibit 证明了旧形状是用户写得出的：`q.* = zcall f()`（`q = @ptrCast(p)`）
在准入里是 `.arg` 叶子、在发射里是 `load` 叶子，于是走到“准入没准入的目的地”那条 ICE。新判据下它
是 `param` 根 + `bitcast` 步骤，读数 `direct=1`。底部是 load 的 place 仍在 caller-side 槽，留给
`open-issues.md` 的 `DeliveryStep.load` 一项。

### 2.32 两条组合钉子：全局 struct 字段与 `threadlocal struct` 字段（2026-11-16，本机，Debug）

**口径**：指纹 `ef756ea4`（**编译器源码未改**，只加语料，所以不重建、指纹不变）；全量
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（698 例，批量；`run-tests-1116-121415`）、
`./work/run-reject.sh`（100；`run-reject-1116-121540`）、`./work/run-unit.sh z_lowering`（41；
`run-unit-1116-121632`）、`./work/gates.sh`（43；`run-gates-1116-121727`）。语料级 `call-result-placement`
由同一批量日志求和；逐例帧字节未单独拆解。

两项补的都是**组合**，不是新判据：语料此前只分别钉住每条判据的叶子与投影，没有钉住叠在一起的形状。
`global-field`（`tests/zcall-store-delivery-global-field.zig`）的目的地是 `<*u32, &g.hits>`——前端把
`&g.hits` 折成一个 interned 常量指针，基址是 `g` nav 上的 `field`，所以准入走
`constAddressSurvivesResume` 的 `.field` 递推、答 `constant_or_abi_arg` 根零步骤，AIR 里没有投影指令（只有把
结果指针交给 callee 的那条 `bitcast(*anyopaque, ...)`）。`threadlocal-field`
（`tests/zcall-store-delivery-threadlocal-field.zig`）的目的地是 `runtime_nav_ptr` + `struct_field_ptr`，
答 `nav` 根 + `field_ptr` 步骤；跨线程驱动是它的牙——同线程下“源码处取样”与“投放点取样”读到同一个
实例，值断言分不开，只有让 worker 完成 drive 才能区分（worker 的 `g.hits` 必须是 42，主线程的必须是 0）。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **698/698** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未复跑，不隐含通过 |
| 十四例 store-delivery 钉子 | 新钉 `global-field`／`threadlocal-field` 均 **`direct=1 stack=0`**；其余十二例逐字段不变 |
| `call-result-placement` 全量合计 | `total=361 direct=82 stack=211 frame=68`（698 例）；上一读数 `359/80/211/68`（696 例），差额 = 两例新语料各 +1 total/+1 direct |
| 帧版式 | 编译器未改，相对上一指纹无变化；两例都落在既有判据的答案上，没有新帧槽，也没有步骤之外的指令 |

### 2.33 底部是 load 的 place：单写单元进帧，`load` 成为一步（2026-11-16，本机，Debug）

**口径**：指纹 `8c2f1048`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（699 例，
批量；`run-tests-1116-132150`）、`./work/run-reject.sh`（100；`run-reject-1116-132306`）、
`./work/run-unit.sh z_lowering`（41；`run-unit-1116-132358`）、`./work/gates.sh`（43；
`run-gates-1116-132454`）。逐例帧读数用 `ZIG_CO_NO_BATCH=1` 单独重跑三个形状
（`run-tests-1116-132702`；改后再跑一次，`run-tests-1116-180826`，逐字段相同）；语料级
`call-result-placement` 由同一批量日志求和。改前的帧读数用同一工作树把当时的 lowering pass 换回
`7953ffe7` 的版本重建（指纹回到 `ef756ea4`，`build-1116-180255`）后跑同三条用例取（`run-tests-1116-180723`），
所以下表是两次测量之差，不是机制推算。

本项把“目的地的底部是一条 `load`”这一整类收进判据。`singleWrittenCell` 回答该单元是否每一驱都一样：
到该 `alloc` 的写恰好一条、落在 main body（每个首驱在任何挂起之前跑它）、在发射序里早于该单元的每条
读，并且没有任何一条使用把它的地址交给 callee、assembly、原子操作或字节拷贝。满足时该单元按
`PromotionReason.delivery_cell` 提升进帧，`compileDeliveryPlace` 接受 `load` 并把它编成一步，
`replayDeliveryPlace` 在 label 之后发 `field_ptr(slot)` + `load`（`a[i]` 再叠一步 `slice_elem_ptr`，
索引必须是 comptime 常量：运行期索引是首驱算出的值）。写点有多条的形状仍留在 caller-side slot，
`tests/zcall-store-delivery-rewritten-cell.zig` 就是这条负向对照。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **699/699** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未复跑，不隐含通过 |
| 十五例 store-delivery 钉子 | `derived-param-field` **`direct=0 stack=2` → `direct=2 stack=0`**、`derived-index` **`direct=0 stack=1` → `direct=1 stack=0`**；新钉 `rewritten-cell`（两站点）**`direct=0 stack=2`**；其余十二例逐字段不变 |
| `call-result-placement` 全量合计 | `total=363 direct=85 stack=210 frame=68`（699 例，285 条计数行）；上一读数 `361/82/211/68`（698 例）。差额 = 三条 load 底站点由 stack 转 direct（+3 direct，−3 stack），负向对照新增两站点（+2 total，+2 stack） |
| 帧代价（逐例 `frame-bytes`，改前 → 改后） | `derived-index` 的 zfn `locals=8 total=40` → `locals=24 total=56`（**+16**，`[]u32` 临时量一个槽）；`derived-param-field` 的 `bump_ordinary` `8/32` → `16/40`（**+8**，`*Counter` 临时量）、`bump_loop` `28/64` → `28/64`（**0**：它的单元本来就被 `crosses_suspend` 提升了）；对照 `rewritten-cell` `24/56` → `24/56`（**0**，同上）。所以增长只落在“源里所有读都在同一段、本来没有进帧理由”的单元上 |
| 字节归属的转移 | 同一次改动把这三个 zfn 的 `stack_bytes` 归零（`derived-index` 20→0、`bump_ordinary` 12→0、`bump_loop` 4→0），`call-result-placement` 的 caller-side 槽由 `stack=1` 变 `direct`（`direct_bytes` +4）。被提升单元的字节是从栈**搬进**帧（`alloc` 也随之不再发射），被删掉的是 caller-side 槽与 guard 之后的那次拷贝，所以帧增长不是净增存储 |
| 单形状指令面 | 投递点从 `field_ptr(slot)` + `load` + `field_ptr(场)` 三条（`derived-param-field`）与 `field_ptr(slot)` + `load` + `slice_elem_ptr` 三条（`derived-index`）取代了原来的 `stack` 拷贝；反向对照仍是 `stack=2` 的入口区槽 |

**读法**：这一项改的是**能力**而不是读数：判据从“底部是值就拒绝”变成“底部是值，但值所读的存储可证明
不变就重发”。拒绝方向仍是安全的（写点不明、索引运行期、底部是 call 结果或算术 ⇒ caller-side slot），
所以代价只体现在帧字节上，收益体现在三条站点不再付 caller-side 槽与拷贝。帧增长是搬迁而非净增
（见上表第二行）；更省槽的写法是重放**写者**的右值 place 而不是读回单元，但它只覆盖“右值本身是
place”的形状，本规则要覆盖任意单写值，边界写在 `maintenance.md` §1.2.3。`delivery_cell` 作为
`PromotionReason` 的一员被记入日志（`alloc-promotion: reason=delivery_cell`），它的生产者是
`decidePlacement` 里的 `.note(.delivery_cell)`，不是任何一条源码使用；`decide` 按严重度选主理由，
真实逃逸或跨挂起会盖过这个合成理由，其余理由进 `alloc-promotion-also`，注释里写明这一点，
`check-log-schema.py` 的词汇表也同步。

### 2.34 单写单元的挂起前提与运行期索引反向对照（2026-11-16，本机，Debug）

**口径**：指纹 `f1ac2d59`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（700 例，
批量；`run-tests-1116-195245`）、`./work/run-reject.sh`（100；`run-reject-1116-195400`）、
`./work/run-unit.sh z_lowering`（41；`run-unit-1116-195453`）、`./work/gates.sh`（43；
`run-gates-1116-200108`）。语料级 `call-result-placement` 由同一批量日志求和（286 条计数行）。

本项把 `singleWrittenCell` 的证明补到它注释与 spec 写的强度：写点不仅要早于该单元的每条读，还要早于
**每个挂起点**。发射序按位置比较读，而 cleanup body 记录在 entry walk 之后、位置恒大于任何 body-0
写；只比读的话，一个落在挂起之后的写仍会排在 cleanup 的读之前，检查看不见“读先于写”的实际执行
顺序。写点早于所有挂起点后，`maintenance.md` §1.2.3 与 `z-spec.md` §6.4 的“每个首驱在任何挂起之前
执行它”才成立。
同时补 `slice_elem_ptr` 的 comptime 索引反向对照
`tests/zcall-store-delivery-derived-index-runtime.zig`：运行期索引是首驱算出的值，重放会指向那一驱
的元素，故该站点留在 caller-side slot。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 | **700/700** Debug／**100/100**／**41/41**／**43/43**（`pass=43 red=0 skip=0`）；ReleaseSafe／ReleaseFast／ReleaseSmall 未复跑，不隐含通过 |
| 十六例 store-delivery 钉子 | 新钉 `derived-index-runtime` **`direct=0 stack=1`**；`derived-param-field`／`derived-index`／`rewritten-cell` 及其余钉子逐字段不变（收紧的挂起条件没有拒绝任何现有形状） |
| `call-result-placement` 全量合计 | `total=364 direct=85 stack=211 frame=68`（700 例，286 条计数行）；上一读数 `363/85/210/68`（699 例，285 行）。差额 = 新负向对照 +1 total/+1 stack，其余 285 行逐字段未动 |
| 新负向对照的帧（逐例 pin 日志） | zfn `pc=1 params=24 locals=8 child=8 total=48 align=8`，`call-result-placement total=1 direct=0 stack=1`；`locals` 是它自己的 spill，不是 delivery cell |
| 帧版式 | 收紧条件不改现有形状的准入，既有钉子的 `frame-bytes` 未变；本项没有新增帧槽 |

**读法**：这一项不改能力，只把拒绝方向补严：原来的检查在 entry walk 内是对的，但位置比较跨不过
cleanup body 与 entry walk 的边界，而注释/spec 的措辞覆盖了那个边界。补上挂起条件后，规则的实际
判据与文档一致；运行期索引的反向对照则把 `slice_elem_ptr` 的 comptime 条件从“只在代码里”变成
“有计数行钉住”。

### 2.35 退役 `delivery_cell`：load 底的 place 退回 caller-side slot（2026-11-27，本机，Debug）

**口径**：指纹 `f11b55e6`；全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（718 例，
85 个 unit；`run-tests-1127-135746`）、`./work/run-reject.sh`（118；`run-reject-1127-134807`）、
`./work/run-unit.sh`（120；`run-unit-1127-134916`）、`./work/suites/run-iterator{,-reject}.sh`（19／18）、
`./work/gates.sh`（48；`run-gates-1127-135128`）、`./work/tools/gates/sweep-gate-teeth.sh`（138）。
语料级 `call-result-placement` 由同一批量日志求和（321 条计数行）。逐例帧读数用
`ZIG_CO_NO_BATCH=1` 单独重跑四个形状；该次运行随后被全量运行按套件保留规则剪掉，读数如下表。

本项把 §2.33／§2.34 的准入整条删除：`singleWrittenCell` 的证明、`PromotionReason.delivery_cell`
的帧提升、`DeliveryStep.load` 的重放步骤与 `PlanTables.delivery_cells` 的标记。`compileDeliveryPlace`
现在拒绝一切底部是值的 place（load、call 结果、运行期算术），只保留 `field_ptr`／`bitcast` 与
comptime 索引的 `slice_elem_ptr`。拒绝方向仍是 caller-side slot，所以这是能力回退，不是语义改动。

| 量 | 读数 |
|---|---|
| 语料 / reject / 单测 / 门 / 牙齿 | **718/718** Debug／**118/118**／**120/120**（`z_lowering` 71/71）／**48/48**（`pass=48 red=0 skip=0`）／**138/138**；ReleaseSafe／ReleaseFast／ReleaseSmall 未复跑，不隐含通过 |
| store-delivery 钉子 | `derived-param-field` **`direct=2 stack=0` → `direct=0 stack=2`**；`derived-index` **`direct=1 stack=0` → `direct=0 stack=1`**；负向两例保持 `direct=0`（`derived-index-runtime` `stack=1`、`rewritten-cell` `stack=2`），拒绝点由“单元写两次／运行期索引”前移到“place 底部是 load” |
| `call-result-placement` 全量合计 | `total=405 direct=84 stack=252 frame=69`（718 例，321 条计数行）；与 §2.34 的 `364/85/211/68`（700 例）不可直接相减，语料多 18 例。本项只改判 3 个站点（由上表逐例读数钉住），total 与 frame 不变 |
| 帧读数（逐例 `frame-bytes`，§2.33 改后 → 本项） | `derived-index` 的 zfn `locals=24 total=56` → **`8/40`**；`derived-param-field` 的 `bump_ordinary` `16/40` → **`8/32`**，`bump_loop` `28/64` Δ0；`rewritten-cell` `24/56` Δ0。三个 zfn 回到 §2.33 的改前值，帧增长消失 |
| 单测面 | `isCalleeFilledStore` 随 `singleWrittenCell` 删除，单测少一条：**120/120**（`z_lowering` 71/71），前读数 121/121（72/72） |
| 放置词表 | `PROMOTION_REASONS` 只剩 `crosses_suspend`／`address_escape`；`alloc-promotion: reason=delivery_cell` 不再可达，`alloc-promotion-also` 的其余两项不变 |

**读法**：这一项把一处“为 3 个站点维持 200 行证明”的准入退回成拒绝：价值断言不受影响（回退路径
本来就由两个负向钉覆盖），代价是这 3 个站点各付一次 caller-side 槽与拷贝，收益是常驻帧少 8–16 B
且最脆的一段判据消失。§2.33 的“搬迁不是净增”因此不再适用于这三个单元：帧字节确实变小了。

### 2.36 帧槽 load 的读数：每个 spill def 的 uses 与 loads（2026-11-28，本机，Debug）

**口径**：指纹 `d1fb79bb`（`cat build/stage3/.source-stamp`；`spill-load` 事件落地的读数）。
全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（728 例，85 个 unit；
`run-tests-1128-014933`，**728/728 PASS**），把每个 `t_*.c.log` 的 `spill-load:` 行按字段求和。
过渡读数：这一版只有 per-reader 形态，所以 `uses == loads` 恒成立，比值没有信息量；它记的是
后面两级的**分母**（多少定义落槽、多少个 reader 需要 load），也是 `loads` 从 uses 上掉下来的起点。

| 量 | 读数 |
|---|---|
| 落槽的寄存器值定义（`spill-load` 行数） | **333** |
| reader 数（`uses=` 之和） | **422** |
| load 数（`loads=` 之和） | **422** |
| `uses/loads` | **1.000** |
| `anchor_kind` 分布 | `def_reader` **333**（其余三类为 0：分组规则尚未发射） |

语料含本项新增的 6 个钉子（8 个 def / 13 个 use）；扣掉它们，落地前的 722 例语料是
**325 个 def / 409 uses / 409 loads**，比值同为 1.000。

### 2.37 帧槽 load 按执行位置共享：同体分组 ＋ 容器 preheader ＋ resume value（2026-11-28，本机，Debug）

**口径**：指纹 `4664be42`（最终树；`cat build/stage3/.source-stamp`）。同语料、同一批量口径的
**改前／改后各一次**全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（731 例、
85 个 unit）：改后是最终树（`run-tests-1128-023319`）；改前是把 `BodyPrologue.groupReaders` 临时退化
成“每个 reader 一条 load、不 hoist”的同一棵树（`run-tests-1128-024353`，测完即从
`git restore --source=HEAD` 复原并重建）。两次的 case 集与 unit 组成完全一致，所以下面的
Δ 只来自分组。`spill-load:` 行按 `def`/`anchor_kind`/`uses`/`loads` 求和；放置读数按各事件求和。

| 量 | 改前（每 reader 一条） | 改后（分组） |
|---|---|---|
| `spill-load` 行数（落槽 def） | **345** | **345** |
| reader 数（`uses=` 之和） | **438** | **438** |
| load 数（`loads=` 之和） | **438** | **403** |
| `uses/loads` | **1.000** | **1.087** |
| `anchor_kind` 分布 | `def_reader` 334 ／ `continuation` 11 | `def_reader` 311 ／ `continuation` 9 ／ `body_first` 22 ／ `container` 3 |
| `frame-bytes` | pc 1324 ／ params 4254 ／ locals 7376 ／ child 4809 ／ total **22305** ／ align 5645 | **同左，逐项相同** |
| `alloc-placement` | total 799 ／ stack 129 ／ frame 670 ／ 959 ／ 4656 | **同左** |
| `register-value-placement` | total 8621 ／ direct 8287 ／ frame 334 ／ 47752 ／ 2193 | **同左** |
| `locals-placement` | total 10077 ／ direct 8430 ／ stack 525 ／ frame 1122 ／ 48331 ／ 3117 ／ 7376 ／ max_slot_bytes 3945 | **同左** |
| `resume-value-placement` | total 70 ／ direct 59 ／ frame 11 ／ 238 ／ 41 | **同左** |

**读法**：sharing 只动 `load` 的落点，所以四个放置读数与帧字节逐项 Δ0（这是“没动到语义”的判据），
省下的是 **35 条静态 load（−8.0%）**：其中 23 组是 body 内共享（`body_first` 22 ＋ `container` 3，
每个容器组替掉的是“每次迭代每 reader 一条”），9 条 resume value 的 load 仍是未共享形态
（`continuation`），`def_reader` 311 是“同段只有它自己”的 reader——它们本来就只有一条。
`uses/loads` 的语料读法是分析次数口径（批量 unit 会共享泛型实例），跨语料规模不可直接相减；
同一语料、同一 unit 组成的配对读数才是本表的判据。

**同批水线（Debug）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **731/731 PASS**；
`./work/run-reject.sh` **124/124 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` **72/72**）；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh` **18/18 REJECT**；
`./work/gates.sh` **pass=49 red=0 skip=0 (total=49)**；牙齿
`./work/tools/gates/sweep-gate-teeth.sh` **140/140**。发布档（ReleaseSafe／ReleaseFast）本指纹未复跑，
不隐含通过；本项只动 load 落点，但收口读数仍只覆盖 Debug。

### 2.38 direct resume value 的 payload load 按段入口共享（2026-11-28，本机，Debug）

**口径**：指纹 `110d9052`（`cat build/stage3/.source-stamp`）。同一批 733 例（含本改动新增的两个
`tests/zfn-payload-load-*`）一次全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
（`run-tests-1128-115556`）。`payload-load` 行按 `def`/`uses`/`loads` 求和；改前没有这一行，但改前的
形状由构造确定：direct 半边每条 reader 一条 payload load，所以改前 `loads == uses`。

| 量 | 改前（每 reader 一条） | 改后（段入口一条） |
|---|---|---|
| `payload-load` 行数（direct 且至少一读的 def） | 23 | **23** |
| reader 数（`uses=` 之和） | **28** | 28 |
| load 数（`loads=` 之和） | **28** | **23** |
| `uses/loads` | **1.000** | **1.217** |
| `anchor_kind` 分布 | （未计） | `segment_entry` 23；`def_reader` 0 |

**读法**：语料里 23 个 direct 值只有 5 个有第二个 reader，省下 5 条静态 load（28 → 23，−17.9%）；
没有一个回退（`def_reader` 为 0），说明段入口判据在这批语料上没有拒绝任何形状。收益的量级由“一个
值有几个 reader”决定，不由语料规模决定——语料只是分母。

**没动到的一面**：`spill-load` 的合计与 §2.37 逐项相同（def 345 ／ uses 438 ／ loads 403，`body_first`
22 ／ `container` 3 ／ `continuation` 9 ／ `def_reader` 311），说明 slot 半边没有被这次改动碰到；
`frame-bytes`／四条放置读数只随新增的两个 pin 增加（`frame-bytes` total 22305 → 22314，
`resume-value-placement` 70/59/11 → 72/61/11），与“只挪 load 落点”一致。

**同批水线（Debug）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **733/733 PASS**；
`./work/run-reject.sh` **124/124 REJECT**；`./work/run-unit.sh` **121/121**；iterator **19/19**、
iterator-reject **18/18**；`./work/gates.sh` **pass=50 red=0 skip=0**；牙齿 **142/142**；
`./work/run-shape.sh` **156/156 PASS**。发布档本指纹未复跑。

### 2.39 call result 的读回 load 按段入口与 body 共享（2026-11-28，本机，Debug）

**口径**：指纹 `8cfc84ea`（`cat build/stage3/.source-stamp`）。同一批 736 例（含本改动新增的三个
`tests/zfn-call-result-load-*`）的**改前／改后各一次**全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering"
./work/run-tests.sh`：改前是把 `BodyPrologue.placeCallResultReads` 临时退化成“每个 reader 一条 load”
的同一棵树（`run-tests-1128-130516`），改后是最终树（`run-tests-1128-131106`）。两次的 case 集与
unit 组成一致，所以下面的 Δ 只来自共享。`call-result-load:` 行按 `def`/`anchor_kind`/`uses`/`loads`
求和；放置与帧读数按各事件求和。改前的形状由构造确定（每个 reader 一条 load），改前那次运行也实测
`uses == loads`。

| 量 | 改前（每 reader 一条） | 改后（段入口 ＋ 分组） |
|---|---|---|
| `call-result-load` 行数（至少一读的 def） | **322** | **322** |
| reader 数（`uses=` 之和） | **474** | **474** |
| load 数（`loads=` 之和） | **474** | **337** |
| `uses/loads` | **1.000** | **1.407** |
| `anchor_kind` 分布 | `def_reader` 322 | `segment_entry` 250 ／ `continuation` 65 ／ `body_first` 6 ／ `def_reader` 1 |

**读法**：省下 **137 条静态 load（−28.9%）**，两个半边分摊：`.stack` 挡位 272 个站点里 250 个有
读回的 def（157 个只有一条，93 个共享：61 个 `uses=2`、28 个 `uses=3`、4 个 `uses=4`）合计 379 uses
→ 250 loads，省 129；`.frame` 挡位 71 个站点（65 `continuation` ＋ 6 `body_first`，后者每个 def 都
有两个组）合计 94 uses → 86 loads，省 8；`.direct` 挡位唯一的站点
（`switch-continue-call-result-operand`，loop-switch 槽）保持 1/1，因为重入（回边，不是挂起点）会重写
那个槽，这一挡位按规则不共享。`segment_entry` 的 157 个 `uses=1` 行说明共享只改变“有第二个 reader”
的定义的代价，改不了单 reader 的定义——收益的量级由读者数分布决定，不由语料规模决定。

**没动到的一面**：`spill-load` 与 §2.37 逐项相同（def 345 ／ uses 438 ／ loads 403，`body_first` 22 ／
`container` 3 ／ `continuation` 9 ／ `def_reader` 311），`payload-load` 与 §2.38 相同（23 ／ 28 ／ 23，
`segment_entry` 23），说明另外两个存储的读回没有被这次改动碰到；`call-result-placement` 合计
`total=427 direct=84 stack=272 frame=71`（335 行），比上一水线多 3 个站点，正好是三个新 pin
（`stack +2`、`frame +1`）——放置本身未动；`frame-bytes` total **22314 → 22343**（+29），由三个新 pin
的六个 zfn 精确解释（worker 2／12／12 与 child 1／1／1）。

**同批水线（Debug）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **736/736 PASS**；
`./work/run-reject.sh` **124/124 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 72/72）；
iterator **19/19**、iterator-reject **18/18**；`./work/gates.sh` **pass=51 red=0 skip=0**；牙齿
**144/144**；`./work/run-shape.sh` **156/156 PASS**。发布档本指纹未复跑，不隐含通过。

### 2.40 单 reader 的 direct 值改锚在 reader 上（2026-11-28，本机，Debug）

**口径**：指纹 `4f97f83c`（`cat build/stage3/.source-stamp`）。同一批 738 例（含本改动新增的两个
`tests/zfn-*-load-one-reader.zig`）一次全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
（`run-tests-1128-155858`）。两个读数的差值由 §2.39／§2.38 的已记录合计给出，两边同语料口径：本改动
不改 `loads`，只把“只有一个 reader”的 def 的锚点从段入口移到那条 reader。

| 量 | 改前（§2.38／§2.39） | 改后 |
|---|---|---|
| `call-result-load` 行数 | 322 | **323**（+1 是本改动的新钉） |
| reader 数 | 474 | **475**（+1） |
| load 数 | 337 | **338**（+1） |
| `anchor_kind` 分布 | `segment_entry` 250 ／ `def_reader` 1 ／ `continuation` 65 ／ `body_first` 6 | `segment_entry` **93** ／ `def_reader` **159** ／ `continuation` 65 ／ `body_first` 6 |
| `payload-load` 行数 ／ uses ／ loads | 23 ／ 28 ／ 23 | **24 ／ 29 ／ 24**（+1 是新钉） |
| `payload-load` 的 `anchor_kind` | `segment_entry` 23 | `segment_entry` **5** ／ `def_reader` **19** |
| `spill-load` | 345 ／ 438 ／ 403（`body_first` 22 ／ `container` 3 ／ `continuation` 9 ／ `def_reader` 311） | **逐项相同** |
| `frame-bytes` total | 22343 | **22364**（+21 = 两个新钉的帧：call-result 的 child 1 ＋ worker 12，payload 的 worker 8） |

**读法**：这条修的是一处方向性退化，不是新收益。段入口锚点在**多 reader** 时是必需的（`if` 两臂谁都
不支配谁），但对**单 reader** 它把 load 提前到段的开头：静态条数不变、运行时执行次数从“reader 执行时”
变成“每次进段”、live range 还要跨过段内的分支。改后 157 个 call-result def 与 18 个 payload def 的锚点
变成 `def_reader`（各自与新增的钉合计 159／19），`segment_entry` 只剩真正的多 reader 形状
（93 ＝ 61×2 ＋ 28×3 ＋ 4×4；payload 5）。`loads` 一条没变，`spill-load` 与帧读数逐项未动。判据当时写成
“没有取舍面：静态不变、动态只减不增、live range 只减不增”——**这句话在环内 reader 上不成立**：单 reader
在循环体里时，锚在 reader 上等于每迭代一条，段入口是每次进段一条（`tests-probe/zdirect-one-reader-loop.zig`
与 `zcall-result-one-reader-loop.zig` 给出这个形状的读数：两条半边都是 `def_reader`、load 在环内）。这条
形状又是同一取舍曲线，规则取了 live range 这一端；真正的动态最优是容器 preheader（每次进环一条），这也
是落槽半边 `preheaderFor` 与形参 `classify` 已经有的那一挡，两个 direct 半边还没有。

**同批水线（Debug）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **738/738 PASS**；
`./work/run-reject.sh` **124/124 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 72/72）；
iterator **19/19**、iterator-reject **18/18**；`./work/run-shape.sh` **156/156 PASS**；
`./work/gates.sh` **pass=51 red=0 skip=0**；牙齿 **144/144**。发布档本指纹未复跑，不隐含通过。

### 2.41 形参的 reader 按 body 合并（2026-11-28，本机，Debug）

**口径**：指纹 `168bed68`（`cat build/stage3/.source-stamp`）。形参半边没有计数事件（只有
`param-load-placement`／`param-cleanup-load` 两条轨道日志），所以这条读数的观测面是**钉子**与**一次
`ZIG_CO_IR=pre` 全量静态清点**，不是 `*-load` 计数行。

**钉子**：`tests/zfn-param-two-reads-one-block.zig`（一次挂起之后 `p +% p *% 2`）——门
`zfn-param-load` 的新形状 `one-body` 断言 caller 体里**一条** `load i32`、不在 `Entry`、不是
preheader，且它的使用者多于一个。改前同形状是两条（每个 reader 一条）。

**探针**：`tests-probe/zparam-read-three-times.zig`（`p + p * 2 + p * 3`）改前在 `pre` 与 `opt` 里
都是 3 条 `load i32`，改后两个模块都是 **1 条**：静态 −2、动态从“每次进块 3 条”降到 1 条。Debug 的
`opt` 模块不合并这类重复读，所以这不是“留给 LLVM 就行”的形状。

**全量静态清点**（`ZIG_CO_IR=pre` 全量 Debug，85 个 batch 模块；按帧字段清点，排除 pc）：

| 量 | 改前（738 例） | 改后（739 例） | 同一用例集 |
|---|---|---|---|
| 0 store 帧字段（形参 + `call_result` 帧槽 + 容器） | 752 个字段 | 753 个字段 | 752 |
| 它们的 load 总数 | 965 | 933 | **932**（−33） |
| 其中带 >1 条 load 的字段 ／ load 数 | 133 ／ 346 | 125 ／ 305 | — |
| **同一 block 里两条 load** 的字段 ／ load 数 | 17 ／ 66 | **0 ／ 0** | — |
| 1 store 以上的帧字段（落槽值／容器） | 758 ／ 1351 | 758 ／ 1351 | **逐项不变** |

“同一 block 两条 load”是分组生效的家族不可能出现的形状（每个 body/段至多一个锚点），所以这 17 个
字段就是本次被合并的形参多读点；`st1+` 逐项不变说明落槽值与 `value_container` 的判词没有被顺手改掉。
`catch-min` 一类 catch 容器的同块多读仍在（`st1+` 侧），那是 `closed-issues.md` 的容器判词。

**帧字节**：新钉的帧 8 字节（pc 1 + 参数 4），别的用例 Δ0——合并 load 不改变帧版式。

**同批水线（Debug）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **739/739 PASS**；
`./work/run-reject.sh` **124/124 REJECT**；`./work/run-unit.sh` **121/121**；iterator **19/19**、
iterator-reject **18/18**；`./work/run-shape.sh` **156/156 PASS**；`./work/gates.sh`
**pass=51 red=0**；牙齿 **144/144**。发布档本指纹未复跑，不隐含通过。

### 2.42 direct/`.stack` 段入口的两处读数（2026-11-28，本机，Debug 与 ReleaseFast）

**口径**：源码指纹 `168bed68`。Debug 侧 `ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering"
./work/run-probe.sh -j2 zcall-result-…`；Release 侧
`ZIG_CO_IR=opt ZIG_CO_ZFLAGS='-OReleaseFast' ./work/run-probe.sh -j2 zcall-result-frame-if-arms`
（`conventions.md` §4.1：`opt` 模块只有在 ZFLAGS 里带 `-OReleaseFast` 时才是优化面）。

**段入口的代价面**：`zcall-result-entry-early-exit`（两个 reader 都在 `if (flag == 0) return 0;`
之后）报 `segment_entry uses=2 loads=1`，pre 模块里那条 `load i32, ptr %slot` 站在 `flag` 测试**之前**：
早退的那次 drive 付一条 load、不读任何 reader。逐 reader 锚点能省掉这次执行，代价是静态 +1 条（两臂
形状动态相等、静态 +1）。两个方向是同一取舍曲线的两端：帧槽半边选“每 body 一条”，本节的
direct／`.stack` 两半当时选“每段一条”。随后两半并入了同一分组规则（§2.43），理由与重开判据在
`closed-issues.md`。

**LLVM 面**：`zcall-result-frame-if-arms` 的 framed 半边（`.frame` 槽，两臂各一条，Debug 报
`continuation uses=2 loads=2`）在 `-OReleaseFast` 的 `opt` 模块里**合并回一条**：两臂的计算
（`+7`／`*7`）共享同一条 `load i32` 再 `select`，两臂之间的 store 写的是同一个基址的其它常量偏移
（BasicAA 能分开）。同一个 case 的 `.stack` 半边在 Release 模块里连槽都没有了（该值只在不需要跨挂起的
路径上活，槽被提起）。Debug 档相反：`pre` 与 `opt` 同形，重复的 load 一条都合并不掉（§2.41 的形参
三点读是同一现象）。结论：**能不能让 LLVM 代劳取决于优化级与别名面，不取决于“帧槽／栈槽／payload”
这个分类**；pass 的放置不能建立在 LLVM 会合并的假设上。

### 2.43 direct/`.stack` 的读回 load 并入分组引擎（2026-11-28，本机，Debug）

**口径**：源码指纹 `62bba5f2`。Debug 侧 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`；
探针对照 `ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j8 …`。
语料是同一 739 例配对：742 例的总数里减去三个新钉（`zfn-call-result-load-loop`、
`zfn-payload-load-loop` 各 1 条 load，`zfn-call-result-load-loop-resume` 2 条）。

**改了什么**：`BodyPrologue.placeDirectYieldReads` 与 `placeCallResultReads` 的 `.stack` 分支改调
`groupReaders`，与帧槽／`.frame` 共用同一套分组与 `preheaderFor`；`directAnchor`／
`segmentEntryServing`／`ReadAnchorKind.segment_entry`／`SuspensionGraph.resumedSegmentEntry` 退役。
`preheaderFor` 的单根判据换成 `SuspensionGraph.driveRootsAtOrBefore`——`zcall` 续点与发起它的 entry
同时可达，单根要求会把“call 之后的环”全部挡在 preheader 外。

**探针读数**（`pre`，Debug；`uses/loads`）：

| 探针 | 改前 | 改后 |
|---|---|---|
| `zdirect-one-reader-loop`（payload，单 reader 在环内） | `def_reader 1/1`，load 在环内 | `container 1/1`，load 在 preheader |
| `zcall-result-one-reader-loop`（`.stack`，同一形状） | `def_reader 1/1`，load 在环内 | `container 1/1`，load 在 preheader |
| `zcall-result-entry-early-exit`（同 body 两 reader，都在早退测试之后） | `segment_entry 2/1`，load 在 `flag` 测试前 | `body_first 2/1`，load 移到测试之后 |
| `zcall-result-two-reads`（同 body 两 reader） | `segment_entry 2/1` | `body_first 2/1` |
| `resume-value-direct-two-records`（同 body 两 reader） | `segment_entry 2/1` | `body_first 2/1` |
| `resume-value-direct-if-arms`（两 `if` 臂） | `segment_entry 2/1` | `def_reader 2/2`（每臂一条） |
| `resume-value-loop-body`（环含 `@yield`） | `def_reader 1/1` | **不变**：preheader 被 `def_node` 拒，per-reader 是强制的 |
| `zcall-result-loop-resume-refused`（环内有 `zcall`，续点在容器内） | 未计 | `continuation 2/2`，两条 load 都留在环内：preheader 被 `driveRootsAtOrBefore` 拒（根站在容器内） |
| `zspill-one-reader-loop`／`zspill-arm-and-join` | `container 1/1`／`continuation 2/2` | **逐项相同** |

**语料读数**（同 739 例；`anchor_kind` 按 def 的最早一组计）：

| 量 | 改前 | 改后（同 739 例） |
|---|---|---|
| `call-result-load` 行数 ／ uses ／ loads | 323 ／ 475 ／ 338 | 323 ／ 475 ／ **437**（+99） |
| `call-result-load` 的 `anchor_kind` | `segment_entry` 93 ／ `def_reader` 159 ／ `continuation` 65 ／ `body_first` 6 | `def_reader` **225** ／ `body_first` **33** ／ `continuation` 65 ／ `container` 0 |
| `payload-load` 行数 ／ uses ／ loads | 24 ／ 29 ／ 24 | 24 ／ 29 ／ **28**（+4） |
| `payload-load` 的 `anchor_kind` | `segment_entry` 5 ／ `def_reader` 19 | `def_reader` 23 ／ `body_first` 1 |
| `spill-load` | 345 ／ 438 ／ 403（`def_reader` 311 ／ `continuation` 9 ／ `body_first` 22 ／ `container` 3） | **逐项相同** |
| `frame-bytes` total（742 例） | 22372（739 例） | **22398**（+26 = 三个新钉的帧：+4 ＋ 环内续点 case 的 22；本项不动槽版式） |

**读法**：`loads` 的 +99 全部来自兄弟 body 形状——原来一个 def 一条段入口 load，现在每个 body 各
一条；这些 load 只在各自那条路径上执行，所以**动态次数不增**（每次进段的执行次数相等，进段但不读任何
臂的路径降到 0）。同 body 的 27 个 def 静态不变、动态只减、live range 变短（`segment_entry` 不再出现，
`body_first` 从 6 涨到 33）。环内单 reader 的两个形状从每迭代一条变成每进环一条，这正是
`groupReaders` 的 preheader 挡位；`zcall` 之后的环能拿到它，靠的是 `driveRootsAtOrBefore` 的放宽。
`spill-load` 逐项不变说明槽聚集的既有形状没有被这次放宽改动，`frame-bytes` 只随新钉增加说明本项
不碰版式。环内续点的钉子（`zfn-call-result-load-loop-resume`）把放宽的边界钉在反方向：容器里站着
一个 drive 根时 preheader 必须被拒，两条 load 留在环内；把任一条提到环前，门会报“load 不在环内”。

**同批水线（Debug，`62bba5f2`）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **742/742**；
`./work/run-reject.sh` **124/124**；`./work/run-unit.sh` **122/122**（z_lowering 73/73，新增
`driveRootsAtOrBefore` 一例）；`run-iterator.sh` 19/19、`run-iterator-reject.sh` 18/18；
`./work/run-shape.sh` 156/156；`./work/gates.sh` **51/51 red=0**；牙齿 **144/144**。发布档本指纹未复跑，
不隐含通过。

### 2.44 形参的 preheader 判据与其它来源统一（2026-11-29，本机，Debug）

> 已被 §2.48 部分取代：本节的 loop-switch 那条 pin 后来改成“头 reader 两问都豁免”，它的
> `reason` 从 `root-not-before` 变成 `admissible`，牙齿也从改 `root-not-before` 改成改 `admissible`；
> 本节其余的 census（744 例）是 `a6648ba7` 的水线，保留不动。

**口径**：`z_lowering` 的改动落在 `a365b8a5`；两条新钉加入后的全量读数在 `a6648ba7`（该指纹只在其后
改了一处 `Sema.zig` 注释措辞，`z_lowering` 未变）。Debug 侧 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
（全量 744 例，一次跑同时给出 `param-load-placement`／`param-cleanup-load` census）；
`ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh zfn-param` 用于逐例核对；
`ZIG_CO_IR=pre` 读门 `zfn-param-load` 的优化前 IR。

**改了什么**：`ParamReaders.classify` 不再用“drive 入口根集合只有一个根”判定 preheader，改问
`preheaderFor` 问的两个位置判据——`driveRootsAtOrBefore(entry_root, container_node)`（每个能到达容器的
drive 入口都站在它之前）与 `anchorReachesInSegment(container, reader)`（容器到 reader 之间没有挂起点），
loop-switch 头是它自己的容器时跳过第二问。单根查询 `SuspensionGraph.driveRootSet` 与
`DriveRootSet` 的唯一消费者就是这里，一并删除；该事件随之更名 `param-load-placement`，只报
`container`/`reader`/`placement`/`reason`，`reason` 词表改成失败的那一问
（`admissible`／`root-not-before`／`anchor-crosses-suspend`）。

**census（同一次全量跑，744 例）**：

| 量 | 读数 |
|---|---|
| `param-load-placement` 行数 | **54** 个有容器的环 reader（744 例，含两条新钉） |
| 其中 `placement=preheader reason=admissible` | **23** |
| 其中 `placement=prologue reason=anchor-crosses-suspend` | **30** |
| 其中 `placement=prologue reason=root-not-before` | **1**（`zfn-param-loop-switch-zcall`；该形状后来改为头 reader 豁免，见 §2.48） |
| `param-cleanup-load` 行数 | **16** |

**读法**：在添加下面那条 loop-switch 钉子之前，语料里每一​条被拒的形参 preheader 都是“容器到
reader 之间跨挂起点”，零条是“某个 drive 入口站在容器之后”。两个判据都不能省：`zcall` 环与
sparse-read 由第二问拒绝（reader 在 `zcall` 之后，续点进环，preheader 没跑过），而 loop-switch
头读参数、臂内 `zcall` 的形状反过来——reader 就是容器（`user == container`），anchor 判据被跳过，
只有“续点回边站在头之后”这一问会拒。把同一条读挪进臂内则两问都拒（环内回边让锚点到 reader 的
路径跨过挂起点），事件只会按先问的顺序报 root；所以钉子把 reader 放在头上，钉的是**唯一可能拒绝
的那一问**，不是“另一个判据会放行”。单根规则当年把两件事混成一个 `root-not-single`，因此两种
形状看起来是同一类拒绝。root 判据本身是否只是保守、能否整体退役，作为待验证条目登记在
`docs/open-issues.md`（本节读数不变）。

**落点变化**：只有 `zfn-param-cleanup-inner-loop` 的环 reader 从序言移到容器 preheader（该参数的静态
load 2 → 3：`Entry` 的一条序言 load 拆成“首驱路径上的 body load”与“容器 preheader”两条，cleanup
entry 那条不变；两条新 load 各自服务不同的 reader，都在同一 cleanup 入口域内执行，动态次数不变）。
其余 pin 的落点逐项不变，`zfn-param-zcall-loop` 与 `zfn-param-sparse-read` 仍是序言——原因现在写成
`anchor-crosses-suspend`。

**门牙**：两条新钉各自被 `sweep-gate-teeth.sh` 破坏一次——`zfn_param_load_pair` 把形参的
`container` 改成没有 call result 落点的 id（两个半边不再同指）；`zfn_param_load_reason` 当时把
`root-not-before` 改成另一条理由，头 reader 豁免后改为把它的 `admissible` 改成 `root-not-before`
（见 §2.48）。两次都必须报出各自的红字。

**探针读数**（该探针已随本项提升为钉子 `tests/zfn-param-loop-after-zcall.zig`）：同一环节上两个
半边的对照。改前 `param-root-set ... placement=prologue reason=root-not-single` 与
`call-result-load ... anchor_kind=container` 互相矛盾；改后两侧都指向同一个容器
（`param-load-placement: container=18 reader=26 placement=preheader reason=admissible` 与
`call-result-load: def=7 anchor=18 anchor_kind=container uses=1 loads=1`）。

**同批水线（Debug，`a6648ba7`）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **744/744**；
`./work/run-reject.sh` **124/124**；`./work/run-unit.sh` **122/122**；`./work/run-shape.sh` **156/156**；
`./work/gates.sh` **51/51 red=0**；牙齿 **146/146**。
发布档本指纹未复跑，不隐含通过。

### 2.45 `hasCycleWithinDrive` 的查询成本（2026-11-29，本机，Debug）

**口径**：源码指纹 `56685816`。Debug 侧，`SuspensionGraph` 里临时加两个计数器（`hasCycleWithinDrive` 每进一次加一，
DFS 每压栈一个节点加一）和 `deinit` 处一行 `cycle-query-probe` 输出，跑
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`（744 例），再按函数体聚合。计数器不入库，
本节的数字是它的读数。

| 量 | 读数 |
|---|---|
| 有图的函数体 | **1362** |
| 查询总数 / 每函数体 | **1976** / mean 1.45，median 1，p95 5，max 64 |
| 每函数体查询数分布 | 0 次 **411**，1 次 **540**，2–4 次 **337**，≥5 次 **74** |
| 访问节点总数 | **35,178**；单次查询最多 **227** 个节点 |
| 图规模（节点/函数体） | mean **30.9**，median **18**，max **4417** |
| 同批矩阵 | 744/744，wall **67 s**（user 8 m 50 s） |

**读法**：整个语料一共压栈 35,178 个节点，量级是毫秒的千分之几，相对 67 s 的 wall 可以忽略；查询
次数由“被放置的 reader 数”决定而不是由节点数决定——每函数体中位数 1，最大的 64 次出现在参数多、
环 reader 多的形状里。所以 `hasCycleWithinDrive` 不是编译热点，把每查询一次 DFS 换成 Tarjan／
Kosaraju 的强连通分量表在当前调用面下没有收益：只有把查询推到“每个节点一次”的那种调用面才会
变成 O(N²)，而现在的两个调用者（`readerRepeatsWithinDrive`、`preheaderFor`）都按 reader 计。
`driveRootsAtOrBefore` 形状相同（每个环 reader 至多一次反向遍历），量级同此表。

**钉子**：`SuspensionGraph` 的 drive 根与同 drive 环单测（`hasCycleWithinDrive` 的
yield／zcall 两侧）；调用面由 `zfn-param-*` 与 `zfn-spill-load-*` 等放置钉子覆盖。

### 2.46 direct dispatch 槽的读回 load 在 body 内共享（2026-11-29，本机，Debug）

**口径**：源码指纹 `e6a5ed7db20c8f77124389300ddc5a77066a6c5cbe96df17b4cb91141443cdc7`；全量 745 例，
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` 一次跑同时给出 verdict 与计数行。新钉的逐例
读数用 `ZIG_CO_NO_BATCH=1` 补取。

**改了什么**：`placeCallResultReads` 的 `dispatch_delivery` 分支从 `unsharedGroups`（每 reader 一条）改为
`groupByBody(..., delivered_by = z_inst)`；新增 `SuspensionGraph.anchorReachesInSegmentDelivered`，它是
read-to-read 查询，但把交付挂起点自己的 bit 从 `cut_rows` 交集里减掉（别的挂起点仍算）。失去消费者的
`unsharedGroups` 删除。`BodyPrologue.groupByBody` 多一个 `delivered_by` 形参，参数与槽的调用点传 null。

**为什么安全**：同一 body 的成员按发射序执行；重入从 loop-switch 的 head 重新进入 case body，先重跑
最早的 reader 及其 load，再到后面的 reader。load 站在交付调用的续点之后，所以交付自己的挂起不是分离；
第二个挂起点仍会分开两组。跨 body 的 reader 各留各的 load。loop-switch 槽同时是操作数槽，所以 load 仍
不能提到环前。

**读数**：配套 probe `zcall-result-dispatch-two-reads` 改前是 `def_reader uses=2 loads=2`；转正的新钉
`tests/zfn-call-result-load-dispatch.zig`（`worker` 里 `r = zcall child(5)`，随后 `acc +%= r; acc ^= r;
continue :sw r`）是 `body_first uses=2 loads=1`，运行值 3（probe 保留复现，读同一组数）。
`SuspensionGraph` 新增一条单测，钉住“交付自己的挂起不算、第二个挂起仍算”。

**语料（745 例，同一跑）**：

| 量 | 读数 |
|---|---|
| `call-result-load` 行数 ／ uses ／ loads | **328** ／ **482** ／ **443**（744 例的 327／480／442 加本钉的 1／2／1） |
| `call-result-load` 的 `anchor_kind` | `def_reader` **226** ／ `continuation` **66** ／ `body_first` **34**（+1）／ `container` **2** |
| `spill-load` 行数 ／ uses ／ loads | 346 ／ 439 ／ 404（逐项不变） |
| `payload-load` 行数 ／ uses ／ loads | 25 ／ 30 ／ 29（逐项不变） |
| `call-result-placement` | `total=433`／`direct=85`／`stack=276`／`frame=72`（本钉贡献 1／1／0／0） |
| 新钉的 `frame-bytes` | 两条行：`total=8` 与 `total=16`（align=4） |

**门**：`check-call-result-load.py` 增加第 7 个 pin（`zfn-call-result-load-dispatch`，形状
`shared_slot`）。该槽还被 switch head 自己读（操作数），门把“消费者只有 switch 指令”的那条 load 从
call-result load 计数里排除，再断言共享的那条被两个 reader 读；六个旧 pin 的读数不变。

**同批水线（Debug，`e6a5ed7d…`）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **745/745**；
`./work/run-reject.sh` **124/124**；`./work/run-unit.sh` **123/123**（`z_lowering` 过滤 **74/74**）；
`./work/suites/run-iterator.sh` **19/19**；`./work/suites/run-iterator-reject.sh` **18/18**；
`./work/run-shape.sh` **156/156**；`./work/gates.sh` **51/51 red=0**；
`./work/tools/gates/sweep-gate-teeth.sh` **146/146**。发布档本指纹未复跑，不隐含通过。

### 2.47 跨 body 的支配共享：call-result 与帧槽的 `body_first` 覆盖 block/父体（2026-11-29，本机，Debug）

**口径**：源码指纹 `6fcf7b4ecfb70b0823ce1d80af30c9970a5795affc6ed1b45436892041c8efeb`；全量 749 例，
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` 一次跑同时给出 verdict 与计数行。新钉的逐例
读数用 `ZIG_CO_NO_BATCH=1` 补取。与 §2.46 的 745 例基线比较时，四个新钉的贡献按逐例读数扣除
（`call-result-load` 每个新钉都是一行，见下表）。

**改了什么**：`BodyPrologue.groupByBody` 不再只把新 reader 并进“同一 body 的最近组”。它按发射序扫描
已有组，选**最近的、能满足 `anchorDominatesReader(anchor, reader)` 的组**加入；没有覆盖它的组才开新组。
`anchorDominatesReader` 是 body 树的支配证明：同 body 是最早 reader 的特例；`block`/`inline` body 的
reader 只有在块内没有先于它的、回到该容器的 branch 时才把 load 带到父 body；祖先 body 的 reader 天然
站在子 body 的每个入口之前；两个 sibling 子树只有锚点侧是单入口 block/inline 且到达 join 时才覆盖
reader 侧。cleanup body 不是普通 child（cancel arm 进入），两侧必须同 cleanup domain。`parentBody`／
`bodyDepth`／`sameCleanupDomain` 是这条证明的支撑，`latest_of_body` 的“每个 body 只能并最近组”假设
随 cross-body 候选一起删除。分组之后的 `anchorReachesInSegment`（`.direct` 用
`...Delivered`）仍是第二道门：跨挂起一律不共享。

**为什么安全**：`block`/`inline` body 只有一个入口；它的退出都在 `branches_of` 里（`break` 与 inline
return 都是到容器的 branch）。一个 branch 在锚点之前就把控制送到父 body 的下一成员，父 body 的 reader
会跳过锚点，所以拒绝；在锚点之后则锚点已经执行。`loop`／`then`／`case`／`try` body 的 join 可以在不进入
该 body 的情况下到达，故不能作为锚点到父 body 的通道。祖先 body 的锚点按发射序必然在通往 reader 的
第一个子容器之前（子 body 的成员排在容器之后、下一个父成员之前），所以它支配子 reader，子 body 是否
分支、是否循环都不影响。跨域（cleanup）两侧没有这条路径。挂起仍由第二道门拒绝：drive 从 continuation
进入，锚点的 load 在 resume 路径上没有执行。

**读数**：

| 量 | 745 例（改前） | 749 例（改后） | 745 例基线（改后扣除四个新钉） |
|---|---|---|---|
| `call-result-load` 行数 ／ uses ／ loads | 328 ／ 482 ／ **443** | 332 ／ 491 ／ **385** | 328 ／ 482 ／ **380** |
| `call-result-load` 的 `anchor_kind` | `def_reader` **226** ／ `continuation` **66** ／ `body_first` **34** ／ `container` 2 | `def_reader` 208 ／ `continuation` 60 ／ `body_first` **62** ／ `container` 2 | `def_reader` **207** ／ `continuation` **60** ／ `body_first` **59** ／ `container` 2 |
| `spill-load` 行数 ／ uses ／ loads | 346 ／ 439 ／ **404** | 346 ／ 439 ／ **389** | 346 ／ 439 ／ **389** |
| `spill-load` 的 `anchor_kind` | `def_reader` **312** ／ `continuation` 9 ／ `body_first` **22** ／ `container` 3 | `def_reader` 302 ／ `continuation` 9 ／ `body_first` **32** ／ `container` 3 | 同 749（四个新钉不产生 spill load） |
| `payload-load` 行数 ／ uses ／ loads | 25 ／ 30 ／ 29 | 25 ／ 30 ／ 29 | 同左（逐项不变） |
| `call-result-placement` | 433 ／ direct 85 ／ stack 276 ／ frame 72 | 437 ／ 85 ／ 280 ／ 72 | 433 ／ 85 ／ 276 ／ 72 |
| `frame-bytes` 合计 | — | **22531** | — |

四个新钉的逐例读数（`ZIG_CO_NO_BATCH=1`）：

| 钉 | 形状 | 读数 |
|---|---|---|
| `zfn-call-result-load-labeled-block` | block reader 在唯一 `break` 之前，父 body 再读一次 | `body_first uses=2 loads=1`；`frame-bytes` 8 与 16 |
| `zfn-call-result-load-labeled-block-break` | 唯一 `break` 在 block reader 之前，父 body 再读一次 | `def_reader uses=2 loads=2`；`frame-bytes` 8 与 16 |
| `zfn-call-result-load-parent-arm` | 父 body 在 `if` 前读一次，`then` 臂读一次，join 后再读一次 | `body_first uses=3 loads=1`；`frame-bytes` 1 与 12 |
| `zfn-call-result-load-parent-loop` | 父 body 在循环前读一次，循环体读一次 | `body_first uses=2 loads=1`；`frame-bytes` 1 与 2 |

**语料账**：改后的 745 例基线与 §2.46 的 745 例逐项相比，`call-result-load` 的 uses 不变（482），loads
从 **443 降到 380（−63）**：`def_reader` −19、`continuation` −6、`body_first` +25（`container` 不变）；
`spill-load` 的 uses 不变（439），loads 从 **404 降到 389（−15）**：`def_reader` −10、`body_first` +10。
两组合计 **−78 条静态 load**，全部来自“已有锚点覆盖了它支配的 reader”，没有新增锚点，也没有把 load
抬到环前。`payload-load` 不变；`call-result-placement` 的四项在 745 基线上与改前逐项相同。
`frame-bytes` 的 22531 是 749 例合计；§2.43 的 22398 是 742 例，差值含 742→749 之间新增的 7 个用例
（本节四个钉贡献 64 字节，其余为 §2.44／§2.46 的用例）。

**门**：`check-call-result-load.py` 从 7 个 pin 扩到 **11** 个：新增 `labeled-block`（`body_first 2/1`）、
`labeled-block-break`（`def_reader 2/2`，`split_body` 形状要求两条 load 分处两个 block）、
`parent-arm`（`body_first 3/1`）、`parent-loop`（`body_first 2/1`）。`spill-load`／`payload-load`／
`zfn-param-load`／`placement-reach` 的 pin 不变且全部通过；兄弟臂的 `if-arms` 仍是 `def_reader 2/2`，
环内续点仍是 `continuation 2/2`，单 reader 仍是 `def_reader 1/1`。

**同批水线（Debug，`6fcf7b4e…`）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **749/749**；
`./work/run-reject.sh` **124/124**；`./work/run-unit.sh` **123/123**（`z_lowering` 过滤 **74/74**）；
`./work/suites/run-iterator.sh` **19/19**；`./work/suites/run-iterator-reject.sh` **18/18**；
`./work/run-shape.sh` **156/156**；`./work/gates.sh` **51/51 red=0**；
`./work/tools/gates/sweep-gate-teeth.sh` **146/146**。probe 集合 42 例：**41 pass + 1 已登记 CRASH**
（`void-switch-ordinary`，普通函数的零位 loop-switch 对照，与本改动无关）。发布档本指纹未复跑，不隐含通过。

### 2.48 loop-switch 头 reader 的 root 判据豁免（2026-11-29，本机，Debug）

**口径**：源码指纹 `67b3d17ce245857e6215ad3f317faca5a228bd85747badf4468ab1073d832ef0`；全量 750 例，
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` 一次跑同时给出 verdict 与计数行。新钉的逐例
读数用 `ZIG_CO_NO_BATCH=1` 补取。

**改了什么**：`ParamReaders.classify` 只对**非头** reader 询问 `driveRootsAtOrBefore`：`user == container`
的 loop-switch 头两问都跳过，报 `admissible`。`preheaderFor` 的 root 判据**保留**——它是
`zfn-spill-load-root-in-loop` 唯一拒绝 preheader 的那道证明；本节末的补充说明该判据后来对头成员也
随同一份判据一起豁免。`PlacementReason.root_not_before` 与
`param-load-placement` 的 `root-not-before` 词表保留给非头 reader（本语料没有非头形参形状用它；反例钉
在帧槽一侧）。

**为什么头可以跳过**：头 reader 的参数读是 head label 之前的初始 store；`switch_dispatch` 跳到 head
label，不重跑那条 store；臂内的 `zcall` 续点恢复后也不会重新执行 head。preheader load 在每个读参数的
路径上都已执行。非头 reader 没有这条保证：续点可以到达它，而 preheader load 在 resume 路径上没有执行。
一次“两个调用都去掉”的实验（749 例，去掉 `classify` 与 `preheaderFor` 的 root 判据）把 `spill-load` 的
一个非头分组从 `def_reader` 移到 `container`（`def_reader` 302→301、`container` 3→4，总数不变），
anchor 判据在容器到 reader 之间没有挂起点，所以 root 判据有独立工作；这条宽修法因此被推翻（判词
`closed-issues.md`），只保留头 reader 的豁免。

**读数**：

| 量 | 749 例（改前） | 750 例（改后） | 749 例基线（改后扣除新钉） |
|---|---|---|---|
| `param-load-placement` 决策 | 54 | 54 | 54 |
| 其中 `preheader` ／ `prologue` | 23 ／ 30 | **24** ／ **30** | 24 ／ 30 |
| `reason` 分布 | `admissible` 23 ／ `anchor` 30 ／ `root-not-before` 1 | `admissible` **24** ／ `anchor` 30 ／ `root-not-before` **0** | 同左 |
| `call-result-load` 行数 ／ uses ／ loads | 332 ／ 491 ／ 385 | 332 ／ 491 ／ 385 | 同左（新钉的 `zcall` 结果被丢弃） |
| `spill-load` 行数 ／ uses ／ loads | 346 ／ 439 ／ 389 | 347 ／ 440 ／ 390 | 346 ／ 439 ／ 389（新钉 +1） |
| `spill-load` 的 `anchor_kind` | `def_reader` 302 ／ `continuation` 9 ／ `body_first` 32 ／ `container` 3 | `def_reader` **303** ／ 9 ／ 32 ／ 3 | 302 ／ 9 ／ 32 ／ 3 |
| `payload-load` | 25 ／ 30 ／ 29 | 25 ／ 30 ／ 29 | 同左 |
| `call-result-placement` | 437 ／ direct 85 ／ stack 280 ／ frame 72 | 438 ／ 85 ／ **281** ／ 72 | 437 ／ 85 ／ 280 ／ 72（新钉的丢弃结果走 stack） |
| `frame-bytes` 合计 | 22531 | **22563** | —（新钉的两帧 +32） |

**新钉**：

- `tests/zfn-param-loop-switch-zcall.zig`（改判词）：参数是 loop-switch 头的操作数，臂内 `zcall`；事件
  `param-load-placement: container=22 reader=22 placement=preheader reason=admissible`，load 落在
  head 之前的 preheader（`blocks=ZLabel2`），运行值 1。门 `zfn-param-load` 的
  `switch-head-preheader` 形状要求 `container == reader` 且原因为 `admissible`；牙齿
  `zfn_param_load_reason` 把这个 `admissible` 改成 `root-not-before`，门必须报“the head preheader does
  not name admissible”。
- `tests/zfn-spill-load-root-in-loop.zig`（新增）：`v` 在 loop-switch 的 case 0 读，case 1 的 `zcall`
  续点经 dispatch 回到 head，resume 后进入 case 0 的 reader；anchor 判据（容器到 reader 的 case 0 路径）
  通过，root 判据独自拒绝 preheader。基线 `spill-load: ... anchor_kind=def_reader uses=1 loads=1`，
  `preheaderFor` 的调试读数为 `reason=root-after-container`（一次实验性插桩）；`spill-load` 门新增第
  10 个 pin（`reader` 形状），运行值 14。

**门/水线**：`spill-load` 门 10 个 pin；`zfn-param-load` 门 18 个 pin（原
`prologue-root-not-before` 换成 `switch-head-preheader`）；`call-result-load` 11 个、`payload-load` 4 个。
`./work/gates.sh` **51/51 red=0**；牙齿 **146/146**（`zfn_param_load_reason` 的 red-path 改为 head
preheader 的 `admissible`）。

**后续：豁免随判据移进 `preheaderAdmissible`（`98ec48a4`，指纹 `8f50a7ed…`）**。两问原先在
`ParamReaders.classify` 与 `preheaderFor` 各写一遍，头豁免只进了前者；合并后 `preheaderFor` 也走同一
答案，于是**全部成员都是头**的分组首次通过 preheader 步骤。生成代码不变（load 仍注册在头指令上，
`loads` 与 IR 逐条相同），变的只是事件词：`spill-load` 的 `anchor_kind` 由 `def_reader` 303／
`container` 3 变成 **302／4**（`continuation` 9、`body_first` 32、总数 347 与 `loads` 390 不变）。
上表的 303／3 是 `67b3d17c` 的水线，不改写；`param-load-placement` 的 24／30 与本改动前后一致。

**同批水线（Debug，`67b3d17c…`）**：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` **750/750**；
`./work/run-reject.sh` **124/124**；`./work/run-unit.sh` **123/123**（`z_lowering` 过滤 **74/74**）；
`./work/suites/run-iterator.sh` **19/19**；`./work/suites/run-iterator-reject.sh` **18/18**；
`./work/run-shape.sh` **156/156**；`./work/gates.sh` **51/51**；
`./work/tools/gates/sweep-gate-teeth.sh` **146/146**；probe 集合 42 例：**41 pass + 1 已登记 CRASH**
（`void-switch-ordinary`，与本改动无关）。发布档本指纹未复跑，不隐含通过。
