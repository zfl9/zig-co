# comp 1b 切片计划：plant 原语重写 lowerCompositor（2026-09-06）

## 1. 现状与病根（取证 `t3a-comp-param`）

- leaf 已 plant 化（输出干净）；comp 仍走旧 chunk 机（`seg_code/top_kept`）。
- 旧机输出双病（与 §7.9 同源）：
  1. `block(noreturn, {...})` 包裹直线派发序列（无 entry 语义，Liveness 不变量违）。
  2. `%%22: dead operand %%9 reused and killed again`（frame bitcast 跨 wrap 块复用，
     线性 kill 跟踪错乱）。
- 结论：旧机不可修（wrap 即原罪），必须按 plant-label 重写发射；旧机的**语义部分**
  （child frame 内联、call＋判 yielded、cancel 检查）可搬，**发射形**全弃。

## 2. 新模型（plant-comp：与 leaf 同构＋三处扩展）

- **挂起点**：comp 无自有 `@yield`（语义禁 mix）；挂起点＝`z_call` 站点（子 yielded 即父 yielded）。
  survey 需记 `zsites[]`（inst＋body＋slot＋pos），与 `yields[]` 同权驱动 splice。
- **R 语义＝重驱（re-drive）**：resume 从头进＋dispatch 到 R_k；R_k ＝原站点代码原样重跑
  （子 frame 在父 frame 内持久，子内部分派到子 R 继续/完成；幂等，leaf"prologue 重算"同构）。
  故 splice 形状与 leaf 一致：`[store pc, 跳yielded] + [R_k 标定＋原站点代码]`，控制流零新增。
- **frame 版式**：`{pc, params, allocs, spills, children}`；children＝**逻辑 union 单槽**
  （旧案 T6 `91dbed5c` 照搬：单字段＝max child frame，站点内 bitcast 到 callee 帧型，LLVM 零指令；
  顺序 z_call 同时至多一子活跃；`child_slot` 恒为 params/allocs/spills 后首字段）。
- **值**：子 done 值（non-void z_call）＝普通跨挂起值走 spill 槽（R-head 现载点在父 R_k 内，
  load 源为子 frame 结果槽/调用返回值——调用返回 SSA 在重驱路径上重算，同迭代有效）。
  注意：重驱后子 done 值是**新调用返回值**（SSA 重算），非 frame 装载——天然正确，无需 spill！
  唯跨 R 用点（站点后 def 在更后 R 用）走正常 spill。
- **cancel**：父 canceling 置位→子 cancel 位透传（`z_cancel` 原语复用，站点代码内联检查）。
- **嵌套 comp**：子 frame 亦为 actor frame（actor 签名统一），递归同路，无特判。

## 3. 切片序（垂直，每步一探针，全矩阵验收）

- 1b-1：直线单 z_call（void 子，`t3a-comp-param` 转绿；frame＋站点＋重驱＋yielded 收敛）。
- 1b-2：子 non-void 值（`comp-nv-r`；done 值直用＋return）。
- 1b-3：多站点顺序（`t3b-comp-multi`；R1..RN＋EXIT/DONE，ids 扩展）。
- 1b-4：comp 内 plain-call/spill 跨站点（`t7b*`；spill 槽复用 leaf 通路）。
- 1b-5：臂内 z_call（cond/switch/loop 臂；splice 复用 leaf 三槽＋loop 路径）。
- 1b-6：嵌套 comp（comp 调 comp；children 槽套 frame）。
- 1b-7：cancel 透传（`cancelrewind-comp-truncate` 等）。
- 之后：44 红收敛＋phase-2 会计（重驱去冗等；union 已终态，无收缩项）。

## 4. 验收线

- 每步：目标探针 PASS＋全矩阵零回归（crash/runfail 恒 0）。
- 旧机代码整刀删除（不留双机并存；`lowerCompositor` 全文 plant 化）。
- 语义 spec 对齐（`docs/sessions/2026-09-04-z-semantics-spec.md` comp 章；`z_task.hpp` 父子模型）。

## 5. 待办（2026-09-06 夜追加，用户裁定）

- [x] **P0：5a 纯绿收官**。已首绿（2026-09-07 晚，见 step1 §7.29）：D 拍板落地
  D-flat（plan §7）→ LLVM `no-BB` 尾跳死码删除 → printer 标量 select 兼容 →
  `comp-if-pure-min` PASS；全矩阵 85/32/total117，reject 零漂移。
  - 现象：内层 cond（%50/%69）then＝挂起动作（z_indirectbr 终结）／else＝空续行
    （纯形）→镜像死亡不对称（else_deaths `[%22,%19,%20]`，then 空）→外层 %6 回放
    mismatch（首臂 record `{}` vs 次臂 live `{%22}`）。
  - 根因：内层 cond 的挂起 then 臂以 z_indirectbr 终结、else 空续行，双臂不对称
    破坏 mirror 数学（EXP-B/F3 同源：flat 重入体／空续行破坏 reconcile；
    原生双臂恒 br 结尾重置 live）。appendCondBr 契约已明文（重入臂须 br 结尾）。
  - 对照：诊断3–18（原生 plain-fn 复刻：noreturn-call 终结／可返回 call／块后
    store／optional_payload／block 包裹，全 PASS）均绿——唯 z_indirectbr 终结形
    无原生对照（上游无此终结器），系 plant 独有形状。
  - 候选根治（待决策，见 §6）：A）else 空续行改 br 汇聚（需 join 标号——plant
    无 join 模型，恐引入新结构）；B）挂起 then 臂改“store pc＋br 外层 block”
    （退化成普通分支，挂起改由外层统一跳 EXIT——改语义模型）；C）内层 cond 改
    Sema try 同形（outer Block＋else-br，F3 同款——结构最重）；D）重审 5a 发射
    模型：臂内站点改直线脊柱式（cond 外提，站点落主路——即 5a/5c 统一模型）。
  - 顺序：§6 决策→根治发射→首绿→全矩阵→记档 §7.29。TEMP 诊断已回退（工作区干净）。
- [x] **P1：zres 统一回迁（plant port 3291e57c）**。已落地（2026-09-07 午，见 step1 §7.30）：
  已删 max-union zres 槽（marker 当 def 走 spill，A 档段内直连／B 档跨挂起登记，
  33 PASS；记档 overnight-l2d 末节）；2026-09-06 `bc871283`（1b-2b）plant 重写时
  未 port 回专用槽（本 plan §2 原文明示“子 done 值＝普通跨挂起值走 spill 槽”；
  旧机 `lowerCompositor` 侧 `zres union 槽已删` 注释仍在，仅 plant 路径 regressed）。
  范围（只动 plant）：删 `max_zres_ty`／`zres_slot`（`spill_base＝carrier_result＋1`）；
  site_res 改 prologue 精确 R 栈 alloc；段内 remap／跨段 done 臂 store＋逐段取
  （4c 形保留只换源，删“zres 免存”优化，phase-1 多存认账）；5a 纯臂 void-only 不动；
  step1 §7.21/7.23/7.26 作废另记 §7.30。**前置：P0 基线**（动共享 frame 版式）。
- [x] **P2：1b-5b 条件位消费**（`bnd-zcall-in-cond` S1＋L2-driver 块嵌套，见 step1
  §7.32；84/33 total=117）。
  剩余：旧机删除（`t7b-plaincall-seg`）。
- [ ] **P3：1b-6 嵌套 comp → 1b-7 cancel 透传 → 44 红收敛 → 全矩阵＋ReleaseFast**
  → phase-2 会计。
- [ ] **early-ret 方案：选 B（立项 1b-5-early-exit），排 P3-2**（2026-09-07 晚用户拍板；
  决策原则：最正确最根治，不怕工作量）。R0 首入区 flat 求值
  `select(cond,DONE,NEXT)+indirectbr`，触发则 result-store 后直跳 DONE（禁 cond
  重放——P0 红线）。排接管之后：R0 求值点位落在主路装配区，现在写是在旧机装配
  上做两遍；期间探针保持响亮 REJECT。
- [ ] **P3-1 切口：D-flat 接管直线多站，不修旧机**（2026-09-07 晚用户拍板，同上原则）。
  根因性质：旧机 spill 站 R1 把 setup（含子帧 pc＝0）搬进重入路径，首入／重入不分
  是结构 invariant 缺失（§7.33），点修只是堵出水口；D-flat carriers/setup 天生首入
  一次是结构保证。且 plan §4 旧机删除既定，修旧机＝测试做两遍纯沉没。顺序：P3-1
  接管（含 cancel flat 路由＋drive cancel-yield 翻译）→ P3-2 early-ret → 删旧机 →
  全矩阵＋ReleaseFast → phase-2。

## 6. 需用户决策（P0 根治方向，2026-09-07 晨记）

背景见 §5 P0 取证。内层 cond（站点 yielded 判分）`then＝挂起动作／else＝空续行`
的不对称是 mismatch 之源。四个候选：

- **A）else 空续行改 br 汇聚**：else 尾加 br→新 join 块。代价：plant 至今无 join
  模型（脊柱/右嵌皆无 join），引入 join＝新结构＋新 liveness 形状，风险高。
- **B）挂起 then 臂改普通分支**：then 改“store pc＋br 外层 block”，挂起改由外层
  统一跳 EXIT。代价：改重驱语义模型（挂起点不再原地跳 EXIT），cancel 回卷点位
  全动，牵连 1b-3/1b-7。
- **C）Sema try 同形**：内层 cond 包 outer Block＋else-br（F3 同款修法）。
  代价：每站点一层 block，结构最重，但全是原生已验形（F3 实证绿）。
- **D）5a/5c 统一模型（推荐，但需拍板）**：臂内站点不原位 splice，改 cond 外提——
  臂内站点＝直线脊柱式落主路（R 统编号，pre/post 切分由 5c 本就要做）。代价：
  5a 与 5c 合并，纯形探针重标为 5c 首例；但消灭“臂内 cond”这一整类形状，
  与 plan §2“R 语义＝重驱”正交（重驱点位从臂内搬到主路，语义不变）。

推荐 D（一次消灭整类形状，无新结构），备选 C（结构重但全已验）。A/B 不推荐
（新结构／改语义模型）。等用户起床拍板后推进。

## 7. D 落地记（2026-09-07 午，用户已拍板 D）

### 7.1 最终形态：D-flat（零 cond 全 flat computed-goto）
D 按计划实施中发现 cond 本身即毒（见 7.2），最终形态取消一切 cond：
- R_sel：`cond` → `select(co_cond, S1addr, S2addr) + z_indirectbr`（flat）。
- inner：`cond{then:存pc跳EXIT, else:dup跳DONE}` → 挂起存 pc＋res_store（双路无害：
  yield 路 result 无人读，done 路 pc 残留不再用）＋`select(cmp, EXITaddr, DONEaddr)
  + z_indirectbr`（flat）。
- carriers：R_sel/段内分散存 → 装配期一次存（flat 首入必经，重驱越过读旧值）。
- 删除：new_arms／keep-alive／then-else/cond_pay／pre_post 克隆／Ra／ai 换序
  （顺序自由，ai 序直发）；约 -100 行净删。

### 7.2 Liveness 定律（实证，verify 机制级确认）
1. `else` 从空集分析（`live_set.move()` 置空，`analyzeInstCondBr` 实锤）。
2. `else` 死亡最后应用（verify 先恢复 then 前现场再应用 else 死亡）。
3. 空集起步的 use 必记 tomb（`fetchPut null → tomb`），forward 重放提前杀值
   （`%88: dead operand %2 reused` 双 tomb 实锤）。
- 推论：**post-live 值永不可出现在 else 臂**（mirror 杀）且**永不可只在 else
  臂使用**（tomb 杀）——两者合取 ⟹ **发射体禁 cond**（P0 原始 `different deaths`
  同源）。leaf 无此问题（全 flat，单 tomb 恒真）。
- 副定律：`@ptrCast(&slice)` 取 fat-pointer 头地址（写坏 extra，`{ptr_lo,0,len,0}`
  四字签名）；slice 本体禁 `&`（数组才要）。

### 7.3 验收
- `comp-if-pure-min`：comp 侧 liveness 全过（三种死亡先后 `%23/%19`→`%40/%18`→
  `%2` 系列消灭）；仅剩 main 侧 `@spawn` TODO（20:5，L2c 地盘，预期内）。
- 全矩阵：80 PASS／36 REJECT／0 crash／0 runfail（total 116；PASS 数与基线齐平）。
- P1（zres 回迁）路径已清：res_store 取 Sema ret 操作数（门保常量），5c 放宽即通。

### 7.4 pure-min 残留 reject 根因（2026-09-07 午取证，非 liveness）
- 现象：comp 侧全过；`20:5 TODO z_call marker` 来自 **main 的两个 `@spawn` 全跳过**
  （log 无 `spawn expanded`）。
- 根因：两 spawn 藏在 `{ }` 块内（非顶层），`expandSpawnOne` 定位期只扫
  `main_block` 顶层（`pos_* orelse return false`）⟹ 双双 miss → marker 残留。
  对照 `comp-nv-r`（spawn 全顶层）PASS。
- 同理 `expandDrive`（resume）须验块嵌套覆盖（main 另有 resume=2 在块内）。
- 处置：L2-driver 工作流内修（owner-body 定位＋块内 splice；Sema 零改动纪律下无他选，
  方案唯一不议）。顺序仍按 P1→P2→P3→L2（P1 动共享 frame 版式，先行）。
- **收官注**（2026-09-07 晚）：L2-driver 块嵌套已落地（step1 §7.32），pure-min PASS，
  本节残留分析作废，以 §7.29 为准。
