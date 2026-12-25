# z lowering pass 性能基线

> 本文只写**仪器口径、当前读数、供引用锚点与诚实边界**。逐次实验的推理、差分过程与一次性读数
> 归那次提交的 git 记录；`docs/README.md` 要求的帧版式/投递里程碑只在 §3 留一行。
> `work/log/**` 不入库，所以数字必须留在文档里；但“数字留档”不等于把实验日志搬进基线。

## 1. 仪器与口径

| 仪器 | 语料 | 量什么 | 复现命令 |
|---|---|---|---|
| `work/shape-matrix.py metrics` | 156 形状矩阵（`tests-shape/` 生成器产物） | 每例 `frame_bytes`（最后一次 `@co.spawn_alloc` 的第 1 个 `i64`）、`alloc_align`（第 2 个 `i64`）、`zfn_insts`／`zfn_blocks`（该例所有 lowered zfn 之和，排除 `*.main` 驱动） | `python3 work/shape-matrix.py metrics`（读最新 `work/log/run-shape-*`，输出表格并落 `metrics.tsv`） |
| `work/instruments/frame-bytes.py` | 全量 `tests/` 语料 | 每帧 `pc`／`params`／`locals`／`child` 四组与尾部 padding 的字节和；`locals` 组含原先独立的 `spills` 组 | `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` ⇒ `python3 work/instruments/frame-bytes.py` |
| `work/instruments/corpus-footprint.py` | 全量 `tests/` 语料 | 每任务请求字节 = 头（按 `Result` 推，ctx／ResumeArg 近似）＋帧，再按分配器 size-class 取整（二次幂／glibc 两条规则） | 同上逐例运行 ⇒ `python3 work/instruments/corpus-footprint.py` |

* 矩阵指令数取自 `--verbose-llvm-ir`，是**优化前** IR，即本 pass 的产物；`-femit-llvm-ir` 是优化后的 LLVM 产物，与版本相关，不能当基线。
* 逐例日志仪器必须绕开批量 unit：不加 `ZIG_CO_NO_BATCH=1` 时一次编译覆盖整个 unit，case 口径会变成 unit。
* 156 形状是极端形状扫描，全量 `tests/` 是真实用例；两者的均帧本来就不相等。均帧也不是每任务成本，引用容量时用“头＋帧＋size-class”。

## 2. 读数

> 本表历史读数中的 `uses=N` 是当时水线的日志 key；当前树的 load 事件已改为 `readers=N`，
> 数值含义（被这个槽服务的 reader 数）不变。历史读数保留各自的 key 与数字，不按今天的拼写重写。

### 2.0 当前读数（每行是各仪器最近一次测量，不是同一次构建）

| 问题 | 最近一次读数 | 水线与口径 |
|---|---|---|
| 156 形状矩阵 `frame_bytes`／`zfn_insts`／`zfn_blocks` | **6654／10998／3584** | 2026-12-15，`2347d4e0`，156 例，Debug，`shape-matrix.py metrics`。stack 参数传参落地：`frame_bytes` 较上一水线 `04e66db1`（7132／10590／3512）少 478 B，`zfn_insts` +408、`zfn_blocks` +72；减少的是不再占帧的 `stack` 参数槽，增加的是 tuple 打包／字段 load 与单 call 汇合形状的静态指令／块 |
| 全量 `tests/` 帧字节 | **22,442 B**（799 例语料／797 例有帧／1,506 帧，四组 17,629＋padding 4,813；均帧 14.9 B）；四组细分：`pc` 1,507／`params` 3,439／`locals` 7,888／`child` 4,795 | 2026-12-15，`2347d4e0`，stage3 ReleaseSafe，逐例 `--debug-log z_lowering`；`params` 组占四组 19.5%（2.3 B/帧），只包含 `frame` 档参数槽。语料较上一水线 `648abec7`（24,896 B／826 例／794 例有帧／1,492 帧）新增 5 个钉子并重塑 `zfn-debug-vars`，帧数多 14，**不可直接相减**。`stack` 参数不再占帧槽，`params` 组下降由 344 个 `param-crossing passing=stack` 事件对应；完整读数见 §2.63 |
| 每任务请求字节（头＋帧＋size-class） | **41.33／57.04（二次幂）／56.28（glibc）** | 2026-12-06，`36f10d75`，1,420 帧；头 `alloc_align` 已落地为 u16。与 2026-11-06 的 647 例口径不同，不能直接相减 |
| 宽体 `zfn` 编译时间（仅这两个形状） | arms-400 **2.79／3.16 s**；seq-400 **2.82／2.88 s** | 2026-10-18，`1fc4a77b`；全新 cache、`-fno-emit-bin`，同形 ordinary 对照约 2.53 s |
| 直接 `zcall` 的 caller 形状 | **AIR 57 条／513 B，优化前 IR 24 条** | 2026-11-08，`93edc616`，`tests/zcall-param-frame-transfer.zig`；修前快照见 §2.12／§2.20 |
| 块级 cold 标记（callsite `cold` + `z_label` 落点） | `ordinary_cold_if` 冷块 **0.058823**（父 1.0）；`hinted_cold_if` 冷 label **0.029411**（父 0.5）；旧 bundle **0.5**（无效果），过渡权重 **0.00024988** | 2026-12-09，`892123fa`，Debug，`tests/zfn-branch-hint.zig`，`opt-20 -passes='print<block-freq>'`；帧版式不变；汇编块序与产物尺寸未单独重测（二阶） |
| 放置与读回 census | `call-result-placement` **438／85／281／72**（total／direct／stack／frame）；`call-result-load` **332／491／385**（行／uses／loads）；`spill-load`（现 `register-value-load`）**347／440／390**；`payload-load`（现 `resume-value-load` 的 direct 半边）**25／30／29**；`param-load-placement` **24 preheader／30 prologue**（逐 reader 的旧口径，见上方事件名注记） | 2026-11-29，`67b3d17c`，750 例，Debug；事件名取当时拼写，现行名见上方注记；门 `call-result-load`／`register-value-load`／`resume-value-load`／`param-load` 逐例钉住（当时门名 `spill-load`／`payload-load`）；判词见 `maintenance.md` 与 `closed-issues.md` |
| `inCycle` 查询成本 | **1976 次查询／1362 个函数体／35,178 个节点访问**，744 例 | 2026-11-29，`56685816`，Debug；每体 median 1、max 64，不是编译热点，强连通分量表无收益 |
| 低优化 IR 的槽位 load 普查（pre-opt） | **7,684 loads／6,245 行**（frame 3,844／alloca 1,332／other 2,508；无读者 load 1,480） | 2026-12-06，`36f10d75`，808 个模块／1,417 个 lowered zfn，Debug；`slot-load-census.py` 的 CAST 正则缺捕获组曾让此行无法测（`919ce6e0` 修复）；`other` 是工具无法归根的指针形状，不等于浪费 |

引用任何数字都要带**仪器 + 语料 + 水线**：上表各行测于不同提交，不能拼成一条增长曲线。

### 2.1–2.61 读数锚点

这些节号只作**引用锚点**：每行保留该次测量的关键读数与现行状态，过程、逐例表与差分推理在 git 提交里。
标“历史快照”的行是当时水线，不是当前值；标“已退役”的机制只留下“为什么现在不用”的结论。

> **事件名（2026-12-01）**：§2.0 与 §2.36–§2.48 里的 `spill-load` 是当时的事件名，它同时覆盖寄存器值与
> frame 放置的 resume value；`payload-load` 覆盖 direct 放置的 resume value。现行事件名是
> `register-value-load`（寄存器值）与 `resume-value-load`（frame／direct 两种放置共用），
> `call-result-load` 不变。`param-load-placement` 按 reader 逐个报放置决定，现行 `param-load` 每个形参
> 一行报 `uses`／`loads`；两套口径不可直接相减，现行事件的行尚未重测。门名也从
> `spill-load`／`payload-load` 改为 `register-value-load`／`resume-value-load`；下面的历史读数保留
> 当时的事件名、门名与数字。

| 节 | 主题（水线） | 关键读数与现状 |
|---|---|---|
| §2.1 | 156 形状矩阵首轮（2026-09-19） | 8604／14449／3237；已被 pc 位宽自适应与后来的矩阵读数取代，历史快照 |
| §2.2 | 语料帧分解首轮（2026-09-19） | 492 例／879 帧，均帧 15.7 B，`pc` 4.0 B/帧；pc 位宽落地后不再成立，历史快照 |
| §2.3 | yield 恢复值槽（2026-09-19） | 40 个有值 `@yield`：36 direct（152 B 不进帧）、4 frame；栈放置已退役，终态是 direct／frame 两个放置 |
| §2.4 | 优化后 IR／汇编取证（2026-09-20） | 栈投递槽的 `alloca` 消失、callee 可被内联，帧槽仍是真内存往返；与优化前口径不可混比，不进基线指标 |
| §2.5 | 操作数走查成本与帧版式地板（2026-09-22） | 895 函数／199,307 次走查／55,891 指令，比值 3.57，量级数十毫秒，use-index 记账关闭；地板 2460 B（2.7/帧）、可回收 518 B（0.6/帧），重排上界 ≤4% ⇒ 帧版式重设计不做；临时探针已回退 |
| §2.6 | 宽体 `zfn` 编译时间（2026-10-17） | 修前／修后 arms-400 72.04→5.03 s、seq-400 133.32→5.71 s；热点是 `SpillAnalysis.analyze`；后续 §2.8–§2.11 继续降 |
| §2.7 | 溢出配对代价普查（2026-10-18） | arms-400 1.15M pairs／1148 ms；挂起点密集形状 23.4 s 落在屏障扫描；一次哈希查找约 130–150 ns，每对 7 次查 |
| §2.8 | 稠密化落地（2026-10-18，`0cf73c9b`） | arms-400 5.03→4.11 s，挂起点密集 26.84→5.68 s；哈希表改为 AIR 索引稠密数组 |
| §2.9 | 屏障 value 半边＋反向边索引（2026-10-18） | arms-400 4.11→3.97 s，挂起点密集 5.68→2.89 s；pass 不再含 O(defs×insts) 项；两类差分均为零分歧 |
| §2.10 | pass 余量与包线（2026-10-18） | arms-400 的 verify 占 907 ms 中的 884 ms；`max_body_nesting` 256→1024；挂起子树位置、`.local` 屏障按实测关闭 |
| §2.11 | 验证器支配检查重写（2026-10-18） | arms-400 3.97→2.79／3.16 s，seq-400 3.84→2.82／2.88 s；支配树替代块×指令扫描 |
| §2.12 | 直接 `zcall` 的实参与 child frame（2026-11-04） | caller AIR 66→61 条／594→549 B，优化前 IR 30→24 条，child frame 参数 load 3→0；Release 运行期 Δ0；已被 §2.20／§2.22 的后续读数取代 |
| §2.13 | `@spawn` 首驱擦除入口（2026-11-04） | emitted AIR 的 call 实参从 user＋hidden 降为 hidden 三参；优化前 IR 仍是四参、运行期 Δ0；carrier 留作 orphan，不是体积收益 |
| §2.14 | 全量帧分解＋每任务请求（2026-11-05） | 633 例／1091 帧，组和 12,668 B；请求 46.76／70.83／60.04；均帧 14.9 B 不是每任务成本，u16 折算见 §2.18 |
| §2.15 | loop-switch 操作数出帧＋head 共享 switch（2026-11-05） | 17 个操作数／23 B 从 frame 移到 entry-zone stack，`loop-switch-placement frame=0 stack=17`；请求 46.74／70.82／60.05 |
| §2.16 | dispatch 作为投递目的地（2026-11-05） | 12398 B／1101 帧；call-result `direct=56 stack=196 frame=66`；单形状 AIR 92→89，`continue :sw @yield()` 帧 12→8 B；跨挂起对照仍走 frame |
| §2.17 | 零位 local 的声明对齐成本（2026-11-05） | 取地址且 `align(64)` 时帧 total 16→128 B，多出的 112 B 全是 padding；零宽不等于零成本，判据是地址稳定性与声明对齐 |
| §2.18 | 任务头 `alloc_align` u16（2026-11-06） | 空 ctx 头 16／24／32 B，94% 落在 24 B；请求 39.56／55.08／54.85；上限 32768；u8 log2 在 `bench-resume` 上慢 9%／18%，被否决 |
| §2.19 | 局部地址闭包（2026-11-07） | 12,399 B／1128 帧；`alloc-placement total=494 stack=94 frame=400`，`address_escape` 42 行／36 例；现行跨挂起判据已统一为发射序 CFG 的 segment |
| §2.20 | `zcall` 的 pc 槽指针复用序言那条（2026-11-07） | 同一 caller 的 AIR 61→60 条／549→540 B，优化前 IR 24 条 Δ0；只减 AIR 体积，不改帧与投递 |
| §2.21 | hidden 三参不带调试物化（2026-11-08） | 入口 3×(`alloca`＋store＋`dbg.declare`)→0，每次 resume 少 3 条动态指令，Debug 栈帧 −16 B；墙钟两个探针方向相反，不报性能收益 |
| §2.22 | `zcall` 的 pc 死写与纯 tail cancel guard（2026-11-08） | caller AIR 60→57 条／540→513 B；纯 tail 无 cancel load，非纯 tail 保留并加 `branch_weights {1, 2000}`；墙钟未做同机配对 |
| §2.23 | 形参 load 的同 drive 环与容器 preheader（2026-11-09） | 35 个环 reader：17 preheader／18 退回序言，12 个 pin；cleanup reader 后来分离，见 §2.24／§2.44 |
| §2.24 | cleanup body 一次性入口 load（2026-11-10） | 13 个 pin，三个 cleanup 形状各一条 entry load；只搬 load，帧 Δ0 |
| §2.25 | cleanup entry 的 load 不被序言 sweep 覆盖（2026-11-10） | 15 个 pin；同一 cleanup 的每个被读参数各一条 load，且每条必须有使用者；帧 Δ0 |
| §2.26 | 直投 store 接受链接期常量地址（2026-11-13） | `call-result-placement total=344 direct=70 stack=208 frame=66`（对照 69／209／66）；恰好一例 stack→direct，帧 Δ0；`threadlocal` 目的地仍退回 stack |
| §2.27 | 帧组并成 `locals`＋`register-value-placement`（2026-11-14） | 13,030 B／1197 帧逐例 Δ0；`locals` 4898＝3509＋1389；`register-value-placement total=7039 direct=6813 frame=226`；纯记账口径，不是收益 |
| §2.28 | 形参目的地在续点重读 param 槽（2026-11-15） | `total=355 direct=74 stack=213 frame=68`，13,234 B／1216 帧；八例钉；准入不再依赖形参 load 的落点 |
| §2.29 | 目的地在投放点重新派生（2026-11-15） | `356／77／211／68`；`derived-field` 与 `threadlocal-target` 转 direct，跨线程实测 `worker_g=42 main_g=0` |
| §2.30 | 线程契约 place／value 成词（2026-11-15） | `358／79／211／68`；`z-spec.md` §6.9 的六条线程契约与两组对拍钉；发射未变，只增一例 |
| §2.31 | 投放点编成步骤列表，准入与发射合一（2026-11-16） | `359／80／211／68`；`derived-param-cast` 转正，`StoreDestinationOrigin` 折成三个 tag |
| §2.32 | 全局字段与 `threadlocal` 字段组合钉子（2026-11-16） | `361／82／211／68`；两例新钉均 direct；只加语料，编译器未改 |
| §2.33 | load 底 place 的单写单元进帧（2026-11-16） | `363／85／210／68`；两例转 direct，帧分别 +8／+16 B；该机制已退役，见 §2.35 |
| §2.34 | 单写单元的挂起前提与运行期索引（2026-11-16） | `364／85／211／68`；`derived-index-runtime` 留 stack=1；该机制已退役，见 §2.35 |
| §2.35 | 退役 `delivery_cell`（2026-11-27） | `405／84／252／69`（718 例）；三个站点退回 caller-side slot，帧少 8–16 B；现行准入拒绝底部是 load／call／运行期算术的 place |
| §2.36 | `spill-load` 初始分母（2026-11-28） | 333 defs／422 uses／422 loads，比值 1.000（728 例）；这是共享之前的基准，不是当前值 |
| §2.37 | 帧槽 load 按执行位置共享（2026-11-28） | 345／438／403，比值 1.087，`uses/loads` 1.000→1.087，静态 load 少 35 条；四个放置读数与帧字节逐项不变 |
| §2.38 | `payload-load` 段入口共享（2026-11-28） | 23／28／23，比值 1.217；省 5 条静态 load，`def_reader` 为 0 |
| §2.39 | call result 读回 load 共享（2026-11-28） | 322／474／337，比值 1.407；省 137 条（−28.9%），`.direct` 单站点不共享 |
| §2.40 | 单 reader 的 direct 值锚在 reader（2026-11-28） | 323／475／338，loads 不变；157 个 call-result 与 18 个 payload def 改 `def_reader`；环内单 reader 的取舍留在 `closed-issues.md` |
| §2.41 | 形参 reader 按 body 合并（2026-11-28） | 全量帧字段 load 965→933；同块两条 load 的字段 17→0；Debug 的 `opt` 模块不代劳这类合并 |
| §2.42 | direct／`.stack` 段入口的代价面（2026-11-28） | 早退形状 `uses=2 loads=1` 且 load 站在 flag 测试之前；ReleaseFast 把两臂合并回一条；两半随后并入 §2.43 的分组规则 |
| §2.43 | direct／`.stack` 读回并入分组引擎（2026-11-28） | 323／475／437，loads +99 全来自兄弟 body，动态次数不增；`segment_entry` 系列退役，preheader 改问 `driveRootsAtOrBefore` |
| §2.44 | 形参 preheader 判据与其它来源统一（2026-11-29） | 54 行：23 `admissible`／30 `anchor-crosses-suspend`／1 `root-not-before`；最后那条 loop-switch 头后来豁免，见 §2.48 |
| §2.45 | `inCycle` 查询成本（2026-11-29） | 1976 查询／1362 体／35,178 节点访问，744 例 wall 67 s；不是热点，强连通分量表无收益 |
| §2.46 | direct dispatch 槽在 body 内共享（2026-11-29） | 328／482／443；`body_first` +1；交付自己的挂起不算分离，第二个挂起仍算 |
| §2.47 | 跨 body 支配共享（2026-11-29） | 同 745 例基线：call-result loads 443→380（−63），spill loads 404→389（−15），合计少 78 条；门扩到 11 个 pin |
| §2.48 | loop-switch 头 reader 的根判据豁免（2026-11-29） | `param-load-placement` 24 preheader／30 prologue，`root-not-before` 归零；`param-load` 18 个 pin；后续 `98ec48a4` 把豁免移进 `preheaderAdmissible`，`spill-load` 的 anchor 分布变 302／4 而计数不变 |
| §2.49 | 发射后边集断言的编译期成本（2026-11-30，`669a07aa`） | 宽体探针 `perf-wide-{arms,sequence}-400`，`-fno-emit-bin`、冷 local cache、断言开／关（关闭版＝调用点 comptime-false 重建）各 6 次交替：arms-400 均值 +0.036 s（中位 +0.033，总编译 2.43 s），sequence-400 均值 +0.006 s（中位 +0.001）；ordinary 对照自身漂移均值 ∓0.015 s、单对最大 0.10 s ⇒ 点估计 ≤ 1.5%，不超出噪声 ⇒ 保留 always-on 断言，不为省这次全扫去复用 `EmittedBody.check` 的块表 |
| §2.50 | value_container `.stack` 同 body reader 共享（2026-12-01） | `tests/zfn-value-container-two-reads`：容器 alloca 的 load 2→1，一条 load 服务 2 个 reader；`value-container-placement total=1 stack=1 frame=0` 不变。全量水线见 `open-issues.md` §2（tests 761／reject 124／iterator 19／iterator-reject 18／unit 130／gates 52／teeth 149／shape 156，Debug） | 只覆盖 `.stack`、同 body、所有投递在最早 reader 之前的形状；`.frame` 同 body 形状在 §2.52 补上，跨 body／segment 的普通 reader 仍 per-reader；cleanup reader 的共享在 §2.57 落地。门 `value-container-load` 读 pre-opt IR，运行结果不能替代它 |
| §2.51 | alloc 单 store 同段 load 转发（2026-12-02） | `tests/alloc-two-reads-same-segment`：local alloca 的 load 2→1，一条 load 服务 2 个 reader；`alloc-placement total=1 stack=1 frame=0` 不变。反例 `alloc-two-reads-store-between` 与 `alloc-two-reads-call-between` 保留 2 条 load。全量水线见 `open-issues.md` §2（tests 763／reject 124／iterator 19／iterator-reject 18／unit 130／gates 53／teeth 150／shape 156，Debug） | 只覆盖单 store、同段、同 body、直接 load/store 的形状；第二条 store、派生地址、call／未建模写、cleanup body 与 spill load 一律退回 per-load。`.frame` 与 `.stack` 共用判据，但 frame 正例要求某个 access 跨挂起，同段条件会拒绝，故没有 `.frame` 正 pin。门 `alloc-load` 读 pre-opt IR，运行结果不能替代它 |
| §2.52 | value_container `.frame` 同 body reader 共享（2026-12-02） | `tests/zfn-value-container-frame-two-reads`（投递 → `@yield` → 两个 reader）：容器帧字段的 load 2→1，一条 load 服务 2 个 reader；`value-container-placement total=1 stack=0 frame=1` 不变，`frame_bytes=4`。判据与 `.stack` 同一份（`serveSlotReads`），挡位只决定槽是 alloca 还是帧字段。全量水线见 `open-issues.md` §2（tests 764／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 151／shape 156，Debug） | 只覆盖同 body、所有投递在最早 reader 之前的形状；跨 segment 的普通 reader 仍 per-reader（同一帧槽可能是不同投递写的值）；cleanup reader 的共享在 §2.57 落地。门 `value-container-load` 按挡位读 alloca／帧字段，运行结果不能替代它 |
| §2.53 | preheader 之后的二次收口（2026-12-02） | `tests/zfn-param-two-loops`（两个参数各在两个无条件顺序循环读一次）：每个参数的 load 2→1、`uses=2`，两条读共用第一条 preheader 的 load；`tests/zfn-call-result-load-two-loops`（`.stack` call result 同形状）：load 2→1、`uses=2`。反例 `tests/zfn-param-two-loops-skippable`（第一个环在条件分支里）：判据不成立，每环一条、`uses=2 loads=2`。全量水线见 `open-issues.md` §2（tests 765／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 152／shape 156，Debug） | 只把组并入**更早锚点**的组（目标锚点在发射序中更前），所以动态次数只会降；`anchorReachesInSegment` 拒绝跨段的组合，cleanup 组与 entry 组不参与。判据与 `groupByBody` 共用同一对查询。门 `param-load` 的 `two-loops`／`two-loops-skippable` 与 `call-result-load` 的 `two_loops` 读 pre-opt IR，运行结果不能替代它（两条 load 的运行时值相同） |
| §2.54 | 通用 `cleanup_entry` 锚点：单写槽的 cleanup 读共读首成员一条（2026-12-02） | `tests/cancel-cleanup-spill-arm-reads`（spill def 在 defer 之前，cleanup 里 `if` 两臂各读一次）：`uses=4 loads=4` → `(4,3)`，两条 cleanup 读共用 cleanup entry 一条 load，普通返回路径仍是每臂一条；`tests/cancel-cleanup-call-result-arm-reads`（早于 defer 的已完成 call）同 4→3；`tests/cancel-cleanup-call-result-inner-loop`（cleanup 体内的环读）：`uses=2 loads=2` 静态不变，但那条 load 从环体移到 cleanup entry，每次任务 4 次执行变 1 次。全量水线见 `open-issues.md` §2（tests 768／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 154／shape 156，Debug） | 只对单写槽、且写点支配 body 克隆自的那个 `z_call` 站点时成立（`CleanupProof.write_dominates_site`）；形参的 `unconditional` 与 entry load 复用不变，resume value 的 cleanup reader 不可构造（zfn 不能混用 `zcall` 与 `@yield`），`value_container` 的 cleanup 共享后来在 §2.57 落地；多 store `alloc` 仍 per-reader（`closed-issues.md`）。拒绝形状对这两个来源不可构造（defer 只能命名词法上已在它之前、在其作用域内的指令），所以门钉正例与落点：`register-value-load` 的 `cleanup_arms`、`call-result-load` 的 `cleanup_arms`／`cleanup_loop` 按 cancel target 块与可达子树判定，运行结果不能替代（错位的 load 会读到未写槽或旧值，但静态计数相同） |
| §2.55 | 非 reader 锚点：条件分支与交付恢复点（2026-12-02） | `tests/zfn-register-value-load-branch-merge`（spill 在 `if` 臂与 join 各读一次）：`uses=2 loads=2` → `(2,1)`、`anchor_kind=branch`，load 站在 `cond_br` 自己的块里、两块读者共享；`tests/zfn-param-branch-merge`（形参同形状）：`(2,2)` → `(2,1)`、`branch`。`tests/zfn-call-result-load-two-loops-skippable`（两个环分处条件两侧，preheader 不能合并）：`(2,2)` → `(2,1)`、`anchor_kind=delivery`，load 在 call 的恢复点、不在 preheader；`tests/zfn-call-result-load-labeled-block-break`（`break` 绕过块内 reader）：`(2,2)` → `(2,1)`、`delivery`。两臂互斥的形状不变：`zfn-register-value-load-if-arms`／`zfn-call-result-load-if-arms`／`zfn-resume-value-load-direct-if-arms` 仍 `(2,2)`、`def_reader`；`zfn-call-result-load-two-loops` 仍 `(2,1)`、`cycle_container`（前后合并已够，恢复点不再多铺一条）。全量水线见 `open-issues.md` §2（tests 770／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 157／shape 156，Debug） | 两个合成锚点的判据都是“按名字取 + 现有 body 级查询”，没有建指令级 dominator 树；成立条件是 `groupsReadTwice`（某条路径读到两个组的读者），所以收益是那条路径 2→1，其余路径至多多付一次（从臂里提前退出、或两个环都不执行）。代价判据与 preheader 的取舍同类，理由写在 `maintenance.md` §1.2.9。分支锚点不是 `closed-issues.md` 拒绝的兄弟臂合并：那条判词（两臂互斥、无路径读到两组）仍由三个 `if-arms` pin 钉住 |
| §2.56 | 分支锚点穿过臂内的 block／loop body，恢复点接住 switch 的两组（2026-12-02） | `tests/zfn-param-two-loops-skippable`（第一个环在带花括号的 `if` 臂里）：两组各在环 preheader 的 `(2,2) cycle_container` → 分支前一条 load，环参数 `(2,1)`、`anchor_kind=branch`，条件读的 load 与它同块；`tests/zfn-call-result-load-two-loops-skippable`：`(2,1) delivery` → `(2,1) branch`（分支比恢复点更晚，live range 更短）；`tests/zfn-call-result-load-labeled-block-break` 仍 `(2,1) delivery`；新 pin `tests/zfn-resume-value-load-direct-switch`（`@yield` 后接 `switch`，case reader + join reader）`(2,1) delivery`。全量水线见 `open-issues.md` §2（tests 771／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 160／shape 156，Debug） | `mergeBranchGroups` 沿 `parentBody` 上溯整条属主链，只在 `then_body`／`else_body` 上问属主，穿过 `block`／`loop`／case body，遇 cleanup body 截止（cancel arm 是独立域）；`mergeForwardGroups` 的目标从“创建更早的组”放宽到“任意锚点严格更早的组”。门 `param-load` 的 `branch-two-loops`、`call-result-load` 的 `branch`、`resume-value-load` 的 `delivery` 读 pre-opt IR 与计数行；运行结果不能替代（两种落点的运行时值相同） |
| §2.57 | value_container 的 cleanup reader 共享（2026-12-03） | `tests/cancel-cleanup-value-container-two-reads`（cleanup 两臂各读一次）：`(4,3)`——cleanup entry 一条 load 服务两臂，普通返回路径每臂一条；`value-container-placement total=1 stack=0 frame=1`、`frame_bytes=4`。反例 `tests/cancel-cleanup-value-container-inner-delivery`（容器在 cleanup 内定义）：cancel 与 normal 两个 clone 各 `(2,2) def_reader`，`total=2 stack=2 frame=0`。全量水线见 `open-issues.md` §2（tests 773／reject 124／iterator 19／iterator-reject 18／unit 130／gates 54／teeth 162／shape 156，Debug） | 只对投递全部在 cleanup body 之外的容器成立（`CleanupProof.deliveries_outside_cleanup`）；cleanup 内投递退回 body 分组，跨 body／segment 的普通 reader 仍 per-reader（重开判据在 `closed-issues.md`）。门 `value-container-load` 的 `cleanup_entry`／`cleanup_refused` 按 cancel target 块定位，运行结果不能替代（错位的 entry load 会读到投递前的槽） |
| §2.58 | value_container 的 preheader／branch 合并（2026-12-05） | 投递在环前、reader 在环内与环后（`zfn-value-container-loop`）：`(3,3) def_reader` → `(3,1) cycle_container`；投递在 `if` 前、两臂与 join 各读一次（`zfn-value-container-branch`）：`(3,3) def_reader` → `(3,1) branch`；同形状跨 `@yield`（`...-branch-frame`，`.frame` 挡）：`(3,3) def_reader` → `(3,1) branch`。反例不变：容器在环体内（`...-loop-inner`）仍 `(2,1) body_first`，互斥两臂无 join reader（`...-sibling-arms`）仍 `(2,2) def_reader`。pre-opt IR：正例的容器槽一条 load、三个 use；loop-inner 一条两条 use；sibling-arms 两条各一 use。改前读数取自 stamp `60a6c516`，改后取自 `607c5628`；同 stamp 的定向门 `value-container-load`、六条 load 门、`placement-reach`、`live-across-suspend-reach`、`suspension-graph-arms` 全绿，牙齿四条旧例 + 两条新例（`value_container_load_preheader`／`..._branch_refusal`）全绿。全量套件在语料并发并入 iterator 例期间跑过：tests 798／reject 143／unit 149；未在本 stamp 重取全量 `gates.sh` 水线（本轮全量为 pass=53 red=1，唯一红是手跑探针目录被 `work-tree` 拒；目录删除后 `work-tree` 单跑绿），故本行不构成新水线 | 写模型是 `SlotWrite.deliveries`（容器 + 投递表），证明是 `valueContainerReaches`：容器与全部投递在锚点之前、容器支配锚点、锚点不在容器 body 内；类型化容器在每条离开 body 的路径上都有投递（Sema 拒绝 fall-through 结果），所以“容器跑过”等价于“某个投递写过槽”。`mergeBranchGroups` 仍要求 `groupsReadTwice`，互斥两臂不合并；环体内投递被位置测试拒绝（preheader 在投递前）。门读 pre-opt IR 与 `anchor_kind`：两种锚点的运行时值相同，计数与 IR 同绿也可能把 load 放错频率位置，所以事件 token 与 use 数都要钉 |
| §2.59 | `alloc` 单 store 的跨 body 转发与 preheader 提升（2026-12-05） | store 在 `block` 子体外、两读在子体内（`alloc-two-reads-child-block`）：目标 alloca 的 load 2→1，块仍是子体、`alloc-load readers=2 loads=1`；store 在环前、两读在环内（`alloc-two-reads-store-before-loop`）：load 2→1，块从环体 `ZLabel6` 移到 preheader `ZLabel3`、`readers=2 loads=1`。反例不变：store 在环体内（`...-store-in-loop`）仍 1 条、块在环体；call 夹在两读之间（`...-loop-call`）仍 2 条、无事件；同 body／第二 store／同 body call 三例仍 1／2／2 条。改前读数取自 stamp `e6188bf`（改前树重建），改后取自 `ef1a92b9`。全量：tests 802（含四个新例）／reject 143／unit 149／teeth 179（全扫），Debug；文档注释级重建 `c57e6c83` 后 gates 54／0，行为读数不变。`open-issues.md` §2 的 156 形状与 iterator 套件未在本 stamp 重取，本行不构成新水线 | 转发放宽为“store 支配首 load”的 body 级证明（`anchorDominatesReader` + `anchorReachesInSegment`），单入口子体因此可共享；循环体不是单入口，改问 preheader：所有 load 同一 `cycleContainer`、`inCycle`、`driveRootsAtOrBefore`、store 与容器同段、容器到每条 load 同段，区间写检查不变。提升移动**存活首 load**（`LoadsBefore` + `alloc_forwarded_loads` 原地跳过），保留发射节点，`EmittedBody.assertAllocPlacements` 的栈局部同段问题才可问；pass 新插入的无节点 load 不能命名栈局部。门 `alloc-load` 按 store 计数定位局部并钉 `(total, stack, frame)` 与 preheader／环内块位置；牙齿 `alloc_load_ir` 与 `alloc_load_preheader` 各钉一条红路 |
| §2.60 | cleanup entry 改为按收益落点（2026-12-05） | `zfn-param-cleanup-outside` 的 cleanup 行从 `cleanup_entry`（anchor=首成员）变为 `def_reader`，IR 里参数 load 从 cleanup block 的首条指令移到 `add` 前（全局 load 之后）；`zfn-param-cleanup-two-params` 的两条 `cleanup_entry`（共享首成员）变成每参数一条 `def_reader`，静态条数 2 不变；新例 `zfn-param-cleanup-two-reads` 一条 `body_first` load 有 2 个 use；新例 `zfn-param-cleanup-conditional` 的条件读落在臂内（`flag=0` 的 cancel 不执行该 load，运行时 `g_cleanup=0`）。反例不变：`zfn-param-cleanup-inner-loop`（cleanup 内的环）仍 `cleanup_entry readers=1 loads=1`，`cleanup-loop`／`multi-root` 仍复用 entry；register／call-result／value_container 的两臂与环内 cleanup pin 全绿。改前读数取自上一轮全量 stamp `c57e6c83`（旧门的 `cleanup_entry`／`cleanup-entry-multi` 形状），改后 `8f7ee53a`。全量：tests 804（含两个新例）／reject 143／unit 149／gates 54／teeth 180（全扫），Debug；`open-issues.md` §2 的 156 形状与 iterator 套件未在本 stamp 重取，本行不构成新水线 | 判据：cancel arm 每 task 至多进入一次、cleanup body 无挂起点；`groupByBody` 单组且无环时该锚点至多执行一次，与 entry 同动态次数而 live range 更短，条件臂还能整条跳过，故挂该锚点。需要多个锚点时 entry 是每路径 1 条（body 会到 2 条），reader 在 cleanup 的环里时 entry 是 1 条（body 每轮 1 条），故保留 entry。事件按 cleanup body 各一行，普通行 `body_id=0` 区分，`anchor_kind` 报真实落点；牙齿 `param_load_cleanup_body` 把 body 行改回 `cleanup_entry` 即红 |
| §2.61 | zfn 运行时调试信息（2026-12-05） | `tests/zfn-debug-vars.zig`：用户参数 `a`/`b`、`var total`、`const fixed`、hidden `z_task`/`z_frame`/`z_result` 在 yield 前后可由 gdb 读出；普通函数 `ordinary` 的 `seed`/`doubled`/`result` 对照可读。`tests/zfn-debug-shadow.zig` 用用户 `z_task` 局部和 `z_task` 参数验证冲突时整组 hidden 变成 `z_task_`/`z_frame_`/`z_result_`，用户变量保留。IR 门 `check-zfn-debug-info.py` 在 Debug／ReleaseSafe／ReleaseFast 三档正例、`check-zfn-debug-info-strip.py` 在 `-fstrip`／ReleaseSmall 两档负例全绿（当时是一个门，现按模式拆成两门）。全量：tests 806／reject 143／unit 149／gates 54／teeth 180／shape 156，Debug；水线 `d254d1bb`。strip 一致性：改前 `09adb62b` 与改后的编译器在 `-fstrip`／`-OReleaseSmall` 下，`tests/zfn-debug-vars.zig` 的 pre-opt LLVM IR 与整个二进制逐字节相同；Debug／ReleaseSafe／ReleaseFast 的 `.text`／`.eh_frame` 逐字节相同。`frame_bytes` 7272 不变，`zfn_insts` 10498→11682 全为调试记录 | 记录不参与放置，唯一新增的 AIR 指令是调试记录；用户参数用 `dbg.value`＋`DW_OP_deref`，帧槽 local 在 prologue 复用同一条记录以覆盖 resume，hidden 三参只做 local。`z_task` 在源码使用 `@task()` 时可见；未使用时 LLVM 可能不给未使用实参 location，这是写明的边界。hidden 名字固定 `z_task`/`z_frame`/`z_result`，冲突时整组加 `_`；`z_task` 的 debug 类型按 hidden ABI 参数位置识别，不按名字。门与探针见 `work/gates/check-zfn-debug-info.py`、`work/probe-zfn-debug.sh`；探针要求 gdb，失败日志落 `work/tmp/scratch/probe-zfn-debug/` |
| §2.63 | no-crossing 用户参数经 `params` tuple 走 stack 传参（2026-12-15） | Debug 全量：tests 831／reject 150／unit 158／gates 64／shape 156，stage3 ReleaseSafe `2347d4e0`；`-OReleaseFast`／`-OReleaseSmall` 各 828/828（3 例 `mode-scope: safety-only` 排除）。普查（799 例有帧／1,506 帧）：`param-crossing` frame=637／stack=344（共 981 个多值参数）；`param-load` 964 行：`def_reader=783`／`body_first=121`／`entry=30`／`cycle_container=26`／`branch=4`。帧字节 22,442 B（四组 17,629＋padding 4,813；均帧 14.9 B），`params` 组 3,439 B（2.3 B/帧，19.5%）、`locals` 7,888 B（44.7%）、`child` 4,795 B（27.2%）、`pc` 1,507 B、padding 4,813 B。形状矩阵 6654／10998／3584。`work/probe-zfn-debug.sh` PASS；`zstack-param-opt` 在 ReleaseFast／ReleaseSmall 的优化面门钉住共享指针槽折叠为 `phi ptr`＋null、单 call、内联体只一份。 | zfn 机器签名恒为四参 `(task, frame, result, params)`；`ParamFact.init` 用 reader 集与 `crossesSuspend` 分类（`unknown` fail-closed 进 `frame`），`none` 无 `.arg`，`stack` 打包进 `StackParams` tuple 经 `params` 传入、不占 `frame.params` 槽，`frame` 保留帧槽与 `entry` 回退。zcall 站点共享一份 entry-zone tuple 存储（`abiSize` 与 `abiAlignment` 独立取最大）和一个可空指针槽，setup 存指针／resume 存 null／merge 后单 `.call`；空 tuple 传 typed null 且零分配。`@spawn` 每站点自持普通栈 `.alloc`（`SpawnAllocs.alloc_insts`），不复用宿主 zcall 槽。`stack` 字段 load 走 `SlotLoads.groupReaders` 无 entry 回退，每组在锚点有序片段派生 `optional_payload`→`bitcast`→`struct_field_ptr`→`load`；`frame` 参数是唯一的 `.param` 槽管理对象。调试：`frame` 为序言 `dbg_param_ptr`（源码序 `arg_no`），`stack` 为每个非 absorbed 组字段 load 锚点的 `arg = 0` 值记录，resume 后不可用。取舍见 `docs/discussions/2026-12-15-stack-param-passing-implementation.md` |
| §2.64 | 无 reader resume value 清理 state/payload 指针材料（2026-12-17） | `tests/zfn-resume-value-no-reader.zig`／`tests/zfn-resume-value-void.zig`：worker pre-opt IR 均无 task-field GEP 与 `.resuming` payload 指针（删去无 reader 体上的 state access 与 payload 指针材料）；valued yield 的 `resume-value-placement` 为 `total=1 direct=1 frame=0 direct_bytes=4 frame_bytes=0`、`frame-bytes locals=0`、无 `resume-value-load` 行；void yield 不进 placement／load 事件。Debug 全量 tests 843／reject 150／unit 160／gates 65，门牙齿 `resume-value-load` 五例全绿；未重取 shape／probe／cross-targets 全量 | 只删 `BodyPrologue.serveResumeValueReads` 为无 reader yield 提前下发的材料，不改 placement 计数、帧版式、槽或 load 分组：0 reader 的 yield 仍由 `zInstResultStaysInSegment` 的空 user 集判 direct，`ResumeArg = void` 仍走 `resume_value_zero_width`；门 `resume-value-load` 的两个无 reader pin 断言 IR 与计数行，运行结果相同不能替代 |

### 2.62 发布窗口 cost/perf 盘点（2026-12-06，指纹 `36f10d75`）

> 本行是本轮同一指纹上的测量锚点：仪器口径见 §1 与 `tests-probe/coroutine-cost/README.md`，
> 出厂判词与在账 bug 见 `open-issues.md` §1。墙钟只在下面这台机器同一批读数内可比。

| 面 | 当前读数 | 读法 |
|---|---|---|
| 单次 resume（ReleaseFast／ReleaseSafe／Debug，同进程配对，best-of-5） | **1.581／1.098／5.806 ns**；手写状态机 1.502／0.867／2.177 ns | z/手写比 1.05／1.26／2.66。本机为 i7-12700H ＋ WSL2，与 i5-12400 那批绝对值不可比 |
| 迟读形参（ReleaseFast 配对） | z **1.601 ns**／手写 0.843 ns | 只测一个环外形参；差值包含驱动形状差异，不当作这一条 load 的净收益 |
| 任务生命周期（ReleaseFast，200k） | libc z **9 ns**／裸 alloc-free 8；`smp_allocator` z **24 ns**／裸 23 | 额外成本在分配器，不在 drive |
| 轮转工作集（ReleaseFast，2M resume） | 10／100／1k／10k／100k 任务 **2.381／2.424／2.749／3.267／4.047 ns** | 100k 任务比热态约 +1.7 ns |
| `zcall` 链深（ReleaseFast，2M） | 1／2／4／8／16 层 **1.349／1.464／1.818／2.648／3.363 ns** | 斜率约 0.13 ns/层 |
| 派发（ReleaseFast） | 64 挂起点 z **2.017 ns** vs 手写 1.869；loop-switch z **2.183 ns** vs head 1.885 | 优化后 IR 仍是稠密 `pc` load ＋ `switch`（65 个 label），无 `blockaddress`/`indirectbr` 来自 lowered zfn |
| RSS／任务（200k 同时存活） | 二次幂类：minimal 32／medium 64／big 2048；glibc 47／47／1071；GPA-Debug 131／163／2148 | 请求字节 25／40／1056；大帧的 size-class 取整远大于任何帧版式收益 |
| 语料内存 | 1,420 帧，请求 **41.33 B**，二次幂 **57.04 B**，glibc **56.28 B**；padding 3.4 B/帧（地板 2.8、可回收 0.6） | locals 进帧 1,164／10,992（10.6%）；register-value direct 9,062／9,411（96.3%）。帧版式重排收益仍 ≤4% |
| 编译期静态量 | 形状矩阵 7272／11682／4321；低优化 IR 7,684 loads（frame 3,844／alloca 1,332／other 2,508） | `pc` 每 lowered zfn 恰好一条 load（1,417 条）；`other` 是工具无法归根的指针，不是已证实的浪费 |
| LLVM 边界 | 跨 `-M` 的 `zcall` 子调用仍被内联，仅首驱保留一次 `comp` 调用；strip 与 ReleaseSmall 下 zfn 调试记录消失，加记录前后 `-fstrip`／ReleaseSmall 整个二进制逐字节相同、Debug／ReleaseSafe／ReleaseFast 的 `.text`／`.eh_frame` 逐字节相同（§2.61） | `noalias`、含挂起点的自然环两个"不做"裁定的重开判据不变；cold 块级落点已落地为 callsite 属性 + `z_label` 标记；entry/user/loop switch 的 case/else 直接命名 body label，switch trampoline 已不存在 |

发布档矩阵与在账 bug 不重复在本行记数：Debug 808/808、ReleaseFast 807/808、
ReleaseSmall 与 `-OReleaseFast -fstrip` 各 804/808，三条真红已经进入 `tests-bug/`。
墙钟的 run-to-run 漂移、折算头的 ±2 B 误差与无 PMU 的边界同 `discussions/2026-10-28-…`
§8；本行不把配对比值当精确 overhead，只报绝对量级与同批差分。

## 3. 帧版式与投递里程碑

`docs/README.md` 要求每次动帧版式或投递在此追加一行。这里只记里程碑的水线与那一行的判词；
为什么改、怎么差分验证、哪些反例曾失败，都在对应提交的 git 记录里。

| 里程碑 | `frame_bytes` 合计 | 均 | `zfn_insts` 均 | `zfn_blocks` 均 | 该行判词 |
|---|---|---|---|---|---|
| 改名基线（放置前） | 8932 | 57.3 | 93.1 | 20.8 | 起点 |
| `70e57517` 调用结果三个放置 | 8876 | 56.9 | 93.1 | 20.8 | −56 B，指令不增 |
| `5f77662e` 值容器槽两个放置 | 8604 | 55.2 | 92.6 | 20.8 | −272 B，指令 −0.5 |
| `54a3b39b` yield 恢复值槽两个放置 | 8604（矩阵 Δ0） | 55.2 | 92.6 | 20.8 | 语料 −152 B，40 个有值 yield 中 36 个走栈；栈档随后退役 |
| `98338aae` yield 栈档 ⇒ direct | 8604（矩阵 Δ0） | 55.2 | 92.6 | 20.8 | 帧字节 Δ0，36 个同运行 yield 各少一条 alloc 与一次 load/store |
| 2026-09-19 稠密序号＋`switch` 派发 | 8604（Δ0） | 55.2 | 14109 合计（−340） | 4201 合计（+956） | `blockaddress` 28→12、`indirectbr` 8→4；帧字节 Δ0 |
| `f92c641b` loop-switch dispatch 作投递目的地 | 12398／1101 帧 | — | 未复跑 | 未复跑 | AIR 92→89；resume 值帧 −4 B；跨挂起仍走 frame |
| `69948cd5` pc 位宽自适应 | 8072（−532 B） | 51.7 | 14109 Δ0 | 4201 Δ0 | `pc` 组 4.0→1.0 B/帧；到手的收益只有帧字节 |
| `69948cd5` tuple 逐字段声明对齐 | 8072（Δ0） | 51.7 | 14109 Δ0 | 4201 Δ0 | 版式中性；`align(32)` 局部前后地址稳定，child 槽挂最严子帧对齐 |
| `9899b7d4` 声明对齐取下界＋child 对齐钉子 | 8072（Δ0） | 51.7 | 14109 Δ0 | 4201 Δ0 | `max(声明值, 自然对齐)` 自证；敌意分配器钉子反向敏感 |
| `7e07d079` 等环回携带判据＋raw-word 兜底退役 | 8072（Δ0） | 51.7 | 14105（−4） | 4201 Δ0 | 判据＝线性段∨环回携带；bare-word 兜底的命中全是巧合，删后全量仍绿 |
| `0f69431b` 形参 load 按 reader 分档 | 7272 | 46.6 | 13586 | 4215 | 帧布局 Δ0；墙钟配对中位 0 ps，收益只是静态 load 频率 |
| `9ea7b1d7` 局部地址闭包 | 12399／1128 帧 | — | 未复跑 | 未复跑 | `alloc-placement 494／94／400`，`address_escape` 42 行／36 例 |
| `0f32ceac` 跨挂起判据＝发射序 CFG 的 segment | 12384（−127 B） | 10.8 | 未复跑 | 未复跑 | 五处站点共用一份答案；旧 `different_segment`／`loop_carried` 退役 |
| `38e917d2` 源 `.block` 的结果值是派生而非地址发布 | 12426（−4 B） | 10.8 | 未复跑 | 未复跑 | 只动 `alloc-br-block-result` 一例 36→32 B |
| `6628696b` spawn 展开审计改读跨挂起 | 12426（Δ0） | 10.8 | 未复跑 | 未复跑 | 该审计只决定是否 abort；15 个展开 body 读到的 off-frame 值为 0 |
| `decce64a` 直投 store 接受常量地址 | 13030（Δ0） | 10.9 | 未复跑 | 未复跑 | 恰好一例 stack→direct；全局钉 direct、threadlocal 钉 stack |
| 帧组收成 `locals`＋`register-value-placement` | 13030（Δ0） | 10.9 | 未复跑 | 未复跑 | 记账口径统一；`locals` 4898＝3509＋1389，帧逐例 Δ0 |
| `zcall` 站点内联（纯尾判据，`d22e4eb5`） | 7132（相对 §2.0 上一行 −146 B） | 45.7 | 10590 合计（−1092） | 3512 合计（−809） | `tail-return--*` 的 callee body 内联进 caller：没有 child 槽、参数副本与那次 call；全量语料 24,421 B／1,464 帧（均 16.7），与矩阵不同仪器，不可直接相减 |

## 4. 诚实边界

* 语料测得的事实对任意程序没有证明力，与“零拒绝”判据同性质；出厂判据以 `z-spec.md` 为准。
* 本文不含二进制尺寸；`zfn_insts` 是静态计数，不是执行成本；wall-clock 只对 §2.6–§2.11 与 §2.49 的探针形状有数，不代表通用负载。
* 直投／栈槽／帧槽的确定收益是帧字节与静态指令，不是寄存器或分配消除——优化后 IR 已证伪后者。
* 跨语料、跨仪器、跨提交的均帧不可比；引用数字必须写清仪器、语料与提交。
* 156 形状矩阵的形状生成器不使用有值 `@yield`，该放置对矩阵恒 0 影响，只能用语料行度量。
* §2.1–§2.51 是带水线的历史锚点，不是当前值；当前值读 §2.0，现行规则读 `z-spec.md` 与 `maintenance.md`。
