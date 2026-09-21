# z-pass：走查命中覆盖的续作计划（2026-09-21 夜）

> 性质 ✓：**可接续的施工图** ✓（不是规约 ✗）。写作时点 = 护栏弧线刚落地 ✓。
> 下一步 = 覆盖两处 `verify` 家族（①）✓ 与差分 oracle（②）✓。
> 同族前档：`docs/sessions/2026-09-21-next-arc-plan.md` ✓。

---

## 0. 现场（接手时先核对 ✓）

| 项 | 值 |
|---|---|
| `HEAD = origin/master` | `3790174f` ✓（工作树 CLEAN ✓） |
| 本弧线提交 | `0db41d54`（C：构建期锁步）✓、`b2a8a5d8`（C 档）✓、`b8c0e584`（11 处护栏 + `log.err`）✓、`3790174f`（护栏档）✓ |
| 内容指纹 | 护栏版 `054365b3…` ✓、C 版 `d2fea655…` ✓、注入版 `26a3961e…` ✓（已回退 ✓） |
| 水线（对 `054365b3…`） | Debug 501/501 ✓、ReleaseFast 501/501 ✓、单测 60/60 ✓、reject 49/49 + 八关 ✓、矩阵 156/156 ✓、metrics Δ0（8072 / 1336 / 14105 / 4201）✓ |

现成设施 ✓：`flatCfgDataHoldsRef`（typed 探测 ✓，只扫自然对齐字 ✓）、`flatCfgReportMissedRef`（统一
`log.err` ✓）、`AllocDemote.missed_ref` ✓、C 的 comptime 锁步门 ✓、容器名字段清单 `container_fields` ✓。

---

## 1. ① (b) 前置位图：覆盖两处 `verify` 家族

> **已落地 ✓（2026-09-21 ✓，`62c2d6d7` ✓）**：`flatCfgScanUnreportedRefs` ✓ + `FlatPlan.unreported_ref` ✓；
> 两站点查位图 ⇒ 置位即 decline ✓；语料 `missed a reference` = **0** ✓；恒置位注入 = `pass=4 / reject=497` ✓；
> 详见 `docs/zpass-roadmap.md` §17.18 ✓。

### 1.1 为什么需要

两处 `verify` 站点**没有 target** ⇒ `flatCfgDataHoldsRef`（签名 `(sema, user, target)` ✓）套不上 ✓：

* `assertEmitOrder`（`z_lower.zig:2064` ✓，自检家族 ✓）：`walker.visit(inst, .{ .verify = seen })`（`:2100` ✓）；
  唯一入口 `:1994` ✓，递归子体 `:2113` / `:2115` / `:2120` ✓。
* `flatCfgVerifyBody`（`:5794` ✓，emit-verify 那趟 ✓）：`walker.visit(inst, .{ .verify = &visible })`（`:5924` ✓）。

后果 ✗：走查漏读 ⇒ **验证变弱** ✓（不是直接决策 ✗）⇒ 该漏读可能穿过后端才现形 ✓。

### 1.2 设计（**不拓宽** `visit` ✓）

承既有决策「不得拓宽共享 `RefWalker.visit`」✗ ⇒ **不加** `.collect` 上下文 ✗。改为每函数一次**只读前置扫描** ✓，
产出位图 `unreported_ref: []bool` ✓（按 AIR 下标 ✓）：

1. 逐指令扫其 Data 载荷的**自然对齐**字 ✓（步长 `@alignOf(Air.Inst.Ref)` ✓，与 `flatCfgDataHoldsRef` 同法 ✓）。
2. 凡 `bit31` 置位 ⇒ 取候选 `k = word & 0x7fffffff` ✓（与 `Air.Inst.Ref.toIndexAllowNone`
   的编码判定一致 ✓：`>> 31` ✓）。
3. 用 `flatCfgWalkUser(..., .{ .find = k })` 问走查 ✓：`ok == true` 且 `found == false` ⇒ **置位** ✓
   + `flatCfgReportMissedRef` ✓ + 计数 ✓。
4. 位图落点 ✓：plan 层只读段里的每函数结构 ✓（与 `FlatOrderWalk` / `FlatSpillPlan` 同级 ✓），
   生命周期随该次 lowering 与快照 ✓。

消费 ✓：两处 `verify` 站点在原有 `!result.ok` 之外再查位图 ⇒ 置位即 `decline` ✓（= 编译中止 ✓ 响亮 ✓）。

> 现有 **11 处护栏不动** ✗ —— 改成"查位图"只是 churn ✗，且它们各自的保守动作已按规则定好 ✓。

成本 ✓：O(指令数 × 2 个对齐字 × 一次走查) ✓，每函数一次 ✓；只有 `bit31` 置位的字才触发走查 ✓。

### 1.3 落地与验收

* 落点 ✓：`z_lower.zig`（位图构造在 plan 层只读段 ✓；消费点 = `assertEmitOrder` ✓ 与 `flatCfgVerifyBody` ✓）。
* 真态验收 ✓：Debug 501/501 ✓、ReleaseFast 501/501 ✓、单测 ✓、reject 49/49 + 八关 ✓、矩阵 156/156 ✓、
  metrics **Δ0** ✓、两轮全量日志里 `missed a reference` **0 次** ✓。
* **注入双向 ✓**：位图恒置位 ⇒ 语料必须整体 `decline` ✗ 且**每条都带日志** ✓
  （对照本轮护栏注入 `pass=4 / reject=497 / runfail=0 / crash=0` ✓）；回退 + 重建 ⇒ 指纹必须与落地版一致 ✓。
* 台账 ✓：`docs/zpass-open-issues.md` 加 dated 条 ✓ + `docs/zpass-roadmap.md` 加 §17.17 ✓。

---

## 2. ② 测试级差分 oracle：tag→成员映射 / layer-2 `extra`

### 2.1 为什么需要

C（构建期锁步 ✓）只覆盖 `Data` 的**字段形状** ✓；护栏只覆盖**已识别的决策点** ✓。剩下两类两者都到不了 ✗：

1. `RefWalker.visit` 的 **tag→成员映射写错** ✗（手写 switch ✓）；
2. layer-2 `extra()` 的**偏移 / 长度错** ✗（手写 per-tag ✓）。

### 2.2 第二意见来源（★ 开工第一件事 = 先核实其独立性 ✗）

候选 ✓：上游自带的操作数枚举 —— `work/zig-src/src/Air/Liveness.zig`（`categorizeOperand` 约 `:224` ✓）与
`work/zig-src/src/Air/print.zig` ✓。

**起点假设**（出自 `docs/sessions/2026-09-11-port-diff-audit.md` ✓，**待开工复核** ✗）：

* `Air/Liveness.zig` = **+6/0 纯增** ✓（null 容忍），`Air/Liveness/Verify.zig` = +3/0 纯增 ✓；
* `Air/print.zig` = **+92/−2** ✓，唯一 MOD = **select 打印容纳 scalar** ✓。

⇒ 若复核确认「**操作数枚举部分未被 fork 改动**」✓，它即可作独立第二意见 ✓；否则换来源 ✓ 或先记录差异 ✗。

### 2.3 形态（优先**开关门控的编译器内自检** ✓）

* 单测里没有可用 `Sema` ✗ ⇒ 不在单测里硬凑 ✓。
* 做法 ✓：门控自检 ✓ —— 对每条指令取「走查枚举出的操作数集」✓ 与「上游分类器给出的操作数集」✓ 比对 ✓，
  不一致即 `log.err` + 计数 ✓；**不改变任何决策** ✓ ⇒ 行为中立 ✓。
* 走查侧的"枚举全部操作数" ✗（`visit` 不得拓宽 ✗）⇒ 复用 1.2 的手法 ✓（扫对齐字 + `.find` 逐个确认 ✓）；
  上游侧用其现成 API ✓。
* 若可复现的语料面很窄 ✓ ⇒ 把"跑过一遍、0 处不一致"钉成**实测数字** ✓（写进台账 ✓）；
  能落单测的局部性质（如 `extra` 偏移的类型/长度 ✓）再补单测 ✓。

### 2.4 验收

同 1.3 ✓（真态全绿 ✓ + 注入必红 ✗ + 指纹一致 ✓）；额外要求 ✓：报告里给出**"独立性核对"的结论与依据** ✓。

---

### 2.5 开工复核结论（2026-09-21 ✓；首轮曾撤净 ✗，见 §2.6 已落地 ✓）

**① 独立性核对 ✓（硬证据：相对纯上游 `15a2fd51` 的累计 diff ✓）**

| 文件 | 累计改动 | 判定 |
|---|---|---|
| `Air/Liveness.zig` | **+6/0** ✓（两处 `z_* => unreachable` 臂 ✓） | 上游 tag 分类 = 上游原样 ✓ |
| `Air/Liveness/Verify.zig` | **+3/0** ✓（一处 `z_* => unreachable` ✓） | 649 行验证逻辑 = 上游原样 ✓ |
| `Air/print.zig` | **+64/−2** ✓（两处 MOD 均在 `select` 打印容纳 scalar ✓ + `z_*` 臂 ✓） | 上游 tag 枚举 = 上游原样 ✓ |

⇒ 对**上游 tag** 独立性成立 ✓；对 `z_*` 双方都是私写/`unreachable` ✗ ⇒ 比对必须**排除 `z_*`** ✓。

**② 换源结论 ✗**

* `categorizeOperand` ✗ **不是** mention oracle：它大量返回 `.none` 表示“提到了但存活” ↔ “没提到”**不可区分** ✗（还依赖真 `Liveness.tomb_bits` ✗）。
* `Liveness/Verify.zig` ✗ **对 z_fn AIR 不可用**：`analyze`/`verify` 把 `z_*` 当 `unreachable` ✗（正是我们“跳过 liveness”的固定不变量 ✓）⇒ “接线成门”在本 pass 的 AIR 上走不通 ✗。

**③ 打印机 oracle v1 实测 ✗（有价值 ✓）**

`Air.print.writeInst` ✓（自建 per-tag 枚举 ✓）作第二意见 ✓：渲染出的 `%N` 若走查答 `!found` ⇒ 记未命中 ✓。
实测（全量 ✓）：**505 条**“未命中” ✗ **全部**是 `br`（475 ✓）/ `repeat`（30 ✓）的
**“块/循环目标以裸 `%N` 打印”** ✗（本仓打印器不区分 target 与 value ✓）⇒ **假阳性通道** ✓；
按证据排除该两 tag ✓ 后，单用例 30 指令报 **no disagreement** ✓（0 未命中 ✓）。

**④ ✗ 决策性发现（已更正 ✓）**：开审计 ⇒ `control-loop-continue-label` **`crash=1`** ✗；关掉 ⇒ 绿 ✓。
**更正 ✓（响亮）**：`work/run.sh:20` 明载 **`CRASH` = 编译器崩溃** ✗（非程序段错误 ✗）⇒ 真凶 = **打印器
SIGSEGV** ✗ —— 崩溃栈 = `Air/print.zig:408 writeBlock` ← `:274 writeInst` ← 本仓 `:4909` ✓，它在读
**被 pass 改写过的容器体** ✓（extra span 正被编辑 ✓）⇒ 解引用失效内存 ✓。
**不是**“审计扰动发射” ✗：`air changed`（长度不变式 ✓）= **0** ✓、开闸矩阵 metrics **Δ0** ✓ ⇒ pass 未被扰动 ✓。
**处置 ✓**：容器族并入跳过集 ✓（它们本由容器层判据覆盖 ✓）⇒ 崩溃消失 ✓、全量 `timeout` **86 → 0** ✓。

**⑤ 成本 ✗**：开审计时全量 `timeout=86 / 501` ✓ ⇒ 必须**显式开关** ✓（曾实现 `ZIG_CO_AUDIT_AIR_OPERANDS` ✓，已随撤净移除 ✓）。

**⑥ 现场（首轮 ✓）**：`z_lower.zig` 曾回到 `3e73ba68` ✓（指纹 `7f208e93…` ✓）；水线 **501/501** ✓（开关关闭 ✓）。

### 2.6 已落地 ✓（2026-09-21 ✓，`dacd719b` ✓）

* **形态 ✓**：`flatCfgAuditPrintedOperands` ✓（+ `...Gated` ✓）—— 逐指令渲染 ✓（`Air.print.writeInst` ✓）、
  抽 `%N` ✓、逐个以 `.find` 问走查 ✓：`ok ∧ !found` ⇒ `log.err` 点名 tag+ref ✓；收束行报指令数 ✓。
* **开关 ✓**：`ZIG_CO_AUDIT_AIR_OPERANDS` ✓（无则零开销 ✓）；`enable_debug_extensions` 为假 ⇒ 整体编译掉 ✓。
* **跳过集 ✓**（每条均有证据 ✓）：本仓 `z_*` ✓（打印器私写 ✗）、`br`/`repeat` ✓（目标裸 `%N` ✓）、
  **容器族** ✓（改写中的体 ⇒ 打印器 SIGSEGV ✗）。
* **读数 ✓**：全量 **895 次审计** ✓（= census 的 895 帧 ✓）、**55,891 条指令** ✓、**未命中 = 0** ✓、
  **越界渲染 = 0** ✓（`6e304419` ✓：渲染出的 `%N` 不在 AIR 内 ⇒ 响亮计数 ✓，不再静默跳过 ✓）、
  `air changed` = 0 ✓。
* **能红 ✓（注入对照）**：走查答案钉成 `found=false` ⇒ **96 条未命中 + 2 条汇总** ✓，用例仍 `pass=1` ✓。
* **接线成门 ✓**：`work/tools/check-operand-audit.py` ✓（`b91ad20c` ✓）—— 五钉子 ✓ + 私有 run root ✓；
  断言“**每例真的跑过审计**” ✓（开关失效时审计读起来是干净的 ✗）+ **自账目一致** ✓；
  注入 ⇒ `rc=1` 并**点名计数** ✓。
* **中性 ✓**：开闸矩阵 metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓）；真态水线全绿 ✓：Debug 501/501 ✓、
  ReleaseFast 501/501 ✓、单测 60/60 ✓、reject 49/49 + 八关 ✓（Δ0 ✓）、矩阵 156/156 ✓。
* **指纹 ✓**：含审计树 = `74682e7f…` ✓。

## 3. 顺序与纪律

1. 先 ①（它同时给 ② 准备好"枚举操作数"的手法 ✓），再 ② ✓。
2. **回退前先提交** ✓ —— 本轮命中一次 ✗：未提交时 `git checkout --` 把 11 处护栏一并抹掉 ✗
   ⇒ 逐字重做 + 指纹自证 ✓（`054365b3…` ✓）。
3. 注入三件套 ✓：注入 ⇒ 观察必红/必响 ✓ ⇒ `git checkout --`（**已提交** ✓）⇒ 重建 ⇒ 指纹一致 ✓。
4. 日志档位 ✓：报内部不变量破**只用 `log.err`** ✓ —— `log.warn` 在 ReleaseSmall 会被丢 ✗（已实测 ✓）。
5. 门必须**双向** ✓；不得改测试期望 ✗；一次 `edit` 只动一个文件 ✓；锚点取"读出来的整行" ✓。
6. 文档 ≤110 列（用 `python3 len()` 核 ✓，表格行豁免 ✓）；不把未证实的机制写进文档 ✗。
7. 每步收尾 ✓：`./work/build.sh` ⇒ 单测 ⇒ Debug/ReleaseFast 全量 ⇒ reject + 八关 ⇒ 矩阵 metrics Δ0
   ⇒ 台账 dated 行 ✓ ⇒ commit / push ✓。

---

## 4. 未决 / 挂起

* **加固③ 隔离探针**（保险 A = 整函数保守 ✓、保险 B = `use_shape` 宽版 ✓ 是否承重 ✗）—— 未做 ✓。
* **发布口径三问**（tag 名 ✓ / 是否发构建产物 ✓ / 版本串说明 ✓）—— 待拍板 ✓，"暂不急" ✓。
* **家里机指纹核对**（四行只读脚本 ✓，见 `docs/sessions/2026-09-21-next-arc-plan.md` §5 ✓）—— 不阻塞本机 ✓。

---

## 5. 参考

* 本弧线台账 ✓：`docs/zpass-open-issues.md`（C 条 ✓、护栏条 ✓）、`docs/zpass-roadmap.md` §17.15 / §17.16 ✓。
* 上游面清单 ✓：`docs/zpass-port-checklist.md` ✓、`docs/sessions/2026-09-11-port-diff-audit.md` ✓。
* 前一条计划 ✓：`docs/sessions/2026-09-21-next-arc-plan.md` ✓。
* 上游对位实现笔记 ✓：`docs/sessions/2026-09-21-upstream-backend-notes.md` ✓
  （C 后端 `c.zig` 的 AIR→C 翻译 ✓、`types_resolved.checkBody` ✓、`Liveness/Verify` ✗ 未接线 ✓、
  LLVM 后端把提升外包 ✓ ⇒ 给 ①/② 提供同构物与反面教训 ✓）。
* 纪律 ✓：`docs/agent-discipline.md`（回退纪律 ✓）。
