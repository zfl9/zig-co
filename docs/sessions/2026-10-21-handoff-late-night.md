# 2026-10-21 深夜交接（回家机 → 明天办公室接续；第二轮复核 U35–U37 ＋ D59–D61）

接续自 `docs/sessions/2026-10-21-handoff-night.md`（办公室，水线 `c52bc608`）。本段在家机从 `a0ed3843` 起，
读完 `z_lower.zig` 的第二轮三个单元（U35–U37），产出 9 个提交，其中 2 个动源码（均为注释/测试，行为面零变化）。

## 一、当前状态（可直接开工）

- 仓库 `/home/zfl9/zig-co`，分支 `master`，**HEAD `e3e855d9`（与 `origin/master` 同步），工作树干净**。
- **构建指纹 `dd20e8384ec7326f73262c493ce3e8f9aa323fdd06d3bd69922c7da083a21fd9`**
  （`cat work/zig-src/build/stage3/.source-stamp`；本段最后一次重建是 D61 的注释改写，此后 `a62051c5`、
`cf1eb7ae`、`e3e855d9` 及本档全是文档，代码树未再动）。
- 该指纹下**四条腿全量实测、退出码全 0**：

| 腿 | 读数 |
|---|---|
| 正例 | **557/557** |
| 拒降 | **63/63 ＋ 18 闸 `rc=0`**：`matched=64 uncovered=0 mismatch=0 noann=0 nofile=0` · `pseudo residue OK` · `guards=30 covered=25 gaps=0 allowlisted=5` · `0 findings (59 impure scopes)` · `anchors=82 searched=5 stale=0` · `source doc refs 0 occurrence(s) over 171 source file(s), 199 doc(s)`※ · `demote: loop_carried=9` · `coverage: 902 instruction(s) over 6 pin(s)` · `tags=222 narrow=35 overrides=35 cited=8 arms=195` · `walk tags=222 visit=218 live=222 extra_rows=34 abstain=4` |
| 单元 | **69/69**（本段从 66 升到 69，见 D59） |
| 探针 | **8/8**（`./work/run-probe.sh -j8 perf-`） |

※ doc 计数随 `docs/` 树变动：本档落盘后实测读 **200**。引用这个数时连代码树指纹一起引用，不跨树比。

## 二、本段做完的事（9 个提交，不含本档自身）

| 提交 | 内容 |
|---|---|
| `10548a68` | **D59**：支配区间补三条单测（菱形／回边＋自环／无前驱块），单元 66→69 |
| `243195bc` | U35 记录 |
| `27c95fcf` | **D60**：`LayoutSignature.verify` 补上"扫描只覆盖展开新增的指令，另一半由 `spill_defs` 比对兜住" |
| `771aebcf` | U36 记录（含单元边界改切） |
| `bef8ab30` | 水线表移到 `c0200f73` |
| `f2ec7007` | **D61**：两处分节标记把"第一次 AIR 增长"说错位（`read-only` 段头 ＋ `Mutation point`） |
| `a62051c5` | U37 记录 |
| `cf1eb7ae` | 水线表移到 `dd20e838` |
| `e3e855d9` | U37 留一条开放问题给 U38（不先假定） |

指纹链：`c0200f73`（D59 重建）→ `9acc76f6`（D60 重建）→ `dd20e838`（D61 重建）。

## 三、三个发现的实质（回家对齐用）

- **D59（中危，测试空白，已补）**：`dominatorIntervals`/`intersectDominators` 是"算错就**拒掉合法程序**"的唯一算法，
  却只靠 557 个程序端到端兜着。三条图钉读**区间关系**（与 `VerifyVisibility` 同一判据）而不读编号；
  有牙证据＝把 `intersectDominators` 改成"保留较浅者"，菱形单测立刻在 `!Dom.holds(2,3)` 处失败。
- **D60（低危，注释只写规则没写分工）**：栈档扫描只扫 `inst_count` 之后的指令；"既有指令的操作数被展开改写"这一半
  由 `spill_defs` 比对兜住（重建在改写后的整条 AIR 上重跑 `spillAnalyze`）。
- **D61（低危，标记说错位）**：`// ---- Cross-suspend analysis (read-only) ----` 底下第一句就是 `lowerTries`（每次
  下降追加两条替身）；`// ---- Mutation point ----` 又写"AIR mutation starts here"。**顺序对，话错**——而这个 pass
  的切片纪律全挂在"第一次追加在哪"上。

## 四、三个单元读后的结论摘要

- **U35（7460–8060）发射后自检**：`blockTargets` 认全部终止符，**入口派发那条边单列**（缺它 resume 路会走出图，
  被 resume 绕过的定义就会"看起来支配"）；分支目标缺失走 `gateFail`（方向对：少一条边只让"看起来支配"变宽）。
  可见性判据＝同块更早且非 `z_label` ∨ 区间包含；不可达块对外一律答"可见"。**verifier 用 `visit` 而非 `walkUser`
  ⇒ 站点实参不作为操作数被验**，这不是漏：setup 在标签前把实参写进子帧（那条 store 照样被验），call 在标签后从
  子帧槽读回。盲区（帧基址 cast、用户 `bitcast`、arm 逐臂 cast）都**明写在代码里**。
- **U36（8132–8372）计划层可重建**：`planBegin` 的所有权单向移动（`carried_tries` 搬入并清空调用方）、
  `planWalk` 必须在 `lowerTries` 之后且重建时**不重跑** `lowerTries`、`verify` 必须排在重建走查**之后**
  （`InstTable.reset` 会清空重录）、`spawn_calls` **故意不重采**（展开把伪指令的 `z_call` 换成了首驱 call，
  重采就丢掉"这条 `z_call` 不开段"的豁免）。`seg_of` 段号是全局的（`stations.items.len` 跨体累加），跨体可比。
- **U37（8372–8900）`emitPlan` 前半**：所有跨挂起判定都在半段做完，后半段只按表发射。投递三档判据各自点名；
  栈档的物理依据是**入口区 alloca**（每次驱动重跑入口区 ⇒ 地址属于"读它的那次驱动"）；`loop_switch` 操作数
  **不能**用这一档（要跨回边挂起）；`child_ty_max` 与 `child_slot_align` 分开取。消费者扫描是三层嵌套
  （站点 × 体 × 成员），`perf-wide-arms-400` 正压这条。

## 五、台账与待裁定

- `docs/review-zlower.md`：第二轮覆盖表 **U25–U37 ✅ 已读**；**D1–D61 全部有处置行**；Q1/Q2 仍关闭。
  单元边界本段改切：U36 = 8132–8372、U37 = 8372–8900、U38 = 8900–9495（原 7883–8958 会把 1063 行的
  `emitPlan` 从中间切开）。
- 本段新增一条**开放问题**（写在 U37 记录末尾，不预设答案）：站点结果的 store 落在发射器续行哪一条 ——
  直接投递档没有这条 store，栈/帧两档有；读 U38 时钉死，若与"同段"判据不对应则升级为真发现。
- 仍待用户裁定（沿用）：① scratch 清理范围（`work/tmp` 2.1G / `work/log` 1.3G，10-20 夜读数）；
  ② 发布五件留到 release point（见 `docs/zpass-roadmap.md`）。

## 六、下一步

1. **U38（8900–9495）**：`emitPlan` 后半——帧普查与定稿 → 发布（D46 A′ 案：先发布后展开）→ spawn 展开 ＋
   `LayoutSignature` 核对 → 序言 → `emitBody` 收口 → 派发表 → 尾巴 → `verifyEmittedBody` 回填。这是全文件最后一段。
2. 之后 **U39+ 扩面**（第二轮收尾半轮）：`Sema.zig` 的 z 面、`Zcu.z_ctx_validated`、`lib/std/ztask.zig`。
3. 每次源码改动固定流程：`./work/build.sh` → 核指纹 → `./work/run-tests.sh` → `./work/run-reject.sh`（**查退出码**，
   现 18 闸）→ `./work/run-unit.sh` → `./work/run-probe.sh -j8 perf-` → 记账 → 提交 → push。
   纯文案/改名可只跑 build ＋ 代表例；**注释改写仍按全量四条腿**（本段 D60/D61 都跑全量）。

## 七、关键锚点（现行行号，引用前先 grep 核实；文件 9495 行）

- 计划层：`planBegin` 8132 · `orderWalkFor` 8167 · `LayoutSignature` 8188（`capture` 8221 · `verify` 8256）·
  `planWalk` 8331 · `emitPlan` 8372。
- `emitPlan` 内分节标记：计划层 8391 · 范围门 8404 · 跨挂起分析 8676（**已去掉 read-only**）· Mutation point 8727
  （**已改写**）· 帧定稿与发布 ~8971 · spawn 展开 8988–9055 · 序言 ~9057 · 派发 9315/9399 · 保留标签
  `done_id/yield_id/next_label = label_count/+1/+2` 9341–9343 · `verifyEmittedBody` 回填 9458。
- 支配/可见性：`blockTargets` 7518 · `VerifyVisibility` 7622 · `dominatorIntervals` 7660 · `intersectDominators` 7795
  · 三条单测 7812–7900 · `verifyEmittedBody` 7905。
- 投递三档与档位判据：`pseudoReadsStayInRun` 5871 · `blockStaysOnStack` 5977 · `allocStaysOnStack` 5751 ·
  `directDeliveryOk` ~6515 · `storeDeliveryOk` ~6500 · `PseudoTarget` 6488。
- 发射器：`Emitter` 6665 · `emitStation` 6924 · `emitBody` 7051 · `lowerBody` 8112。
- 台账 `docs/review-zlower.md`（U35/U36/U37 三节在文末）；水线表 `docs/zpass-open-issues.md` §2；
  工具索引 `work/tools/README.md`。

## 八、建议回读顺序（明天开工 15 分钟）

1. 本文第一节（水线）→ `cat work/zig-src/build/stage3/.source-stamp` 核对指纹 `dd20e838`。
2. `docs/review-zlower.md` 末尾三节（U35 → U36 → U37）：**注意 U35 的"verifier 用 `visit` 不是漏"**、U36 的
   四条可重建前件、U37 末尾那条留给 U38 的开放问题。
3. `docs/zpass-open-issues.md` §2 水线表 → 确认本机是否重建、指纹是否与办公室一致（本段指纹链写在第二节）。
4. 然后开 U38：从 8900 起读帧普查 → 发布 → 展开 → 发射；**先读第七节的服务性标记**（分节标记与保留标签那几行），
   再读 `emitStation`/`emitBody` 的收口部分，最后读 `verifyEmittedBody` 回填。
5. 纪律提醒（本段踩过的）：①注释改写也要跑全量四条腿；②`git diff -U0` 只查新增行宽度（≤110）；
   ③新增单测先证明有牙（变异后必须失败）再回退核指纹；④发现一律落 `docs/review-zlower.md`，不留对话里。
