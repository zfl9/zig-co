# 统一 Frame 与统一 lowering（架构指令）

> **落档注（2026-09-22）**：本指令已落地，归档于此。正文是 2026-09-14 的时点记录，除本注与链路修正外不改写。
> 核心三条（帧统一、发射器统一、结果即普通 local）均已兑现；三处与原文有偏差，以本注为准：
> A. `child` 不是 per-callee union，而是**单 max 槽**（`FrameLayout.appendChild` 断言至多一槽，
>    `z_lower.zig` 以 `maxUnionTy` 取最大子帧）—— 沿用旧案 `91dbed5c` 的单字段设计，
>    “同时至多一子活跃”照样成立，只是省掉了 union tag。
> B. 交付机制**没有整套删除**：§3/§7 的“没有投递概念 / 只剩一条路”被 2026-09-19 C3 裁定取代，
>    现行是**三档阶梯**（直投 `flatCfgDirectDeliveryOk` / 栈槽 / 帧槽）—— 直投快路作为省略层保留。
> C. 帧 schema 以 spec 为准：`pc` 位宽自适应（u8/u16/u32，`pcSlotType`），组序为
>    `params → locals → spills → child`（`locals` 独立成组）—— 见 `docs/zpass-final.md` §1.3 §3.1。
> 现行权威：帧版式与判据以 spec §1.3 §3.1 为准；行号锚点（§6.1/§6.2/§7 现状列）指向已删除的旧代码，
> 仅作时点证据。

日期：2026-09-14（深夜）。状态：**已落地（2026-09-22 归档），实施中有三处偏差，见顶部落档注**。来源：用户当日口头指令（原文要点见 §0）。
关联：`./2026-09-14-uniform-lowering-study.md`（降层错误与组合爆炸）、`./2026-09-14-zlower-architecture-review.md`
（降层错误的成因诊断项与选项）、`2026-09-14-flat-cfg-spike.md`（阶段 0 spike；本指令修订其阶段 0 的目标签名）、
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

## 0.1 范围纪律（用户 2026-09-14 明确 ✓，不得漂移 ✗）

> **我们只是优化 `z_lower.zig` 的内部实现，不是重构 / 推翻 zpass spec。**

| 属于本次范围 ✓ | **不属于**本次范围 ✗ |
|---|---|
| `z_lower.zig` 内部：帧结构统一、发射器统一、扁平化、判定与发射分离 ✓ | **`zpass-final.md` 的任何语义** ✗ |
| 消除形状动物园 / 结果交付特化等**实现冗余** ✓ | **actor ABI**（3 个隐藏尾指针 / `*result` 回传 ✓）✗ |
| 保持 423 例 + 矩阵的**行为不变** ✓ | `ztask_traits` / `Result` / `ResumeArg` / 两原语与**禁 mix** 规则 ✗ |
| 用既有测试与矩阵作**验收网** ✓ | 为迁就实现而改测试期望 ✗（**测试即规约** ✓） |
| 内部数据流判据取代形状匹配 ✓ | 新增语法 / 原语 / 运行时机制 ✗ |

**推论（实施时反复对照 ✓）**：

1. 统一的成功判据是“**行为等价的实现更简单**” ✓，不是“语义变了” ✗；
2. 若某处发现“只有改语义才能解决” ✗ ⇒ **停下讨论** ✓，不擅自扩大范围 ✗；
3. 规格文档 `zpass-final.md` **优先级最高** ✓（高于钉住的测试 ✓、高于实现 ✓）——本指令只改**实现层次** ✓。

---

## 1. 为什么这条指令是“降一层”的关键

| 既有诊断 | 本指令如何回应 |
|---|---|
| **三套发射器并行**（`lowerCompLoop` 549 / `lowerCompLoopBodyFast` 611 / `plantElseTail` 396 / `plantFlatSegments` 483 / `lowerCompSwitch` 183） | 再加 comp/leaf 这一轴 ⇒ 实际分裂面比该诊断记的更大 ✗。统一后**只剩一套**（`child` 的有无退化为**数据** ✓） |
| **判定与改写同体**（`plantSurveyShape` 2080 行） | 统一逻辑后不再需要"按形状决定交付方式"⇒ 判定退化为数据流判据（跨 suspend 才 spill ✓） |
| 研究 §5"资产可保留（帧布局/前导/spill/投递）" | 本指令把它**升格为强制目标**：帧要做成**单一构造器**（且 comp/leaf 共用）✓ |
| spike §1.5 的硬发现（帧层形状耦合 ✗） | 与本指令同向：先统一帧（单一构造器），统一发射器才有落脚点 ✓ |

---

## 2. 统一 Frame 的语义（拟定）

| 字段 | comp（compositor） | leaf | 说明 |
|---|---|---|---|
| `pc: u32` | ✓ | ✓ | 挂起点编号 + resume 派发（leaf 也有 `@yield` ⇒ 同样需要 ✓；差别只是 leaf 的 dispatch 表更小 ✓） |
| `params: struct{...}` | ✓ | ✓ | 用户参数（隐藏三指针属**外层 ABI** ✓，不进逻辑 frame ⚠️ 见 §6.2） |
| `spills: struct{...}` | ✓ | ✓ | **唯一**的跨挂起值存储：局部、表达式中间值、**`z_call` 结果**（§3）一律按此判据 ✓ |
| `child: union{...}` | ✓ | **无** ✗ | **各 `z_call` 目标的 Frame**（同一时间只有一个子调用活跃 ✓）⇒ 见 §2.1 |

**不变量（拟定）**：帧布局是 `(参数个数/类型, 槽集大小/类型, 是否有 child)` 的**纯函数** ✓ ——
与容器形状、臂数、站的位置**全部无关** ✗（这正是当前实现违反的一条 ✓）。

### 2.1 `child` union 的形态（已澄清 ✓）

`child` 的每个 field 就是**该 `z_call` 目标的 Frame 类型**：(用户 2026-09-14 补充 ✓)

```zig
// 某 z_fn 的 z_call 目标为 a / b / c ⇒
child: union { a: FrameA, b: FrameB, c: FrameC },
```

理由：**同一时间只能有一个子调用活跃** ✓（父在子运行期间处于挂起 ✓）⇒ union 语义天然成立 ✓。
`FrameX` 自身递归含 `child: union{...}` ✓ ⇒ **整个 task 只分配一次**（= root fn 的 Frame ✓），
这正是 `~/ztask/src/z_task.hpp` 的核心设计 ✓。

**两个前提**（均为现有约束 ✓）：
1. `z_call` 目标**编译期静态已知** ✓ ⇒ 目标的 Frame 类型可得 ✓；
2. **递归被禁** ✓ ⇒ 联合嵌套有限 ✓（递归禁令因此同时是“单次分配可终止”的保证 ✓）。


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

`z_call` 的指令结果就是一个 **Sema 产出的普通 ref** ✓。

**机制澄清（用户 2026-09-14 补充 ✓）**：callee 的结果是**经 `*result` 指针参数返回**的 ✓，
且必然是 **callee 最后一段 resume 上的最后一条语句** ✓（user `return` 被降为 `store result -> *result; ret .done` ✓）。
因此的“跨站”判据非常直白 ✓：

```zig
const res = z_call foo();
print(res);          // store 与 load 之间没有跨越 suspend ⇒ 不需要 spill ✓
```
```zig
const res = z_call foo();
_ = z_call bar();    // 中间插入了一次 z_call ⇒ res 跨越了 suspend ⇒ 该结果槽位需要 spill ✓
```

⇒ 准确含义：**结果槽位与普通局部共享同一套跨挂起判据** ✓（不是按形状决定交付方式 ✗）。

* 站前/站后若都活着且**跨了 suspend** ⇒ 分配一个普通 spill 槽（与 locals **同一判据、同一机制** ✓）；
* 不跨 suspend ⇒ 与普通表达式结果一样**留在寄存器/原地** ✓（阶段 2 的省略层天然覆盖 ✓）；
* **没有“投递”概念** ⇒ 没有 void 特例、没有按类型的交付分支 ✓；
* 连**每站的 prologue `alloc`**（`site.alloc`）与 `delivery_slot` 的**形状特化**也不再需要 ✓ ——
  结果槽始终在 **caller 侧**（栈 `alloc` 或 `spills` 槽 ✓），由 ABI 的 `*result` 回传 ✓（见 §6.1 ✓）。

**直接推论（重要）** ⇒ **矩阵 F1 / F2 / F5 一整批格子在统一规则下自然消失** ✓
（它们不是三个独立缺陷，而是同一套"结果投递"机制在三个面上的投影 ✓）。

---

## 4. 统一 lowering 逻辑（拟定）

```
lowerZFnBody(func)                       // 单一入口，不再分 comp / leaf
  ├─ CfgSurvey.run(...)                  // 复用（体树 / 挂起点 / live 界）
  ├─ 帧构造器（统一 schema：pc / params / spills / child?）
  ├─ 扁平发射器：体 → 块标签；站 → 续接标签；结构化跳转 → z_br / z_condbr
  └─ 入口 pc 派发（稠密序号 switch，轴 B 已于 2026-09-19 由 indirectbr 改为 switch）
```

* comp / leaf 的差异**只体现为数据**：有没有 `z_call` 站 ⇒ 有没有 `child` 状态 ✓；
* 上层（AstGen / Sema）继续**禁止 mix** ✓（语义层不变 ✓，规约 §1.1 不动 ✓）；
* `z_task`（无 `@yield` 也无 `z_call`）退化为**同一构造器的平凡实例** ✓。

---

## 5. 对既有计划的修订

| 项 | 原计划 | 本指令后 |
|---|---|---|
| 阶段 0 spike 的目标签名 | `FrameParams{ param_fields, slot_fields, has_arms, result_ptr, dispatch_ids, cont_base }` ✗（含形状痕迹 ✗） | **`FrameParams{ params, spills, child? }`** ✓（形状痕迹全部去掉 ✓） |
| 阶段顺序 | 阶段 1（CFG）→ 阶段 2（省略层）→ 阶段 3（帧单一构造器） | **先统一帧构造器（含 leaf ✓）** → **再统一发射器（含 comp/leaf ✓）** → 阶段 2 省略层 ✓ |
| 可删代码量 | 按"三套发射器"估 | 加上 **leaf 侧帧/前导/发射**与**结果投递机制** ⇒ 更多 ✓（度量项 ✓） |

---

## 6. 已澄清（用户 2026-09-14 补充；实施依此 ✓）

1. **`child` union = 各 `z_call` 目标的 Frame** ✓（不再是待定 ✗）—— 见 §2.1；整个 task **只分配一次** ✓
   （= root fn 的 Frame ✓），与 `~/ztask/src/z_task.hpp` 一致 ✓。
2. **外层 ABI 不变** ✓：actor 仍带 3 个隐藏尾指针（task / frame / result）✓ —— “结果 = 普通 local”只改变
   **槽位如何活过挂起**，不改变如何回传 ✓。
3. **leaf 不特化** ✓：统一 `pc: u32` + `switch(pc)` 派发（2026-09-19 前为 `base + pc` 的 `indirectbr`，因 LLVM 对 indirectbr/blockaddress 一律拒绝内联而改；计算 goto 的语义不变）。
4. **leaf 快路径保留** ✓，但实现为**同一构造器的特化实例** ✓（非独立代码路径 ✗）。

## 6.1 结果槽的真实机制（**以代码为准**，2026-09-14 核实 ✓）

我先前推测“结果落在 callee 的 Frame 区域” ✗ —— **错误**，已作废 ✓。实际（读码确认）：

| 事实 | 代码锚点 |
|---|---|
| **结果槽在 caller 侧**：caller 把 `*result` 经隐藏 ABI 指针交给 callee ✓，callee 在 user-ret 处 `store` 写入 ✓ | `plantPrepare`：`result_ptr` 入口派生一次（`z_lower.zig:2785–2796`）、前导写回（`:3192`）；ret 处 `store result_ptr, value`（`:3107`、`:3272`）|
| **不跨挂起 ⇒ 物理栈上的 `alloc`**（Sema 自带的 AIR `alloc` ✓，按需 hoist 进前导 ✓） | `site_res`：注释“the station's stack alloc (prologue exact R; *R -> *anyopaque -> wrap)”，取 `site.alloc`（`:10846–10856`）|
| **跨挂起 ⇒ 普通 spill 槽**（帧内 ✓，与普通 locals 同机制 ✓） | 既有 locals/spill 机制 ✓ |
| **帧里永远没有“result”这个特殊字段** ✓ | 结果只可能作为 `spills` 里的一个普通溢出槽出现 ✓ |

⇒ “结果 = 普通 local” 的**完整含义**：槽位**由 caller 决定**（栈 `alloc` 或 `spills` 槽 ✓），
由 **use 是否跨挂起**决定 ✓；交付始终走 ABI 的 `*result` ✓（这正是该 ABI 存在的意义 ✓）。

## 6.2 已核实的现状（不是新设计 ✗）

| 项 | 现状 + 锚点 |
|---|---|
| **递归禁令** | **Sema 层已限制** ✓：`Sema.zig:7291` `"recursive z_fn is not supported"`（`cyclic` 检测 ✓）—— 现状 ✓ |
| **`ResumeArg`** | **Task 状态里的字段** ✓：`lib/std/ztask.zig:50` `resuming: ResumeArg`（`@yield` 返回 / `@resume` 实参同源 ✓，`ztask.zig:13`）—— **机制不改** ✓ |
| **child 帧存储** | 就在 **caller 帧内** ✓：`child_slot` + `max_child_ty`（`z_lower.zig:10820–10833`、`:10854`）—— 与本指令的 `child: union{...}` **同构** ✓ |
| **union 去重** | 按 callee 的 `z_fn` 去重 ✓；**不去重也完全可以** ✓（只是多一个 field ✓）|

> 方法纠正（自我提醒 ✓）：以上四个问题的答案**全在现有代码里** ✓ —— 后续先读码再提问 ✗/✓。

---

## 7. 影响清单（实施面）

| 面 | 现状 | 目标 |
|---|---|---|
| 帧构造 | `plantPrepare`（490 行，形状耦合 ✓ 见 spike §1.5/§1.6 的 A1–A8 解剖） | 单一构造器（输入 = 参数/槽集/`child?`）✓ |
| 发射 | `plantFrontAssemble` + `lowerCompSwitch` + `lowerCompLoop` + `plantFlatSegments` + `plantElseTail` + leaf 侧发射 ✗ | 单路（块 + 标签 + 续接）✓ |
| 准入 | `plantSurveyShape`（33 字段 / 42 谓词 / 268 处形状查询） | 数据流判据（跨 suspend ⇒ 槽）✓ 其余删 ✗ |
| 结果交付 | `delivery_slot` / 直路交付 / 无站臂常量 / 每站 prologue `alloc` 的形状特化 / `result_ptr` 链 ✗ | **只剩一条路**：结果槽在 **caller 侧**（栈 `alloc` 或 `spills` 槽 ✓），经 ABI `*result` 回传 ✓；无形状 / 无类型特化 ✓ |
| 验收 | 手写 423 例 | 手写 423 例 + **矩阵 156 格**（if 族 56 格优先 ✓） |

**验收判据（沿用降层错误研究的 §5 口径 ✓）**：统一路径下 423 例 + 矩阵 if 族 56 格全绿 ✓，
且帧字节/指令数不劣于基线（`metrics.tsv` ✓），否则走省略层补回 ✓。
