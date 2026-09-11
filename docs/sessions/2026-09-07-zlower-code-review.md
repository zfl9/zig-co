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

## 8. Liveness 可绕过性评估（2026-09-07 补，潜在复杂度大头）

> 问题：z_lower 大量报错/约束围绕 Liveness，LLVM-only fork 能否完全跳过它？
> 结论：**分析本身可去，但 z_lower 的复杂度主要来自 llvm.zig 的 isUnused 剪枝（“准必需”
> 约束），不是 Verify——方案 A（去 liveness + 自建断言）可实质降复杂度、消灭一类 P0 bug。**

### 8.1 Liveness 做什么（代码级）

`Air/Liveness.zig:140 analyze()`：反向数据流，产出 ①tomb_bits（每指令结果是否 unused +
每操作数是否死亡）②cond_br 双臂死亡集/block 死亡集（extra 表）。核心 `analyzeInstCondBr`
(:1739)：双臂各自从当前活集倒退——else 从空集起步、then 死亡先应用后恢复。
“Liveness 数学”（liveness-laws §一）即源于此。

### 8.2 三层消费者（谁真的需要它）

| 消费者 | 用途 | LLVM-only 需要？ |
|---|---|---|
| native 后端 | 寄存器分配/死亡操作数原位复用 | ❌ |
| llvm.zig（仅 7 处） | ①`isUnused` 剪枝：主循环 `if (isUnused and !mustLower) continue`（llvm.zig:4892）跳过死指令；②try/optional `is_unused` 微优化（:5587/:7967）；③`canElideLoad` 用 `categorizeOperand` 判 load 死前无副作用（:9903） | ①**准必需**（防 IR 膨胀）；②③可硬编码 false |
| Verify（PerThread.zig:4507，仅 `std.debug.runtime_safety`） | 交叉验证 = AIR 合法性防火墙（def 支配 use/无 dead reuse/cond 臂死亡对称） | Debug 构建必跑——z_lower 报错主源 |

**翻译本身不需要 liveness**：llvm.zig 逐指令 switch 直译（SSA→SSA），LLVM 自带 regalloc。

### 8.3 为什么 z_lower 被 Liveness 困住（真实机制）

不是 z_lower 需要 liveness 信息（它自算 spill 边/支配，`SpillEdge`/`RefWalker`），而是产物要过
**isUnused 剪枝 + Verify**：

- **isUnused 剪枝**：z_lower 产出“结果无 use 边”的指令（如 entry def 只被 `z_indirectbr` 目标块
  引用——Liveness.zig:521 把 `z_indirectbr` 分 `.noret`，**不知道跳转目标块**）→ liveness 判死 →
  llvm.zig 跳过生成 → 目标块悬空 → broken module/错码。z_lower 内“Liveness 视 arg 用后即死”
  （:1179）、“entry 内 def 不得被 chunk 用”（:1123）、“chunk 不可引用 .arg”（:3066）全是绕剪枝
  workaround。
- **Verify**：`error(liveness_verify): different deaths across branches` 即它抛；build-fast 是
  `-Doptimize=Debug`（build-fast.sh:129）→ 矩阵恒跑 Verify → z_lower 必须产“数学规范”AIR。

### 8.4 能否完全跳过（三条路径）

现状障碍：`wantsLiveness`（codegen.zig:88）对 LLVM 返 true，llvm.zig:1508 `liveness.*.?` 强制
解包——需先改 llvm.zig。

| 路径 | 改动面 | 收益 | 代价/风险 |
|---|---|---|---|
| A. 全跳过 | llvm.zig ~15 行（null 容忍：isUnused→false 不剪枝、is_unused→false 保守）+ codegen.zig 1 行 | 删“绕剪枝”workaround（arg 跨块限制/entry def 提升/死亡对称），复杂度实质下降；“different deaths”类问题消失 | LLVM IR 含死指令（LLVM DCE 兜底，编译略慢）；**失去 Verify 防火墙**——只剩 broken module（可见）或静默错码（最可怕） |
| B. 保留现状 | 无 | Verify 免费逼规范 AIR | 复杂度债继续 |
| C. 折中：Release 走 A，Debug 保留 analyze+verify 作 CI 自检 | 同 A + 开关 | 开发期仍有防火墙 | **矩阵是 Debug → 等于没省约束** |

### 8.5 建议（方案 A + 自建轻量替代检查）

1. llvm.zig 容忍 null liveness（纯机械 ~15 行）；
2. z_lower 自建结构断言：改写完自检“所有被引用 def 都有定义路径”（已自算支配，加断言成本低）；
3. tests-probe 严格值断言继续兜语义错误；
4. Debug 下保留 `--debug-log` 开关手动跑 verify 作取证工具（不默认跑）。

预计省 300~600 行且消灭整类 P0 型 bug（liveness-laws §一三定律的坑全在此域）。
**待另一 pi P0/P3 收口后作为独立实验验证**（先实现 A 的开关，对比同批探针 Debug/无 verify 双跑）。

### 8.6 实施清单（方案 A 落地版，2026-09-08 补）

> 结论：文件保留，只动引用点。上游已预留此路（`stage2_aarch64` 的 wantsLiveness 即 false
> 先例，`print.zig` 全是 `?Air.Liveness`）。真正的动手只有 3 处（约 20 行），其余零改动。

| # | 文件 | 改动 | 说明 |
|---|---|---|---|
| 1 | `src/codegen.zig:88` wantsLiveness | LLVM 加一条返 `false` | 开关，仿 aarch64 先例 |
| 2 | `src/codegen/llvm.zig:1508` | `.liveness = liveness.*.?` → 容忍 null | `FuncGen.liveness` 改 `?Air.Liveness` |
| 3 | `src/codegen/llvm.zig` 7 处 | isUnused→false（全发射）、is_unused→false（不 elide）、canElideLoad→false（恒拷贝） | 全是自称 optimization 的点，保守值语义正确 |
| 4 | `src/Zcu/PerThread.zig:4494` | wantsLiveness 已 false，走 else→null | **零改动**，开关自动生效 |
| 5 | `src/Zcu/PerThread.zig:4507` verify 块 | `liveness orelse break` 已有 → 自动跳过 | **零改动** |
| 6 | `src/Air/print.zig` | 全 `?Air.Liveness`，null 安全 | **零改动** |

附带收益：`Liveness.zig +83 / Verify.zig +25` 的 z_* 分类代码变死代码 → 直接 revert，
两文件恢复纯上游，port 清单 -2 文件。被禁用的后端（wasm/x86_64 等）只是类型引用，
文件保留即照常编译。

设计取舍（已验证）：不用“全 alive stub”而用 null——`BigTomb.feed()` 第 4 次起读
`extra[]`，空 slice 会 OOB（`categorizeOperand` 的 `.call` 等路径 feed 多次，
`canElideLoad` 可能撞上）；null 走上游现成 optional plumbing，无此风险。

后续（另一 pi 收口后）：z_lower 删“绕剪枝”workaround 群（entry-def 提升/arg 中转/
R-head 重派生/死亡对称），每删一处跑探针验证，预计省 300~600 行。

## 9. 去 Liveness 的性能影响 + LLVM 自带 Verify（2026-09-08 补）

### 9.1 性能：Release 零影响，Debug 仅膨胀（正确性无损）

- 优化等级映射（llvm.zig:1018）：Debug→`CodeGenOptLevel.None`（O0，无中端优化），
  非 Debug→Aggressive（O3）。Release 下 LLVM 的 DCE/GVN/SROA/memcpyopt 会收掉一切
  前端 DCE 能收的东西，且更强（跨块跨函数）；regalloc 本来就是 LLVM 独立做的。
- Zig 的 liveness 在 LLVM 路径上从来只是“发射过滤 + elide 提示”，不是优化器——拿掉它
  不是换轮子，是拆滤网。`canElideLoad` 恒 false 导致的多余 memcpy，O3 下基本被收掉。
- Debug（O0，矩阵模式）：死指令留在二进制里 → 代码稍大、栈流量稍多、测试二进制稍慢；
  编译时间多一点 IR 开销，但省了 `analyze()` 本身 O(n) → 基本打平。**正确性不受影响**：
  `mustLower` 共 218 条，副作用指令一律强制生成（全部 `div_*`、全部 `*_safe` 算术、
  store/call/trap 全在列），`isUnused` 能跳过的只剩纯指令。

### 9.2 心智模型修正：LLVM 默认不 verify IR

实证（2026-09-08）：全仓库 grep `verifyFunction|verifyModule|LLVMVerify` → **零命中**；
`bindings.zig` 无 verify 绑定——Zig 从不显式调 LLVM verifier。LLVM 哲学是 garbage in,
garbage out，verifier 是 opt-in 调试工具，不是默认门。

关键发现：`src/zig_llvm.cpp:320,361` 管线首尾其实埋了 `VerifierPass()`，但门控是
`assertions_on`；本机 `llvm-config --assertion-mode` = **OFF** → 门实际关闭，坏 IR 可静默错编。
去掉 liveness-verify 后，这就是唯一的真空——必须补一道门，而不是假设 LLVM 兜底。

### 9.3 替代门：显式调 `LLVMVerifyModule`（5 行绑定 + 1 处调用）

- `LLVMVerifyModule` 是十几年稳定的 LLVM C API；`bindings.zig` 是手写 extern（避 @cImport），
  在 `Module` 段（约 :51）加 5 行声明即可，无需 C++ glue。
- 调用点：`updateFunc` 尾（llvm.zig:1145，module 句柄在作用域内），`builtin.mode == .Debug`
  门控，`Action=.ReturnStatus`，失败带函数名报错。per-function 粒度，定位比 module 级更准。
- 它查的是 LLVM 真正的不变量（SSA dominance、类型一致、CFG 合法、`indirectbr` 目标表完备），
  无 death 对称类噪音；开销 O(n) 只在 Debug；与 `assertions_on` 无关，OFF 环境照样工作。
- 与 §8 关系：去 liveness（§8.6）+ 加 LLVM 门（本节）= 完整方案；且本节可独立先做，
  不依赖去 liveness，正好给 P0/P3 当安全网。

## 10. Release/Debug 差异的三层性（2026-09-08 补）

> 结论：“release/debug 只差在 LLVM 内部”是**错的**——差异自上而下存在于 Sema→AIR、
> AIR→LLVM IR 发射、LLVM 管线三层；矩阵目前只验了 Debug，ReleaseFast 形态尚未覆盖。

### 10.1 三层实证

| 层 | 差异 | 证据 |
|---|---|---|
| Sema→AIR（结构级） | `wantSafety` 按 mode 开关：Debug/ReleaseSafe 发 `add_safe`+检查块，ReleaseFast/Small 发裸 wrapping op；另有除零/越界检查、error trace | Sema.zig:537 |
| AIR→LLVM IR 发射 | panic call vs trap（:9856）、Debug 专属 alloca（:7365）、ReleaseSafe 跳 jump table（:6553）、ReleaseSmall 尺寸优化（:2930）、float fast 标志、DWARF 有无 | llvm.zig 约 10 处 |
| LLVM 内部 | Debug→None / 非 Debug→Aggressive | llvm.zig:1018 |

连 z_lower 自身都按 mode 分支：drive 终态 guard 在 Debug/ReleaseSafe 合成 safetyPanic
call，ReleaseFast/Small 用裸 `.unreach`（z_lower.zig:5337，对标 Sema.analyzeUnreachable）。

### 10.2 对项目的影响

1. **矩阵盲区**：run-probe.sh:128 裸 `build-exe`（无 `-O`，默认 Debug）→ 117 探针全是
   Debug AIR 形态；ReleaseFast（少安全块、guard 变裸 unreach）**未被覆盖**。
2. spec 已预见：zpass-final §5.1 step 7 验收线即“Debug/ReleaseFast 双模式行为一致”——
   该条必要，非冗余。
3. 对去 liveness 计划：开关本身与 mode 无关，但**验证必须双 mode**（guard 在两种 mode 下是
   不同指令，isUnused 拿掉后两条路径都要重确认）。建议落地时探针矩阵加一轮
   `-OReleaseFast` 全量双跑。

## 11. 调整落地记录（2026-09-08 公司场，HEAD=`46e0ea14`，91/29/0/0）

> 只做低风险收口；架构项（拆阶段／§6 helper／§8 去 liveness／§9）留待对齐后动。
> 本节只追加，不改上文（作者另侧仍在写）。

- **§2-#2 清零**：活代码零 `zres/max-union/走偏`；8 处“旧机接管”注释过期
  （P3-3 后无旧机可接）→ 改“他形→false 响亮拒”措辞；`zMaxUnionTy` 剩 def＋2 真调用
  （多站 union 仍需，非残留）；`plant-nested-spill-nyi` 等是 leaf 防火墙族（下）。
- **§2-#4 归属**：`zTodo` 定义处加族→切片单点映射（调用处 30＋ 免逐条注；comp 侧
  一律 `return false` 门拒，归 P4 各增量）。另两处 leaf 门注释“待 2c”术语作废
  （切分器已接管嵌套 loop，plant-loop 系绿为证；顶层 `.loop` 恒拒不变）。
- **§10 部分验证**：`ZIG_CO_ZFLAGS=-OReleaseFast` 抽跑
  comp-loop-call-min／nospill-min／bnd-if-yield／comp-nonvoid-child-min 全绿——
  “盲区”对已抽形状不成立；全量 ReleaseFast 双跑仍列 P4 关账硬门槛（脚本已支持透传）。
- **§9 暂缓＋新发现**：§9.3 按裸 LLVM C API 设计，但本 fork llvm.zig 已切新 Builder
  API（无 raw Module 句柄、无 verify 绑定），真做需 C++ glue（`ZigLLVMVerifyFunction`
  级）＋重编，量级远超“5 行”。暂缓，等作者对齐或下次联调真需要时再议。
- **§2-#3／§6／§7／§8**：未动。#3 恶化中（plant1b1 继续膨胀＋新增 lowerCompLoop
  ~150 行），重申 P4 关账后立刻拆；@ptrCast 88→111，第一刀新增现取点记入 A 类待收。
- **§8 提前落地（2026-09-08 下午，去 liveness＋LLVM verifier 常开，91/29/0/0）**：
  开关＝`wantsLiveness` 加 `.stage2_llvm=>false`（aarch64 先例）＋`fgIsUnused`
  null 恒 false＋`canElideLoad` 早返；verifier＝`zig_llvm.cpp assertions_on` 常开
  （全文件仅门控两处 `VerifierPass`，零 Zig 成本——§9.3 的绑定方案作废，更原生）。
  代价＝两崩（被 liveness-skip 掩盖的合成期孤儿＋被 Verify 拦的坏 AIR），已根治／门回：
  ①bnd-loop-yield→**改写前置门原则**（var 改写不可逆，tail 门前移 5a-ret 后）；
  ②comp-arg-from-prev-seg→segs 早源实参门回 false（setup 存原始引用失支配，P4-5 根治）。
  **workaround 同步拆除**：Liveness.zig／Verify.zig 整文件 revert 纯上游（＋82／＋68→
  ＋6／＋3，三处穷尽 switch 加 `z_*=>unreachable` fail-loud 不变量臂）；entry anchor
  前期已自然消亡（零悬空 blockaddr）；`save_err_return_trace` 补 `.none→0` spec 路。
  认知修正：LLVM verifier 接不住合成期错（跑在 module 管线口，崩在逐函数 codegen 途中），
  AIR Verify 的替代＝前置门＋崩溃 fail-loud，不是 verifier。ReleaseFast 四形状重抽全绿。
- **原生化开刀（2026-09-08 晚，P1，91/29/0/0）**：通读 z_lower 定性——params 取帧
  （ABI 承重，resume 重调参数位 undef）与 prologue 提升（支配承重）动不得；
  真 liveness-only 的是**静态跳转全套动态派发**（select＋取址＋indirectbr＋ids）。
  P1 删 leaf param“used 才合成”整轮扫描（comp 侧本就无条件）；路线图锁
  `2026-09-08-zpass-native-goto-plan.md`（P2 自建断言→P3 z_br/z_condbr→P4 逐站→P5 删械）。
- **P2 落地＋证伪（2026-09-08 晚，91/29/0/0）**：自建断言（引用完整性＋零 marker 残留）
  ＋ZSnap 快照回滚（非成功即 restore＋drop frame 键，孤儿永不外泄）。落地中发现初版
  设计洞：成员检查不够——flat 区 use-before-def 死在 codegen 到不了 verifier，
  补真发射序 DFS 顺序检查（seen 单调不清零，真支配违例仍交 verifier）。
  双证伪：禁门复活 bly／prev-seg 孤儿，均被点火回滚转干净 TODO（原先崩），门恢复。
  附带教训：`ZIG_CO_ZFLAGS` 只经 run-probe.sh 透传，直接调 zig 须放 argv；
  版本号不变会命中 zig-cache 旧件（取证一律 `--cache-dir` 新目录）。
- **改名提议（本侧只读 review，待作者侧执行）：`z_blockaddr`→`z_labeladdr`**。
  理由：五原语 domain 词汇已统一在 label 上（`z_label`／`ZLabel` 载荷／
  `zGetLabelBlock`／“标定”注释；`ZBlockAddr = ZLabel` 别名自证同一概念），
  唯 `blockaddr` 把 LLVM-BB 词汇漏到 AIR 层；AIR 概念实为“取 z 站点标定地址”，
  BB 只是 lowering 懒物化细节。反方（与 LLVM `blockaddress` 术语镜像断裂）用一行
  lowering 注释对冲（`// lowers to LLVM blockaddress`）。范围：全仓库 65 处命中，
  其中 `lib/std/zig/llvm/{ir,Builder}.zig` 是 LLVM 自有 `blockAddress` 须排除，
  实际 `src/` 内约 60 处（tag 定义／载荷类型／`airZBlockAddr`／`appendZBlockAddr`／
  print-Legalize-types_resolved-Liveness 条目／各 arch `unreachable` 穷举行），
  文件全在 port 清单内、零新增面。时机：station-2b 落地后、P4 收尾时独立零行为
  commit 做，勿与行为改动同 diff（当前工作区正改同一批行，直接改必冲突）。
- **去 liveness 完成度审计（本侧只读，HEAD=`b6c928fe` P5，91/29/0/0×5 连）**：
  机制层 100%（开关＋null 容忍＋verifier 常开；Liveness/Verify vs 上游仅 +6/+3
  fail-loud 臂）；跳转层 100%（indirectbr 收敛至 leaf:1289／comp:3435 两个真 entry
  派发点＋P5 铁律关账；select 派发 2c 清零，静态 18 处全走 br/condbr）。未竟两项：
  ①R-head rcasted/rpc/rfp 重派生冗余仍在（z_lower:1110 自标 phase-2）——liveness 时代
  “chunk 不敢用 prologue def”的活化石，去 liveness 后 prologue 值 LLVM 支配合法，
  可直接复用；每站多余 bitcast/gep/load，O0 可见（O2 才被收），是“未完全发挥”的最大项；
  ②疑似死 blockaddr 一处（z_lower:3633 `z_exit_addr`：值引用仅 def＋sg-append 两处，
  消费者随 2b/2c select 退役；`appendZIndirectBr` 目标表为显式 ids 切片 誓不扫描 body，
  且 BB 存在性由 mustLower 的 z_label 保证——故该取值零作用）。零运行时成本
  （unused constant），纯 IR 噪音；P6 建议按“值引用数＝2 即死”逐个审计 13 处 blockaddr。
  注释层约 80%：~8 处 Liveness 旧注残留（如 :1152“entry 内 def 不得被 chunk 用”——约束
  已解除，留之误导后人；P5 扫雷漏网）。另：§11 记档停在 P2，P4 三站＋P5 未补；改名提议未回应。
- **Liveness 主题总验收（本侧只读，HEAD=`aec6ee5b`，91/29/0/0×8 连，total=120）**：
  ✅改名落地（`b377c588` 14 文件 53/53 对称零行为；代码零残留已验，仅 ~5 处历史注释
  提“blockaddr”旧名如 :1549，可顺手刷）；✅死 labeladdr 清零（`1031a68f`；本侧按
  “绑定变量引用恰==2 即死”重扫 15 处发射点，无漏网）；✅R-head 重派生入 phase-2
  （对方审计回执接受，O0 可见/O2 自收，理由成立）；✅记档回填（P3-P5 入 plan＋回执）。
  结论：**机制层＋跳转层完美收官；值复用层剩 R-head 一项（已认领延期，非遗漏）**。
  仅剩注释卫生：~8 处 Liveness 旧注中 :6-7（时序契约，仍真）/:1798（中性）可留，
  :708/:868/:1052/:1152/:1194/:2157（“不得被 chunk 用”“dead reuse”“LivenessInvalid 后拒”）
  描述已不存在的约束，建议 P6 顺手清（审计回执未覆盖此项）。LLVM IR 优势发挥度：
  跳转层 100%（br/condbr/indirectbr 三档各就其位＋铁律），值复用层 95%（差 R-head 一刀）。
- **P4-2/P4-3 进展验收（本侧只读，HEAD=`067644cb`，101/19/0/0 双模式）**：
  ✅遗留项清零：上次 flag 的 3 处误导性 Liveness 旧注（不得 chunk 用/dead reuse/
  LivenessInvalid 后拒）已消失，剩 9 处皆良性（时序契约/历史注/中性）；R-head 仍 phase-2
  按计划（:1481）。✅§10 双模式建议被完整采纳：`ZIG_CO_ZFLAGS="-O ReleaseFast"` 全矩阵
  第二轮＋§7.46 全同确认（Debug/ReleaseFast 双绿才算绿）。✅矩阵 91/29→101/19，
  约 15 commits 零 crash 零 runfail；终局数学清晰（剩 8 可转＝P4-3 值流 3＋P4-4 难形 4，
  恒红 13＝rej-*10＋defer-suspend×2＋panic-parity，关账目标 107/13/0/0）。
  ✅P4-3 路线无偏离（三重门逐层剥＋`zEarlyRetOf` 加宽＋白名单，§7.47 同步，交接文档
  156 行 P4-2 四刀复用手册）。⚠️唯一 watch 项：z_lower 8458 行（+2270），与收口目标
  反向——但增长全由转绿驱动（每刀对应 pass+1），phase-2＋旧机删除是计划内收获，暂不告警，
  关账时再算总账。Liveness 主题维持“收官”判定。
- **Linker 瘦身总验收（本侧只读，`fc14b5ab`）：完美收官 ✅**。B（`-fno-lld` 忽略）＋C
  （dev.zig 15 行 linker 开关＋Config 8 行跟随）共 +38/−0，零文件删除——与 §12.4-C
  方案逐字对应。验证质量极高：nm 实证 Elf/Coff/Wasm.flush/open 全零、MachO/Lld 存活；
  stage3 81M→70M（−11M，Sema 期死亡的二进制级证据）；矩阵纹丝不动；连初版无条件强制
  的坑（m68k-elf 有 LLD 无 LLVM 会被误伤→改按 `use_llvm` 条件）都自己踩完填了；Wasm 残留
  65 符号正确归因泛型容器（引 §12.7 per-decl 粒度）。**§12 全章关闭**（B/C/例外表/MachO
  保留/Sema 死亡验证逐项落地）。fork 栈现为：前端 Zig＋后端 LLVM＋链接 LLD（＋MachO 资产）。

### 12.8 fork 栈五件套确认（2026-09-09 补）：已达二进制级极简

| 件 | 状态 | 证据/备注 |
|---|---|---|
| Zig 前端（AST/Sema/AIR/z_lower） | ✅ 本体，不可约 | z_lower 为 fork 增量 |
| C/C++ 前端（Clang） | ✅ intact | translate_c.zig 6682 行、`-fclang`、`@cImport`；砍它＝砍 Zig 招牌特性，不可议 |
| LLVM 后端 | ✅ 强制唯一 | use_llvm 硬化＋`llvm_only` 剔除 |
| LLD（＋MachO 资产） | ✅ 默认唯一 | §12 全章关闭；81M→70M |
| compiler_rt＋libc/C++ 全家桶 | ✅ 必要 | `lib/compiler_rt`、musl/glibc/mingw/wasi、libcxx(abi)/unwind/tsan；裸目标＋zig cc 的地基 |

剩余重量仅两类，皆非技术债：①**有意的树内压舱物**（自研后端/链接器源码在树、
二进制里已死——瘦身铁律要求，port-friendly 的代价就是树不极简）；②**产品级取舍**
（zig cc 全家桶：libcxx＋libc 全集是最大重量级；动它＝回答“fork 还当不当 C 编译器用”，
是产品决策不是 hygiene）。结论：**二进制层面已极简，树层面故意不极简**——这正是最优态。

### 12.9 终态确认（2026-09-09 决策）：“LLD＋MachO 即最小形态”成立，零可用平台损失

- 决策：codegen 只留 LLVM，link 只留 LLD＋MachO；不砍交叉编译与平台支持，只做 slim。
- 闭环验证（“LLVM 支持但链接器被关”的目标对）：穷举 ofmt——elf/coff/wasm→LLD 全覆盖
  主流（Linux/Windows/*BSD/裸机/UEFI/Wasm 全 arch）；macho→MachO.zig；plan9/.c 无 LLVM
  本就出局（pre-existing）；**xcoff/goff（AIX/zOS）：`flush` 为 112 行空桩（`_ = self` 直接
  返回，Xcoff.zig:104 实证），上游亦不可链接——关门无损失**；spirv/-ofmt=c 系 backend
  强制阶段 pre-existing 出局，非 linker 范畴。结论：**所有上游可链接的目标在 fork 下
  照样可链接**，“不砍平台支持”100% 成立。交叉编译完整：LLD 跨链 ELF/COFF/WASM，
  MachO.zig 跨 host 链 macOS（含签名，§12.6）。
- 执行状态：已落地（B/C），无需新动作；本节即关账标准。

## 13. z_lower 体量系统性复查（2026-09-09 补，8683 行，plant1b1 占 3243=37%）

### 13.1 解剖：行数去哪了（实测）

| 成分 | 规模 | 占比 | 性质 |
|---|---|---|---|
| 通用 AIR 发射样板（208 处 append×~8 行） | ~1600 行 | ~50% 的 plant1b1 | API 税，可收 |
| 154 道门（return false） | ~400-500 行 | ~15% | 防火墙，**不是债，不碰** |
| 79 处形状分支×7 形态族 | 散布 | 结构 | 形状×阶段矩阵，可拆 |
| 真核（frame/pc/dispatch 设计） | ~800-1000 行 | ~30% | 不可约 |
| 注释 469 行（14%） | 健康 | — | 不是问题 |
| 死代码 | 仅 `spliceAtMain` 1 函数 | ~0 | 卫生优秀 |

### 13.2 根因：三个叠加

1. **API 税（最大头）**：Zig AIR 构指令人均 5-10 行（类型求解＋addExtra＋append）；
   LowerWriter 仅抽象了 z_*/结构指令（11 helper），200 处通用发射（store/load/gep/cmp…）
   全裸写。`appendZBr` 范式已证可行，只是没推广。
2. **形状×阶段矩阵 uno 函数**：7 形态族（直线/臂形/循环/switch/catch/errdefer/早退…）×
   6 阶段（survey/门/分区/帧/派发/装配）全 inline 于一函数，靠共享可变状态黏合。
   分层本身是对的（survey 纯读已基本外置：zLoopSiteOf/zSwitchSiteOf/zEarlyRetOf…），
   错的是**包装**不是设计——15 commits 零 crash 恰证分层 sound。
3. **三处同构重复**：var 帧化 leaf/loop/comp 三实现（注释自标“同构”＝作者已知）。

### 13.3 改进清单（按 ROI，P4 关账后做，勿打断转绿）

1. 通用发射 helper（`emitStore/emitLoad/emitBinOp/emitFieldPtr/emitConst…` ~15 个）：
   **−600~800 行**，零行为，矩阵即证。ROI 最高。频次实证：struct_field_ptr×101／
   bitcast×55／store×54／load×38——前 4 类 248 处×~2.5 行即 ~600 行。且 helper 防的不止
   行数：每处发射＝“addExtra 手工装载荷＋appendSlice 手工线程索引”两步手工活，前者是
   字段错位之源，后者是**孤儿引用之源**（P4-1/P4-2 的 crash 主因）；helper 把正确性推进
   构造期，与 P2 断言防火墙同类收益。后续 P4-4 新形状臂用 helper 写，diff 天然短、可审。
2. plant1b1 按阶段拆（各阶段 fn＋`PlantCtx` 显式 in/out）：行数不减，但杀死 3243 行巨兽，
   reviewability++，且是 (3) 的前置。
3. 装配按形状拆（assembleFlat/Arm/Loop/Switch/…）：plant1b1→~300 行 orchestrator。
4. var 帧化三合一：−100~200 行。5. R-head＋旧机删除（phase-2 既定）：−~1000 行。
6. 门 154 道**禁以行数为由删**——每道门都是 spec 条款＋探针覆盖，防火墙不是债。

### 13.4 目标修正

- 旧目标 3500~4000（5938 行时估算，前提已变）作废；现实目标：**P4 关账＋phase-2 后
  5000~5500 行**（8683−800 helper−1000 旧机/R-head−零散）。
- 架构 verdict：**设计 OK（分层 sound，有 101/19 实证），包装需拆（单函数反模式），
  无方向性问题**。先转绿后收口的顺序正确——形状爆炸期拆函数只会制造冲突。

### 13.5 发射 helper 之外的优化项（2026-09-09 补，按正确性 ROI 排序）

1. **FrameLayout 结构体（正确性 ROI 最高）**：槽基派生散 leaf/loop/comp 三处（:1502/:5336/
   :5393，均“禁魔术值全派生”）——槽索引重叠＝静默内存损坏，且只靠注释纪律保证。收进一处
   算（输入 params/vars/children/carriers/spills 计数，输出全部基址），约 −50 行，
   附带把“一处改三处忘”类 bug 杀死在结构里。
2. **Dispatch 一处建**：leaf/comp 各造 entry 派发（base＋pc＋indirectbr 三件套，两处同构）。
   收进 `emitEntryDispatch`，约 −40 行；更重要的是 leaf/comp 派发**必须同构**（resume 语义），
   单一源头比“两处注释写同构”可靠一个量级。
3. **拒因机制统一**：leaf 用 zTodo×37 软标、comp 用 return-false 硬拒（:189 明示分流）。
   统一为一种＋已落地形状的 marker 顺手删，约 −50 行＋诊断一致。
4. **识别器轻量归一**：10 个 z*Of 识别器各自步树；抽“块成员模式扫描”公共循环，约 −100 行。
   点到为止——过度抽象（pattern DSL）风险大于收益，RefWalker 已有部分复用。
5. **log.debug×58 scrub**：纯阅读噪音（~80 行，运行时已编译消除），留 ~10 个关键 trace 点。
6. **编译期性能（不同轴，非行数）**：survey＋N 识别器多遍步树＝O(形状×函数体)的编译器自身耗时。
   先量（大函数 --verbose 计时）再定夺，不预设优化。
7. ✅好消息：13 条 TODO 全是“残留→TODO”优雅降级契约注记（:89/:93/:7077…），无隐藏缺口；
   死代码仍仅 spliceAtMain。卫生底子比行数暗示的好。

### 13.6 可维护性专项（2026-09-09 补：不数行数，只算理解成本与 bug 类）

- **646 个局部变量**（plant1b1）：人脑工作集溢出，可维护性第一杀手。解法即 PlantCtx，
  但论据换：不是为行数，是为把隐式全局可变状态变显式 in/out，让每阶段读写集可见。
- **长参数表坏味道（2026-09-09 实证，P0）**：`lowerCompLoop` **35 参**、`lowerCompSwitch` 23 参、
  `plantEmitRHead` 18 参（外层 lowerLeaf/Compositor/Drive 反而干净 3-4 参——烂在中间层）。
  致命的不是数量，是**10 个连续 `Air.Inst.Ref` 同类型位置参数**（frame_ptr_ref…null_opt）：
  任意两个写反都照常编译、静默错行为——这是活的 bug 农场，不是美学问题。另有 Index×6、
  Type×4、u32×3 同类 cluster；7 处调用点，每加一个槽位全改。解法：PlantCtx 分三层收
  （PassCtx{pt,sema,lw}＋TypeCtx{4 Type＋通用 refs}＋FrameCtx{slot 基址，兼 FrameLayout 项}），
  Loop 35→~7，Switch 23→~6。ctx 在干净的外层一次建成向下传——与现有分层天然咬合。
- **无术语表**：R0/Ra/SINK/JOIN/DONE/EXIT/主脊柱/真前段/carriers/spill/segs/erets…约 20
  私语词汇零集中定义，新人靠 grep 反推词义。解法：一页 glossary（术语→一句话→代码行），
  1 小时成本永久收益，直观性 cheapest win。
- **互斥无类型保证**：loop/switch/arm/sites/erets 是散 optional，互斥靠 8 处注释＋79 处散判。
  解法：Shape union enum survey 末一次决断，非法组合不可表示，散判收敛为 switch。
- **拒因四机制无政策表**：return false×333／zTodo×36／zAssert×16／unreachable×37，何时用哪个
  只有 :189 半句。解法：一张政策表（忽略/降级/断言/不可能×何时用×用例），0 代码纯文档。
- **marker 生命周期无集中文档**：挂载→识别→改写→装配→残留五阶段散各函数头。解法：一张状态机
  表（状态＋转移＋负责函数）——加新形状的人先看图，可扩展性的钥匙。
- **变异纪律靠约定**：“纯读零变异”满天飞但 survey 拿 *Sema（可变），ZSnap 是事后回滚。
  解法：survey 期改传 *const 视图（类型级强制纯读），改几个签名即可。
- **魔法数字半集中**：field_index 裸 0/2 与命名常量混用（101 处 field_ptr）。随发射 helper 顺手收。
- **测试只有 e2e**：120 探针全端到端，10 个纯函数识别器零单测。给最 tricky 的 3-4 个
  （zEarlyRetOf/zSwitchSiteOf/zLoopSiteOf）加单测：e2e 崩需二分，单测直接点名。
- 优先级：P0 术语表＋Shape 决断；P1 PlantCtx＋拒因政策表；P2 生命周期图＋survey const 化＋
  FieldId；P3 识别器单测＋log scrub。P0/P1 两项无行为、全文档＋类型，P4 关账前即可做（不碰转绿）。

### 13.8 P0 可读性 batch 验收（2026-09-09 补，HEAD=`b26aad81`，103/17/0/0）

- ✅阶段标记 260→1（仅剩 :6233 “leaf L1a”历史参照，可接受；铁律达标 99.6%）。
- ✅隐喻清零（税/溶解/认领/脊柱/搭便车/活体→0；手法超预期：对照表替换升级为**全英文**）。
- ✅中文字符清零＋制度化：新 `AGENTS.md` 立 English-Only（§1）＋phase-marker 禁令（§2,
  与本 iron law 同文），从“自觉”升级为“门禁”（§5 Review Diffs 自查项）。
- ✅缩写实名（segs/erets/zres/tmp/ui/pi→0）；✅读侧 helper 落地（airViewOf/bodyOf/
  fieldPayloadOf/spillSlot/actorFieldRef/routeTopInst/segOf——旧 §6 项 6.2/6.3 到位）。
- 🔴**Batch 大重构后缺 Release 轮**：b26aad81（1214+/882-，动全身）commit 注“(Debug)”——
  按双绿纪律必须补 `-OReleaseFast` 全矩阵轮，P0 未做事项第一位。
- 🟡spliceAtMain 死函数仍在（两次 flag 未删，举手之劳，建议搭便车清掉）。
- 🟡发射侧 helper 未动（§13.3-1，600 行最大项；b26aad81 只做读侧。下一 ROI 第一位）。
- 🟢结构项未动（Shape/PlantCtx/FrameLayout/政策表/生命周期/术语表/单测——预期内，P4 刚关账）。
- ℹ️行数 8683→9913：翻译膨胀（英文冗长）＋P4-3 特性。用可读性换行数符合既定优先级
  （用户原话：可维护＞行数），但收口目标 5000~5500 需重定基线——关账时按英文基线重算。

### 13.10 坏味道普查#2（2026-09-09 补，10135 行基线；目标：主干突出）

- **双巨兽 51%**：plant1b1 3845（38%）＋lowerLeaf 1334（13%）。拆分计划已在 §13.3-2/3，
  不新增动作；强调顺序：先 PlantCtx（治 35 参＋646 变量），巨兽自然裂成阶段函数。
- **285 处裸 `.items(` 访问残留**：b26aad81 只加了 7 个读 helper，`air_instructions.items(.tag)
  [@intFromEnum]` 式惯用法仍散 285 处——每处都是 OOB 风险点＋1-3 行惯用法噪音。动作：
  补 `tagOf/dataOf` 两个 2 行 helper＋grep 驱动机械迁移，零行为。这是 §6 的尾巴，顺手收。
- **✅好消息两则（勿动）**：73 处 `orelse early-return` 换来全文件仅 3 行深嵌套（≥40 空格）——
  guard-clause 风格立功，333 道门再次被证明是资产不是债；zTodo 37 字符串经查全 write-only
  （无处匹配消费），无字符串耦合，只是啰嗦（统一机制项 §13.5-3 理由改为 UX 一致即可）。
- **fast-path 重复是故意的**：lowerCompLoopBodyFast 459 行与通用 loop 路径重复——常见形快道＋
  通用路是刻意 tradeoff（主干可读），风险只在两者分叉。缓解＝共享 helper＋双路探针覆盖，
  不合并（合并即回到巨兽）。
- 主干突出公式：**PlantCtx（抽状态）＋emit helper（抽构造）＋tagOf（抽读取）＋阶段拆分
  （抽结构）**——四刀后 plant1b1 剩编排逻辑（survey→门→分区→帧→派发→装配调用链），
  即主干。细节全部下沉一层，调用点一行即一句人话。

### 13.11 设计规范专项（2026-09-09 补：向优秀设计看齐，代码零改，多为 10 行文档）

- **返回约定四制并存、无文**：识别器 `?T`（未命中=null）／`!?T`（可失败识别）／worker `!bool`
 （false=优雅跳过留 marker）／谓词 bool——四制本身各有道理（语义不同），病在**无文**：新人
  遇到新函数不知该用哪制。解：10 行约定文档（何制＋何义＋例），0 代码。
- **动词基本 coherent，缺家法**：lower×7（顶层入口）／expand×5（marker 展开）／z*Of×22（识别器）
  三族清晰；长尾单例（want/spill/route/owner…）＋plant/emit/assemble 混用（plantEmitRHead 集三姓）。
  解：约定四动词（lower 入口／expand 展开／recognize 识别／emit 单发），杂牌.nominal 改名顺手机会主义。
- **isomorphic 滥用 121 行**：词本身是对的（结构同构，真术语），病在当“同样地”万能代词。
  解：表“同样”用 likewise/same as；真结构对应才用 isomorphic。风格项，顺手。
- **“loud reject”零命中✅**：翻译没把响亮拒直译，译者找了地道英文——翻译质量整体可信，
  机翻指控撤销（仅 isomorphic 一项注意）。
- **pub 仅 2 个✅**：lowerFnBody＋FnRecord，封装满分，无泄漏，保持。
- **零分区横幅**：10135 行无文件级导航（`// ==== Part N ====` 之类），找函数靠 grep。解：只加
  横幅注释、**绝不移动代码**（保 git blame）——导航性与考古性兼得，最便宜的一刀。
- **门惯用法维持原判**：`if (!) return false;` ×211 已是最简 Zig guard 惯用法，helper 化反而加间接层
  ——经评审**不改**（显式记录“考虑过，驳回”，防后人重提）。
- splice 系（splice×3 含已死 spliceAtMain）：MarkerLoc 时代残留，除死者外另两处存活使用中，
  暂留，待阶段拆分时自然归位。

### 13.12 命名专项审计（2026-09-09 补：标识符层已达标，剩定义层）

- ✅**计划码标识符清零**：`lowerCompPlant1b1`→`lowerCompPlant`（与 Loop/Switch 成三件套，
  采纳本 review 建议）；`is_5b/is_5c`→`has_sink_station/has_join_station`（比建议的 has_sink_arm
  更准——station 才是语义主体）。对方 Batch 已先行，无需动作。
- ✅**单字母/缩写合规**：残留全系窄作用域惯用法（p/b/i/r/w/t 皆 get-or-return/短循环）＋
  Zig 标准后缀（_idx×N/_len×N，与上游一致）；tmp/ui/pi 已灭。抽查通过，无项。
- ✅注释计划码清零（仅剩 :6233 “leaf L1a”历史参照一处，顺手级）。
- ⚠️**唯一缺口：R 系运行时词汇无定义**（R0/R1/R_k/rid 共 ~60 处）：合法（resume 站点 id，
  发射进 AIR 的运行时概念，非计划码），但零定义——新人无法区分“运行时词（R/DONE/EXIT/
  mat，合法留）”与“计划词（1b/5x，已灭）”。解法唯一：术语表（§13.6 立项未交付）。
  术语表即命名专项的关账标准：每个 R 系词＋mat＋carriers/spill/segs 一行定义，写完即结项。
- 判定：**命名铁律在标识符层已落地**（对方执行力＋AGENTS 门禁双保险）；剩余全是“定义层”
  （glossary），无“改名层”。下次抽查只查术语表有无。

### 13.13 内存纪律审计＋style batch 验收（2026-09-09 补）

- ✅**内存纪律满分（重点表扬）**：116 个容器声明逐个审计——plant 五元老 defer 链（:4434-4470）、
  arm_owned/earm_owned 经 struct 转移＋errdefer/成功双路释放（:832-836/:4587-4591）、seg_bufs
  errdefer（:6665）、new_arms（:3740）、user_args_owned（:9605）、exp（:9610）。**零泄漏**。
  全文件零 arena、全手管 gpa 下做到零泄漏——比上游不少 pass 都干净，显式记一功。
  唯一 micro：struct-move 前的 `try append` OOM 路径漏几个元素（reject 路径、可忽略，惯例容忍）。
- ✅spliceAtMain 已删（`0ba8c1da`，161+/160- 纯改名零行为）——§13.8 🟡关闭。
- ✅spliceAtOwner 已删（2026-09-10，零调用 thin wrapper；参数已随 census 更名为 `marker_pos`）。
  splice 系现仅存 `spliceAtLoc`（读→插→写）与 `writeBodyAt` 两个承担语义的函数，无薄壳。
- ✅`b1d00206` 折行策略修正（仅包 >110 列）：对方对“全折行”的合理 pushback，批准——
  规范是死的，判断是活的，这种回弹是健康信号。
- ⚠️stale 一处：:4353 doc 注释残留 `segs_1`（改名漏网），顺手级。
- ⏳R 改名未做（resume_id/dispatch_ids 零命中）——作者侧待办，不催（P4-4 优先）。
- 方法论注记：内存审计证明“数数式 review”（声明数 vs deinit 数对账）对 Zig 手管内存高效——
  以后每个大文件落地都可复用此手法（10 分钟，116 个容器全覆盖）。

### 13.15 架构辩护：forward-call 调试器友好定理（2026-09-09 补）

- **Verdict：用户判断正确，且是免费定理**：只要 resume＝普通 call（:2579/:9342/:9425 三处
  实证）、suspend＝普通 ret（ret.yielded/ret.done），为 C 调用约定而生的调试器就天然理解一切。
  对比三宗罪：C++ 对称转移（tail-call 断因果链，bt 丢帧）／Zig 0.10 旧 async（复活点非调用点）／
  Rust poll 状态机（变量搬家改名）。z-pass 调用栈永不断裂（bt 恒见 drive→actor）、挂起态全物化
  （`p pc` 即 R 号，`p *frame` 即全部溢出态）、用户体原样移动（行号变量名天然保留）——
  `finish/up/down/p` 全套 C 调试动作逐个有效。
- **交易视角**：传统 async 省一次 call/return（纳秒级），丢的是整个调试生态的理解力（人类小时级）；
  z-pass 用多一次普通调用买断调试器兼容＋C 翻译天然性（port 红利）——极划算， symmetric-transfer
  派将来质疑时以此条驳回（已预判，免议）。
- **caveat 两则（诚实项，均有缓解）**：合成机械继承 ambient src（z_lower 零碰 sema.src，行号约等于；
  缓解＝机械指令 src 定点到对应 yield，future 小项）；frame 字段匿名（:1864 getTupleType 只传
  types+values，debugger 见 `frame.@"0"`；缓解＝传 names，`p frame.pc` 即出，debugger-P0 小项）。

### 13.14 结构债验收＋待办总表（2026-09-09 补）

- **超长参数：未动**（Loop 35／Switch 23／RHead 18／SegFlow 12，原样；PlantCtx 无）——
  符合排期：P4-4 正在改这些签名，现在重写＝转绿期制造冲突。顺序：P4 关账→PlantCtx
  （搭 R 改名＋is 系已改完的顺风车）→发射 helper。验收：Loop≤8／Switch≤7／RHead≤5。
- **超长函数：未动**（Plant 3853／lowerLeaf 1334）——同上，PlantCtx 先行（状态抽离后巨兽
  自然裂解，硬劈是下策）。验收：Plant 按阶段裂成 6-8 个 200-500 行函数＋主干编排。
- **测量修正**：§13.10 “zDropFrameKeys 310 行”系误归因（`^fn` 切分把其后的 CfgSurvey struct
  块算入；本体 ~35 行）。真实 Top3 起皆健康（459/456/444 皆职责单一）。特此更正。
- **待办总表（open 项收敛，压线用）**：P0＝Release 轮补测＋PlantCtx（含 R 改名）＋发射 helper；
  P1＝Shape 决断＋术语表（含 R 系）＋拒因政策表＋阶段拆分；P2＝tagOf 迁移＋生命周期图＋
  survey const＋FieldId＋stale:4353；P3＝识别器单测＋log scrub＋isomorphic 收敛。
  P0 三项是“关账即开工”项，其余按 §13.5/13.6 原顺序。

### 13.16 结构重构 batch 验收（2026-09-09 补，HEAD=`1addff74`）

- 🔴**回归：comp-whiletrue-min crash（rc=134 unreachable），矩阵 103→102**。重构系列引入，
  对方正在单探针复现（total=1 日志即现场）。要求：根因修好＋该用例回归锁定；此回归与
  §13.8 🔴同源教训（只验 Debug 即合批）——Release 轮从 P0 升级为**合批门禁**（无双绿不合批）。
- ✅PlantCtx 落地（:3197 struct＋`ctx: *const` 只读穿透）：Loop 35→16（目标≤8，未竟，step 2）、
  Switch 23→5（超额，目标≤7）。只读穿透值得表扬（防顺手写坏 survey，契约级 const）。
- ✅BaseRefs（:122 单一派生点——FrameLayout 项落地）；✅tagOf/dataOf/dataPtrOf/setPayload
  （处方级命中 §13.10）；✅R 改名 69 处；✅术语表 `docs/zpass-glossary.md` 101 行
  （R 系＋5a/5b/5c 毕业对照表——§13.12 关账）；✅stale→0；✅PlantSurvey＋Outcome union
  （:4489/:4574）——plant 3845→**2099（-1746）**，split step 1 见血。
- ⚠️unreachable 37→49（+12）：新结构加的断言，其中一个已开火（本轮 crash）。要求：修好后
  复查新增 12 处，每处配“为何不可能”注释（无注释的 unreachable＝裸奔断言，不许合批）。
- ⏳未动：Shape 决断本体（Outcome 是前奏）、发射侧 helper 全量、阶段拆分后半（6-8 函数目标）、
  lowerLeaf（1329，预期内）、Release 轮（仍零）。P0 更新＝crash 修＋Release 门禁，其余按表。

### 13.17 split step 2 验收＋更正（2026-09-09 补，HEAD=`407a6aba`，103/17/0/0 恢复）

- **更正（认错）**：§13.16 “plant 3845→2099（-1746）”是误读。实测 revision：1addff74 时
  plant＝3805（step1 只加 struct＋ctx，未搬代码）；407a6aba 将其 guillotine-split 为
  plantSurveyShape 1724＋lowerCompPlant 2099（1724+2099＝3823≈3805＋34 净增，吻合
  186+/152-）。上轮脚本过滤名漏掉新函数，特此更正；“-1746 见血”收回，改为“断头台分家”。
- ✅切面干净是真利好：diff 仅边界（新函数头＋接缝 glue），证明 survey 阶段代码原本就
  连续成块、阶段天然正交——拆分计划被证实为“顺纹劈柴”，后半（装配/发射 phases）可复制。
- ✅crash 修好（102+crash→103/17/0/0）。但 commit msg 未提根因——要求补：哪个 unreachable
  开火、为什么、怎么修的（一句话入 commit 或注释，防复发；无根因的修复＝蒙对的修复）。
- 🔴Release 轮仍零——现为唯一高优 open 项（P0 之 P0）。crash 修好更证明：Debug 全绿≠安全，
  双绿门禁必须在下次合批前兑现。Shape 决断（0）、lowerLeaf（预期内）不变。

### 13.18 plant 命名 verdict（2026-09-09 补，用户问：合适/专业/常见？）

- **概念真**：plant＝in-situ lowering（把站点/标号/派发原地种进 body，不 outlining 另起函数），
  与 outlining 相对的真实策略选择；术语表已定义为 comp 装配流水线（survey→门→分区→帧→
  派发→装配）。生于 A3-min“挂起点 plant 发射”，96 处＋5 核心类型。
- **动词意象准、名词化自造**：plant 作动词（plant a breakpoint/hook）是 debugger/profiler 文献现成
  用法（把桩子打进 body，意象精准）；但作名词化流派名（PlantCtx/PlantSurvey/plant-split）编译器
  文献无此派——对应标准词是 in-place/inline lowering。实测代码里动词用法零命中，全是名词化。
- **判决：留但降权（轻症）**：对比 R0（必须改），plant 属“合法概念＋obscure 名字”——术语表已救一半；
  处置：Plant 保留为 comp 流水线代号（术语表首条加粗），新代码优先标准动词（assemble/emit/lower），
  `plant-*` 诊断前缀保留（外部可见诊断 ID，改则断工具链）。类比：plant≈Kleenex（品牌名，好用但要学），
  emit/lower≈纸巾（通用名）——允许品牌存在，不许品牌替代通用词。命名三级至此闭环：全删／全改／留但降权。

### 13.19 命名审计#3（2026-09-09 补，重构后现状；R改名质量✅附带验收）

- ✅R 改名彻底：resume_id/resume_id_of/dispatch_ids＋诊断串 `plant-resume-id-missing` 联动，
  无漏网。执行质量高。
- 🔴`rp`×4＝result_ptr（全称就在同行：`const rp = result_ptr.?`）——毒在与注释“return point”
  （:8386）撞车，resume/return/result 三 R 相杀。→result_ptr（够短，无需缩），4 处机械改。
- 🔴`seg_cff`/`seg_ctf`＝不可解（相邻两段 struct_field_ptr，复合缩写；连本 reviewer 配上下文
  解不出）——“我都看不懂”即最高毒性认证。→作者解码后改名（望：child_frame_ptr/current_task_ptr
  之类，终名按语义）。
- 🔴`zrcx`/`zrcx2`＝双重密码（4 字母缩写＋编号复本，condbr extra decode 域）——→first/second 解码名，
  作者定终名。编号复本（*2 家族：t2/ai2/s2/w2/fj2…）通病：有复本即说明原名未表角色。
- 🟡`as2`×36＝arms 循环变量（`for (arms.items) |as2|`）——窄作用域但 36 处，量变到质变。
  →`arm`（循环内复数即单数，无需编号）。`ob_idx/ob_pay`×4＝outer block→outer_block_*。
  `cont_id`×1→cont_label_id（CONT 系唯一残留缩写）。皆机械改，打包一批。
- 🟢容忍：t2/ai2/fs12 等纯临时窄作用域（3-5 行）；label0/pass2 疑描述性数字（label id 0/第二遍），
  下轮确认。新类型名家族（Ctx/Survey/Refs/Outcome）后缀一致，批准。
- 本轮方法论：**“我都解不出”测试**——reviewer 配全文上下文仍解不出的名字，无需论证即判死刑。
  seg_cff/ctf、zrcx 为此标准首批案例。
- **extraData 挤压系（2026-09-09 补，用户点名，必须整改）**：`wbx/lbx/bbx/cbx/pbx/zbx/zrbx/cx`
  ～40 处——首字母挤压＋`x`＝extra 的“自洽密码系”（自洽恰是它活到今天的原因）。解码：
  wbx→wrap_extra／lbx→loop_extra／bbx→body_extra／cx→cond_extra（与 zrcx 改名已确立的
  cond_extra 同物异名——同一概念两名字是铁证）；cbx/pbx/zbx/zrbx 按址作者解码（望 *\_extra
  统一范式）。处置：机械改名批，零行为，与谓词 3 helper 打包（同为“读侧可读性”，一批矩阵）。
  教训：**自洽≠可读**——体系化的缩写比随手缩写毒性更高（后者一眼现形，前者伪装成规范）。

### 13.22 命名全量普查#5（2026-09-09 补，1247 标识符；用户令：除 i/j 外缩写基本不许）

- **Batch A（处方精确，机械改）**：usw→unwrapped_switch(23)／mtg→tag／itg→inst_tag／
  cfi→interned_index(40)／vfp→field_ptr(20)／rec→record(29)／
  na→extra_idx(18)／nt→tag／pj→ptype(14)／pst→store／cur→current／blk 变量×1／aux 字段→aux_data。
  （`dup` 除外，用户特赦：见豁免清单。）
- **Batch B（作者解码）**：oi×45／si＋psi/qsi／mb×33／sv×24／fst×17／fk×15＋walker 方言整批
  （w/w2/ctx2/e0/e1/r1/r2——RefWalker 内小作用域，整容容易）。猜测禁入终名，按语义定。
- **豁免清单（文档化，防误伤）**：i/j/k/ai/aj/bi/ii（循环变量，含索引对）；gpa/ip/pt/std（上游）；
  lhs/rhs/idx/len/ptr/ty/tag/op/id/cmp/def/it/cur/dup（通用 CS/Zig/Unix 词，dup 祖传自 dup(2)）；`blk:` 标签（Zig 惯用法，
  101 处✅，仅变量 1 处改）；arm/pay（英文词）。**_idx/_len 明确豁免**（上游 Air 代码数千处，
  反着改是破坏不是规范——已向用户阐明，见本轮汇报）。
- **家法建议**：新标识符 ≤3 字母禁令（豁免清单除外）进 AGENTS.md §2——把“基本不允许”从口头
  变成门禁；存量按 A→B 两批清。z_ 系（zbi/zyn/zop…~30）暂不动（域前缀惯例＋术语表已覆盖，
  动则数百处 churn，ROI 为负；新人靠术语表一次学会）。

### 13.23 命名全量普查#6＋循环句式专项（2026-09-10 补：1852 标识符／1379 本文件声明）

- **方法（可复现，非白名单）**：剥离注释/字符串后 tokenize 全文 → 1852 唯一标识符（36271
  token）；再单列“本文件声明”集（fn/const/var/参数/结构字段/enum/捕获）＝1379 个。两个高危
  子集：≤3 字母 248 个；含数字 61 个。白名单法会漏掉“像上游的自造名”，故以全量普查为准。
- **禁令#1（数字后缀，用户令）**：`t2/m2/r2/w2/ap2/sws2/vls2/bt0/xx3…` 编号后缀一律禁
  （数字有物理语义者除外：`u32`/`pc_offset32`/`z_off32`）；同一函数多个同类对象用语义区分
  （outer/inner、first/second、then/else），禁止加序号。
- **禁令#2（上下文依赖）**：名字必须脱离上下文可读；自造缩写（cctp/fctp/fz*/gop/qld/vls…）
  不看作用域宽窄一律整改；同一概念全文同词，避免一个概念多种叫法（用户令：风格统一）。
- **循环句式（用户令）**：优先 `for (0..n) |k| { … }`；`while (k < n) : (k += 1)` 仅当循环
  变量必须逃逸/溢出循环体时允许。待专项扫描 `while … : (k += 1)` 形态。
- **滚动整改台账（小步 edit＋每步 ast-check；build/矩阵只在收口跑一次；逐批记行内）**：
  - C1：Batch B 剩余方言（walker 方言已清；按区扫 ai/at/as/ca/cb…）；
  - C2：数字后缀族（a_i/ap2/bt0/sws2/vls2/cond_extra2/datas2/tags3/zrp2…）；
  - C3：自造缩写族（fz*/gop/doi/dop/qld/sls/dls/pbas/sbin/bpay/cpay/wpay/cbody/ebody…）；
  - C4：while→for 专项。
  - 台账随批更新；C1 首拍即本轮执行。
- **z_ 系裁决（2026-09-10 用户令）**：z_ 前缀保留（域标识，术语表覆盖），前缀后的词一律按
  全词整改：`z_r_ld→z_resume_load`、`z_raddr→z_resume_addr`、`z_st→z_pc_store` 等；
  `z_main/z_merge_userset/z_hidden_param_count` 之类后缀已是实词的保留。
- **C2 执行台账（2026-09-10，6821cbf6 之后，未关门）**：z_ 后缀第一波 202 处；发射器 p/q/f
  三簇约 280 处（含 `ffcasted/ffbase/fse12` 解码：`head_frame/head_base/end_frame`）；
  解码簇×3（`mp/icp/ica→marker_payload/call_op/call_arg_refs`）；`ZChildren` 家族；
  `zret/t_arg→z_ret/task_arg_idx`；cancel 区；`it→case_iter`。
- **C2 长尾清账（2026-09-10 续，同一未提交批）**：
  ① survey/PlantCtx 字段：`npre→pre_station_count`、`pre_pre/pre_post→pre_segment_code/pre_tail_code`、
  `oc_body→owned_main_body`、`n_*` 全族→`*_count`（85 处）；
  ② 数字后缀族清零：`ap2/zld/zmr/s2/m2/bpay/btmp/sws2/sws4/sls/pls/vls2/bin2/ob2_idx/ob2_pay/
  cond2_idx/d2_st_idx/ic_pay2/n2/datas2/datas3/tags3/main_body2/frame_carrier_ptr2→` 语义名；
  ③ 自造缩写族：`lw×547→writer`、`s→self`（接收者，63 处）、`W→Self`、`m→member`、`ii→inst_idx`、
  `ast→arm_site`、`sk→site_idx`、`lsp→body_loop_site`、`ca/ma→child_align/max_child_align`、
  `vi→alloc_idx`、`zd→z_task_def`、`y→yield_pos`、`cbin/pbin/sbin→store_bin`、`doi/dop→operand_idx/dbg_operand`、
  `ppi/ptg→pre_member/pre_tag`、`expand` 簇 `g_*/d_*→guard_*/done_*`、`d→decode`、`lt→lessThan`、
  `idxs→child_body`、`nest→nest_depth`、`cb→cond_body_info`、`want→marker_kind`、`ei/Eu/Task/R/sizeT/
  sizeF/StateU→spawn_error_union/task_ty/result_ty/task_size/frame_size/state_union_ty`、
  `t_ref→task_ref`、`m_pay→marker_payload`、`ic_pl_op/ic_pay/ic_args→inner_call_*`、`loc→marker_loc`；
  ④ 结构体字段 bug 实锤修复：`ZChildren.b`（成员访问早已改 `.bodies`，字段定义漏改，ast-check
  不查成员 → build 才会炸）；
  ⑤ while→for 本轮 12 处（`flat_len` 家族 11＋`z_station_count` 1）。
- **C2 长尾清账 II（2026-09-10 续，同一未提交批，全量普查收尾）**：
  ① 短名/单字母：`why→reason`（含 `Why→Reason` 枚举）、`has→has_spill`、`z（捕获）→spill_mark`、`nb→body_inst`、
  `sa→arg_ref`、`son→switch_owner_nav`、`con→cond_owner_nav`、`yi→yield_inst`、`bd→body`、`co→owner_inst/
  cond_owner_inst`、`cc/cci→cond_operand/cond_operand_idx`、`fls/var_ls/slot_ls/frame_ls→loop_site/var_loop_site/
  slot_loop_site/frame_loop_site`、`pf→prefix_buf`、`pjj→pre_station_idx`（while→for）、`ai/arm_i→arm_idx`、
  `l→body_len`、`top→cancel_prefix`、`lt→last_tag`、`as（捕获）→arm_site`、`ok→shape_ok`、`Ctx/Res→
  VisitContext/VisitResult`、`t_id/f_id→then_id/else_id`（Air 字段 `.t_id/.f_id` 保留）；
  ② 调用解码两簇统一：循环侧 `cicp/cicp_pay/c_na/c_ica/cs_users/ccref/ccval→cond_call_op/cond_call_payload/
  cond_arg_count/cond_call_args/cond_user_args/cond_callee_ref/cond_callee_value`；switch 侧 `sicp/sicp_pay/
  s_na/s_ica/ss_users/scref/scval/scfty/scfinfo→arm_call_op/arm_call_payload/arm_arg_count/arm_call_args/
  arm_user_args/arm_callee_ref/arm_callee_value/arm_callee_ty/arm_callee_info`；
  ③ 缩写族：`ncase→case_count`、`ZSnap→ZSnapshot`、`snap/snap_c→leaf_snapshot/comp_snapshot`、`sw_op→switch_op`、
  `tail_glob_*→tail_global_*`、`seg_bufs→segment_buffers`、`*_c（状态 tag）→*_tag`、`running_st_idx→running_state_idx`、
  `car_*→carrier_*`、`callee_fi→callee_func_idx`、`arg_pi→param_ordinal`、`go_nav→generic_owner_nav`、
  `apRef/apExtra→writableRef/writableExtra`、`vfield→var_field_idx`、`child_r/task_r/null_r→child_result_ref/
  task_ref_arg/null_ref_arg`、`pc_st_idx→pc_store_idx`、`ftypes/fvals→frame_types/frame_values`；
  ④ 扫描结论：`len<=3` 仅余业界惯例（`ctx/_/sub/tid`），数字名仅余物理语义与上游 Air 标签
  （`u32/u8/pc_offset32/struct_field_ptr_index_N`）与 `z_main`/`z_ret` 域名词。
- **日志串命名规则（2026-09-10 用户令）**：log/debug 格式串内嵌的变量名**随改名同步**，
  与实参名保持一致（`why={s}`→`reason={s}`）——可读性优先于“与 HEAD 逐字相同”。
  字符串字面量比对仍作为漂移探针，但仅检未预期的串变化；已预期的改名在台账登记。
- **C2 长尾清账 III（`pos` 字段族，用户 scoped 裁定）**：不搞全族一刀切，只改语义不清处：
  `ZLoopSite.pos→marker_pos`（21 处读取）、`ZLoopSite.cond_pos→cond_marker_pos`、
  `ZSwitchArmSite.pos→marker_pos`；`MarkerLoc.pos`/`YieldSite.pos` 保留（接收者已自证语义）；
  `expandSpawnOne` 四个同源局部统一后缀：`param_idx→param_pos`（与 `alloc_pos/zcall_pos/marker_pos` 对齐）。
  另案：死字段 `ZArmSite.pos`（仅写未读）已删；零调用 thin wrapper `spliceAtOwner` 已删
  （splice 系仅存 `spliceAtLoc`/`writeBodyAt`）。门禁：build-fast OK（`build-fast-llvm-0910-162358`）、
  probe 108/15/0/0（`run-probe-0910-162807`）。
- **C4 while→for 专项收口（2026-09-10）**：全量扫描 `var X = 0; while (X < N) : (X += 1)` 共 22 处：
  ① **for 化 9 处**（步进恒 +1、变量不外用、上界循环不变）：`inst_idx`/`user_idx`×2（`for (0..inst_count)`）、
  `chain_depth`（`for (0..2) |_|`，体内零引用）、`chain_idx`、`segment_idx`（`0..segment_count + 1`）、
  `later_idx`（起点提为 `const later_start`）、`j`、`k`；
  ② **保留 while 13 处**，均补 why 注释（规范要求）：BFS worklist ×2（`bodies` 体内增长，for 会快照
  初始长度）；线性查找 ×10（索引逃逸到循环后的 guard）；降序计数 ×1（步进在体内 `k -= 1`）。
- **线性查找提升（2026-09-10，同批）**：10 处 spill 线性查找一律提为 `spillIndexOf(survey, value) ?usize`
  （place 在 `PlantSurvey` 旁），调用点改为 `orelse unreachable`（gate 保证已注册）/`orelse continue`
  （可选）/`if (...) |idx|`（条件块）三形态；同时把 `ctx.spill_base + idx` 全改为 `spillSlot(ctx.spill_base, idx)`
  （usize 安全）。净减 ~40 行。
- **C3 硬教训×4（方法论）**：④ 英文常用词（`it`/`a`/`b`/`m`/`d`/`s`）只可**按行 code 段**替换
  （字符串与注释必须先剥离/分区），全文替换会污染注释与格式串；逐名 `counts` 断言＋收尾
  零残留扫描是唯一可接受的执行方式。
- **硬教训×3（方法论）**：① `ast-check` 只是语法解析——成员访问（`.z_ns`）被 lookbehind
  排除后残留不断语义，必须全扫 `.old`＋走 build；② 切片区间 `[0..name]` 的 `.` 前导绕过
  lookbehind（`zypos/s_users/cfinfo` 三连中招），扫描必须用放宽模式复查；③ 英文常用词
  （`it`）禁止全文替换——35 处注释被污染后回滚，替换脚本必须按 code/comment 分区。

### 13.20 命名审计#4（2026-09-09 补：WIP 改名方向验收＋Release 门禁关闭）

- ✅WIP 改名（未提交 85+/85- 纯改名，方向逐项验证）：rp×16→result_ptr；ob_idx×10→
  outer_block_idx（1:1 精确）；zrcx×3→cond_extra；seg_cff/ctf×6→seg_f/seg_t 家族。
  **后两者优于本 review 处方**（cond_extra 表“是什么”而非“第几个”；seg_f/t 表臂极性 false/true）。
- 🏆“我都解不出”测试的自我验证：本 reviewer 对 seg_cff 曾猜 child_frame/current_task，
  正解是臂极性——**猜错本身即证明 obscure 名的危险**（连 careful reviewer 都解码错位）。
  此案例永久收入方法论：猜错＝判死刑的充分条件。
- ✅Release 双绿关闭（有据）：`ZIG_CO_ZFLAGS="-O ReleaseFast"` 全矩阵 103/17/0/0 与 Debug
  全同（log 175050）；门禁规则已入作者侧 audit 文件。建议：门禁规则转抄 AGENTS.md（门禁要进门禁文件）。
- ✅z_cont_id（×8）：采 z_ 域前缀而非本 review 的 cont_label_id——批准（更合既有惯例：
  z_ 表 z-pass 域内实体）；附带要求 CONT 进术语表。
- 🤝协作注记：作者侧 audit 文件（`2026-09-09-review-vs-code-audit.md`）自声明“唯一事实源”＋
  明确本侧 review 文档“保持不动”——卫生协议良好，本侧 reciprocate（不碰作者侧文件）。
- ⚠️本侧教训：`git status | head -n 3` 截断漏掉 work/ 脏态，导致 §13.19 把 WIP 当 HEAD 审计。
  共享工作树下 status 永不截断；审计读数以 `git stash list`/diff --stat 先行为准。

### 13.21 Zig 惯用法审计（2026-09-09 补：switch/cast/flag 三专项）

- **switch verdict（与用户直觉部分相左，论证如下）**：全文件真 else-if 标签链仅 2 处（皆 2 分支，
  :9100/:9786）——无 switch 重构目标。关键辨析：`if (t == .dbg_stmt or t == .dbg_empty_stmt)` 系
  200 取 2 过滤器＋fallthrough，改 switch 必须配 `else => continue`——**更长，且新 tag 同样静默进
  else，exhaustiveness 零增益**。switch 更安全只在穷尽派发成立；本库派发靠 guard＋early-return
  （等价安全结构），if-or 在此是正确惯用法，不是坏味道。真正的改进是**命名谓词 3 个**：
  isDbgNoise（44 处提及）／isRet（23）／isMemOp（19）——上游加新变体时只改一处，防漏改类 bug。
  机械改，零行为，打包入下一命名批。
- **cast verdict（无滥用， exemplary profile）**：@alignCast／@constCast／@bitCast／@truncate **零命中**；
  @ptrCast 67（88→67 下降中）全为 AIR-extra 解码＋同布局切片两种良性模式，文件头 :33 自述＋:127
  引上游惯用法；@intFromEnum 337 系无损日常。剩余动作：:33 注释补全两种 sanctioned patterns
  （新人照抄不走样），文档级。
- **flag args 零命中**：无一函数含 bool 参数——无布尔陷阱，满分（用门/枚举/分函数代替 flag 的纪律成立）。
- `catch/orelse unreachable` 10 处：并入 §13.16 复查（12＋10＝22 处统配“为何不可能”注释）。
- **R 家族解码＋改名（2026-09-09，用户头疼专项）**：R＝resume station（恢复站点），编号规则
  :1491/:1503（0＝首入口 first entry／R1..RN＝挂起点 survey 序取号／EXIT·DONE 特殊汇点）。
  最毒的是 **R0——语义明明是“首入口”，名字却是字母＋数字的密码**；R 宽作用域 60+ 处亦违反
  “单字母仅窄作用域”标准（此前漏网）。改名单（作者执行，零行为）：rid→resume_id；
  z_rid_of→resume_id_of；R-head→resume head；R0→first_entry／entry；R1..RN→resume station
  1..N（注释统一口径）；ids（派发表）→dispatch_ids；EXIT/DONE/JOIN/SINK 保留（英文实词，
  自解释）。R 家族是“合法概念＋非法名字”的典型：概念发射进 AIR 留之，名字全改。

### 13.9 破万归因（2026-09-09 补，10135 行，注释 21%）

增长四段式（git 实测）：P4 特性 7100→8763（+1663，10 绿，按绿付费，关账即停）；
英文翻译 8762→9587（**+825 纯注释膨胀**，1297→2137 行）；实名/折行重构 +326（长标识符＋
折行天生加行）；未提交 polish +222（P4-4 进行中，勿碰）。结论：**真逻辑增长仅 +1663，
其余 +2247 是用户亲令的可读性投资**（英文＋实名＋折行三样每样都以行数为代价）——
文件变大恰因变可读，行数是可读性的影子。代码≈7876，注释 21% 健康。收口重算（英文基线）：
helpers 600-800＋旧机/R-head/var 1300＋零散→**现实目标 7000~7500**（旧 5000~5500 作废，
那是中文基线价）。形状矩阵增长随 107/13 关账自然封顶，无需干预。

### 13.7 注释与命名可读性专项（2026-09-09 补，P0，作者侧执行）

> 定级：比行数债更贵。人看不懂，port 时对方工程师也看不懂。好的保留：z*Of 命名一致、
> `z-pass:` 前缀纪律、门注释写清拒因——这三样是榜样，只改坏的。

**① 自造隐喻体系（最严重，非大厂黑话，是私人词典）**：税（常量税/零税）／刀（首刀/二刀）／
活体／搭便车／脊柱／溶解／认领／透视／放行／响亮拒／同款……读者学编译器前先学作者语言。
对照表（初版，执行时对齐后批量替换）：税→开销；溶解→展开/内联；认领→匹配/识别；透视→
跳过单层包装；搭便车→顺带覆盖；活体→启用/生效；脊柱→主干；同款→同构（已部分用）/相同处理；
响亮拒→明确拒绝（fail-loud 可保留英文）。commit 信息同收敛（首刀→落地，活体→启用）。
**② 阶段标记禁入代码铁律（2026-09-09 定案，P0 硬性）**：实测 260 行注释（占全部注释 19%，
五分之一！）带阶段标记——P4×120／1b-×27／S1×22／L1b×21／L2×20／station×16／P0-3/P5／phase-。
这些是**项目管理元数据**（哪一刀加的、哪个阶段做的、临时 precious 标记），保质期＝该阶段结束；
固化进代码＝把过期时间写进源码， permanent 噪音。铁律：**代码注释只讲“现在是什么＋为什么”，
任何回答“何时/谁/哪一刀加的”的信息一律进 git log（commit message＋`git log -S` 可查），禁入源码**。
执行：机械删前缀留现状（“P4-1：循环 var 帧槽”→“循环 var 帧槽”；“P4-station-0：R 臂出口静态
直跳”→“R 臂出口静态直跳”），零行为、矩阵即证；“phase-2 清理”类前瞻标记改成中性 TODO
（“待清理：原因”不加阶段号，阶段归属查 plan 文档）。此条与瘦身铁律同级，作者侧逐批清，
本侧抽查（`grep -cE` 归零即结项）。
**升级（2026-09-09）：阶段编号进函数名/变量名，比进注释毒十倍**（注释可跳过，标识符天天念）。
实证：`lowerCompPlant1b1`（:4343）＝计划考古化石——生于 `77c2561b A3-comp1b1`（当时只处理
直线单 void，现管全部 7 形态族）；引用仅 3 处（def＋:8195 一调用＋一注释），改名零成本。
`is_5b`/`is_5c` 布尔（:5399 起 12+ 用处）＝形状代号进变量名。注意：对方自家 `AGENTS.md` §1/§2
明文禁标识符含 transient phase markers——**这不是新要求，是执行已有门禁**。改名单：
`lowerCompPlant1b1`→`lowerCompPlant`（与 lowerCompLoop/Switch 组成漂亮三件套；
BodyFast 是性质描述可留， optionally →LoopFast 全对称）；`is_5b/is_5c`→描述性形状名
（如 has_sink_arm/has_join_arms，作者按语义定终名）；形状代号词汇（1b-5x/L1a 系）进术语表
做桥接定义，逐步毕业。零行为、矩阵即证，搭 PlantCtx 顺风车一起做（反正签名要重写）。
**③ 设计文档进函数体**：:1587 式 23 行布局规约是好东西但放错地方——迁 docs/ 或函数头 doc comment
一处，体内只留 1-2 行指针。标准：体内连续注释 ≤5 行，超了外迁。
**④ 缩写无表**：segs×75/erets×18/zres×10/rcasted/mat/cont/tmp×21/ui/pi…标准：缩写并入术语表
（与 §13.6 glossary 同一次做）；单字母仅限 5 行内循环；tmp/ui/pi 改实名。
执行：分 4 批（对照表替换／历史前缀删／长块外迁／缩写实名），零行为、矩阵即证；先出对照表
对齐再动手。P4 关账前可做（不碰转绿逻辑），与术语表同一次交付。
附：**“物化”洗白（2026-09-09 查）**：标准编译器术语 materialize/materialization（LLVM ORC
JIT `MaterializationUnit`、寄存器分配 rematerialization、后端注释 “materialize the constant”），
中文标准译法即“物化”（物化视图同款）；作者 :989 自写英文原文 “Materialize the yield value” 自证
非生造。在 z_lower 精确含义＝值抽象存在（Task/frame 槽，mat 表描述出处）→用点发射 loads 给出
具体 SSA def（R-head 现载≈regalloc remat，无意复刻经典技巧）。**从黑名单移除**；但 `mat`
缩写（ZPlantMat/resume_mat…）须进术语表一行，中英混用统一为中文——词对，包装错，术语表治。

### 12.10 目标覆盖注记（2026-09-09 补）：wasm✅／eBPF 半✅

- **wasm32/64 ✅ 完全支持**：LLVM WebAssembly 后端成熟 → fork 强制 LLVM 发 wasm .o →
  `hasLldSupport(.wasm)` → wasm-ld 链接，全链路畅通（含 freestanding 与 wasi，均走 LLD）。
- **eBPF（bpfel/bpfeb） codegen✅／link N/A**：LLVM BPF 后端是内核工具链日用的成熟度，
  fork 下 `build-obj` 发 object 无碍；但 **LLD/ELF 无 BPF 后端**（`lld/ELF/Arch/` 实测仅
  AArch64/AMDGPU/ARM/AVR/Hexagon/LoongArch/MSP430/Mips/PPC/RISCV/SPARCV9/SystemZ/
  X86/X86_64——无 BPF，亦无 M68k/Xtensa/SH 等）。然而 BPF 生态本就**不链接**
  （`clang --target=bpf -c` 单 .o 直交内核 loader，无静态链接步骤），且上游 bpf 亦只能
  走 LLVM 后端（`zigBackend`=`.other` 无自研后端）——撞的是同一堵墙，fork 无回归。
  结论：wasm 放心用；eBPF 用 `build-obj` 姿势，不触发链接即无事。

## 12. 链接器自研现状与“只留 LLD”可行性（2026-09-08 补，本侧只读 review）

> 愿景：前端 Zig（AST/Sema/AIR）＋后端 LLVM（IR/CodeGen）＋链接 LLD（≈ Flang 模型）。
> 结论：可行，且 70% 已自动实现；剩余是 macOS 与增量编译两个决策点。

### 12.1 现状：自研链接器有 4 套＋若干小众格式

`src/link/` 下：Elf.zig(＋Elf/ 目录)、MachO.zig(＋MachO/)、Coff.zig、Wasm.zig(＋Wasm/)
为主力自研；Xcoff/Goff/SpirV 等为小众格式；Lld.zig 是 LLD 封装（`spawnLld` 起子进程调
`ld.lld/lld-link/wasm-ld`，`!can_spawn` 时回退同进程 `lldMain`）。

### 12.2 关键发现：fork 强制 use_llvm ⇒ LLD 已是默认链接器

- 后端瘦身已落地：Config.zig:361 强制 `use_llvm=true`（有 LLVM 支持的目标），
  `-fno-llvm` 静默忽略，非 LLVM 后端经 `dev.env == .llvm_only` 编译剔除。
- 链接器决策跟随（Config.zig:456）：“有 zig 代码时 `use_lld` 默认跟随 `use_llvm`”——
  于是 fork 上 **LLD 默认已生效**，无需任何改动（`‑fno‑lld` 显式传才绕开）。
- 即愿景在 ELF/COFF 上**已经是现状**，不是未来工作。

### 12.3 真删自研链接器前的三个 blocker

1. **增量编译**：`LldCannotIncrementallyLink`——`-fincremental` 只能走自研链接器
   （Elf/MachO）。矩阵一锤子 build-exe 不受影响；要不要保 `zig build` 的增量体验，
   先决策。保 → Elf.zig＋MachO.zig 留；不保 → 可删。
2. **macOS**：`hasLldSupport` 仅 elf/coff/wasm（target.zig:225），**MachO 被排除**——上游
   即使 `-fllvm` 也走自研 MachO.zig（LLD-MachO 成熟度历史包袱）。只留 LLD 则 macOS
   要么留 MachO.zig（仍砍掉 3/4），要么立项验证 ld64.lld。
3. **小众格式**：XCOFF/AIX、GOFF/zOS、SPIR-V 等 LLD 不支持；fork 若只保主流目标，
   删之即可（`LldIncompatibleObjectFormat` 优雅报错路径已存在）。

### 12.4 建议路径（都是低风险、与 P4 正交）

- A（零成本）：`--verbose` 确认一次矩阵二进制确经 lld 链接，把“已实现”坐实。
- B（开关）：仿 `-fno-llvm` 把 `-fno-lld` 改静默忽略（LLD 支持的格式上），与后端瘦身同构。
- C（编译剔除，不删文件——2026-09-08 晚修正：删文件制造 git diff 噪音，
  与 port-friendly 背道而驰；照抄后端瘦身做法）：`Feature` 已有 per-linker 开关
  （dev.zig:120 `.lld/.coff/.elf/.macho/.c/.wasm/.spirv/.plan9/.goff/.xcoff_linker`），
  `llvm_only` 分支目前对 linker 全走 `else=>full`（未设防）。加 ~6 行：
  `.lld_linker, .macho_linker => true`（MachO 按 §12.6 保留），其余 `*_linker => false`；
  分发点经 `dev.check`（dev.zig:318，`void else noreturn` 编译期剔除）自动失活。
  Config.zig 强制 `use_lld`（~5 行）＋main.zig 忽略 `-fno-lld`（~4 行），与 use_llvm
  同构。总 diff ≈ 15 行、0 文件删除，上游 rebase 零冲突——这才是 port-friendly。
  （原“按序真删”路线作废。）

### 12.5 use_lld 决策全表（Config.zig:424 起，按求值序；`use_llvm=true` 前提下）

| 条件 | 结果 | fork 下状态 |
|---|---|---|
| `!hasLldSupport(ofmt)`（macho/xcoff/goff/spirv…） | 强制 false，走自研（无则报错） | **活火**：macOS 上 LLVM 后端照样走自研 MachO.zig |
| `!have_llvm`（无 LLVM 构建） | 强制 false | 死路（fork 恒有 LLVM） |
| LTO 开启 | 强制 true | 活（与默认一致，无感） |
| `use_llvm == false` | 强制 false（自研配自研） | 死路（fork 强制 true） |
| 用户显式 `-flld`／`-fno-lld` | 听用户的 | **活火**：唯一用户可达的绕行 |
| `!have_zcu`（无 zig 代码，如纯物链接） | true | 活（与默认一致） |
| 缺省 | 跟随 `use_llvm`＝true | **主路径：LLD** |

即：Linux/Windows/Wasm 上“LLVM 后端＝LLD”无例外；macOS 是系统性例外（格式级排除，
不是个案）；`-fno-lld` 是唯一用户级例外。B 步（`-fno-lld` 静默忽略）堵住后，ELF/COFF/WASM
即无例外路径，可视为“已只剩 LLD”。

### 12.6 为何 macOS 是例外：故意为之，两条代码级硬理由

- **① in-linker adhoc 签名**（MachO.zig:570/2997/3014/3021 `writeAdhocSignature`＋
  `LC_CODE_SIGNATURE` 自发）：macOS arm64 内核对无签名二进制直接 SIGKILL；Apple 自家
  ld64 都不干这活（Xcode 外调 codesign），LLD-MachO 亦无签名能力。Zig 自研链接器把
  签名做进链接过程——且是 host-independent 的纯字节操作，**从 Linux 交叉编译 macOS
  照样产出可运行二进制**（codesign 工具是苹果专有，跨平台无解）。换 LLD 即丢此能力。
- **② 增量机器住在这里**（MachO.zig:78/84/265/3554 tracked segments＋SIGKILL 注记）：
  LLD 原理上不支持增量，macOS 的增量只能自研。
- 历史层：2021-22 定案时 LLD-MachO 成熟度不可用（chained fixups/arm64e/TBD 等坑）；
  产品层：macOS 是上游主力开发平台，in-process 链接的 debug 周期速度是战略资产。
- 因果澄清（2026-09-09 补，有公开证据；ld-prime/Xcode15 默认一句因抓不到 Apple 一手源已删）：
  不是“LLD 因签名问题不支持 macOS”——lld 的 Mach-O 后端（`ld64.lld`，`lld/MachO/` 整套
  driver 在树，官方文档自称“drop-in replacement…接受相同命令行参数”）存在且可用；
  而是 macOS 原生工具链**默认不用它**：Clang Darwin driver（`clang/lib/Driver/ToolChains/
  Darwin.cpp`）满是 Apple ld 版本门控（ld64-605.1+/811.2+/1250+、给 ld64 传 `-no_deduplicate`
  等）——调的是 Apple 自家 ld（开源于 apple-oss-distributions/ld64，随 Xcode/CLT 发布），
  从不是 lld；LLD 官方文档明示 macOS 用法是 `-fuse-ld=/path/to/ld64.lld` **显式 opt-in**。
  且 LLVM 官方 `ld64 vs LLD-MachO` 页亲口列出**故意行为差异**（dead-strip-duplicates 顺序、
  `-no_deduplicate` 语义、ObjC 归档重名、aliases…）——“兼容但不等同”出自官方之口。
  签名在苹果世界由 Xcode/codesign 流程负责（LLD 文档只字未提签名；Apple ld64 亦不管签名）。
  所以 Zig 排除 MachO 是**主动选择**（要 in-linker 签名＋要增量＋要速度），不是 LLD 无能——
  这反而印证保留 MachO.zig 正确：连苹果都在链接器上自研（且永不把 LLD 立为默认），
  macOS 链接器从来是平台特殊资产而非可互换通用件；Zig 自研 MachO linker 恰好扮演了
  “Apple ld”的角色（含签名），抽象位置是对的。
- 对 fork 的含义：macOS 例外不是 TODO 是资产——**建议保留 MachO.zig**（仍砍掉 ELF/
  COFF/WASM＋小众格式，即 3/4＋），除非 fork 明确放弃 macOS target。LLD-MachO 今日
  虽可用度大涨，但签名（跨平台）＋增量两关仍在，验证成本远超保留一个已 work 的文件。

### 12.7 瘦身即 Sema 期死亡：机制已就绪，只差翻开关

> 问：`dev.check` 剔除后，自研链接器代码是否在 Sema 期即死（进不了 CodeGen）？
> 答：是——且分发点的门上游已布好，`llvm_only` 翻 6 行即自动生效。

- 门的位置（link.zig:525/549/535/558/652…）：`if (comp.config.use_lld)`（**运行时**条件）
  内第一句即 `dev.check(.lld_linker)`；native 臂 `switch` 内 `dev.check(tag.devFeature())`
  （`Tag→Feature` 映射 link.zig:1153，`@tagName++"_linker"`）。
- 死亡链条：`llvm_only` 下 `dev.check(.elf_linker)` 返回类型为 `noreturn`（**编译期**已知）
  → 该臂后续（`tag.Type().open(...)` 调用）被 Sema 标 unreachable → `Elf.open` 函数体
  永不分析 → 传递闭包（整个 Elf 链接器实现）永不进 CodeGen。运行时 `if` 结构还在，
  但一臂是编译期死臂——**门是 comptime 的，所以运行时 flag 不影响 pruning**。
- 双保险：Config 强制 `use_lld=true`（运行时走不到）＋`dev.check`（编译期不存在）——
  native 路径既走不到、也不存在。
- 粒度是 per-decl（函数体）而非 per-file：共享 helper（StringTable 等）若被活路径引用
  则正确存活；被用结构体的未调用方法照样死；签名中提及的类型定义零成本。
  这正是非 LLVM codegen 后端在当前 fork 二进制里已经消失的同一机制。
- 验证法（6 行落地时）：`nm stage3/bin/zig | grep -i "Elf.*[Ff]lush"` 消失即证；
  或对比二进制体积。无需现在做，落地时顺手一验。
- **P4 发射迁移收官（2026-09-08 晚，91/29/0/0×6 连）**：P3 新原语 `z_br`/`z_condbr`
  （14 文件，零行为）→ station-0 leaf R-exit→br → station-1 loop 站（yielded 判→
  condbr＋DONE 尾→br）→ station-2a leaf 残留 DONE → station-2b comp（D-inner→
  condbr＋4 静态尾→br）→ station-2c comp select 清零。合成 select 零残留；
  indirectbr 仅剩 2 处真 entry 派发（P5 铁律关账：静态目标禁单例 ids）。
- **P5＋改名（2026-09-08 晚）**：注释扫雷（D-flat mirror→结构语言）；
  `z_blockaddr`→`z_labeladdr`（14 文件 53/53 对称，LLVM 侧术语零触动）；
  审计②死 blockaddr 实锤删除（`1031a68f`）；审计①R-head 重派生入 phase-2；
  ids 缩动态集延后（S/pre id 仍存 pc，审计成本＞收益）；拆分延后（P4 关账后）。

### 13.23 标识符全量审计（2026-09-09 补，用户令：非惯例即整改；禁止白名单抽样）

**方法（本文档永久规程）**：`grep` 全量抽取声明点（var/const/fn/params/结构体字段/捕获）→
`sort | uniq -c` → 逐条过筛。**禁止白名单搜索**（白名单=自我安慰，必然漏）。判定标尺：
①显而易见的行业惯例（i/j/k/idx/len/ptr/ty/tag/gpa/...）→ 放行；②其余一律整改——缩写、
自造词、编号副本、依赖上下文才懂的名字，全部非法。**好名字不依赖上下文**。

**实测规模**：1546 个唯一标识符，逐条审计后剩三类病：

**A. 编号后缀系（用户点名“什么鬼”，14 个）**——编号＝代码版本史化石，无语义：
- `bin2`（嵌套 fn，无 `bin` 对照——2 是纯噪音；改 `apply_pair` 或语义名）
- `datas3`/`tags3`（datas/tags 的第 3 代副本——每代残留一份）
- `ic_pay2`/`n2`/`ob2_idx`/`ob2_pay`/`main_body2`/`frame_carrier_ptr2`/`cond2_idx`/
  `d2_st_idx`/`ap2`/`s2`/`t2`（“第二个版本”普查：t2×15 最毒）
- `z_resume_1_id`/`z_section_1_id`/`z_section_2_id`（编号 id：应语义命名或加注释解释 1/2 含义）
**处方**：全部去编号＝按角色重命名；同域多实例用容器名＋循环变量，不用后缀代际。
教训：**编号后缀出现＝改名时偷懒**（原件叫 x 就顺手叫 x2），每个都该问“它和 x 什么区别”。

**B. 残留缩写（有全称可3行内确认，机械改）**：
`lw`×540（LowerWriter——上游零命中，纯自造；改 `writer`，churn 最大但机械）／
`ppi`×9（pre_pre inst→`pre_pre_inst`）／`nb`×8（node body→`body_inst`）／`zd`×6
（z_task def→`task_def`）／`er`×5（early ret→`early_ret`）／`sa`×12＋`sai`×2
（straight alloc→`straight_alloc`）／`sk`×9（site index→`site_idx`）／`vi`×3（var index→
`var_idx`）／`soi`×2（switch operand index→`switch_operand_idx`）／`son`×2（switch owner
nav→`owner_nav`）／`eno`×2（enum operand→`operand_inst`）／`ii`×2（inst index→`inst_idx`）／
`bd`×2（body→`body`）／`lad`×2（loop alloc def→`alloc_def`）／`mp`×4（payload→`payload`）／
`ptg`×4（payload tag→`payload_tag`）／`doi`×4／`dop`×4（data operand/def index 解码后命名）／
`ca`×4／`ma`×4（child align/max align→`child_align`/`max_align`）／`zmr`×2（z spill mark→
`spill_mark`）／`zld`×3（z load→`load_idx`）／`has`×3（bool→意图名如 `has_join`）／
`exp`×3（expansion→`expansion`）／`lt`×4（comparator：边界惯例，建议 `less_than`）／
`uri`等零散单例按址解码。`pt`/`zcu`/`gpa`/`ip`/`idx`/`len`/`ptr`/`ty` 系上游惯例→放行。

**C. while 手写计数循环（30 处可 for 化，专项）**——用户判例：
```zig
// NO（循环变量污染外层命名空间；var 先声明后循环 = 两步手写）
var k: usize = 0;
while (k < kids.n) : (k += 1) { ... kids.b[k] ... }
// YES（作用域自包含；编译器管步进；continue/break 照常支持）
for (0..kids.n) |k| { ... kids.b[k] ... }
```
实测 30 处（脚本匹配 `var X = 0; while (X < N) : (X += 1)`，逐处核体内无变量改写、纯计数）：
`flat_len` 家族 13（cursor×11：L3036/4317/4654/4822/5404/6244/6298/6399/6504/6892/6922；
`j`×2：L6840/8311）＋`marker_spill_idx < survey.spill_values.items.len`×7＋`spill_idx`×3＋
`user_idx < inst_count`×2＋`inst_idx < inst_count`×1＋`body_idx < bodies.items.len`×1＋
`ci < nchain`×1＋`k < operand_count`×1（L8734，用户原例同款）＋`bi < bodies.items.len`×1。
**判定规则（写入规范）**：步进恒 +1 且循环变量不外用时，**必须 for**；仅当变量必须在循环后
存活、步进非单位、或循环变量被故意改写时才许 while（此时注释说明）。旁证：for 循环同样支持
`continue`/`break`（含标签），作用域自包含反而消除“循环变量被后续误用”类 bug。

**D. 注释联动**：改名必须同 commit 更新引用该名的注释/文档（本轮已发现“注释引用已删名”
前科多处）；验收＝`grep 旧名` 全仓库零命中。

**执行**：A 批（编号系 14 个）→ B 批（缩写 24 组，含 lw 大件）→ C 批（while→for 30 处）→
D 验证。全部零行为，矩阵即证（双绿）。**新规入 AGENTS.md**：禁止编号后缀命名、禁止 ≤3 字母
新缩写（白名单除外）、计数循环必须 for。

### 13.24 缩写甄别复核（2026-09-09 补，用户令：逐个查，不许想当然）

**方法**：`grep -rw <tok> --include=*.zig src/ | grep -v src/z_lower.zig` 统计上游（排除本文件）
命中数，并逐条看**语义角色**是否与本处一致。命中数高 ≠ 惯例——可能是同形异义。

| 记号 | 上游命中 | 上游语义角色 | 本处语义 | 判定 |
|---|---|---|---|---|
| `gpa` | 6509 | `gpa: Allocator`（全仓惯例） | 同 | ✅放行 |
| `zcu` | 11978 | `zcu: *Zcu`（全仓惯例） | 同 | ✅放行 |
| `pt` | 7312 | `pt: Zcu.PerThread`（Sema.zig:41 等） | 同 | ✅放行 |
| `lw` | 4 | **riscv64 指令助记符 `.lw`（load word）** | LowerWriter | ⚠️非同源；用户降级暂留，改名 `writer` 待裁 |
| `nb` | 10 | **x86_64 条件码 `.nb`（not below）** | container body 循环变量 | ❌同形异义→`body_inst` |
| `vi` | 231 | **aarch64 `ValueInstruction` 缩写**（`initial_vi`/`def_vi`） | alloc_defs 循环下标 | ❌同形异义（且上游用法是类型名非下标）→`var_idx` |
| `mp` | 1 | 仅注释文本 | `ty_pl.payload` | ❌无惯例→`payload` |
| `ppi` | 0 | — | pre_pre 元素 | ❌→`pre_pre_inst` |
| `zd` | 0 | — | z_task_defs 元素 | ❌→`task_def` |
| `er` | 0 | — | early ret 指针 | ❌→`early_ret` |
| `sk` | 0 | — | site 下标 | ❌→`site_idx` |
| `ptg` | 0 | — | payload tag | ❌→`payload_tag` |
| `zmr` | 0 | — | z spill mark | ❌→`spill_mark` |
| `zld` | 0 | — | z load（resume head 现载） | ❌→`load_idx`（z 域词，术语表另册） |
| `ca` / `ma` | 0 / 0 | — | child align / max align | ❌→`child_align`/`max_align` |
| `doi` / `dop` | 0 / 0 | — | operand index / operand ref | ❌→`operand_idx`/`operand_ref` |

**结论**：仅 `gpa`/`zcu`/`pt` 三项经得起“上游惯例”核验（用户判断准确）；`lw` 是真缩写但被
用户降级；`nb`/`vi` 两项最阴险——**与上游同名但语义毫不相干**（ISA 条件码／ValueInstruction），
属“伪惯例”，比纯自造更危险（查上游会得到“命中很多”的假安全信号）。其余 11 组 0 命中，全部整改。
**教训固化**：核验惯例必须查**语义角色**，不能只查命中数；`grep -w` 后要读上下文。

### 13.25 对方进度抽查（2026-09-10 补，用户令：高速前进中）

**基线**：矩阵 108/15/0/0（total=123，双绿，T2 closeout 66bf4248）；P4-4 T2 双步并进
（8aad88e9 loop-arm head crossing spill＋ecb51013 nested if-blocks）；squeeze 三批连发
（cd30914d extraData系＋403b2d43 then_b/else_b系＋bf05bfa8 bodies/slices系，均±对称纯改名）；
6821cbf6 全普查改名 ~700 处（r_ty→result_ty 等，引用 review 13.23）。

**WIP（未提交 843+/859-）审计结论：纯改名＋循环改形，零逻辑混入**：
- 逻辑关键字全对称：return false −34/+34、return null −13/+13、append −231/+231、
  orelse return −23/+23、zTodo −0/+0、unreachable −2/+2——逐行搬运，无行为漂移；
- §13.24 改名方向验证：`nb`→`body_member`（优于处方 `body_inst`——迭代的是 member 而非
  泛 inst）、`vi`→`alloc_idx`（优于处方 `var_idx`——精确到 alloc 域）、附带 `vfield`→`var_field`、
  `v_ty`→`var_ty`（v* 家族顺手扩展）；
- §13.23 C 批兑现：`while (cursor < flat_len)` 11→0，`for (0..` +19——for 化进行中；
- 新增短标识符：仅 `tag`（豁免级）——**无新债**；
- §13.24 残留：ppi×9/zd×5/sk×9/ptg×10/zmr×5/zld×6/ca×8/ma×8/doi×4/dop×6/lw×540 在 WIP
  队列中（nb/vi/mp/doi/dop 部分消化）。

**评价**：改名质量连续两轮优于处方（cond_extra、seg_f/t、body_member、alloc_idx）——说明
概念在作者脑中是清晰的，之前只是“懒得拼全称”。保持当前节奏：WIP 合批后复验矩阵＋残留清零。

### 13.26 未结项收口＋phase-1 关账（2026-09-10 补，HEAD=`5fb6a4da`，111/13/0/0 双绿）

**背景**：P4-4 四刀收官（§7.49–§7.52）后，本 review 未结项按 ROI 过一遍，挑两项在
phase-2 前落地。

**① 更正 §13.6 未结项 #4（marker 生命周期图）——已交付，非未结项**：`docs/zpass-marker-lifecycle.md`
早由 `b9a907bf`（09-09 22:10，audit #9 标 ✅）交付（五阶段＋跃迁守卫）。本节首次
误判为未结项并覆盖重写，**已还原原版**（保持 blame／已评审内容），仅**增量**补：§6 排障速查
（含 §7.53 教训）、§7 加新形状检查单、§8 双模式围栏。**教训：动手前先 `git log -- <path>`
确认交付状态，勿凭 review 遗留句断定为未做。**

**② 收口 #5（拒因政策表）**：`docs/zpass-policy.md` 早已存在（Closes audit #6/#18），
本次**刷新计数**并加交叉引用。实测漂移：`return false` 192→211、`.rejected` 146→148、
`zTodo` 37→36、`zAssert*` 16→18、`unreachable` 30→26。

**③ 收口 §7.52 遗留缺口（通用 def 嵌套用点）**：发现比登记的更严重。
`lowerLeaf` 通用 def 候选循环（`suspendBodyPos` 落地时只改了 yield 值那一支）仍用
`arm_idx_of` **直查**，于是"普通 def 被 yield 后嵌套容器内的用点消费"落到
`outerTopPos` 分支——`outer_pos == owner_pos` 时既不判 crossing 也不拒，**无 spill 边**，
LLVM verify 直接崩（`Instruction does not dominate all uses!`），**不是**原以为的
"zassert 静默拒"。修法：该分支换用 `suspendBodyPos`（与 §7.52 同法，一行替换＋注释）。
新探针 `tests-probe/bnd-nested-def-use.zig` 锁定（修复前 CRASH，修复后 PASS，total 123→124）。

**教训**：同类缺陷会成族出现——`§7.52` 修了 A 支（yield 值），B 支（普通 def）被
"已知缺口"标签放过，结果它是 crash 不是 fail-safe。**"已知缺口"必须写成探针立刻复现**，
否则标签会掩盖严重度。已把此条写进 `zpass-marker-lifecycle.md` §6 排障表。

**phase-1 关账**：B+C 18 项全部转绿（`89/31`→`111/13`，0 新增 reject，`comm` 实证）；
恒红 13 全部为语义守卫/设计豁免（无 crash、无错编译），归档见
`docs/sessions/2026-09-10-phase1-closeout.md`。**104/13 口径差额查清＝过期分母**
（117−13），真实不变量 `pass = total − 13`，每档精确达成。phase-2 入口条件满足。

**仍未结项（转入 phase-2 窗口）**：识别器单测（0 test/20 个 `*Of`）、Shape 决断本体、
survey `*const` 化、lowerLeaf 1253 行／plantSurveyShape 1731 行阶段拆分、发射侧 helper
全量（现仅 `LowerWriter` 22 方法，直接构造仍 42 处）。**已驳回不再提**：门惯用法 helper 化、
fast-path 合并、3500 行目标。

### 13.27 源码中文化清零（2026-09-10 补，用户令：中文仅限对话与 docs/）

**政策**：AGENTS.md §1 要求源码/注释/日志全英文；用户本轮明确「中文只允许出现在和我的
对话以及 docs 下的中文文档」。据此扫描全仓源码，分三批清零：

| 批次 | 范围 | 行数 | commit |
|---|---|---|---|
| 1 | `tests-probe/*.zig`（124 探针头） | 412 | `27c207a2` |
| 2 | `tests-reject/*.zig` ＋ `tests-bug/*.zig` | 35 | `7f0e572f` |
| 3 | 编译器源码 z-pass 注解（Sema/AstGen/Zir/InternPool/Type/Air/后端桩等 16 文件） | 109 | `0867a87c` |
| 4 | `tests/*.zig`（278 文件，321 用例集） | 996 | `12f45c47` |

**方法（可复现）**：剥离注释后 tokenize → 唯一中文注释行成表（原文→英文平行表）→
带断言脚本落地：① 对数一致；② 英文无中文残留；③ **代码（去注释后非空行）逐字未变**；
④ 行数不变；⑤ 原子写。折行单独一轮（>110 列才折，避开上游既有超长行）。

**验收**：四批均 `git diff` 复核 + 独立脚本重验「代码零改动」；`tests/` 语料 ast-check
结果与 HEAD 逐字相同（315 失败系**存量旧 API**问题，非本次引入）；探针矩阵复跑
**111/13/0/0** 不变（`run-probe-0910-183831.log`）。

**执行教训（值得写进流程）**：
1. **1 中文行 = 1 英文行**是硬约束——翻译时顺手合并/拆分会造成整段错位，且**静默**。
   本轮因两处合并导致偏差，最终用**序列比对（DP，签名＝ASCII 标识符集合）**定位：
   `en_only=0 / cn_only=N` 即「只缺译文」；据此重建顺序表并补齐。
2. 折行后必须重跑「代码零改动」断言——折行插行会改变行号，索引式校验会失效。
3. 遇到字符串字面量中的中文（`tests/errset-error-path.zig` 的 debug 消息）要单独处理，
   它不在注释里，tokenize 的「取 `//` 之后」假设不成立。

**已结清（2026-09-11 复核）**：上述 4 个文档已译为英文（`9cf999b2` 等），复核确认
`tests-probe/`（0 中文）/ `tests-reject/`（0，同期由 `tests-fail/` 改名）/ `tests-bug/`（0）均为英文。
中文允许范围经用户 2026-09-11 明确为 **`docs/`、`ref/`、根 `README.md`**（根 README 保留中文）。
复核手段：`git ls-files` 逐文件扫 Han，排除允许清单后仅 `work/zig-src/**` 命中——
系 vendored 上游 Zig 0.15.2 树（unicode 表/测试数据/二进制），非本项目文件，不得改动。
唯一非中文残留是 `tests-probe/README.md` 的一个 en dash，已按先例 `b94e8569` 改为 ASCII；
`§` 符号（两个 README 共 6 处）属项目惯例（`docs/` 63 文件与上游 `src/dev.zig` 同用），保留。
