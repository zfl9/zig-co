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
