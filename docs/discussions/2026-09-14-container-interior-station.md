# 容器内站位（D 本体）设计草案

日期：2026-09-14（傍晚）。状态：**草案，未施工，待拍板**。
范围：`tests-bug/` 中"站位于容器臂/环体内部"的 17 例（`--debug-log z_lower` 实测坐标见 §1）。
关联：本文继承并更新 `2026-09-13-container-admission-frontier.md`（§5.5b/§5.7/§5.8/§5.9）的结论；
后续施工的每一步都要落会话记录。

---

## 1. 在账坐标（2026-09-14 实测，纯派生准入切片之后）

`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-bug.sh`（30 例）逐例"最后一条 `comp survey scan`"：

| 族 | 例（本族计） | 末条扫描 | 说明 |
|---|---|---|---|
| if / 条件位 | `branch-promote-both`(cond_br)、`branch-promote-else-yield`(ret_safe)、`opt-if-capture-orelse`(block)、`zcall-as-if-cond`(cond_br)、`net-retry`(block)、`block-mixed-suspends`(block)、`block-multi-zcall-result`(block)、`slice-fill-cross-suspend`(block)、`string-slice-cross`(block)、`stress-mix-everything`(block)、`zfn-print-multi`(block) | `block`/`cond_br`/`ret_safe` | 站（或站后的尾码）落在 `if` 容器臂内 |
| 环内站 | `cancel-in-loop`(ret_safe)、`control-while-opt-iter`(block)、`control-loop-continue-label`(block)、`multi-task-loop-zcall`(block)、`zcall-in-loop`(block)、`control-for-array-suspend`(block)、`stress-loop-zcall`(block)、`arraylist-local-cross`(block) | `block`/`ret_safe` | 站位于 `loop` 体内 |
| switch 臂 | `zcall-switch-promote`(switch_br)、`taggedunion-local-cross`(switch_br)、`zcall-switch-enum-payload`(block) | `switch_br`/`block` | N 臂容器 + 臂内站 |
| 嵌套容器（臂内的块值/块容器） | `labeled-block-break-zcall`(block)、`stress-bigframe-manylocals`(block) | `block` | 臂内/体内再嵌一层纯容器 |
| 非本范围 | `catch-errswitch-cross`(ret_safe)、`fmt-allocprint-cross`(block) | — | catch fallback 形状（§12.2/探针） |
| 非形状 | `vector-shuffle-splat`、`nested-spawn-two-level`、`zfn-loop-spawn-pool`、`cancel-defer-unwind` | — | leaf z_yield / spawn 语义 / 运行时缺陷 |

三族的共同点只有一句：**站的恢复路必须能回到容器内部**。其余（臂数、子值形状、臂尾码、嵌套）都是变体。

---

## 2. 现状机制盘点（已核实）

现有 `PlantSurvey` 是一个**形状动物园**：`sites`+`segments`+`pre_code`（线性段流）、`arm_sites`（臂内站）、
`loop_site`、`switch_site`、`catch_joins`、`nested_exits`、`ret_dispatch`、`early_rets`、`pure_containers`、
`straight_allocs`。每加一个形状族就加一套识别器 + 一个门豁免点集合（§12.1 已实测：同一个源码形式
`z_call f() catch X`，X 换成常量/if/switch，Sema 给出的容器布局就换一次，于是"补形状"变成逐例定制）。

已可用的两种"站+容器"发射模型：

1. **臂模型**（`arm_sites`，2026-09-13 起，`branch-promote-if-else` 已转正）
   - 准入（`z_lower.zig:7875-7935`）：臂内 pseudo-instruction 位置固定、pseudo-instruction 后只许 `store` 进投递槽 / `br`，
     **非 void 子值必须投递**且 `child_r_ty == result_ty`；站的实参必须是 `.arg`/常量。
   - 组装（`plantFrontAssemble`）：**二臂 cond 专用** —— `segment_buffers: [2]`、
     `z_then_section_id`/`z_else_section_id`、`rs_jump = appendZCondBr(...)`；**没有 `appendZSwitchBr`** ✗。
   - 形状耦合：`has_join_station` = `arm_sites.len==2 && sites>0 && pre_station_count==0`（`:8234`）；
     `has_sink_station` = `arm_sites.len==2 && pre_station_count==1 && sites.len==1`（`:8237`）——
     二臂、站数、站位置被硬编码进形状判定。
2. **线性段流**（`sites`/`segments`）：每站一个 S/R 段（S = 首进入 setup+call，R = 恢复路），
   段成员按序发射；容器只要**能整块随流**（catch-join / nested-exit / ret-dispatch / 纯流容器）就走这条。
   - 该模型的硬边界：容器一旦**内含站**，恢复路要跳进容器内部，而段流没有"容器内部"这个概念 ✗
     （`catch-join` 之所以能做，是因为它把站**提**到容器外，只让值选择留在容器里）。

环机制（`loop_site`）明确排除站（`:7946` "pseudo-instructions live in arms, never enter sites"）；switch 机制
（`lowerCompSwitch`）保留原生 `switch_br` 并把臂段就地拼进各臂 —— 是唯一已有"N 臂 + 原生结构"的发射器。

---

## 3. 设计选项

### 选项 A：把容器**静态化**成段（扩臂模型）

识别"站位于容器臂内"→ 放弃原生容器，改为合成静态分派：`z_condbr(cond, arm_then_id, arm_else_id)`
（N 臂 = 在 tag/index 上做 `z_indirectbr` 或 `z_condbr` 链），每个臂成为独立段，臂内站的 S/R 段挂在
该臂段里，臂尾码（store/尾调用/phi 交付）按臂发射。

- 优点：完全复用已验证的二臂组装 + 每站 S/R 段 + "值走 frame 槽"的既有结论；
  switch 也有现成参照（`lowerCompSwitch`）。
- 代价：需要泛化四处硬编码（臂数、单臂站、非 void 子值、臂尾码）并新增 N 臂分派器；
  容器是**值**容器时，join 值必须物化到槽（现有 `delivery_slot`/load-tail 已是这个套路）。
- 风险：一条 `z_indirectbr`/`z_condbr` 链对 N 臂是 O(N) 段，帧与 dispatch 表会变大（可接受，先测）。

### 选项 B：保留原生容器 + **臂内续接标签**

容器照原样发射（保住其它臂、phi join、原生 `switch_br`）；把臂内站的**调用**提到全局 S/R 段
（与所有其它站一致），臂内在原调用位置放 `z_label(cont_id)`，续接点从 frame 槽取子结果；
S 段（首进入）与 R 段（恢复）末尾都 `z_br(cont_id)` 回到臂内续接点，之后臂内尾码照原样继续。

- 优点：不动容器的原生结构 → switch/嵌套/phi 都不需要重写；`z_label`/`z_br` 是既有原语
  （catch-join 的 arg 前缀提升、ret-dispatch 的 join 块都是同一族用法）。
- 代价：需要"段流成员表里出现容器内部标签"这一新概念（识别器要能定位臂内调用点并登记续接标签）；
  环体需要用同样的机制（环内也放 `z_label`，环的 `repeat` 边不动）。
- 风险：`z_label` 落在容器体内部后，**容器体的其它成员仍在原容器内发射**，
  于是"段成员"与"容器内部成员"两套顺序必须严格一致（否则 use-before-def）；
  这与 §11 的教训同类：**先验证发射形状能降，再写准入**。

### 选项 C：CFG 级续接重设计（XL，不建议）

把段流升级为通用 CFG 续接（每站记录续接点，图状发射）。收益最大但会重写整个段流/臂/环三套发射器，
且与现有 417 例双模式绿水的验证面重合度过大。**不建议**，除非 A/B 均撞死。

**推荐**：**A 用于 if / switch（有限臂集合），B 用于 loop（环无法静态化）**。两者共享同一件东西——
"每站一个 S/R 段 + 一个续接点"，差别只在续接点的落法（A = 合成段入口；B = 容器内 `z_label`）。

---

## 4. 切片顺序（每片独立验证、独立转正）

| 片 | 内容 | 预期收口 | 代价 |
|---|---|---|---|
| **C1** | 扩臂模型：**单臂站**（另一臂无站）+ 臂内 `store` 后置码 + 每臂投递（join 变体）；解除"二臂"硬编码 | `branch-promote-both`、`branch-promote-else-yield`、`opt-if-capture-orelse`、`zcall-as-if-cond`（4） | M |
| **C2** | 同一模型的**非 void 子值 + 站后尾码**（局部槽在臂内，尾站读它） | `net-retry`、`block-mixed-suspends`、`block-multi-zcall-result`、`slice-fill-cross-suspend`、`string-slice-cross`、`zfn-print-multi`、`stress-mix-everything`（7 中视形状可达者） | M–L |
| **C3** | N 臂容器（switch）：`appendZSwitchBr` 或 index 分派 + 臂段就地拼（参照 `lowerCompSwitch`） | `zcall-switch-promote`、`zcall-switch-enum-payload`、`taggedunion-local-cross`（3） | L |
| **C4** | 选项 B：环内续接标签（站位于 `loop` 体内，`repeat` 边不动） | `cancel-in-loop`、`control-while-opt-iter`、`control-loop-continue-label`、`multi-task-loop-zcall`、`zcall-in-loop`、`control-for-array-suspend`、`stress-loop-zcall`、`arraylist-local-cross`（8） | XL |
| **C5** | 嵌套容器（臂内再嵌纯容器/块值 join） | `labeled-block-break-zcall`、`stress-bigframe-manylocals`（2） | L |

**每片的施工纪律（写进会话记录）**：

1. **先验证发射端形状**：先用探针/最小复现确认目标形状的发射能降（LLVM 收），**再**写准入识别器。
   （§11 的返工就是反例：survey 侧 300 行一次通过，发射假设错了白搭；`pureFlowBodyOk` 那次也是
   因为目标例未转绿才回退。）
2. **每片只动一个硬编码点**：不把"顺手也放开另一道门"混进来（A 切片里 `pureFlowBodyOk` 的回退即此纪律）。
3. **收口判据**：目标例双模式 PASS + `tests-reject/` 37/37 `gaps=0` + `tests/` 全量不破。
4. **无测试收益不下放**：识别器/豁免写好了但目标例仍不绿 → 回退，或明确标注为下一片的前置。

---

## 5. 待拍板的问题

1. 是否接受 **A+B 分工**（if/switch 静态化、loop 续接标签）？还是先只做 C1（4 例）看代价？
2. C1 的"单臂站"语义确认：另一臂无站时，该臂直接投递（常量或尾部值），与已转正的
   `zcall-in-if-return`/`branch-promote-if-else` 的臂交付保持同一套路径 —— 是否作为 C1 的验收面？
3. 是否同意把 `PlantSurvey` 的"形状动物园"治理列为独立技术债项（每个形状族一个识别器 +
   一套豁免点是当前 bug 修复成本的主要来源；治本应是把"段流成员"统一成"续接点图"= 选项 C 的小步版），
   但**排在 C4 之后**、不阻塞功能收口？
