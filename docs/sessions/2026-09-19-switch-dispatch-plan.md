# 接力卡：把恢复点派发从 `indirectbr` 改成稠密 `switch`（2026-09-19 用户裁定 ✓）

> **用户裁定** ✓：这是一个**有价值的结论** ✓，**应该做** ✓ —— 目标 = **性能优势 + 内存优势都拿到手** ✓。
> 状态 ✓：**未动代码** ✗（本轮只定案 + 立卡 ✓）。证据基础 = `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1 ✓。

---

## 0. 为什么（LLVM 原话 ✓，别再重测 ✗）

派发今天 = `pc(= &label − &base) + base` → `inttoptr` → `indirectbr [labels…]` ✓（`z_lower.zig`：`appendZIndirectBr:3472` ✓、入口派发 `:820-847` ✓、yield pc 写 `:4741-4745` ✓、station setup `:4677` ✓、spawn 帧初始化 `:3174` ✓）。

LLVM inliner 的两条**硬性** `NeverInline`（极小真程序 + `-pass-remarks-missed=inline` 实测 ✓）：

| 被调方含 | LLVM 原话 | 结果 |
|---|---|---|
| `indirectbr` | `uninlinable pattern (indirect branch)` / `should never be inlined (cost=never): indirect branch` | 不内联 ✗ |
| 只有 `blockaddress` | `should never be inlined (cost=never): blockaddress used outside of callbr` | 不内联 ✗ |
| **两者皆无** | `inlined into … with (cost=-30, threshold=337)` | **内联成功** ✓ |

* ⇒ 我们的 actor **两条全占** ✓ ⇒ **z_call 链的 actor→actor 内联今天被 LLVM 禁掉** ✓（限制**只在被调方** ✓；调用方带 indirectbr 不影响 ✓ —— 已实测 ✓）。
* **"成熟编译器用 switch" 的准确版本** ✓：**部分成立** ✓ —— 不是"switch 更快" ✗，而是 **switch（稠密、且 N 小）不产生 `blockaddress`/`indirectbr`** ✓ ⇒ ① 可被内联 ✓、② CFG 变换（跳线/展开等）不再受限 ✓。
  ⚠️ **本工具链陷阱** ✓：Zig 自己的 `switch` 在稀疏/大 N 时会降成 `@__jmptab_* + indirectbr` ✗（我们 pre-opt IR 里见过 ✓）⇒ **我们必须用“从 0 连续”的稠密 case** ✓；N 小的时候 LLVM 走**比较链**（无表 ✓），N 大时生 rodata 跳表（8 B×N ✓）—— 这是**已知且接受**的代价 ✓（用户口径 ✓：**内存优势指的不是这个** ✗，见 §0.1 ✓）。

### 0.1 内存优势 = **z_fn 的 frame/task 内存** ✓（用户口径 ✓）

* ① **pc 位宽收缩** ✓（**直接、确定、必到手** ✓）：稠密序号 ⇒ 位宽 = ⌈log2 N⌉ ⇒ 可把 pc 从 `u32` 降到 `u8`/`u16` ✓ ⇒ **每帧净少 2–3 字节** ✓，且小槽更易与邻槽合并（今天 census 里 padding 0.9 槽/例 ✓）⇒ 这是本次**必须拿到手**的内存收益 ✓，落地后用 `work/tools/frame-bytes-census.py` 对账 ✓。
* ② **内联 ⇒ 帧槽提升进寄存器** ✓：跨 actor 边界的调用消失后，LLVM可把原先不得不落内存的槽提升 ⇒ **内存流量下降** ✓；⚠️ 但**布局字节是 pass 自己的决定** ✗ ⇒ 除非后续让 pass 相应减配 ✓，否则 census 的 `frame_bytes` 预期**不变** ✓ —— 这一点必须如实报 ✓，**不许当成已到手** ✗。
* ③ **整条生命周期可见时，任务内存 → 0** ✗（**未证实** ✓）：若 `spawn`+`drive` 在同一函数内被内联（dogfood 式 ✓）且逃逸分析看穿 `Allocator` 接口 ✓，分配/释放可能整体消失 ✓ ⇒ **仅作候选** ✓，先不当承诺 ✓，在步骤 0 预研里量 ✓。
* ⇒ **验收口径** ✓：① “**真的少字节**” ✓；② 报“流量↓ / 布局不变（附证据）” ✓；③ 报“能 / 不能 + 证据” ✓。

## 1. 设计（建议 ✓，施工时按代码现状微调 ✓）

1. **pc 语义变更** ✓：字节偏移 → **稠密序号** ✓（**0 = 入口/首段** ✓，1..N−1 = 各恢复点 ✓；延续今天"pc=0 即首段"的约定 ✓）。
   * 编号来源 ✓：`plan.cont_label` 已经给每个站/恢复点定了 label ✓ ⇒ 在同一处按**确定性顺序**分配序号 ✓ 并保留一张 `序号 ↔ label` 表 ✓（校验用 ✓）。
2. **pc 写点** ✓：`z_labeladdr + sub + trunc + store`（4 条 ✓）⇒ **常量 `store`（1 条 ✓）** ⇒ 每次 park 省 **3 条** ✓。
3. **入口派发** ✓：`load pc` → **`.switch_br`**（Air 已有 ✓，稠密常量 case ✓）⇒ **不取任何 blockaddress** ✓、**无 `indirectbr`** ✓。
   * 需要先确认 ✓：pass 能否直接发出带 **case 常量**的 `.switch_br`（`Air.SwitchBr` 的 payload 形状 ✓）；若不便 ✓，退路 = 自建比较链（`br`/`icmp` ✓，N 小时本来也是这个形态 ✓）。
4. **校验 ✓（不许丢 ✓）**：今天 `z_indirectbr` 带 `ids_len` + id 表 ✓（保证"每个恢复点都在表里"✓）。新方案要等价物 ✓：`switch` 的 case 集合 == 该函数全部恢复点集合 ✓（数量 + 序号连续 ✓），否则拒绝（decline ✓ 而不是静默 ✓）。
5. **可删/可留** ✓：
   * 应删 ✓：pc 的 `labeladdr` 算术 ✓、`indirectbr` 派发合成 ✓、`z_labeladdr` 若无他用（核对 `:771` ✓）⇒ 退役 ✓。
   * 建议**暂留** ✗：AIR tag `.z_indirectbr`（pass 合成专用 ✓，codegen 不见它 ✓）⇒ 退役是纯清理 ✓，**放到 switch 落地之后的独立提交** ✓（避免把两件事混在一个高风险提交里 ✓）。
6. **不动的东西 ✓**：三档阶梯（站/容器/yield ✓）、帧版式 ✓（`pc` 仍是 u32 ✓ ⇒ **帧字节预期不变 ✓**）、cancel/rewind 的**语义** ✓（只换 pc 的编码 ✓）。

## 2. 施工顺序 ✓

* **步骤 0(便宜预研 ✓,建议先做 ✓)**:不写 200 行 ✓ -- 在**真 IR** 上按调研档 V2 的方式**抹掉派发**(去掉 indirectbr + blockaddress ✓)⇒ 用 `-pass-remarks` 数**内联发生了多少** ✓、再比优化后的指令数/帧访问 ✓ ⇒ **先把“内联值多少”量化** ✓，再决定是否全量施工 ✓（用户要“都拿到手” ✓，那这个数字就是验收标准的一部分 ✓）。
  **同时量内存两题 ✓**：帧槽有多少被提升进寄存器（优化后 `load`/`store` 计数对比 ✓ = §0.1 ②）；分配/释放对是否整体消失（§0.1 ③ ✓）。
* **步骤 1** ✓：pc 稠密序号 + 序号表 + 写点改常量 store ✓（**先保持 indirectbr 派发** ✓ ⇒ 可单独验证 pc 语义 ✓：`declines=0` + 语料全绿 ✓）。
* **步骤 2** ✓：派发改 `.switch_br` ✓ + 校验 ✓（此刻 actor 应变为**可内联** ✓）。
* **步骤 3** ✓：清理（`z_labeladdr` ✓ / 派发合成 ✓ / 诊断行 ✓）。
* **步骤 4** ✓：门与钉子 ✓ —— 新增"派发形状"钉子 ⚠️：断言**生成 IR 里该 actor 无 `indirectbr`/`blockaddress`** ✓（这是本次的**核心不变量** ✓，必须能红能绿 ✓，按 tripwire 铁律**实测触发过** ✓）。既有三档钉子（`yield-slot-ladder` / `value-block-slot-ladder` / `zcall-result-three-tier` ✓）+ 第六关 census 必须全绿 ✓。
* **步骤 5** ✓：水线 —— Debug + **ReleaseFast** 语料 **492/492** ✓、reject **42/42 + 六关** ✓（两模式 ✓）、单测 57/57 ✓、`declines=0` ✓。
* **步骤 6** ✓：记档 —— `zpass-perf-baseline.md`（**`actor_insts` 应下降** ✓ = 3 条/次 park ✓；`frame_bytes` 预期不变 ✓；新增"内联计数"行 ✓）、术语表（新增"稠密序号派发" ✓ + 桥接 `z_indirectbr → 稠密 switch` ✓）、`zpass-roadmap.md` §17、本文升级为落地记录 ✓。

## 3. 风险与不变量 ✓（pc 是承重件 ✓）

* pc 被 **spawn 初始化 / yield park / station setup / cancel-rewind / 嵌套子各自 dispatch** 五处使用 ✓ ⇒ 改编码必须**同时**改齐 ✓；错的表现 = **卡住**或**静默错值** ✓（钉子/语料能抓 ✓）。
* `cancelrewind`（`tests/cancelrewind-comp-truncate.zig` ✓）：若它今天对 pc 做**算术/比较**（如截断/回退 ✓），必须逐一复核 ✓ —— **施工前先读它** ✓（本条是最大未知 ✗）。
* 恢复点数量多的大函数 ✓：N 大时 LLVM 生跳表 ⇒ 内存上可能**略增** ✗ ⇒ 实测记档 ✓（不回避 ✓）。

## 4. 起始姿势 ✓（压缩 context 后从这里接 ✓）

1. 读 `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1（证据 ✓）+ 本文 ✓。
2. 读码点 ✓：`z_lower.zig` 的 `:820-847` ✓、`appendZIndirectBr:3472` ✓、`:3174` ✓、`:4677` ✓、`:4741-4745` ✓、`plan.cont_label` ✓、以及 **cancel-rewind** 相关（`grep -n "rewind" z_lower.zig` ✓）。
3. 先做**步骤 0 预研** ✓（IR 抹派发 + remark 计数 ✓）⇒ 把内联收益量化后再开工 ✓。
