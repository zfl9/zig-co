# plant 巨兽裂解进展（2026-09-09，z-pass @ 407a6aba）

## 目标与背景

review §13.14 结构债 P0：`lowerCompPlant` 3853 行巨兽 + 中间层长参数表。
长参数已由 PlantCtx（Loop 35→2 / Switch 23→2）与 BaseRefs 单点派生解决（df62c97a /
d6dca7f5）。本专项解决函数体本身，按「谷线 L6247 Rewrite point」分两步切。

## 已完成

### Step 1（1addff74）：PlantSurvey 会话对象

- 28 个形状解码产物（sites/pre_code/segments/spill 系列/arm_sites/loop+switch 站点/
  straight 集合/分区产物/头部解码）收进**拥有型** `PlantSurvey`，单点 `deinit`。
- ZSite/ZArmSite/ZSpillUse/ZSpillMark 文件级化。
- 动机：X 段 16+ 个散布在 1800 行里的门（return false）都可能中途拒绝，原每表一个
  defer 的清理模式无法跨函数边界；会话对象让「任意深度拒绝都自动清理」成立。
- 验证：矩阵 103/17/0/0。

### Step 2（407a6aba）：plantSurveyShape 切割

- plant：3866 → 2099 行（只剩 rewrite+装配）；plantSurveyShape：1798 行纯读 survey/门段。
- 关键设计：`PlantSurveyOutcome = union(enum) { rejected, fast_done: bool, proceed }`。
- **教训（踩坑实录）**：第一版 naive 拆分（bool 返回）让 comp-whiletrue-min crash
  （union field 误读 panic）。根因：X 段有一个**非尾部终局出口**——loop-body fast path
  的 `return try lowerCompLoopBodyFast(...)`，原语义是 plant 整体返回（不再落装配）；
  拆分后变成「survey 成功」→ plant 继续跑 Y 装配 → 二次装配。三个出口语义不同：
  rejected（上报 false）/ fast_done（透传快道 bool，函数已整降）/ proceed（落装配）。
  **教训：函数切割前先枚举全部非尾部 return 的语义出口，bool 不够就用三态 union。**
- 验证：矩阵恢复 103/17/0/0（comp-whiletrue-min 单测先行确认，再全矩阵）。

## Y 段下一步分析（Step 3 开工单）

(开工单已由 `2026-09-09-plant-y-split-design.md` 接管，下述为执行前分析存档。)

plant 剩 2099 行 / 62 个局部，子段边界（当前行号）：

| 区间 | 内容 | 规模 |
|---|---|---|
| 6320-6484 | rewrite + 帧构造 + slot 分配 | ~165 |
| 6485-6698 | arm pc/result 派生 + 派发表/分区表 | ~215 |
| 6699-7241 | pre 段 + arm/join/sink 主干部发射 | ~540 |
| 7242-7312 | flat 主 trunk + early-exit | ~70 |
| 7313-7411 | loop 装配（lowerCompLoop 内已拆，此处是其骨架衔接） | ~100 |
| 7412-7804 | S/R 段展开（emitSegFlow 游标） | ~390 |
| 7805-8108 | S_END + 双尾 + arm R 装配 | ~300 |
| 8109-8386 | else_k + spill fetch + 统一双尾 | ~280 |

注意：Y 段是**线性装配流水**（lw/z_main/游标全程共享），与 X 段「决策+收集」性质不同；
拆函数前需先统计段间共享（62 局部中跨段者），预计装配游标（z_main/lw/dispatch_ids/
z_cont_id 等）需进会话或 PlantCtx 才能拆。plant(Y) 内的 return false 是 plant 级原样
保留（无出口语义陷阱）。lowerLeaf 1334 行尚未开始（裂解依赖 leaf 侧同类会话对象）。

## Step A 落地（Y-split，103/17/0/0 双绿）

- PlantCtx 25→33 字段：+survey（*PlantSurvey，可变——委托取可变站点指针且
  setup-spill 经 survey 写 args；const 化是 audit #10 未来项）+frame_aref/z_ns/
  z_exit_id/z_done_id（PREP 产物，P_d/P_f/P_g 用）+z_cont_id: *u32（游标指针，
  plant 持有）+z_yret（P_d 产物，双尾用）+prefix（指针，plant 持有+defer，
  dispatch_ids 先例）。借用-only 契约写入 struct 注释。
- `plant_ctx` 局部改名 `ctx`（3 处）+字面量补 8 初始化+P_e 委托区改 ctx 字段
  （survey/z_main/sema 经 ctx；两委托调用取 &ctx）。
- 穿越集脚本实测：z_join/rsel/sink 与 carriers 为 P_d 内聚（last use < 委托区），
  留段内；is_flat_line 为 survey 纯函数（段函数可重算，不进 ctx）。
- 前移安全证明：P_d（6745-7312）零 survey 变异（全 append 落 z_main/局部 buf；
  frame_ty_of.put 为共享编译态与 ctx 快照无关；z_cont_id 仅经 & 游标推进），故
  25 字段字面量求值在 6745 与 7323 等价（本次字面量位置未动，B-D 剪切时再定）。
- 验证：ast-check→build→单测 3 探针→Debug 全矩阵→ReleaseFast 全矩阵，103/17/0/0 双绿全同。

## 纪律备忘

- 单测先行：`./work/run-probe.sh <kw>` 过滤单跑（勿手拼 zig 命令行）。
- 全矩阵 ~25 min；Step 2 的 bug 是「改动极小但行为变」——矩阵不可省。
- 脚本手术三查：真删除行清单审 / 非纯改名对审 / 注释字符串误伤还原；
  段内替换必须限定函数边界（5695 修复曾误伤 lowerLeaf 同形行）。
