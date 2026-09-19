# zpass 性能基线（帧字节 / 分配对齐 / 发射指令数）

> 性质 ✓：**可复现的基线记录** ✓。存在的理由 = `docs/zlower-architecture-review.md` §2 的 D6“**无质量度量**” ✗
> 的解药 ✓ —— 没有基线，任何“优化”都无法被证伪 ✓，也无法被回答“值不值” ✓。
> ⚠️ **`work/log/**` 是 gitignore ✗** ⇒ 度量产物不入库 ✓ ⇒ 数字**只能**活在本文档里 ✓ —— 这正是“基线必须记档”的原因 ✓。

---

## 1. 两个仪器 ✓（口径不同，**不可混比** ✗）

| 仪器 | 语料 | 量什么 | 复现命令（单入口 ✓） |
|---|---|---|---|
| `work/tools/gen-shape-matrix.py metrics` | **156 形状矩阵**（`tests-gen/` ✓ 生成器产物 ✓） | 每例：`frame_bytes`（= 最后一次 `@ztask.spawn_alloc` 的第 1 个 `i64` ✓）、`alloc_align`（第 2 个 `i64` ✓）、`actor_insts` / `actor_blocks`（该例所有 actor 函数之和 ✓，**排除** `*.main` 驱动 ✓） | `python3 work/tools/gen-shape-matrix.py metrics` ✓（自带跑引擎 ✓，输出表格 ✓，落 `work/log/run-gen-*/metrics.tsv` ✓） |
| `work/tools/frame-bytes-census.py` | **全量 `tests/` 语料**（491 例 ✓） | 每帧逐组分解：`pc` / `params` / `locals` / `spills` / `child` / 尾部 padding ✓ | `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh` ✓ ⇒ `python3 work/tools/frame-bytes-census.py` ✓ |

* **IR 阶段口径 ✓（易错 ✗）**：矩阵仪器的指令数取自 `--verbose-llvm-ir` ✓ = **优化前** IR ✓（= **本 pass 的产物** ✓，与 LLVM 版本无关 ✓ ⇒ 才适合当基线 ✓）。
  ✗ **不可**用 `-femit-llvm-ir`（= 优化**后** ✓，`.post_ir_path` ✓）= LLVM 版本相关 ✗，同一份 AIR 会给出不同数字 ✓。
* 语料口径 ✓：156 形状是**极端形状扫描** ✓（帧天然偏大 ✓）；490 语料是**真实用例** ✓。两者的“均帧”**本来就不该相等** ✗（见 §2 ✓）。

---

## 2. 当前基线 ✓（2026-09-19 ✓，提交 `69948cd5` ✓，Debug ✓；下面两小节是**历史快照** ✓，已挂取代指针 ✓）

### 2.1 156 形状矩阵 ✓（`run-gen-0919-120836/metrics.tsv` ✓）

⚠️ **已被 §3 末两行取代 ✗**（pc 位宽 ✓）：当前 `frame_bytes` 合计 **8072** ✓，`actor_insts` **14109** ✓，`actor_blocks` **4201** ✓（复现 ✓：`run-gen-0919-224543/metrics.tsv` ✓）。下列数字保留为该提交的**历史快照** ✓。

| 量 | 合计 | 均/例 | 最大 |
|---|---|---|---|
| `frame_bytes` | **8604** | **55.15** | **112** |
| `actor_insts` | **14449** | **92.62** | **136** |
| `actor_blocks` | **3237** | **20.75** | **28** |

* `alloc_align` ✓：取值集合 **{8, 16}** ✓，最大 **16** ✓。
* 156 / 156 例**都有数值** ✓（无“无 spawn”的洞 ✓）；`frame_bytes` 无一例为 0 ✓。

### 2.2 语料帧分解 ✓（`run-tests-0919-182344` ✓，492 例 ✓）

⚠️ **已被 §3 末行取代 ✗**（pc 位宽 ✓）：当前 census ✓ —— `run-tests-0919-224746` ✓，489 例 / **880 帧** ✓，组和 **11.4** ✓ / 均帧 **14.5 B** ✓；`pc` **1.0 B/帧（8.7% ✓）** ✓ / `params` 3.0（26.1% ✓）/ `locals` 3.7（32.7% ✓）/ `spills` 1.1（9.8% ✓）/ `child` 2.6（22.8% ✓）；尾部 padding 3.0 ✓。下列数字保留为**历史快照** ✓。

* 有帧用例 **488 / 492** ✓；actor 帧总数 **879** ✓；**均帧 15.7 B** ✓（含尾部 padding ✓）。
* 逐组均值（每帧 ✓）：`pc` 4.0 ✓ / `params` 3.0 ✓ / `locals` 3.7 ✓ / `spills` 1.1 ✓ / `child` 3.1 ✓（组和 **14.9** ✓）＋ padding **0.9** ✓。
* 份额 ✓：`pc` **26.9%** ✓ / `locals` **25.0%** ✓ / `child` **20.5%** ✓ / `params` **20.1%** ✓ / `spills` **7.5%** ✓。
* 最大 10 帧 ✓（B ✓）：`bigstruct-param-cross` **152** ✓（`params=144` ✓，= ABI 传参不可动 ✓）、
  `stress-big-frame-3yields` 136 ✓、`methodchain-arena-cross` 136 ✓、`stress-big-frame` 124 ✓、
  `methodchain-wrap-cross` 120 ✓、`hashmap-param-cross` 112 ✓、`fmt-bufprint-cross` 96 ✓、
  `alloc-free-cross` 96 ✓、`slice-fill-cross-suspend` 88 ✓、`stress-bigframe-manylocals` 72 ✓。

### 2.3 yield 恢复值槽阶梯 ✓（2026-09-19 ✓，终态 = **direct / frame 两档** ✓）

* **156 矩阵：0 变化** ✗（`frame_bytes` 仍 **8604** ✓）—— 形状生成器**不用有值 `@yield`** ✓ ⇒ 矩阵测不到这档 ✓（= 仪器盲区 ✓，已记 §4 ✓）。
* **语料（492 例 / 879 帧 ✓）**：诊断行 `flat cfg yield slot:` 合计 ✓ —— 有值 `@yield` 共 **40** 个 ✓ ⇒ **36 走 direct 档**（**152 B 不进帧** ✓，且**连复制都省了** ✗：旧的栈档还要一条 `alloc` + head 的 load/store ✓）、**4 走帧槽**（16 B、需要 head 复制 ✓）✓。
* **档位演进** ✓：旧行为 = **全部无条件 `frame.appendLocal`** ✗ ⇒ 先落地**栈/帧两档**（`70e57517` 后、`54a3b39b` ✓）⇒ 本轮把**栈档换成 direct 档** ✓（判据相同 ⇒ 栈档被**取代** ✗、不是叠加 ✓）。
* **正确性前提** ✓（随本轮 spec 定稿 ✓）：`.resuming` 及其 payload **存留整个 drive** ✓ ⇒ “同一次运行内直读”才成立 ✓；`tests/yield-slot-ladder.zig` 的两个循环形状（同迭代安全 ✓ / 跨本次第二 yield 不安全 ✗）就是这条的钉子 ✓，第六关读其 census（`direct=5 frame=2` ✓）。

---

## 3. 历史 ✓（每次动帧版式/投递必须在此追加一行 ✓）

| 里程碑 | `frame_bytes` 合计 | 均 | `actor_insts` 均 | `actor_blocks` 均 | Δ |
|---|---|---|---|---|---|
| 改名基线（阶梯前 ✓） | 8932 | 57.3 | 93.1 | 20.8 | — |
| `70e57517` 站结果三档 ✓ | 8876 | 56.9 | 93.1 | 20.8 | −56 B ✓（指令不增 ✓） |
| `5f77662e` 值容器槽两档 ✓ | **8604** | **55.2** | **92.6** | 20.8 | **−272 B** ✓（且指令 −0.5 ✓） |
| `54a3b39b` yield 恢复值槽两档 ✓ | **8604**（矩阵不变 ✗） | 55.2 | 92.6 | 20.8 | 矩阵 **Δ0** ✓；语料 **−152 B** ✓（40 有值 yield ⇒ 36 走栈 ✓，§2.3 ✓） |
| `98338aae` yield **栈档 ⇒ direct 档** ✓（栈档退役 ✓） | **8604**（矩阵不变 ✗） | 55.2 | 92.6 | 20.8 | 矩阵 **Δ0** ✓；语料帧字节 **Δ0** ✓，但 36 个同运行 yield **各少 1 条 `alloc` + 1 次 load/store** ✓（§2.3 ✓） |
| 2026-09-19 派发 ⇒ **稠密序号 + `switch`** ✓（`site_rank` ✓、pc 写点 4 条 → 1 条常量 store ✓） | **8604**（矩阵 Δ0 ✓） | 55.2 | **90.4**（合计 14449 → **14109**，**−340** 条 / 156 例 ✓） | **26.9**（合计 3245 → **4201**，+956 ✓：每 case 体一条平凡 `z_br` 块 + 每 actor 一条 `unreachable` 块 ✓，LLVM 折叠 ✓） | 语料 **492/492**（Debug + ReleaseFast ✓）+ reject **42/42 + 七关** ✓；模块 `blockaddress` 28 → **12** ✓、`indirectbr` 8 → **4** ✓；真 pass 输出下 4 actor 链折叠为 **1** ✓、跳 actor 调用 **0** ✓；帧字节 **Δ0**（pc 仍 u32 ⇒ ① 未做 ✓） |

⇒ 合计 **−328 B / 156 例** ✓（**−3.7%** ✓）；指令数**下降** ✓（容器不再需要帧 `field_ptr` ✓）。

---
| `69948cd5` **① pc 位宽自适应** ✓（`pcSlotType` ✓：恢复点 ≤255 ⇒ `u8` ✓，≤65535 ⇒ `u16` ✓，否则 `u32` ✓；父子帧宽度一致由 `fieldType(pc)` 反查 ✓） | **8072**（**−532 B / −6.2%** ✓） | **51.7** | 14109 **Δ0** ✓ | 4201 **Δ0** ✓ | 语料 **493/493**（Debug + ReleaseFast ✓）+ reject **42/42 + 七关** ✓ + 单测 **58/58** ✓；census `pc` 组 **4.0 → 1.0 B/帧** ✓（占均帧 **24.3% → 8.7%** ✓，padding 相应上升 ✓ —— −532 B 是**扣掉 padding 增长后**的净额 ✓）；**独占且唯一**到手的收益 = 帧字节 ✗（帧槽提升进寄存器 / 分配消除均未发生 ✗，证据见 `sessions/2026-09-19-switch-dispatch-plan.md` §10 ✓） |
| `69948cd5` **tuple 逐字段声明对齐** ✓（Route B ✓：`TupleTypeInit.field_aligns` ✓，让帧槽能声明**超过其类型自然对齐**的对齐 ✓） | **8072（Δ0 ✓）** | **51.7** | 14109 Δ0 ✓ | 4201 Δ0 ✓ | 矩阵 **版式中性** ✓（生成器不用 `align(N)` 局部 ⇒ Δ0 ✓）；新增 `tests/frame-align-32-cross.zig` ✓（`align(32)` 局部跨挂起 ⇒ 地址前后皆为 32 的倍数 ✓，修前 `before=1 after=1` ✗）；两条 `@alignCast` 用例由“**偶合**成立”（旧 pc=u32 让局部组从 4 对齐起 ✓）变“**保证**成立” ✓；`step=child-type-align` decline **退役** ✓（child 槽改挂**最严子帧对齐** ✓，子帧按自身类型 bitcast 重解释 ✓）；上游改动**默认关** ✓（`any_aligned_fields=false` ⇒ 既有 tuple 的 extra / key / hash **逐字节不变** ✓） |

## 4. 诚实边界 ✗

* **语料测得** ✓（156 + 490 ✓），对任意程序**无证明** ✗ —— 与“零拒绝”判据同性质 ✓（见 `docs/zpass-roadmap.md` §17.5 ✓）。
* **不含** wall-clock / 二进制尺寸 ✗（未测 ✓）；`actor_insts` 是**静态计数** ✓ 不是执行成本 ✓。
* 直投/栈槽/帧槽三档的收益 = **帧字节** ✓，**不是寄存器** ✗（已由优化后 IR 实测证伪 ✓，见 `sessions/2026-09-19-hardening-round.md` §1-③ ✓）。
* 均帧跨语料不可比 ✓（§2.1 55.15 ✗ vs §2.2 15.9 ✓）；引用数字时必须写清**仪器 + 语料 + 提交** ✓。
* **仪器盲区** ✗：156 矩阵的形状生成器**不使用**有值 `@yield` ✓ ⇒ yield 恢复值槽那档在矩阵上**恒 0 影响** ✗ ⇒ 该档只能用语料行（§2.3 ✓）度量 ✓。
