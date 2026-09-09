# Y 装配区裂解设计定稿（2026-09-09，HEAD=`5edb34b6`，双绿 103/17/0/0）

> 前置：`2026-09-09-plant-split.md`（Step 1+2 验收）与 `2026-09-09-review-vs-code-audit.md`
> （open 项清单，P0-3 = 本设计）。本文件是 Y 段（lowerCompPlant 2099 行）再裂的精确开工单：
> 骨架图、出口清单、切点、会话化方案、验证门禁。

## 1. Y 段控制流骨架（实测，行号 = 5edb34b6）

```
lowerCompPlant
├─ P_a 派生/帧/槽位（6310-6470，~160 行，零出口）
│     survey 调用+Outcome switch → ip/actor_ty/base_refs+11 解包 → frame_ty →
│     loop/straight var 槽位 → spill 槽位 → arg 扫描（t_arg/frame_arg）→ dbg 挂接
├─ P_b 改写（6471-6660，~190 行，含 2 个 late-gate return false @6604/6637）
│     站点 arg 帧化 load 替换 → loop var framing → straight alloc 提升（各带
│     walker，!ok return false——rewrite 期仍可拒，与 6319 注释同读）
├─ P_c 派发/分区表（6662-6744，~80 行，零出口）
│     dispatch_ids 表 → z_ns/z_exit_id/z_done_id → arm setup/S_pre 等静态表项 →
│     JOIN/SINK 表项 → CONT base
├─ P_d 主干前段（6745-7330，~580 行）
│     ├─ 非 arm：pre_code emitSegFlow + pre val-spill（6752 else）
│     ├─ arm 主干部（6807 if，6838 for arm_sites）：Ra/Rk 段+seg_bufs+双尾
│     │    └─ **出口 E1：!join & !sink 时 return true @7239（arm 直形完成）**
│     ├─ JOIN label+pre_post spill（7257 if join）／ SINK label（7283 if sink）
│     └─ is_flat_line 判定（7306）＋ **门 G1：early_exit & !flat → return false @7312**
├─ P_e 委托（7330-7370，~40 行）
│     plant_ctx 构造（25 字段字面量）→ switch 委托 **E2 @7351** → loop 预检+
│     委托 **E3 @7369**（预检含 **G2 return false @7365**）
├─ P_f flat S 段（7371-7944，~570 行）
│     if (is_flat_line)：early_exit 发射 → for sites S 段展开（S label/setup/
│     arg-back/cancel select/S_END/res_store）→ **E4 return true @7944**
└─ P_g else_k/双尾（7946-8403，~460 行，非 flat 的 sink/join/多站直行）
      prefix 表 → while k>npre 逐站 else 装配（arm R/else_k head/spill 全族：
      val-spill/marker-spill/tail-ret）→ **E5 return true @8401**
```

形状分流总结：arm 直形 → E1；switch → E2（委托）；loop → E3（委托）；
flat 直行 → E4；sink/join/其余 → P_g → E5。成功出口 5 个（E1-E5）、拒绝出口 3 个
（G1/G2 + P_b 的 2 个 late-gate）——比 X 段（单 fast-path 出口）多得多，**切割必须
显式建模出口，Step 2 的 Outcome 教训直接适用**。

## 2. 切点方案（与出口对齐，每段一个 fn）

| 段 | 边界 | 函数 | 出口语义 | 返回类型 |
|---|---|---|---|---|
| P_a+P_b+P_c | 6310-6744 | `plantPrepare` | 继续 / 拒绝（G-late） | `SemaError!bool`（false=整体拒） |
| P_d | 6745-7330 | `plantFrontAssemble` | E1 完成 / G1 拒 / 继续 | `union(enum){ finished, rejected, proceed }`（复用 Outcome 模式） |
| P_e | 留 plant | 委托编排 | E2/E3/G2 | 原位 return |
| P_f | 7371-7944 | `plantFlatSegments` | E4（块尾即函数尾） | `SemaError!bool` |
| P_g | 7946-8403 | `plantElseTail` | E5 | `SemaError!bool` |

拆分后 lowerCompPlant ≈ 200 行编排：prepare → front（Outcome switch）→ 委托 →
flat/tail 二选一。**验收命中 review §13.14 的 6-8 个 200-500 行函数**（plantSurveyShape
1724 是 survey 域，另案）。

## 3. 会话化方案（剪切前置，一次做完）

- **PlantCtx 扩为 Y 装配会话**（字段 = 现有 25 + 跨段产物）。新增候选（执行时用脚本
  精确化穿越集，下述为预判）：`survey: *const PlantSurvey`（终端/段函数经 ctx 取
  survey，签名瘦 1 参）、`z_exit_id/z_done_id/z_cont_id/z_yret/prefix`、`frame_aref`、
  `z_ns`（P_e 委托用）、base_refs 解包 11 个**不收**——各段函数头从 `ctx.refs` 解包
  （PlantCtx 终端已确立的 unwrap 模式，样板 11 行/段，段体零改名）。
- z_join_id/z_rsel_id/z_sink_id 在 P_d 内自产自销（last use 7258/7190/7284 < 7330）→
  留 P_d 内部，不进 ctx。
- 委托点现状（7330 手工构造 25 字段字面量）删除 → plant 头一次构造 ctx，7330 原位
  只留委托判断。**7330 构造提前 = 字段求值顺序即 P_a 声明顺序，字面量等价，零行为**。
- 各段函数签名统一 `(pt, ctx: *PlantCtx, survey 经 ctx) → 段出口`；段体头部 unwrap
  所需字段为局部（沿用现名 → **段体代码零改名**）。
- 段内局部（`var_slots/pre_seg/seg_bufs/disp_pc_ptr/…`）随剪切自然归属段函数，不动。

## 4. 执行顺序与验证门禁（分步，每步独立 build+双绿矩阵）

1. **Step A：PlantCtx 扩字段 + 构造提前 + 7330 删除 + 委托点引用改 ctx 字段**。
   零行为重构：`ast-check → build-fast → run-probe 全矩阵 + ZIG_CO_ZFLAGS=-O ReleaseFast
   全矩阵`（双绿门禁已解锁，本轮必守）。
2. **Step B：plantPrepare 剪切**（P_a+P_b+P_c + G-late 出口保持 bool）。
3. **Step C：plantFrontAssemble 剪切**（P_d，E1/G1 → Outcome union——若 P_d 拆后
   E1 语义为函数尾 return true 则 bool 即可，执行时按实测定；**警惕 Step 2 同款陷阱：
   拆前先列全部非尾部出口**）。
4. **Step D：plantFlatSegments + plantElseTail 剪切**（P_f/P_g，块尾 return true 天然
   函数尾——bool）。
5. 每步 diff 三查（真删除行清单 / 改名对 / 注释字符串误伤）；commit 信息含根因级说明。

## 5. 顺带项（切割后）

- plantEmitResumeHead 17 参 / emitSegFlow 12 参：emitSegFlow 已是段间 helper 且被
  P_d/P_f 两处用，其参数面（early_rets/r_ty/result_ptr_ref/done_id/task_ref/cont）是
  「流展开」输入，可收窄 ctx 相关字段后仍 12 参或折半；plantEmitResumeHead 是 leaf 域
  （1114 行区，不在 plant），随 lowerLeaf 裂解轮处理——**本轮不动 leaf 域**。

## 6. 风险注记

- P_b 的 late-gate return false 语义是「rewrite 期仍拒」——若其实际发生在不可回滚
  append 之后则为 latent bug（review 说 rewrite 后不可拒），Step B 剪切时顺手核实
  6604/6637 两处是否确实先于首次不可回滚 append（读上下文确认，不改语义）。
- flat/非 flat 分叉以 is_flat_line 布尔+两段尾部互斥——剪切后 plant 只剩 if，两个
  ~570/~460 段彼此独立，reviewable 大幅提升。
- Release/Debug 双轮都跑（本清单 P0-1 门禁）。
