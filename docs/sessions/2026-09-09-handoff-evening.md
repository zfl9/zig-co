# 晚间交接（2026-09-09，回家后继续用）

## 0. 一分钟状态

- 分支 `z-pass`，HEAD = `06ebb7c4`（命名审计 #3 批，85+/85- 已推）。
- **工作区有未提交改动（都是本侧，可提交）**：
  1. `work/zig-src/src/z_lower.zig`：lowerCompSwitch 内 `cont_label_id`×3 → `z_cont_id`
     （对齐 review §13.20 验收：z_ 域前缀惯例，Y 段已有 z_cont_id 8 处）——**ast-check 已过，
     build 未跑**；
  2. `docs/zpass-glossary.md`：CONT 条目（§13.20 附带要求）+ plant 加粗（§13.18 判决落实）。
- **勿动/勿提交**：`docs/conventions.md`、`docs/sessions/2026-09-07-zlower-code-review.md`
  （另一侧在用，工作树脏是常态；commit 前 `git status` 检查，只 add 自己的文件）。
- 上轮承诺的「review 处理文档 + commit & push」未完成——见 §3 待办第一步。

## 1. 回家后第一步（30 min 内）

1. `./work/build-fast.sh`（~4 min，验证 z_cont_id 改名类型无误；预期 OK）。
2. `./work/run-probe.sh` 全矩阵（~25 min）→ 期望 **103/17/0/0**；
   双绿门禁已解锁，行为零改动下 Debug 单轮即够（有疑虑再跑 Release 轮）。
3. `git add` 上述两个文件 + 本交接文档 → commit（message 建议：
   `refactor(z-pass): unify CONT label id under z_ prefix (review 13.20) + glossary CONT entry`）
   → push。
4. 若 build 意外失败：`z_cont_id` 与 Y 段同名变量不同函数，理论无冲突；查 lowerCompSwitch
   :3842 区是否遮蔽/重复声明，回退为 `cont_label_id` 即可（3 处 edit）。

## 2. 已完成（近几轮，均有提交+矩阵验证）

| commit | 内容 |
|---|---|
| `cf2a283`→`5edb34b6` | review↔代码 audit 清单；**ReleaseFast 双绿轮完成**（103/17/0/0，log `work/log/run-probe-0909-175050.log`）——§13.8/13.16/13.17 三连 flag 的 P0 关闭，门禁解锁 |
| `1ccf29b` | **Y 装配区裂解设计定稿**（`docs/sessions/2026-09-09-plant-y-split-design.md`）：Y 骨架图（P_a…P_g + E1-E5 出口清单）、切点方案（plantPrepare/plantFrontAssemble/plantFlatSegments/plantElseTail）、PlantCtx 会话化机制、风险注记——**下一步大工程的精确开工单** |
| `06ebb7c4` | 命名审计 #3 全项（§13.19）：rp 三族→result_ptr/ret_val/result_ptr_val；seg_cff/ctf→frame/task_carrier_ptr(+2)；zrcx→cond_extra(+2)；as2×31→arm；ob/d_ob→outer_block_*/done_block_*；cont_id→(见工作区 z_cont_id 修正)；85+/85- 零行为 |

## 3. 待办（按优先级，全部有出处）

### A. 收尾当前 WIP（回家第一件事，见 §1）
### B. review 全量差距清单（已完整调查，2026-09-09 903 行版逐章核对）

**已关闭（含本轮调查新增确认）**：术语表/阶段标记归零/PlantCtx+BaseRefs/PlantSurvey+Outcome/
split step1+2/Release 双绿/命名 #3/旧机删除（lowerCompositor 已 4 行薄壳，§2-1 ✅）/spliceAtMain/
z_blockaddr→z_labeladdr/Liveness 去化（§8 ✅ 2026-09-08 落地）/verifier 常开（§9 方案作废改用
assertions_on ✅）/linker 瘦身（§12 全章 ✅）/Air 视图字面量 40→1（§7.1-G ✅ airViewOf 收口）/
L1a 注释残留 0/门禁内化（AGENTS English-Only+phase-marker 已有）。

**未处理 open 项**（= 之前 audit 文档 `docs/sessions/2026-09-09-review-vs-code-audit.md` 的
26 项减已关闭，实测数字刷新）：

| # | 项 | 出处 | 实测现状（2026-09-09） |
|---|---|---|---|
| P0-1 | 发射侧 helper（emitStore/Load/FieldPtr…~15 个，−600~800 行） | §13.3-1 | 0 个；ROI 最高、零行为 |
| P0-2 | Y 装配区再裂（plant 2099 → 6-8×200-500 行） | §13.14 验收 | 设计定稿已备（§1ccf29b），未执行 |
| P0-3 | lowerLeaf 1329 行 | §13.10 | 未动（需 leaf 侧会话对象） |
| P1-1 | Shape 决断 union（互斥 optional → 类型不可表示） | §13.6 | 0 |
| P1-2 | 拒因政策表（return false/zTodo/zAssert/unreachable 四制） | §13.6/13.11 | 无文档 |
| P1-3 | plantEmitResumeHead 17 参 / emitSegFlow 12 参 | §13.14 | 随 P0-2/P0-3 收 ctx |
| P2-1 | tagOf/dataOf 迁移不全：`air_instructions.items` 直碰 ~74、`air_extra.items` 直碰 114 | §13.10/§7.1-A | 残余大；§6 尾巴 |
| P2-2 | marker 生命周期图 | §13.6 | 无 |
| P2-3 | survey 期 `*Sema` → `*const` | §13.6 | 未动 |
| P2-4 | FieldId（裸 field_index 0/2） | §13.6 | 未动 |
| P2-5 | 文件级导航横幅 | §13.11 | 0 |
| P2-6 | 长注释块外迁（体内连续注释 >5 行 ×7 块：:1941/:2030/:4947/:5582/:5809/:6787/:9369） | §13.7 ③ | 未动 |
| P3-1 | 识别器单测（zEarlyRetOf/zSwitchSiteOf/zLoopSiteOf） | §13.6 | 无 |
| P3-2 | log.debug×58 scrub | §13.5-5 | 58 原样 |
| P3-3 | isomorphic 收敛（“同样地”→likewise） | §13.11 | 75 |
| P3-4 | unreachable 无注释 ~11 处（裸奔断言，§13.16 不许合批） | §13.16 ⚠️ | :6246/:7083/:7533/:7552/:7568/:7723/:7776/:7852/:7874/:7890 等 |
| 零散-1 | 拒因机制统一（zTodo 37 write-only） | §13.5-3 | 未动（UX 一致向） |
| 零散-2 | 识别器轻量归一（−100 行） | §13.5-4 | 未动（点到为止） |
| 零散-3 | Dispatch 一处建（emitEntryDispatch） | §13.5-2 | 未动 |
| 零散-4 | var 帧化三合一（leaf/loop/comp） | §13.3-4 | 未动 |
| 零散-5 | 返回约定四制文档（10 行） | §13.11 | 无 |
| 零散-6 | 动词家法文档 | §13.11 | 无 |
| 零散-7 | 编译期性能测量 | §13.5-6 | 未做 |
| 零散-8 | debugger caveat（frame 字段 names 传入 :1864） | §13.15 | 未动（小项） |
| 计划内 | R-head 重派生删除（−~1000 行，phase-2 既定） | §13.3-5/§11 | **勿提前**，与旧机删除同批 |
| 守则 | 门 154 道不删 / guard 惯用法不改 / fast-path 不合并 / 行数目标 7000-7500（英文基线，关账时算） | §13.3-6/13.11/13.10/13.9 | 勿动 |
| 建议 | 双绿门禁转抄 AGENTS.md | §13.20 | 未做（文档小改） |

### C. 建议的继续顺序（与开工单/audit 一致）

1. §1 收尾（build+矩阵+commit push）。
2. 按 `2026-09-09-plant-y-split-design.md` 执行 Y 裂解 Step A-D（每步 build+矩阵，
   出口语义用 Outcome 模式——Step2 教训：拆前先列全部非尾部 return）。
3. 发射侧 helper 第一波（P0-1，零行为 ROI 最高）。
4. lowerLeaf 会话化（P0-3）。
5. P2/P3 零散顺手项；AGENTS 双绿条款（13.20）。

## 4. 纪律备忘（血泪教训合集）

- 命令分步执行，出错即停，不串联（用户明令）。
- **`git add -A` 会卷进对侧脏 docs 与 zig2 tmp 快照**（tmp*.tmp 已加 .gitignore；
   commit 前 `git status --porcelain` 全量检查，只 add 自己的文件）。
- edit tool 是**子串匹配**：缩进不同的相似行会互相命中（8 空格 oldText 可命中 12 空格行
  内部）——oldText 必须带唯一邻行。
- python 脚本改名易误伤，优先 edit tool 小步；要脚本时限定函数边界+代码区（注释/字符串豁免）。
- 双绿门禁：行为改动合批前 Debug + `ZIG_CO_ZFLAGS="-O ReleaseFast"` 双矩阵。
- probe 单跑用 `./work/run-probe.sh <kw>`，勿手拼 zig 命令行。
- 术语表 `docs/zpass-glossary.md` 是命名关账标准；review 文档/约定文档是另一侧在用，
  只读不碰；本侧记录进 `docs/sessions/`。
