# 统一 Frame 与统一 lowering（架构指令）

日期：2026-09-14（深夜）。状态：**已拍板指令，待实施**。来源：用户当日口头指令（原文要点见 §0）。
关联：`2026-09-14-uniform-lowering-study.md`（降层错误与组合爆炸）、`2026-09-14-zlower-architecture-review.md`
（D1–D6 诊断与选项）、`2026-09-14-flat-cfg-spike.md`（阶段 0 spike；本指令修订其 S0 目标签名）、
`2026-09-14-shape-matrix-baseline.md`（验收网与度量）。

---

## 0. 指令（记录，不得漂移）

> 1. **comp 与 leaf 的 Frame 结构要统一，lowering 逻辑也要统一，不要分开** —— 否则重复代码太多。
>    本质上我们只是**上层逻辑（AstGen）做区分**（禁止 mix），`z_lower.zig` 里面**没有必要区分**，
>    当作**同一个类型 / 同一套逻辑**处理即可。
> 2. **Frame 结构**：`pc: u32`、`params: struct{...}`、`spills: struct{...}`、`child: union{...}`。
>    区别仅在于：**leaf 没有 `child` 这个 union 字段**，其它都一样。
> 3. **`z_call` 的结果值只是一个普通 local**（类似普通函数调用的结果槽位）；
>    **只有当这个 result 跨越了 suspend 时才会被 spill**，规则和普通 locals / 表达式结果**完全一样**。

---

## 1. 为什么这条指令是"降一层"的关键

| 既有诊断 | 本指令如何回应 |
|---|---|
| **D2 三套发射器并行**（`lowerCompLoop` 549 / `lowerCompLoopBodyFast` 611 / `plantElseTail` 396 / `plantFlatSegments` 483 / `lowerCompSwitch` 183） | 再加 comp/leaf 这一轴 ⇒ 实际分裂面比 D2 记的更大 ✗。统一后**只剩一套**（`child` 的有无退化为**数据** ✓） |
| **D3 判定与改写同体**（`plantSurveyShape` 2080 行） | 统一逻辑后不再需要"按形状决定交付方式"⇒ 判定退化为数据流判据（跨 suspend 才 spill ✓） |
| 研究 §5"资产可保留（帧布局/前导/spill/投递）" | 本指令把它**升格为强制目标**：帧要做成**单一构造器**（且 comp/leaf 共用）✓ |
| spike §1.5 的硬发现（帧层形状耦合 ✗） | 与本指令同向：先统一帧（S0′），统一发射器才有落脚点 ✓ |

---

## 2. 统一 Frame 的语义（拟定）

| 字段 | comp（compositor） | leaf | 说明 |
|---|---|---|---|
| `pc: u32` | ✓ | ✓ | 挂起点编号 + resume 派发（leaf 也有 `@yield` ⇒ 同样需要 ✓；差别只是 leaf 的 dispatch 表更小 ✓） |
| `params: struct{...}` | ✓ | ✓ | 用户参数（隐藏三指针属**外层 ABI** ✓，不进逻辑 frame ⚠️ 见 §6.2） |
| `spills: struct{...}` | ✓ | ✓ | **唯一**的跨挂起值存储：局部、表达式中间值、**`z_call` 结果**（§3）一律按此判据 ✓ |
| `child: union{...}` | ✓ | **无** ✗ | comp 持有的"在途子调用状态"（哪个站 / 实参 / 子帧）⚠️ 具体形态待定，见 §6.1 |

**不变量（拟定）**：帧布局是 `(参数个数/类型, 槽集大小/类型, 是否有 child)` 的**纯函数** ✓ ——
与容器形状、臂数、站的位置**全部无关** ✗（这正是当前实现违反的一条 ✓）。

---

## 3. `z_call` 结果 = 普通 local（最重要的简化）

### 3.1 现状（将被删除的机制）

当前把"站的结果"当成**特殊交付物** ✗：每站 prologue 槽（`site.alloc`）、直路非 void 交付、`delivery_slot`、
`delivers` 臂纪律、无站臂"投递常量"、`result_ptr`/`carrier_result` 链、按类型的交付路径 —— 这一整套都在做
"**把结果送到容器需要的地方**"的形状推理 ✗。

**代价已经实证**：
* **F1**：无站臂的 void 分支没有"投递常量"可给 ⇒ **ICE** ✗（准入门放行 / 发射侧硬要求 ✗）；
* **F2/F5**：已转正的形状在 `error union` / `void` 列**整列拒** ✗（交付路径按类型特化 ✗）。

### 3.2 新规则（统一）

`z_call` 的指令结果就是一个 **Sema 产出的普通 ref** ✓：
* 站前/站后若都活着且**跨了 suspend** ⇒ 分配一个普通 spill 槽（与 locals **同一判据、同一机制** ✓）；
* 不跨 suspend ⇒ 与普通表达式结果一样**留在寄存器/原地** ✓（阶段 2 的省略层天然覆盖 ✓）；
* **没有"投递"概念** ⇒ 没有 void 特例、没有按类型的交付分支 ✓。

**直接推论（重要）** ⇒ **矩阵 F1 / F2 / F5 一整批格子在统一规则下自然消失** ✓
（它们不是三个独立缺陷，而是同一套"结果投递"机制在三个面上的投影 ✓）。

---

## 4. 统一 lowering 逻辑（拟定）

```
lowerZFnBody(func)                       // 单一入口，不再分 comp / leaf
  ├─ CfgSurvey.run(...)                  // 复用（体树 / 挂起点 / live 界）
  ├─ 帧构造器（统一 schema：pc / params / spills / child?）
  ├─ 扁平发射器：体 → 块标签；站 → 续接标签；结构化跳转 → z_br / z_condbr
  └─ 入口 pc 派发（z_indirectbr，轴 B 不动）
```

* comp / leaf 的差异**只体现为数据**：有没有 `z_call` 站 ⇒ 有没有 `child` 状态 ✓；
* 上层（AstGen / Sema）继续**禁止 mix** ✓（语义层不变 ✓，规约 §1.1 不动 ✓）；
* `z_task`（无 `@yield` 也无 `z_call`）退化为**同一构造器的平凡实例** ✓。

---

## 5. 对既有计划的修订

| 项 | 原计划 | 本指令后 |
|---|---|---|
| spike S0 目标签名 | `FrameParams{ param_fields, slot_fields, has_arms, result_ptr, dispatch_ids, cont_base }` ✗（含形状痕迹 ✗） | **`FrameParams{ params, spills, child? }`** ✓（形状痕迹全部去掉 ✓） |
| 阶段顺序 | 阶段 1（CFG）→ 阶段 2（省略层）→ 阶段 3（帧单一构造器） | **S0′ 统一帧构造器（含 leaf ✓）先行** → S1′ 统一发射器（含 comp/leaf ✓）→ 阶段 2 省略层 ✓ |
| 可删代码量 | 按"三套发射器"估 | 加上 **leaf 侧帧/前导/发射**与**结果投递机制** ⇒ 更多 ✓（度量项 ✓） |

---

## 6. 待澄清（不擅自决定 ⚠️）

1. **`child` union 的具体形态**：变体应包含哪些（在途站的标识 / 实参暂存 / 子帧指针？）—— 需一次设计讨论 ✓。
2. **外层 ABI 关系**：actor ABI 现有 3 个隐藏尾指针（task / frame / result）。逻辑 frame 统一后，
   这层是保留为 ABI 包装 ✓ 还是并入（例如结果以普通槽位传递、不再要 `result` 指针 ⚠️）—— 需拍板 ✓。
   （若按 §3 的"结果=普通 local"，驱动侧读取结果的方式也要相应调整 ⚠️。）
3. **leaf 的 pc/dispatch**：leaf 有 `@yield` ⇒ 需要 pc ✓；但无 `z_call` ⇒ dispatch 表更小 ✓（是否值得特化 ⚠️）。
4. **leaf 快路径**：是否保留？（建议：**同一构造器的特化实例** ✓，而非独立代码路径 ✗ —— 否则又回到 D2。）

---

## 7. 影响清单（实施面）

| 面 | 现状 | 目标 |
|---|---|---|
| 帧构造 | `plantPrepare`（490 行，形状耦合 ✓ 见 spike §1.5/§1.6 的 A1–A8 解剖） | 单一构造器（输入 = 参数/槽集/`child?`）✓ |
| 发射 | `plantFrontAssemble` + `lowerCompSwitch` + `lowerCompLoop` + `plantFlatSegments` + `plantElseTail` + leaf 侧发射 ✗ | 单路（块 + 标签 + 续接）✓ |
| 准入 | `plantSurveyShape`（33 字段 / 42 谓词 / 268 处形状查询） | 数据流判据（跨 suspend ⇒ 槽）✓ 其余删 ✗ |
| 结果交付 | `delivery_slot` / 直路交付 / 无站臂常量 / `result_ptr` 链 ✗ | **不存在**（结果是普通 local ✓） |
| 验收 | 手写 423 例 | 手写 423 例 + **矩阵 156 格**（if 族 56 格优先 ✓） |

**验收判据（沿用 spike D9 §5 口径 ✓）**：统一路径下 423 例 + 矩阵 if 族 56 格全绿 ✓，
且帧字节/指令数不劣于基线（`metrics.tsv` ✓），否则走省略层补回 ✓。
