# Flat-CFG 发射器 spike（选项 1，throwaway）

日期：2026-09-14（深夜）。分支：**`wip-flat-cfg-spike`**（基于 `bba02400`，**可随时丢弃** ✗ 不动绿路径 ✓）。
目的：用**最小代价**回答一个问题 —— **把"站"从"结构化容器形状"里解放出来、改成"块 + 标签 + 续接点"后，
if 族能否被一个统一发射器天然覆盖？** 用数据决定"阶段 1 全面重构"的去留。
关联：`./2026-09-14-uniform-lowering-study.md` §6 阶段 0/§7 判据、`./2026-09-14-zlower-architecture-review.md` 选项 1、
`2026-09-14-shape-matrix-baseline.md`（验收面与度量口径）。

---

## 0. 验收面与判据（先定死，避免事后挪门柱）

| 项 | 内容 |
|---|---|
| **验收面** | 形状矩阵 if 族 = **4 个 scenario × 14 profile = 56 格**（`tail-return`、`if-one-arm-return`、`if-both-arms-store`、`if-one-arm-store`/`-other-const`、`if-both-arms-return`、`if-expr`）|
| **通过** | 56 格全绿（编译 + 运行到断言值），且既有 423 例在 spike 开启下**不回归**（或回归可解释且不劣于旧路） |
| **成功判据（D9 §5）** | 新增**共享**代码量小（≤ ~500 行）且**没有**为个别用例加专门判断 ⇒ 支持阶段 1 |
| **放弃判据（D9 §5）** | 展开机械 > ~500 行共享代码，或 4 例仍需专门判断 ⇒ 停，回动物园（改做维度级机制，见 §6） |
| **度量** | ① 矩阵绿格数（跑 `work/tools/gen-shape-matrix.py`）；② 帧字节 + actor 指令/块数（`metrics.tsv`）与基线对比；③ 可删的旧形状代码行数（按族清点） |

---

## 1. 侦察结论（本 spike 的事实基础，含锚点）

### 1.1 `CfgSurvey` 是**体树遍历器**，不是 CFG（`z_lower.zig:11893`）

```zig
const CfgSurvey = struct {
    const Slot = enum { main, block_body, loop_body, then_body, else_body, try_body,
                        case_body, switch_else, inline_body };
    const BodyInfo = struct { owner: ?Air.Inst.Index, slot: Slot, aux_data: u32, loop_depth: u32, len: u32 };
    const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };
    bodies: …; body_of: AutoHashMap<Index, u32>; yields: …;
    orig_inst_count: u32;   // Sema 期指令界；之上的都是 lowering 自己追加的（isLive）
    complete: bool; reason: Reason;
};
```

**已有**（可直接复用 ✓）：嵌套体的**从属关系**（`body_of`）、每体的**指令范围**（`owner`+`len`）、
`loop_depth`、全部挂起点及其所属体与位置、`isLive`/`orig_inst_count` 的"活着"判据、降级原因。
**没有**（必须新写的部分 ✗）：块身份、块标签、**后继/边**、支配/活跃（这块现在由准入谓词各自现算 ✗）。

### 1.2 comp 流水线（`z_lower.zig:11142` `lowerCompPlant`）

```
plantSurveyShape(...)  →  .rejected | .fast_loop | .proceed       // 识别 + 准入（形状动物园在这里）
plantPrepare(...)      →  frame 布局 / prologue / spill 计划 / dispatch_ids / ctx   // ★ 可复用资产
plantFrontAssemble(...)→  null ⇒ 继续；非 null ⇒ verdict           // 臂/直筒前导 + 主干；形状逻辑重灾区
  ├ switch_site ⇒ lowerCompSwitch
  ├ loop_site   ⇒ lowerCompLoop
  ├ is_flat_line⇒ plantFlatSegments
  └ else        ⇒ plantElseTail
```

**挂钩点** ✓：`plantPrepare` 之后、`plantFrontAssemble` 之前 —— 此处 `ctx`（帧布局/前导/分派表/槽位）已就绪 ✓，
且尚未有任何形状特化发射 ✗。切换用 env 开关（默认关 ⇒ 绿路径零风险 ✓）：

```
ZIG_CO_FLAT_CFG_SPIKE=1
```

### 1.3 可复用 vs 应重写（研究 §5 的"资产可保留"在此落到具体符号）

| 资产 | 处理 |
|---|---|
| 帧布局 + prologue + 参数搬运 + spill 计划 + dispatch ids（`plantPrepare`） | **复用** ✓ |
| 每站 S/R 段骨架、投递优化（`delivery_slot`/load-tail/join 收敛）、结束/cancel 守卫 | **复用** ✓（当作统一发射器的"叶子动作"） |
| 结构性跳转（`z_br`/`z_condbr`/`z_indirectbr` 已原生化 ✓） | **复用** ✓ |
| **形状准入识别器**（`plantSurveyShape` 的 42 个谓词 / 33 字段 / 268 处发射端形状查询） | **本 spike 全部不用** ✗（这正是被试对象） |
| 三套并行发射器（`lowerCompLoop`/`lowerCompLoopBodyFast`/`plantElseTail`，另加 `plantFlatSegments`） | **本 spike 用一个** ✓（对比的基准 = 它们可被删多少行） |

### 1.5 ⚠️ 首个硬发现：**帧布局/前导层也是形状耦合的**（实证，影响路线顺序）

spike 原计划“挂到 `plantPrepare` 之后、复用它的帧布局” ✗ —— 实测**行不通**，两个原因：

**原因 A：钩子位置在前门之后不可达。** if 族的红形状在 **`plantSurveyShape` 就 `.rejected`** ✗（早于 `plantPrepare` ✗）
⇒ 挂钩只能放在 `lowerCompPlant` 的**最前面**（`plantSurveyShape` 之前 ✓），spike 必须**自带 survey + 帧布局 + 前导 + 分派** ✓。

**原因 B：`plantPrepare` 本身形状耦合（实测次数）** ✓ —— 它在 500 行里读：

| 形状字段 | 次数 | | 形状字段 | 次数 |
|---|---|---|---|---|
| `survey.loop_site` | 10 | | `survey.straight_tys` | 3 |
| `survey.sites` | 9 | | `survey.spill_values` | 3 |
| `survey.arm_sites` | 8 | | `survey.straight_allocs` | 2 |
| `survey.pre_station_count` | 6 | | `survey.pre_code` | 2 |
| `survey.owned_main_body` | 6 | | `survey.switch_site` / `segments` / `has_sink_station` … | 各 1–2 |

⇒ 研究 §5 的“资产可保留（帧布局/前导/spill/投递）”**在符号层面真实 ✓、在当前实现下不成立 ✗**：
它们**无法整体复用**，必须先**抽出形状无关的帧布局/前导层** ✓（即研究 §6 表里的“阶段 3 帧布局单一构造器”✓）。

**对路线的影响（建议改动）**：把“帧布局单一构造器”从**阶段 3 提前到阶段 1 的前置** ✓。
否则统一发射器无处落脚 —— 它得自己重新发明帧/前导/分派（约 300–500 行 ✗）⇒ 直接撞上 D9 §5 的放弃判据 ⚠️。
**这不代表 spike 失败** ✓：它交付的**第一条数据**就是这个依赖关系（比预估行数更有用 ✓）。

**修正后的 spike 计划（更省钱的两步）**：

| 步 | 内容 | 产出 |
|---|---|---|
| **S0** | **先只做“抽层”实验**：把 `plantPrepare` 里的帧类型构造/前导/分派部分按“输入=参数/槽集/结果类型”抽成纯函数（不动任何形状判定 ✗），并让旧路先走它 ⇒ **旧路全绿为验收** ✓ | 层是否真的可抽、抽出多少行（真实数量级 ✓） |
| S1′ | 若 S0 成功 ⇒ 统一发射器只需实现“体标签 + 续接 + 跳转降级 + 站切法”（真正的稀疏部分 ✓） | 再对照 56 格与 D9 §5 判据 |

S0 = 一个**低风险、可验收（旧路全绿 ✓）、且无论如何都有价值**（它就是阶段 3 的核心 ✓）的实验 ✓。


### 1.4 关键洞察：spike ≈ **把 `plantFlatSegments` 泛化到任意嵌套**

`plantFlatSegments` 已经在做“直筒 + 尾站”的扁平发射(直线体、站切成段、值走槽)✓;
`if`/`switch`/`loop` 之所以难，是因为**嵌套体的续接点**没有被当成"普通标签" ✗。
只要给每个体（以及每个站的后继点）分配一个**标签** ✓，嵌套就不再是类别 ✓ —— 这正对应
LLVM/GCC/Rust/zig-0.10.1 的共识（"臂就是块、续接点就是标签"）。

---

## 1.6 S0 施工图：`plantPrepare` 的层内解剖（已勘，行号含锚点）

函数范围 `z_lower.zig:9093–9585`（约 490 行 ✓），内部可按“可抽 / 纠缠”二分：

> **本指令修订（2026-09-14）**：帧与 lowering 必须与 leaf **统一** ⇒ S0 的产物是**全 pass 共用的单一帧构造器**
> （不只是 comp 专用 ✓，leaf 侧也是同一个 ✓），且签名**不得含形状痕迹** ✗。
> 见 `./2026-09-14-unified-frame-and-lowering.md` §2（Frame schema）与 §5（计划修订）✓。
> 附加判据：统一后 **leaf 侧的重复帧/前导代码也计入“可删行数”** ✓。

| 区段 | 行号 | 内容 | 可抽性 |
|---|---|---|---|
| A1 | 9093–9240 | `actor_ty`/`BaseRefs`/固定 id 派生 + **布局决策**（`sites`/`arm_sites`/`loop_site`/`pre_station_count`/`straight_tys`… ✓） | **纠缠** ✗（S0 的难点） |
| A2 | 9238–9253 | 前导核心：`casted_idx`（帧位转）、`pc_ptr_idx`、`base_idx`、`appendSlice` ✓ | **可抽** ✓（纯位置算术 ✓） |
| A3 | 9257 | `if (survey.arm_sites.items.len == 0) append(pc_ptr_idx)` ✓ | **区内的形状读** ✗ ⇒ 必须参数化（如 `has_arms: bool` ✓） |
| A4 | 9268–9284 | 结果指针 cast / `alloc` 实例 ✓ | 可抽 ✓（输入 = `result_ptr?` + 槽号 ✓） |
| A5 | 9301–9303 | 参数搬运（args → 帧字段 ✓） | **可抽** ✓（输入 = 参数集 + 字段号表 ✓） |
| A6 | 9353–9383 | 帧内局部变量字段指针（槽集 ✓） | **可抽** ✓（输入 = 槽集 ✓） |
| A7 | 9448–9458 | dbg 跳过 / done-pc 字段 / `pc` 装载 ✓ | 可抽 ✓ |
| A8 | 9477–9518 | 分派：`dispatch_ids` 快照 + `appendZIndirectBr` + `z_label(0)` 入口 + `z_cont_id.* = z_cont_base` ✓ | **可抽** ✓（输入 = dispatch_ids + cont_base ✓） |

**S0 的目标签名（拟定）**：

```zig
// 统一 Frame schema（comp 与 leaf 共用；形状痕迹全部去掉）：pc / params / spills / child?
const FrameParams = struct {
    params: []const ParamSlot,   // 用户参数（名字/字段号/类型）
    spills: []const SpillSlot,   // 跨挂起槽集（由活性判据得出，含 z_call 结果 ✓）
    child: ?ChildSlots,          // comp 有、leaf 无（在途子调用状态）——无 z_call ⇒ null ✓
};
const FrameIds = struct { pc_field: u32, params_base: u32, spills_base: u32, child_base: ?u32 };

fn buildFrameLayout(pt: Zcu.PerThread, frame_params: FrameParams) !struct { frame_ty: Type, ids: FrameIds };
fn emitFramePrologue(pt: Zcu.PerThread, sema: *Sema, writer: *LowerWriter,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index), z_cont_id: *u32,
    layout: anytype, dispatch_ids: *std.ArrayListUnmanaged(u32), ctx: *PlantCtx) Zcu.SemaError!void
```

> 注：`dispatch_ids` / `z_cont_id` / 固定 id（exit/done/join/sink）仍由 ctx 侧持有 ✓（它们是**控制流**输入，不是形状判定 ✓）。

**判定“层可抽”的最小充分条件** ✓：把 A2–A8（含区内的 A3 形状读 ✓）全部改走 `FrameParams` 后，
**旧路全量 423/423 双模式仍绿** ✓（此时 A1 的形状判定留在旧路 ✓，完全不动 ✗）。

**若 A1 无法把“布局决策”与“形状判定”切开** ✗（比如某个槽的存在与否本质上要理解容器臂语义 ✓）
⇒ 这就是 D9 §5 判据里的“展开机械”证据 ✓，把具体交织点（行号 + 谓词名 ✓）记入本表 ⇒ 拍板走 §6 ✓。

---

## 1.7 帧布局侦察（实测 ✓，2026-09-14 通宵）

三个构造点（全是**元组类型** + 并行 `frame_values`；本轮读到的值均为 `.none` ✓）：

| # | 位置 | 布局 | 备注 |
|---|---|---|---|
| 1 | `z_lower.zig:2707–2740`（`zLowerFnBody` 共享前缀 ⇒ leaf / 直路） | `[pc:u32] ++ params ++ alloc 槽 ++ spill 槽` | 无 child / 无 carriers ✓；`alloc_slot_of`・`spill_slot_of` 按 append 顺序填 ✓ |
| 2 | `6120–6156`（`lowerCompLoopBodyFast`） | `[pc] ++ params ++ loop alloc_tys ++ child(max_child_ty) ++ anyopaque ++ anyopaque ++ opt_anyopaque` | **spill 恒空** ✓；`var_base = 1 + user_count` ✓；`child_slot = var_base + alloc_tys.len` ✓ |
| 3 | `9105–9170+`（`plantPrepare`，comp 主路） | `[pc] ++ params ++ loop alloc_tys ++ straight_tys ++ child ++ carriers×3 ++（loop cond res 槽，仅 loop+cond）++ spill 槽` | 尾部 spill 段见 `:9145+` ✓ |

**共同契约** ✓：field 0 = `pc` ✓；params 从 1 起 ✓；child 在 var/alloc 槽之后 ✓；carriers 固定 3 槽 ✓；spill 在尾 ✓。

**`child` union 早已存在** ✓：`survey.max_child_ty = maxUnionTy(...)`（`:9018` ✓），`child_slot` 由各路径自行推算 ✓
—— 本指令的 `child: union{ a, b, c }` **就是现状的推广** ✓（非新机制 ✓）。

### S0 可抽性度量（第一手结论 ✓）

* **布局构造本身很小且位置化** ✓（每处 ≈ 35 行 ✓）⇒ 抽一个构造器**可行** ✓；
* 但**槽集合是形状派生的** ✗（loop allocs / straight allocs / 每站 prologue alloc / cond res 槽 / 是否需 carriers ✓）
  ⇒ 它们必须成为**显式输入** ✓ —— 与指令“布局 = `(参数集, 槽集, child?)` 的纯函数”**一致** ✓；
* 代码里已有两处**天然站队统一**的注释 ✓：
  * carriers = “形状无关的固定 3 槽（直路形状共享布局、忽略它，24B 常量开销）”（`:9136–9140` ✓）；
  * “Child results travel stack allocs + spill frame slots（**no dedicated result slot; layout fixed**）”（`:9159–9161` ✓）
    ⇒ 与用户澄清的规则**逐字一致** ✓。

**⇐ 结论** ✓：统一帧不是“重写” ✓，而是**把已经半统一的三处收敛成一个构造器** ✓；
风险集中在两处：(a) 槽集合的推导（形状侧 ✗）、(b) 字段序号硬编码（`1 + j` 之类 ✓）能否全部收口 ✓。

## 1.8 给明天的待议项（通宵期间不擅自决定 ✗）

1. **carriers 属于 schema 吗？** 指令 schema = `{pc, params, spills, child?}` ✓；现状 comp 帧另有**固定 3 个 carrier 槽**
   （task / frame / result ✓ `:9136–9140`）✗ ⇒ 归入 `spills`（实现细节 ✓）还是 schema 增一个固定组 ⚠️？影响构造器签名 ✓。
2. **字段序是否可自由归一？** 三处路径槽序不同（主路有 `straight_tys`、快路无 ✓；cond res 槽仅 loop+cond ✓）⇒
   统一序是否安全，取决于“字段序号是否有跨函数契约” ✓；
   初查：`zcu.frame_ty_of` 只被**尺寸/对齐**消费（spawn 侧 ✓）+ 同函数内读写 ✓ ⇒ 应为**内部序** ✓，**待你确认** ⚠️。
3. **`.values`（comptime 值）字段**：本轮抽样全为 `.none` ✓；若某路径真用了 comptime 值 ✗ ⇒
   构造器必须支持“类型 + 可选 comptime 值” ✓（初判可支持 ✓）。

## 1.9 S0 增量 1–2 实测：**帧布局收敛完成** ✓（2026-09-15 通宵）

**做了什么** ✓（在 spike 分支 ✓，master 不受影响 ✓）：

* 新增 `FrameLayout`（`z_lower.zig:547` ✓）＝ 形状无关构造器；`appendSlot` **返回它占用的字段序号** ✓，
  顺序契约集中在构造器 doc 里 ✓；
* 三处构造点全部改走它 ✓：leaf / 直路（`2753` ✓ `lowerLeaf`）、comp 快路（`6154` ✓ `lowerCompLoopBodyFast`）、
  comp 主路（`plantPrepare` ✓）。
* **硬证据** ✓：`getTupleType` 现在**全文件只剩 1 处**（`577` ✓，构造器内部 ✓）⇒ 收敛是**可验证的** ✓。

**验收** ✓（行为等价 ✓）：

| 项 | 结果 |
|---|---|
| `ast-check` | OK ✓ |
| build | BUILD OK ✓（stamp `55a0fcf0…` ✓）|
| `tests/` Debug | **423/423** ✓ `crash=0` ✓ |
| `tests/` ReleaseFast | **423/423** ✓ `crash=0` ✓ |
| 形状矩阵（156 例） | `pass=31 reject=125 crash=0` ✓ = **与基线逐格一致** ✓ |
| `tests-reject/` | 37/37 ✓ + annotation OK ✓ + guard `gaps=0` ✓（增量 1 后跑的 ✓；增量 2 未重跑 ✗）|

**S0 第一手结论（对路线的影响 ✓）**：

1. **帧布局层是可抽的** ✓ —— 抽完**代码更短**（三处 append 循环 ≈450 行 → ≈35 行构造器 ✓，净 −16 行且重复消失 ✓）；
2. 三处差异**只在“提供哪些槽”** ✓（loop allocs / straight allocs / 每站 alloc / cond res / carriers ✓）
   ⇒ 与指令“布局 = `(参数集, 槽集, child?)` 的纯函数”**逐字吻合** ✓；
3. **仍未解决**（下一增量 ✓）：① 前导发射（A2/A4/A5/A6/A7/A8 ✓）仍是 comp / leaf 各写一遍 ✗；
   ② 槽位算术（`var_base` / `child_slot` / `carrier_*` / `spill_base` ✓）仍散在 `plantPrepare` ✗
   ⇒ 下一步 = 抽 `emitFramePrologue` + 把槽位算术收进构造器的命名访问器 ✓。

## 1.10 S0 增量 3 设计（已勘，待实施 ✓，2026-09-15 通宵）

**目标** ✓：把“槽位算术”与“前导发射”从三处各自为政 ✗ 变成“构造器产出 + 共用发射函数” ✓。

### (a) 让构造器**承受语义**（role-based API ✓）

现状 ✓：顺序只是**约定**（写在 doc 里 ✓），序号靠**手算** ✗：`var_base = 1 + user_count` ✓、
`child_slot = var_base + allocs.len` ✓、`carrier_frame = child_slot + 1` ✓、`spill_base = carrier_result + 1` ✓。
建议 ✓：构造器增加**按角色**的方法，既**强制**规范序 ✓、又**自动**给出序号 ✓：

```zig
frame.appendPc(gpa);                              // 0
frame.appendParam(gpa, ty);                       // 1..param_count
frame.appendVar(gpa, ty);                         // alloc 槽
const child_slot = try frame.appendChild(gpa, ty);
frame.appendCarriers(gpa, .{ frame_ptr, task_ptr, result_opt });
frame.appendSpillLike(gpa, ty);                   // cond res / spill / cross（按调用序 ✓）
frame.varBase() / frame.childSlot() / frame.carrierBase() / frame.spillBase()
```

⇒ 三处的 `+1/+2/+3` 全部消失 ✓；`emitFramePrologue` 只需查这些命名值 ✓。

**不变量（可断言 ✓）**：同一帧内组序恒为 `pc, params, vars, child, carriers, spill-like` ✓；
若将某路径需要新组 ✗ ⇒ 必须显式加方法 ✓（不让顺序悄悄漂 ✗）。

### (b) 抽 `emitFramePrologue`（leaf 与 comp 共用 ✓）

两处前导的**共同部分** ✓（行号已勘 ✓）：

| 步骤 | leaf 侧 ✓ | comp 侧 ✓ |
|---|---|---|
| `casted`（frame → anyopaque 的 bitcast ✓） | `2747` ✓ | A2（`9238–9253` 区 ✓）|
| `pc_ptr`（field 0 指针 ✓） | `2748` ✓ | A2 ✓ |
| `base`（`zLabelAddr(0)` ✓） | `2749` ✓ | A2 ✓ |
| 参数装载 ✓ | `2756+` ✓ | A5（`9301–9303` 区 ✓）|
| 结果指针派生 ✓ | `2791–2796` ✓ | A4（`9268–9284` 区 ✓）|
| dbg / done-pc / pc 装载 ✓ | — ✗ | A7（`9448–9458` ✓）|

**差异点（必须参数化 ✗ 不可硬合 ✓）**：comp 侧多“分派表（`dispatch_ids` + `appendZIndirectBr` + `z_label(0)` 入口 ✓）”
与“carrier 槽填充 ✓”；leaf 侧恒无 ✓ ⇒ 共用函数建议签名 ✓：

```zig
emitFramePrologue(ctx, .{ .dispatch = bool, .carriers = bool, .result = bool })
```

即“**同一条前导，三个开关**” ✓（而不是两份代码 ✗）。

**风险与纪律** ✓：这两段现在被大量形状分支夹着 ✗（`plantPrepare` A1/A3/A6/A8 ✓）⇒ 抽的时候**只搬代码、不改判定** ✓；
每搬一段跑一次全量 ✓（`ast-check` + build + Debug 423 + ReleaseFast 423 + 矩阵 ✓）。

**若抽不动** ✓：记录“第几处开始出现形状判定与地址算术交织” ✓ ⇒ 触发 §6 放弃判据 ✓。

## 1.11 S0 增量 3 实测：槽位算术收敛 + 前导材料共用 ✓（2026-09-15）

**做了什么**（仍只搬代码、不改判定 ✓）：

* (a) `FrameLayout` 承担语义 ✓：新增角色 API `appendPc / appendParam / appendVar / appendChild /
  appendCarriers / appendSpillLike` + 访问器 `varBase / childSlot / carrierFrame|Task|Result /
  spillBase`，并加组序断言（阶段只能前进）✓；`lowerLeaf` / `lowerCompLoopBodyFast` / `plantPrepare`
  的角色方法化 ✓ 后，`var_base = 1 + user_count`、`child_slot = ...`、`carrier_* = child_slot + 1..3`、
  `spill_base = ...` 全部消失 ✓（空 var 组仍有确定基址：`pc_end + param_count` ✓）。
* (b) 前导**材料**共用 ✓：新增 `emitFrameAccess`（casted/pc_ptr/base ✓）、`emitParamLoad`
  （槽指针 + load ✓）、`emitResultPointer`（`?*anyopaque` 拆包 + cast `*R` ✓）、
  `emitEntryDispatch`（pc load/intcast/add/indirectbr ✓），三处（leaf / 直路 / 主路）全部改走这四个函数 ✓。

**未做什么（可抽性证据 ✓）**：doc 原提议的**单条** `emitFramePrologue`（三个开关）**没做** ✗，原因是
顺序约束：`RefWalker.visit` 对不认识的 tag 返回 `ok=false`（`z_lower.zig` 注释 "anything unknown returns
ok=false"）⇒ 参数重写 walker **必须**在其 load 合成之后、**分派材料合成之前**运行 ✗（否则主路 walker 撞上
`z_indirectbr`，`gateFail` 直接 ICE）✓；主路在参数装载/结果指针之间还夹着“站 alloc 合成 + 站参数同步”
的形状驱动工作 ✓。⇒ 前导材料是形状无关的 ✓，但**合成顺序与重写顺序纠缠** ✗；真正共用的发射器需要
“计划先行、发射在后”的两段式（即 S1′ 的计划 IR 问题 ✓）。

**验收**（行为等价 ✓）：

| 项 | 结果 |
|---|---|
| `ast-check` | OK ✓ |
| build | BUILD OK ✓ |
| `tests/` Debug | **423/423** ✓ `crash=0` ✓ |
| `tests/` ReleaseFast | **423/423** ✓ `crash=0` ✓ |
| 形状矩阵（156 例） | `pass=31 reject=125 crash=0` ✓ = 基线逐格一致 ✓ |
| `tests-reject/` | 37/37 ✓ `gaps=0` ✓ |
| `tests-bug/` | `reject=30 runfail=1`（`cancel-defer-unwind` 预期 ✓）|

**对路线的影响** ✓：S0 产出 = ①帧布局层已收敛（§1.9 ✓）②前导材料层已共用（本节 ✓）③“一条前导三个开关”
被证伪为顺序纠缠 ✗ ⇒ 增量 4 的统一发射器必须自带计划（两段式 ✓）；若拍板不做计划层 ⇒ 触发 §6 放弃判据转
维度级机制 ✓。

---

## 1.12 增量 4 前置：发射端 verifier 设计（2026-09-15）

**已有家底**（不重复造 ✓）：`verifyBody`（body 成员索引/窗口/重复 ✓）、`ZSnapshot` + `assertLowered`
（快照回滚 + 引用完整性 + 零 pseudo-instruction 残留，失败 ⇒ 调用方 rollback + 明确拒绝 ✓）、`RefWalker.verify`
模式（defined-set 悬空检测 ✓）、`assertAlways` / `gateFail` / `ice` ✓。

**缺口（F1 教训的机制化 ✓）**：门（`plantSurveyShape`）准入后，发射器若发现“门保证的前件”不成立，
走 `gateFail` ⇒ **ICE（panic）** ✗，而不是“拒绝 + 诊断” ✗。F1（void site-less arm）就是这样以 ICE 暴露的 ✗。
**verifier = 把这类前件在“首次变异之前”一次性检查** ✓；不成立 ⇒ 返回 `false`（走既有 decline/fallback 链，
最终是明确 NYI 诊断 ✓），发射器内的 `gateFail` 退化为 backstop（应不可达 ✓）。

**放置** ✓：`lowerCompPlant` 的 `.proceed` 分支、`plantPrepare` 首次变异之前
（`verifyPlantPreconditions(&survey) ?[]const u8` ✓）。

**前件清单**（survey 可得 ✓；按 `gateFail` 原因串归类，行号随落地漂移，以串为准）：

| 前件 | 现有 `gateFail` 原因串 | 判定依据 |
|---|---|---|
| 非 void 结果 ⇒ `result_arg` 存在 | "non-void nested early-ret requires the result pointer" / "non-void early-ret requires..." / "non-void shape requires the result arg" / "non-void result pointer missing" | `survey.result_arg != null` |
| 非 void 站 ⇒ prologue alloc 已登记 | "non-void station requires the prologue alloc" / "non-void station alloc must be registered" | `site.alloc != null` |
| pseudo-instruction 已登记 spill | "...pseudo-instruction...spill must be registered" | `spillIndexOf(...) != null` |
| site-less 臂 + 非 void ⇒ `z_ret_value` 存在 | "site-less arm requires the tail ret constant" | 与 `95e16238` 的 void 分支同款判定 |
| dup 非 void ⇒ result slot 存在 | "non-void dup requires the result slot" | 同上 |
| 关系子类型来源非空 | "no relational child-type source" | 已属门阶段（保持 ✓） |

不在 v1（属任务 ② / 计划层 ✓）：walker `!ok` 重跑类（“...walker re-run failed”）——它们靠“门已跑过同一
walker”保证 ✓；计划层落地后改为“计划里记录已验证”或 dry-run 验证 ✓。`verifyBody` / `assertLowered` 的
构造类检查已就位，保持 ✓。

**测试策略**（“自检要能真失败” ✓）：

1. 全量水位不变（verifier 在现有 423 + 37 + 31 + 156 上永不触发 ✓）；
2. 反例 ✓：`tests/void-result-arm-return.zig` 的 void 路必须**不**被拒（前件对 void 判“满足” ✓）；
3. 可失败证明 ✓：临时故障注入（scratch build 里对某条前件强制 false）⇒ 期望干净 NYI 诊断而非 panic ✓；
   跑完移除并记录命令 ✓。

**预算** ✓：~80–120 行（含清单注释 ✓）；验收链同 §1.11 ✓。

### 1.12.1 落地（2026-09-15）

**实现**：`plantPreconditionViolation`（`z_lower.zig:9335`）+ 在 `plantPrepare` 的
站点 alloc 合成循环之后调用（`:9565`）；三条检查：① 非 void 结果 ⇒ `result_arg`；
② `zspill_mark` 的 `site_idx` 合法且 pseudo-instruction 已登记 spill；③ 单 site-less 臂非 void ⇒ `z_ret_value`。

**落地中发现的两个设计修正**（设计稿 §1.12 未预见）：

1. **非 void 站并非都要求 alloc**：预驱动站（`station_idx < pre_station_count`）的孩子直接写
   帧槽，零 alloc——首版把前件写成“非 void 站 ⇒ alloc 非空”导致 **108 例误拒**（`reason=non-void
   station without the prologue alloc`）。修正后按 `pre_station_count` 豁免，与原 alloc 合成循环
   （`z_lower.zig:9554-9564`）的前件一致。
2. **检查点必须在 alloc 合成之后**：`site.alloc` 是 `plantPrepare` 中途赋值的（非 survey 只读产物），
   故 verifier 从函数开头移到 alloc 循环之后；`result_arg` / `zspill_marks` / `z_ret_value` 均已在
   `plantSurveyShape` 阶段定型，放到此处同样成立。

**验收** ✓：Debug **423/423** ✓、ReleaseFast **423/423** ✓、矩阵 **31/125/0** ✓、
reject **37/37**（gaps=0 ✓）、bug **30 reject + 1 预期 runfail** ✓、probe **1** ✓；全程 `crash=0` ✓。

**可失败证明** ✓：临时把 verifier 的末行 `return null` 改为 `return "fault-injection probe"`
⇒ `tests/catch-bound-then-return.zig` 从 PASS 转为 **干净 REJECT**（`TODO (LLVM): z_call pseudo-instruction reached
codegen`，非 panic）✓，`crash=0` ✓，debug log 出现 `comp plant bail ... site=precondition
reason=fault-injection probe` ✓；随后回退注入并重建，版本指纹回到 `47068785...`（与验收时同一指纹，
证明回退后源码/二进制一致）✓。

### 1.13 S1（计划层骨架）落地（2026-09-15）

**实现**（Part 19，文件末，97 行，预算 80–120 ✓）：`FlatPlan`（每个体一个入口标签；
每个挂起点 `z_yield`/`z_call` 一个续接标签；标签空间密集 `[0, label_count)`）+ `flatCfgPlanBuild`
（按 survey 的体 id 顺序扫成员）+ `flatCfgPlanAudit`（survey 未降级、标签计数自洽、每个挂起点落在
已登记体内、每个 `z_yield` 都有续接标签）+ 探针 `flatCfgSpikePlanProbe`；开关
`enable_flat_cfg_spike` 接在 `lowerCompPlant` 入口（`z_lower.zig:11437`）。

**测量**（开关开，行为中性，只打日志）：

| 语料 | 探针数 | audit 失败 | pass/reject |
|---|---|---|---|
| `tests/` | 200（全部 comp 函数） | **0** | 423/423 ✓ |
| 形状矩阵 | **156/156** | **0** | 31/125/0 = 基线 ✓ |

**结论** ✓：计划推导对**整个形状空间是完备且可靠的**——包括 84 个整族红格（`if-both-arms-return` /
`if-expr` / `loop-body` / `nested-if` / `switch-arms` / `block-break`）与 40 个类型缺口格。几何层的
输入（体 + 挂起点 + 标签）在**所有被门拒绝的形状**上都可构造 ✓ ⇒ **瓶颈在发射层（S2/S3），不在计划层** ✓。
与 S0 的结论（前导材料可共用、单函数方案被顺序纠缠证伪）拼成同一条：分层成立，缺的是
“计划 → 统一发射”这一步。

**下一步（S2）** ✓：扁平发射主循环（体顺序 → 标签 → 跳转降级），先以 `if-both-arms-return--u32`
（当前 survey 拒绝）为第一条绿格靶；度量照 §7。

**开关状态** ✓：本提交内 `enable_flat_cfg_spike = true`（spike 分支开发中，探针只打日志、不改变
准入与发射）；评估/收尾前必须置 false 并重跑验收链（置 false 后该 Part 属 comptime-dead，行为逐字节不变）。

### 1.14 S2 前置侦察（2026-09-15）

**首靶为何卡住**：`if-both-arms-return--u32` 在 survey 的 `no-ret` 门被拒（`z_lower.zig:8511`）——
survey 假定“函数尾部有一个顶层 `ret`”作为结果投递点；该形状的两个 `ret` 都在臂内，顶层没有。
`if-one-arm-store--u64` 则先在 `load-tail` 门被拒（`arm-count count=1`）。这两处正是“按形状/按位置”
的假定，计划发射器把它们换成“每个体的终止符就地处理”。

**S2 需要三件事**（工作量集中处）：

1. **每体终止符**：`ret`/`ret_safe` ⇒ 写结果指针 + `z_br(DONE)`（void 直接跳）；`cond_br` ⇒
   `z_condbr(cond, then体标签, else体标签)`；`br`/`break`/`continue` ⇒ `z_br(目标体标签)`。
2. **站切法**（复用 `compChildCall`，`z_lower.zig:3650`）：`[参数打包][child call(users + 3 hidden:
   task/result/null)][pc := z_labeladdr(resume_id)-z_labeladdr(0) 截 u32][z_br(EXIT)]`，随后
   `z_label(resume_id)` 续接；序列与 `plantFlatSegments`（`:10851`）/`plantFrontAssemble`（`:10104`）
   的现有站点发射同构，需抽公共 helper（设计 §3 已预见）。
3. **投递与跨站值**：投递臂（`child_r_ty == result_ty` 且臂直接 `return z_call`）把**函数结果指针**交给
   子任务（既有 `arm_site.delivers`/`carrier_result` 同款）；非投递的跨站使用者一律进帧槽（复用
   `ctx.spill_base` 与既有 spill 机制，保守版全槽化 ✓）。

**接线** ✓：门开时先试 `flatCfgEmitPlan`，返回 `false` 回落既有流水线 ⇒ 不支持形状零影响。
**首绿判据** ✓：矩阵 `if-both-arms-return--u32` 由 reject 转 PASS，且 423 与其余 155 格不变。

#### 1.14.1 标签 + 边数据落地（2026-09-15）

计划层漏掉的另一半是**跳转目标**：join 位置在父体**内部**（非体首），所以 `FlatPlan` 增补
`after_label`（每个容器指令一个 join 位置标签：`block`/`loop`/`cond_br`/`try*`/`switch_br`/
`loop_switch_br`/`dbg_inline_block`）与 `loop_body_of`（`repeat` 的回路目标 = loop 体）。`flatCfgPlanAudit`
相应增查：`br` 目标有 join 标签、`repeat` 目标有 loop 体、非 noreturn 子体（then/else/case/switch_else/try）
有 owner 的 join 标签。

**测量** ✓：`tests/` 200 探针 + 矩阵 **156/156** 探针，**audit 失败 0**（Debug 423/423、
矩阵 31/125/0 = 基线）⇒ 标签 + 边数据对整个形状空间完备。边检查非空跑：`block-break--*`（14 格，
含 `br`）与 `loop-body--*`（14 格，含 `repeat`）均在探针覆盖内且通过。Part 19 现 ~160 行。

#### 1.15 S2 发射器配方（2026-09-15 侦察定稿）

计划层已完备（体 + 容器 join + 挂起点 + 全部边，§1.14.1）。剩下的发射器本体照下面的配方逐条落地；所有行号是
侦察时的锚点，供比对而非硬编码。

**标签 id 空间**：`0` = 主体入口（同时是 pc 基址 `z_labeladdr(0)`）；`1..N` = 挂起点（每站一个续接标签，
即 `plan.cont_label`）；`N+1` = EXIT，`N+2` = DONE（沿用叶子/comp 的 id 约定 `[2 652,2653]`）；体标签 / join
标签用 plan 已分配的空闲 id。`dispatch_ids = [0] ++ cont_labels`（pc 只可能是 0 或续接 id，EXIT/DONE 不是
pc 目标）。**所有进入 `dispatch_ids`/`z_br`/`z_condbr` 的 id 必须各有一个 `z_label` 发射**（`zGetLabelBlock`
只认已发射标签）。

**帧**（`FrameLayout` S0 角色 API）：`pc` → 用户参数（`appendParam`）→ `child(max_child_ty)`
（`appendChild`）→ carriers `{frame,task,result}`（`appendCarriers`，三个 `*anyopaque`/`?*anyopaque` 槽）
→ spill 槽（`appendSpillLike`）。非 void 站的子结果走 prologue `alloc`（`appendInstIndex(.alloc,
*child_r_ty)`），不占专用槽。建好后 `zcu.frame_ty_of.put` 对 `func_index` 与 `owner_nav` 各注册一份
（与 `plantPrepare:10380` 同规）。

**前导**（照 `plantPrepare:9506` 顺序）：(1) passthrough（`arg`/`dbg*`/`save_err_return_trace_index`）先入
`z_main`；(2) `emitFrameAccess` → `{casted, pc_ptr, base}`，`z_main += {casted, base}`（pc_ptr 只在非 arm
形状入体）；(3) 非 void R：`emitResultPointer` → `z_main += insts`；(4) 非 void 站的 prologue alloc：每站
`appendInstIndex(.alloc, *child_r_ty)` 写入 `site.alloc`，`z_main += alloc`；(5) `plantPreconditionViolation`
自检（站切法前提，须在 alloc 合成之后）；(6) 参数改写：每用户 `.arg` → `emitParamLoad` + `RefWalker.replace`；
(7) 派发：`emitEntryDispatch(writer, pc_ptr, base, u32_ref, usize_ref, dispatch_ids)` → `z_main += insts`，
随后 `z_label(0)`。

**体/区发射**：按 plan 体序；每体在 `plan.body_label[b]` 放 `z_label`；成员顺序发射，遇容器处按
`plan.after_label[c]` 切区。终结子：`.br`→`z_br(after_label[br.block_inst])`；`.repeat`→
`z_br(body_label[loop_body_of[repeat.loop_inst]])`；`.cond_br`→`z_condbr(cond, body_label[then],
body_label[else])`；`.ret`/`.ret_safe`→（非 void）`load result_ptr` + `store` + `z_br(DONE)`。容器体自身不在父体
发射（其内容在它自己的体里；`block`/`loop`/`switch_br`/`try` 指令本身不产生代码）。

**站切法**（照 `plantFlatSegments:10797-10880` 的 R 头 / R 尾，逐条同序）：

- **R 头**：`z_label(cont)`；`frame = bitcast(frame_ptr)`；`base = z_labeladdr(0)`；跨 suspend 的 spill 参数从
  `spillSlot(spill_base, idx)` 载回并 `RefWalker.replace`；`child_ptr = fieldptr(frame, child_slot)`；
  `child_typed = bitcast(*max_child_ty)`；`child_any = bitcast(anyopaque_ptr)`；每个参数从
  `fieldptr(child_typed, 1+pos)` 载回、替换入 `call_args`；非 void：`result_any = bitcast(anyopaque_ptr,
  site.alloc)` / `result_opt = wrap_optional`，否则 `null_opt`；`call = compChildCall(callee, call_args,
  task_arg, child_any, result_opt)`；`cmp = cmp_eq(call, yielded)`。
- **R 尾**：`resume_addr = z_labeladdr(cont)`；`pc_offset = sub(resume_addr, base)`；`trunc u32`；
  `pc_field = fieldptr(frame, pc)`；`store`；非 void 且该站结果有 spill：`load site.alloc` + `store spillSlot`；
  `z_condbr(cmp, EXIT, next)`，`next` = 本体的 ret 处理区标签（本站直接返回则 = 该体的 ret 区）。
- **投递**（`arm_site.delivers`）：函数结果指针直接交给子任务，R 尾不载结果、臂体不 store（子任务写结果位置）。

**接线（事务化）**：`lowerCompPlant` 顶部 `if (enable_flat_cfg_spike) { try flatCfgSpikePlanProbe(...);
var snap = try ZSnapshot.capture(sema); defer snap.release(sema); if (try flatCfgEmitPlan(pt, func_index,
sema)) return true; snap.restore(sema); dropFrameKeys(pt, func_index); }`，再入既有流水线；失败必须完全回退
（未支持形状零影响）。

**首版范围**（保证可绿）：仅 `cond_br`(then/else) + 每臂一投递站 + 每臂 `ret <pseudo-instruction>`；无 loop/switch/try、
无跨 suspend 值（无 spill）、无 cancel；R 非 void 或 void。其余形状 `return false`。

**待侦察的未知**（写代码时验证）：`zGetLabelBlock` 对标签发射先后是否有约束；无 cancel 时 EXIT/DONE 尾
（`plantDoneSegmentGuard`）是否必需；`max_child_ty` 的 union 槽共享规则（"slots take max sizing"）在单站时
是否退化为站点自身类型。

#### 1.16 S2 首绿落地（2026-09-15）

发射器本体第一片落地（`z_lower.zig` Part 19，~360 行）：`flatCfgEmitPlan` 按 plan 体序铺发射
（体标签 / 续接标签 / join 标签全由计划给出）。范围 = 主体尾 `cond_br` + 双臂各"投递站 + `ret <pseudo-instruction>`"；
其余形状在**零变更**下回落既有流水线（事务化 snapshot/restore + `dropFrameKeys`）。站切法 = 首次进入（体首）
重置子 pc + 写子帧参数，续接点（`cont_label`）重建子帧指针后投递调用；pc 存续接偏移，`cmp` 分叉
EXIT/DONE。因为结果直接交给子任务（投递），R 尾不需要回填结果。

**测量** ✓：

- 首靶 `if-both-arms-return--u32` 由 reject 转 PASS（`flat cfg emit`）；
- `tests/` **423/423** Debug + ReleaseFast，crash=0；
- 矩阵 **pass 31→40**（`if-both-arms-return` 族 14 格中 9 绿、5 仍红 = 类型缺口），reject 116，crash=0，
  其余族不变；
- `tests-reject/` 37/37（annotation 38/38 matched，guard coverage gaps=0）；`tests-bug/` 31（30 reject +
  1 runfail）；`tests-probe/` 1。

**侦察时验证的未知**：EXIT/DONE 双尾在无 cancel 时足够（`plantDoneSegmentGuard` 不需）；`max_child_ty` 单站
时退化为站点自身类型，无需 union 槽共享。

**新发现（供后续切片）**：臂体含 dbg 装饰（非恰好 `[z_call, ret]`），范围门必须按 `isDbgDecoration` 过滤；
`RefWalker.visit` 对 `z_label`/`z_indirectbr` 返回 `ok=false`，所以参数重写必须排在派发合成**之前**
（§1.11b 的 S0 发现再次命中）。

**下一步**：按度量铺下一个族（`block-break` / `if-expr` / `loop-body` / `nested-if` / `switch-arms`），
或先补同族的类型缺口（5 格）。

#### 1.17 S2 通用递归发射器落地（2026-09-15）

切片式发射器被**递归计划驱动发射器**取代（`FlatCfgEmitter`，~200 行 + 函数改写）。一条走查覆盖计划能
描述的全部体结构：

| AIR | 发射 |
|---|---|
| `block` | 内联展开体，交界处落 `z_label(after_label)` |
| `cond_br` | `z_condbr` 分叉到两臂体；两臂落空续接本体的 join |
| `br` | 非 void 操作数写共享结果位，`z_br(after_label[目标])` |
| `ret` / `ret_safe` | 非 void（且非投递）写共享结果位，`z_br(DONE)` |
| `z_call` | 站切；完成后落**体内新标签**（非 DONE），再继续余下成员 |

值路径仍走**单一共享结果位置**：投递站经子调用直接写函数结果，常量臂 `store` 到该位，所以"被函数返回
消费的值 `block`"不需要第二个槽。站从"体首"进化为"体内任意位置"：续接标签仍是 pc 动态目标，但调用完成边
落在一个新的体内标签，而不是 DONE。

**测量** ✓：矩阵 **pass 31→67**（`if-both-arms-return` 9、`if-expr` 10、`block-break` 9、`nested-if` 9），
reject 89，crash=0；`tests/` 423/423 Debug+ReleaseFast；reject 37/37；bug 31；probe 1。首片族被
通用发射器完全吞并。

**调试中确认的约束**（写在这里供后续切片避开）：

1. `surveyBodyMembers().get()` 是 `air_extra` 上的切片；发射会 append 并可能重分配，必须先拷进自有缓冲。
2. `.arg` 指令是参数的**定义**，必须在帧访问之前落地（否则 `zassert: dangling operand ref`）。
3. 结果 `block` 的结果与投递站同属共享结果位，`br`/`ret` 的操作数检查必须把二者都算作"已投递"。
4. `z_condbr` 之后不能再落指令（无活跃 BB）；站切完成边必须先落到新标签。

**仍拒**：`loop-body`（回边 + 可变局部 store/load）、`switch-arms`（N 臂 + 跳转表）、
类型缺口（子侧 leaf 不覆盖的 5 格）、void 结果、错误联合容器（7 体）。

#### 1.18 值模型：`switch_br` + 每值块独立槽（2026-09-15）

**`switch_br` 降层**：cases 变成比较链——逐个 case 值 `cmp_eq`，未命中落下一个 case，最后落 else 臂；
臂体在链后铺。case 计划在发射前一次性收集（发射会移动 `air_extra` 的借用切片）。

**每值块独立槽**：此前"值 `block` 的结果即函数结果位"只在块类型恰好等于函数结果类型时成立；
`switch-arms--u64`（switch 操作数 u32、结果 u64）暴露了这个巧合。现在：

- 每个非 void `block` 在帧的 var 组占一个自有槽（`appendVar`，排在 child 槽之前）；
- 每个站的**单一消费者**决定投递目标：`ret` 消费 → 函数结果位；`br(B, pseudo-instruction)` 消费 → B 的槽；
  其它消费者 → 拒；
- `ret(block B)` → `load slot(B)` + `store result`（拷贝出）；
- `switch_br` 操作数为块结果 → `load slot(B)`；`br(B, 常量)` → `store slot(B)`。

**测量** ✓：矩阵 **pass 68→76**（`switch-arms` 由 1→9，与其余族同为 9–10 绿），reject 80，crash=0；
`tests/` 423/423 Debug+ReleaseFast；reject 37/37；bug 31；probe 1。

**剩余拒**：`loop-body`（14，回边 + 可变局部 `store`/`load`：站值被 `store` 消费，需要 load-remat）；
各族 4–5 格类型缺口（子侧 leaf 不覆盖非标量挂起结果、错误联合 7 体、void 结果）。

---

## 2. 设计（S1′ 阶段的发射器；其前置 S0 见 §1.6）

### 2.1 扁平化（新代码，`Part 19 (spike)`）

1. **给每个被遍历的体分配一个标签** `body_label[body_id]`（`main` 体 = 入口 ✓）；为每个站 `z_yield`/`z_call`
   分配一个**续接标签** `cont_label[inst]` ✓。
2. **体的发射顺序**：按 `CfgSurvey.bodies` 的深度优先顺序（Sema 的 AIR 顺序即发射顺序 ✓）逐个发射，
   体与体之间用标签分隔 ✓（因为 AIR 里 `block`/`loop` 的成员在 Sema 期就是**连续**的 ✓）。
3. **结构化 → 扁平**（每个体的终止/跳转）：
   - `br`/`break`/`continue`/loop `repeat` ⇒ `z_br(<目标标签>)`（目标 = 目标体的标签或其后继 ✓）；
   - `cond_br` ⇒ `z_condbr(cond, <then 体标签>, <else 体标签/跳过>)` ✓；
   - `switch_br` ⇒ 逐 case `z_condbr(比较, <case 体标签>, <下一个判断>)` ✓（或复用已有 helper ✓）；
   - `ret`/`ret_safe`/`unreach`/`trap` ⇒ 尾段（见 §2.3）✓。
4. **体结束的落点**：体自然结束后落到"该体的后继标签"✓（对 `then_body`/`else_body` ⇒ **join 标签** ✓；
   对 `loop_body` ⇒ 回边或循环出口 ✓；对 `block_body` ⇒ break 目标 ✓）——即"续接点"是**数据**而非类别 ✓。

### 2.2 站（`z_call`）的统一切法

对每个站，在**所属体的发射流**里就地切开（与 `plantFlatSegments` 同构 ✓，但**不再看容器形状** ✓）：

```
<站前指令：实参构造>
[参数打包][child call（写结果指针/参数）][pc := resume_id][z_br(EXIT)]     // S 段：切出去
cont_label:                                                              // R 段：跳回
<站后指令……继续本体剩余成员>
```

* **值跨站**：一律"按活跃/按需"进帧槽 —— 复用既有 spill 机制与 `ctx.spill_base` 位置算术 ✓；
  本轮先做**保守版**（凡跨站使用者都建槽 ✓），阶段 2 再谈省略层 ✓（研究 §6 阶段 2 ✓）。
* **resume id**：沿用 `dispatch_ids` 与既有的 `z_indirectbr` 入口派发 ✓（轴 B 不动 ✓；
  "有界索引 + switch"是**正交**改进，不在本 spike 内 ✗）。

### 2.3 尾与出口（复用既有 guard/收敛）

* `ret`/`ret_safe` 带值 ⇒ 把值写入结果指针（`ctx.carrier_result` 链 ✓）后 `z_br(DONE)` ✓；
  无值（void）⇒ 直接 `z_br(DONE)` ✓（**F1 的教训：void 不做"投递常量"** ✓）。
* `JOIN`/`SINK` 的语义（join = 各臂收敛后继续 ✓，sink = 结束 ✓）⇒ 本 spike 里退化为**标签** ✓：
  join 标签 = 容器体结束后的第一个指令所在标签 ✓。

### 2.4 与绿路径的隔离

* 全部新增代码放 **Part 19**，函数名统一带 `flatCfgSpike` 前缀 ✓；**不修改**任何既有准入谓词/发射器 ✓；
* 在 `lowerCompPlant` 的 `plantPrepare` 之后插入 **6 行**开关分派 ✓（spike 关闭时行为逐字节不变 ✓）；
* 若 spike 对某形状返回 `false`（不支持），**回落到既有流水线** ✓ ⇒ 关闭时零影响、开启时按格翻绿 ✓。

---

## 3. 子任务与工作量（MOE＝工程量粗略估计）

| # | 子任务 | 估计 | 备注 |
|---|---|---|---|
| S1 | 体标签 + 续接标签分配（`CfgSurvey` 之上） | ~80–120 行 | 纯数据，无发射 |
| S2 | 扁平发射主循环（体顺序、标签、跳转降级） | ~150–250 行 | 与 `plantFlatSegments` 大量重叠 ⇒ 需抽公共 helper |
| S3 | 站切法 + 值跨站槽化（复用 spill） | ~100–200 行 | 保守版：全槽化 |
| S4 | 尾/出口/守卫接线 + 开关 | ~50–100 行 | 复用既有 guard |
| — | **合计** | **~400–700 行** | 与审查估的 400–700 一致 ✓（>500 即触发放弃判据 ⚠️） |

---

## 4. 风险与对策

| 风险 | 对策 |
|---|---|
| **发射端 join 不变量**（臂尾 `store + z_br` 必须汇入 join 块，否则 LLVM `Invalid instruction with no BB`） | spike 里"每个体都有后继标签"天然满足 ✓；先在 if 族验证 ✓ |
| `plantPrepare` 的形状假设（它可能按形状预铺了前导/槽） | 若 `plantPrepare` 已经形状特化 ⇒ 把它的**布局部分**单独抽出复用，特化部分留给旧路 ✓（这可能就是 spike 的主要发现之一 ✓） |
| resume id 表偏宽（含非纯动态 id） | 不影响正确性 ✓（只影响优化与可校验性 ✓），本 spike 不动 ✓ |
| 绿用例质量回退（帧变大） | 用 `metrics.tsv` 对比（研究 §6 阶段 2 就是"省略层"✓）✓ |
| 48 小时规则失效（spike 代码混入主线） | 分支隔离 + 关闭开关时零 diff ✓ |

---

## 5. 执行顺序（已按 §1.5 的发现重排：**先抽层，后写发射器**）

1. **S0（第一步，低风险、无论成败都有价值）**：在 `plantPrepare` 里把**帧类型构造 / 前导发射 / 入口分派**
   按“输入 = 参数集 + 槽集 + 结果类型”抽成**形状无关**的纯函数 ✗ 不改任何形状判定 ✗；
   旧路先改走新函数 ⇒ **验收 = 旧路全量 423/423 双模式仍绿** ✓（这是无风险的增量化重构 ✓）。
   产出：**可抽性的真实数量级**（抽不到 ⇒ 统一发射器成本上修，直接触发 D9 §5 放弃判据 ⚠️）。
2. **S1′**（仅当 S0 成功）：统一发射器的真正部分 —— 体标签/续接标签 + 跳转降级 + 站切法 ✓，
   复用 S0 抽出的层 ⇒ 先跑 `tail-return`（14 格自检 ✓）→ `if-one-arm-return`（14 格 ✓）→
   `if-both-arms-store` / `if-one-arm-store*` / `if-both-arms-return` / `if-expr` ✓。
3. 每步跑：矩阵对应格 + 全量 423 例（开关开/关各一次 ✓）。
4. 汇总：**绿格数 / 帧字节与指令对比 / 可删旧形状行数 / 抽层行数** ⇒ 拍板（研究 §6 阶段 1 去留 ✓）。

---

## 6. 若不通过（放弃判据触发）

转做**维度级机制**（不依赖全面重构 ✓，仍可翻绿大批格）：
1. **类型维度统一**（矩阵 F2/F5）：交付一律按尺寸走帧槽、void 直接跳过 ⇒ 预期一次性翻绿 error-union / void 两列 ✓；
2. **发射端 verifier**：把"门/发射不一致 ⇒ ICE"（F1 教训）变成编译期明确诊断 ✓；
3. **矩阵驱动的逐族收敛**：仍按形状补，但每族**先量出该族在类型轴上的格数**再动手 ✓（避免"补一例坏三例"）。

---

## 7. 接力卡（2026-09-15 上午增量 3 完成；下次接手从这里开始 ✓）

* **分支** ✓：`wip-flat-cfg-spike` = `53788b2c`（增量 3 两个提交 ✓ + 本文件 ✓）；`master` = 同步本文件的
  文档提交（S0 代码只在 spike 分支 ✓）。
  * 本分支**只放 throwaway 代码** ✓；**文档归 master** ✓ ⇒ 本文件的新增段需 cherry-pick 回 master ✓。
* **现状** ✓：S0 **增量 1–3 已完成并验收** ✓：`FrameLayout` 三处构造收敛（§1.9 ✓）＋ 角色访问器
  收敛槽位算术（§1.11a ✓）＋ 前导材料四函数共用（§1.11b ✓）；全量 423 双模式 + 矩阵 31/125/0 + reject + bug
  与水位一致 ✓。
* **S0 可抽性结论** ✓（§1.11 ✓）：前导**材料**形状无关、可共用 ✓；“**一条前导 + 三个开关**”不成立 ✗ ——
  参数重写 walker 必须在合成顺序中间运行（未知 tag 返回 `ok=false`，`z_indirectbr` 会触发 `gateFail`）✓。
* **下一步（D9 已裁 2026-09-15：取两段式统一发射器）**：
  1. **①发射端 verifier 先行** ✓ —— **已完成 2026-09-15**，落地 + 验收 + 可失败证明见 §1.12.1 ✓；
     设计 + 前件清单见 §1.12 ✓；
  2. **②if 族垂直切片**（进行中）✓：**S1 计划层骨架已完成 2026-09-15**（§1.13：97 行，`tests/` 200 探针
     + 矩阵 156/156，audit 失败 0 ⇒ 瓶颈在发射层）；**S2 侦察已完成**（§1.14：`no-ret` 门 `:8511`、
     站切法序列 `:10851`/`:10104`、`compChildCall` `:3650`）；下一步 = S2 发射主循环，首靶
     `if-both-arms-return--u32` ✓；验收面 = 矩阵 if 族 56 格 + 手写 423 例不回退 ✓；
     度量 = 绿格数 / `metrics.tsv`（帧字节、actor 指令数）✓ / 可删旧形状行数 ✓；
  3. **③按度量决定**是否铺到 loop / switch / nested ✓（预算 ~400–700 行 ✓）。
* **放弃判据**（转 §6 维度级机制 ✓）：计划层在发出**第一条绿格**之前超 ~250 行 ✗，或识别器行数不降反升 ✗。
* **红格构成**（2026-09-15 复核 ✓）：125 reject 中 **84** 为整族未准入（`block-break` /
  `if-both-arms-return` / `if-expr` / `loop-body` / `nested-if` / `switch-arms` 各 14）✗ ⇒ 类型维度翻不动；
  已准入形状内的类型缺口 ~40 格✓。
* **每步验收链** ✓：`ast-check` → `build.sh` → Debug 423 → ReleaseFast 423 → 矩阵 →（必要时）reject ✓；
  **行为等价是唯一判据** ✓（范围纪律见 unified 文档 §0.1 ✓）。
* **环境 / 陷阱** ✓：`./work/build.sh`（≈4 min ✓）、`./zig ast-check work/zig-src/src/z_lower.zig` ✓、
  `./work/run-tests.sh`（`ZIG_CO_ZFLAGS=-OReleaseFast` 切模式 ✓）、`./work/run-reject.sh` ✓、
  矩阵 `python3 work/tools/gen-shape-matrix.py gen|run|report|metrics` ✓（语料 `tests-gen/` 已 gitignore ✓）；
  **注意** ✓：spike 分支的 build 会覆盖 `build/stage3/bin/zig`（当前含 spike 改动 ✓）
  ⇒ 若要回 master 做事，**先回 master 重新 build** ✓。

* **接力卡更新（2026-09-15 下午）** ✓：S2 计划层**收尾** —— §1.14.1 边解析落地（`after_label` /
  `loop_body_of` + 边审计，`tests/` 200 探针 + 矩阵 156/156，audit 失败 0），提交 `b19dfba4`
  （spike）/ `29aca20b`（master 文档）。剩余工作 = **S2 发射器本体**，精确配方见 **§1.15**（帧 / 前导 /
  标签 id 空间 / 站切法 R 头 R 尾 / 事务化接线 / 首版范围）。下一步照 §1.15 写 `flatCfgEmitPlan`，
  首靶 `if-both-arms-return--u32`，验收链同上。

* **接力卡更新（2026-09-15 下午·二）** ✓：**S2 首绿落地** —— `flatCfgEmitPlan`（Part 19，~360 行）
  按 plan 体序铺发射，首靶 `if-both-arms-return--u32` 由 reject 转 PASS；`tests/` 423/423 Debug +
  ReleaseFast、形状矩阵 **pass 31→40**、reject 116、crash=0；reject 37/37、bug 31、probe 1 不变。
  详细见 **§1.16**。提交 `a567ee12`（spike 代码）。下一步 = 下一个族或同族类型缺口。

* **接力卡更新（2026-09-15 下午·三）** ✓：**S2 通用递归发射器** —— 切片式发射器被 `FlatCfgEmitter`
  取代（`block` 内联 / `cond_br` 分支 / `br`·`ret` 共享结果位 / 站切完成边落体内新标签）；形状矩阵
  **pass 31→67**（`if-both-arms-return`、`if-expr`、`block-break`、`nested-if` 均 9–10 绿）、reject 89、
  crash=0；423/423、reject 37/37、bug 31、probe 1 不变。详细见 **§1.17**。提交 `3619d8fe`。
  下一步 = `loop-body`（回边）与 `switch-arms`（N 臂），或子侧类型缺口。

* **接力卡更新（2026-09-15 下午·四）** ✓：**`switch_br` + 每值块独立槽** —— switch 降为比较链；每个非
  void `block` 自有帧槽，站的单一消费者决定投递目标（`ret`→结果位，`br(B,·)`→B 槽）。形状矩阵
  **pass 68→76**（`switch-arms` 1→9，与其余族对齐）、reject 80、crash=0；423/423、reject 37/37、
  bug 31、probe 1 不变。详细见 **§1.18**。提交 `bd22ac63`。下一步 = `loop-body`（唯一整族，14 格）。
