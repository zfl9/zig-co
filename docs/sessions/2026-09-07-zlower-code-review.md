# z_lower.zig 代码量 Review（2026-09-07）

> 触发：`work/zig-src/src/z_lower.zig` 达 5846 行超预期，review 是否为设计/实现问题。
> 基线：HEAD `9ea9d6d8`，矩阵 83 PASS / 34 REJECT / 0 crash（total 117）。
> 结论一句话：**~60% 真实编译器复杂度 + ~30% 双实现过渡债 + ~10% 单函数可读性债**；
> 设计无根本问题，实现收口后净复杂度预计 3500~4000 行，且完全集中在单文件，port 友好。

## 1. 真实复杂度（正当的 ~3500 行基础）

z_lower 承担等价于一个小型 `CoroSplit` 的完整 lowering，六块不可省：

1. **CFG survey**（`CfgSurvey:4844`）：递归体树遍历，识别挂起点（z_yield/z_call）、
   body 归属、段号——必须知道哪些 def→use 跨挂起才能定 spill。
2. **AIR 改写 × 4 域**：leaf（chunk 切分/spill/帧槽，`lowerLeaf:436` 1130 行）、
   compositor（子帧/重驱/多站点，`lowerCompPlant1b1:2219` 1765 行）、
   drive（resume/cancel 合成，`driveActorInner:5177` 240 行）、
   spawn（alloc size 回写 + entry store，`expandSpawnOne:5545` 394 行）。
3. **Liveness/Verify 数学约束**（见 `2026-09-07-zpass-liveness-laws.md`）：else 臂空集
   起步、死亡最后应用、mirror 不对称——"死值不能跨臂/空续行/镜像死亡"每处都要显式
   处理，不是自找。
4. **fail-loud 纪律**：`zTodo` 36 处 + 各门 `return false` 保基线——"未知形状响亮拒绝，
   绝不错码"逐行内化，必然膨胀。
5. **AIR extra 切片卫生**（`@ptrCast` 88 处 + 两遍克隆纪律）：防 append 重分配悬空，
   属 Zig 编译器层固有成本。
6. **Sema 零侵入纪律**：所有 shape 校验都在 pass 内做，Sema 38k 行零 lowering 新增。

**对照基准**：LLVM `CoroSplit` ~2k 行 C++（且只管 IR 改写，无 spawn/drive 语义）；
zig 0.10.1 async lowering 在 Sema 内 ~6k 行且无独立 pass；master 旧架构 = Sema 6324 行。
本形态（单文件 pass + 注释 15%）内聚合格。

## 2. 冗余源与减债清单（估算可减 2000~2500 行）

| # | 债 | 位置/证据 | 处理 |
|---|---|---|---|
| 1 | **双实现并行**：plant 新机 + 旧机并存，`lowerCompositor:3984` 先调 plant 失败才落旧机（1056 行） | plan §3「旧机代码整刀删除，不留双机并存」尚未执行；liveness-laws §一「旧 sites 脊柱嵌套 cond 保留为回归危险区」 | P3 收口时整刀删旧机（已定案），约 -1000 行 |
| 2 | **历史演进残留**：`lowerLeaf` 内 L1a flatten「走偏中间态作废」注释残留；`zMaxUnionTy`/`zres` 12 处（P1 `3e60d008` 删 max-union 槽后残余） | `zMaxUnionTy` 现仅 1 caller，`max-union` 仅 1 处 | 收尾 grep `zres/max-union/走偏` 清零 |
| 3 | **单函数体量**：`lowerCompPlant1b1` 1765 行单函数（survey→布局→发射→装配 4 阶段交织）；`lowerLeaf` 1130 行 | 「门后无回退 + 确定性复跑」纪律把阶段捆成一条 | **port 前必拆**：survey/布局/改写/装配 4 阶段函数，接口固定 |
| 4 | **11 处 TODO 无归属** | `grep TODO z_lower.zig` | 每项标注所属切片（1b-5b/1b-6/1b-7/L2-driver） |

## 3. 设计判定

- **设计正确**：Sema 只发标记 → z_lower 单 pass 闭环 → LLVM。相对 master Sema 6324 行
  已 12× 收敛；`@yield` 值经 `resuming` payload 物化、children 逻辑 union 单槽（T6 定案）、
  `pc:u32` 相对偏移 + indirectbr 入口——语义决策文档齐全（zpass-final §1/§3/§5），
  无返工设计迹象。
- **实现有过程债（非缺陷）**：plant 重写（`38d640c2` D-flat）后旧机未删是进度管理
  （未知形状回退保基线），但删除是欠账，必须按 plan §3 执行。
- **风险不在行数，在单函数体量**：1765/1130 行两函数强依赖 Air extra 具体布局
  （`extraData/body_len`），新上游若改 AIR 结构需重写而非重贴——拆阶段是 port 前提。

## 4. Port 风险评估（2026-09-07 快照）

- **资产**：逻辑收敛单文件 `z_lower.zig`，Sema/各层仅最小标记/字段扩展；36 文件清单
  即 port 清单（`4f9203a4..HEAD` diff），新上游改动只落 z_lower 的改写器部分。
- **风险**：① 上述两巨型函数；② `@ptrCast` 切片卫生依赖上游 extra 布局（liveness-laws
  §三铁律）；③ `z_task_field_*`/`z_actor_*`/`z_state_*` 魔法常量与 `std/ztask.zig` 字段序
  手工同步（已常量集中，改序须同步注释）。
- **行动**：删旧机 → 拆 4 阶段 → TODO 归切片，三步完成后再谈 port 是最低成本路径。

## 5. 一句话

5846 行 ≈ 真实 lowering 复杂度（60%）+ 双实现过渡债（30%）+ 单函数可读性债（10%）；
设计无根本问题，实现收口（删旧机 + 拆阶段 + 清零残留）后预计稳定 3500~4000 行，
这是该语义的净复杂度，且集中在 `z_lower`，port 友好。

## 6. @ptrCast 依赖评估（2026-09-07 补，port 前必做之二）

> 结论：**@ptrCast 不是 hack，是 Zig AIR 设计的必然写法（上游同款）；真正问题是布局知识
> 散落 88 处、读写混杂。提升路径 = 访问集中化（helper 单点），非消除 ptrCast。**

### 6.1 为什么 ptrCast 必然（上游一致）

AIR `extra` 是 **untyped u32 池**：payload header（如 `Air.Block{body_len}`）经
`extraData()` 按字段类型解码（`inline for (fields)` 自动适配上游改字段）；但 **trailing 区
（body/args 表）无类型视图**，语义只存在于注释。Zig 无 typed 视图机制，读 trailing 唯一
途径即 `@ptrCast`——**上游同款**：

```zig
// Air.zig:1542 getMainBody —— 官方写法
return @ptrCast(air.extra.items[extra.end..][0..extra.data.body_len]);
// Air.zig:2167 unwrapSwitch CaseIterator 同式；Sema.zig:6773 发射端同式
sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_block.instructions.items));
```

port 风险只在 trailing 布局——而上游该布局 0.10→0.15 稳定（header 后紧跟 body，
`Inst.Index` 4 字节）。`extraData()` 侧自动适配，风险低于直觉。

### 6.2 z_lower 真正问题（比 ptrCast 实质）

| 问题 | 现状 | 后果 |
|---|---|---|
| 布局知识散落 | “读 body/cond 双臂/call args”惯用法内联重复 ~35 处（502/780/794/1180/1271/1343/2341/2445/2480/2493/3309/4152…），夹在改写逻辑中 | 上游动 trailing = 改 35 处非 1 处；review 每处重读布局 |
| 手写 main body | 502/2241/4152 用 `main_idx + 1` 手推，绕开官方 `Air.getMainBody`（本文件已多次构造 `Air` 视图 `.{.instructions=…slice(), .extra=…}`，可直接 `view.getMainBody()`） | 语义等价但未用官方 API，port 跟随性差 |
| zSwitchRewrite 手工序列化 | 310-315 手工重建 Switch payload（与上游 `unwrapSwitch` 反向；**写** payload 上游无现成 API，Sema 也手工 append） | 无法消除，可封装 + 对照注释 |
| 读时现取纪律 | 每次读前重建 `ztmp` 视图防 append 重分配悬空 | **不是债，是铁律（liveness-laws §三），helper 化必须保留** |

### 6.3 提升路径：访问集中化（ptrCast 88 → ~15 处）

文件级加一组**只读布局 helper**（单一真源），改写逻辑全部改调 helper：

```zig
fn mainBodyOf(sema) []const Air.Inst.Index;          // 构造 Air 视图 → getMainBody()
fn blockBodyOf(sema, payload) []const Air.Inst.Index; // extraData(Block) + slice
fn condArmsOf(sema, payload) struct{ then, else: []const Air.Inst.Index };
fn callArgsOf(sema, payload) []const Air.Inst.Index;  // 含 z_hidden 裁剪
fn switchCaseOf(...) ...                              // case body 读取（zSwitchArm 内部收敛）
// 发射侧（写 payload）同理：writeBlockBody / writeSwitchPayload 序列化 helper
```

收益：① port = 改 ~6 个 helper（若上游动 trailing），逻辑函数零改动——“重写而非重贴”
风险消除；② 拆巨型函数前置：survey/布局/改写/装配 4 阶段只见语义，噪音下沉；③ 与上游
惯例对齐（`getMainBody`/`unwrapSwitch` 即上游“访问集中”），reviewer 一眼懂；④ ztmp 现取
纪律保留在 helper 内部（每次现取视图，防重分配）。

**禁止**：不消除读侧 ptrCast（无替代）；不缓存切片跨 append（违反铁律）；`zSwitchRewrite`
写序列化保留但进 helper（与 `unwrapSwitch` 对照注释）。

### 6.4 建议动作

1. helper 化是**纯机械重构**，与拆阶段并列 port 前必做；每 helper 一步 + ast-check + 探针回归。
2. 实现时机：**等另一 pi 的 P0/P3 收口后**（工作区 `z-tmp5b` 未提交，`z_lower.zig` 正在被
   改，现在动会撞车）。
3. 完成后 grep 审计：`@ptrCast` 只出现在 helper 区（~15 处）+ 确需的发射端。

## 7. 上游依赖面全盘点 & Port 收敛地图（2026-09-07 补）

> 目标：任何上游 breaking change 都只改单点，不靠“盲 grep”（易漏）。
> 原则：依赖其他模块的访问一律收敛到**单一入口**；散落直碰 = port 雷区。

### 7.1 依赖分级（按风险 × 散布度）

| 级 | 依赖 | 现状散布 | 收敛目标 |
|---|---|---|---|
| A | AIR trailing 布局知识 | `air_extra` 184 处 + `air_instructions` 158 处直接访问；读 body/双臂/args 惯用法 ~35 处内联 | §6 helper 化（~6 个只读 + 写侧 helper） |
| B | 版式/枚举序号魔法常量 | 常量已集中（41-54 行 `z_task_field_*`/`z_frame_field_pc`/`z_actor_*`/`z_state_*`），但**使用点 40+ 处**散布（366/372/615/986/5344-47/5876-78/5905-13…）；依赖 `lib/std/ztask.zig` 字段序 + ActorRet/State 枚举序 | 序号改 `comptime` 反射（`@typeInfo(Task).fields` 找名；枚举已 `enumValueFieldIndex` 抗序）；port 只改 `std/ztask.zig` 一处 |
| C | Zcu 全局共享表 | `z_lower_fns/z_expand_active/z_fn_user_ret_types/z_fn_task_types/z_actor_ret_ty/frame_ty_of` 共 71 处直碰（Sema 写/pass 读），`comp.mutex` 58 处 | 读侧封装唯一入口（如 `zMetaGet/recordRet`）；表定义留 Zcu.zig（Sema 需写），port 只改入口 + 定义 |
| D | Sema 内部结构直访 | `air_extra/air_instructions`（§6）；`resolveValue` 6 处（上游私有 API）；`addExtra` 99 处（0.15 已改双模式 ensure+assume）；`arena/gpa/owner` 12 处 | `resolveValue/addExtra` 包 `zLowerHelper` 层；port 只改 helper |
| E | Type/InternPool API | `toIntern` 221 + `fromInterned` 63（极稳 0.10→0.15 未变）；`zigTypeTag/abiSize/fieldType/unionTagType/child` 30+；`ip.indexToKey/unwrapCoercedFunc` 16 | 无需 wrapper；API 稳，量集中，grep 命中率高 |
| F | 发射 tag 契约（下游 codegen 输入） | 直接构造 ~35 种 Air tag：67 struct_field_ptr/38 bitcast/36 store/30 load/11 br/10 ret/8 block/7 set_union_tag/7 cmp_eq/6 trunc/6 sub/5 wrap_optional/4 optional_payload/3 select/3 cond_br/3 call/2 ptr_add + z_label/z_indirectbr/z_blockaddr/unreach/slice_elem_ptr/get_union_tag 各 1 | 全部经 `LowerWriter`（已存在 :5994）`appendXxx` 发射；port 只查 LowerWriter + 少量直发点 |
| G | Air 结构依赖（ztmp 视图技巧） | `.{.instructions=…slice(), .extra=…}` 构造 Air 视图 40 处——依赖 `.instructions/.extra` 字段名与 extraData 语义 | §6 helper 内部 `airViewOf(sema)` 统一构造；散见字面量清零 |

### 7.2 Port 收敛地图（上游改什么 → 我改什么）

| 上游 breaking change | 收敛后唯一改动点 |
|---|---|
| AIR trailing 布局 / extra 表示 | §6 的 ~6 个 helper |
| Air tag 集合 / 语义 | `LowerWriter` 发射集中器 |
| `Zcu` 表结构 / mutex 语义 | 表定义（Zcu.zig）+ 读侧单点入口 |
| `sema` 私有 API 改名 / 签名 | `zLowerHelper` 层 |
| `std/ztask.zig` 字段序 / 枚举序 | comptime 反射 + 常量区 |
| Type / InternPool API | grep 命中（低风险，量集中） |

### 7.3 现状 vs 目标的真实雷区（port 前必收敛）

- `resolveValue`（6 处）——上游私有，最脆弱；包 helper 前 port 遇改名 = 漏改风险。
- `Air{}` 视图字面量（40 处）——依赖 Air 字段名；上游若改 extra 容器即全炸，须收 `airViewOf`。
- `zcu.z_*` 直碰（71 处）——含跨文件写读约定；读侧收单点入口。
- tag 字面量（35 种散布）——收 `LowerWriter` 后 port 只需对照其 `appendXxx` 与上游 tag 变化。
- `addExtra`（99 处）——上游 0.15 已把 `addExtra` 拆 ensure/assume 双模式，port 时须确认本文件
  用的是哪个变体；helper 化后只改一处。

### 7.4 与 §6 的关系

§6（ptrCast/布局 helper）是 7.1-A/G 的具体化；§7 是**全依赖面地图**（B-F 为新增）。
两者合并 = “port 只改单点”的完整收敛纲领。实施顺序：A/G（§6 helper）→ D（zLowerHelper）
→ F（LowerWriter 收口）→ C（读侧单点）→ B（反射化）→ E（无需动）。
每步均 ast-check + 探针回归，且等另一 pi P0/P3 收口后开工。
