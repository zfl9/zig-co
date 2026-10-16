# 2026-10-16 晚间交接 —— R3-22 契约对齐、try_ptr 覆盖结项、R3-23 决定与两步规划、三处记账收口

> 承接 `docs/sessions/2026-10-15-handoff-passd.md`（Pass D 四类发现入账，止于 `40b746cd`；pull 批止于
> `7e4b8e62`）。本轮（本机）八件事：① 独立复验 pull 批（`73d261ca..7e4b8e62`）并与交接档逐项对上；
> ② 落地 **R3-20**（`.none` 槽不再断言）并复验；③ `z_lower` 逐行覆盖清单结项入账；④ 完成
> **pseudo 命名改名弧**（7 个提交，含命名终审与中文口径清理）；⑤ 精读并处置 **R3-22**（`z_call` 尾字
> 三方契约对齐，零行为）；⑥ **try_ptr"未受测"记录实测结项**并补缺失形状用例；⑦ 回答"回到 review 什么
> 状态"；只读调研后用户拍板 **R3-23 先诊断口径、随后真支持**，两份规划入档；⑧ 三处记账收口（G3 结项、
> 活台账立案、roadmap 口径）。工作树干净，`master` 与 `origin/master` 同步。

## 水线（当前）

- 正向 **527/527**、reject **63/63**（annotation `64 matched / 0 mismatch / 0 noann`、pseudo residue OK、
  guard coverage `30/25/0`、air lockstep `tags=222 narrow=35 overrides=35 cited=8 arms=194`、walk
  lockstep `222/217/222/33/5`、载体门 `pseudo=2 container=2 spill=104`、demote `loop_carried=9`、
  操作数审计 `902 指令 / 6 pin`）、单测 **64/64**、anchors **83 searched=5 stale=0**、`tests-bug/` 空池。
- stage3 指纹 `0.15.2+ztask.dd2eff68cc88c11590be088b05bd3eb93ec14a76c86b29b764ca86aaa17b956c`
  （短号 `dd2eff68`）：`zig version` 自报串与 `.source-stamp` 逐字一致，且**最后一次重建后跑的是全量**
  （R3-22 的契约改动与新用例都在指纹内）。
- HEAD `bfb57d97`（已推）。

## 本轮落地（按提交）

### A. R3-20：`.none` 槽不再断言（`20abafb1` fix + `75f3c141` docs）

Pass D 发现：`z_spawn` 的 ctx 槽在"跳过 ctx / 无 `init`"那条路上是 `.none`，旧读点直接送 `slot()` 解
Ref ⇒ 撞 `toIndex` 的 `assert(ref != .none)`（rc=134 栈中止）。修法：该读点改 `toIndexAllowNone()`，
`.z_spawn` 臂补契约注释；新钉 `tests-reject/rej-spawn-skip-ctx-none.zig`（修前 rc=134，修后干净拒绝
`z pass could not lower z_call: spawn_shape`）。复验：正向/拒绝/单测全绿。

### B. `z_lower` 逐行覆盖清单结项（`e643bfc4`）

报告新增「2026-10-16 — `z_lower.zig` 逐行覆盖清单（结项）」：按当前行段把 Part 1..19 映射到各轮精读，
结论是每个 Part 至少经过一轮逐行、相邻区间边界相接无空洞；诚实边界写明（各轮读到的是当时修订，其后
提交的 hunk 由那些提交自身 diff 复验）。R3-01..23 连续无缺号、TODO/FIXME/HACK = 0。

### C. pseudo 命名改名弧（7 提交 `4b620c52`..`88f63e84`）

- `4b620c52` 源码（24 文件）：AIR tag doc/注释/标识符统一到 **pseudo-instruction / pseudo**；锚点门抓出
  漏网符号 `wantMarkTag` ⇒ `rename-identifiers.py` 改 `wantPseudoTag`，重建指纹 `4dfb68ef…`。
- `09a4e289` 工具+门+语料（50 文件）：`check-pseudo-residue.sh`、`carried: kind=pseudo`、
  `check-carrier-reach.py` 的 `CASES`/`CARRIED_KINDS`、`tests/pseudo-slot-loop-carried.zig`。
- `416581e2` 活文档（11 文件）；`387f3d92` policy 行改用现术语描述归档档（档名仍留旧词，见下）。
- `c306e681` `run.sh` 图例："marker"→"signature"（那是崩溃日志行，与 AIR 无关的假朋友）。
- `ef0bc14a` 中文口径：`comptime 内标记`→`原语`、`conventions.md` 的`标记层`→`发射层`。
- `88f63e84` 命名终审：`site_pseudo`→`site`、`PseudoKind` 补文档、`pseudoReadsStayInRun` 文档重排。
- **诚实边界**：历史档（`docs/sessions/**`、`docs/archive/**`）56 档/311 行旧词**不扫**（冻结历史）；
  档名 `2026-09-10-marker-lifecycle.md` 保留（该档逐字引用当时代码 `wantMarkTag`；先例
  `2026-09-20-userdata-uninitialized.md`）；剩余 `mark*` 全属上游假朋友（`OpEnqueueMarker`、
  `linemarkers`、`else_reloc_marker`）或本仓异义（`Survey.mark`/`declineMark`/`marked` 位图、ctx
  fixture 字段 `marker`）。

### D. R3-22：`z_call` 尾字三方契约对齐（`38ec7dcc`，零行为）

- 契约（doc）说尾字是内层 `.call` 的 **ref**，Sema 写的却是**裸 `Index`**，真通路
  `visitStationArgs` 也按 Index 解——`visit` 的 `.@"z_call"` 臂按 Ref 解，靠"Index 的 bit31=0 ⇒ 被当
  interned ref ⇒ `toIndexAllowNone` 返回 null"的**编码巧合**才无害。
- 陷阱：任何"顺手改成 Index 语义并要求内层 call 是 body 成员"的改法都会让 `verify` 族**拒掉所有含
  z_call 的程序**（内层 call 被 Sema 剪出块流、无 body 拥有）。
- 修法：该臂改为**显式声明"本指令无自有操作数"**（`return .{ .ok = true, .found = false }`）；`Air.zig`
  tag doc 改为 "the inner `.call`'s instruction index (an `Index`, not a `Ref`)" 并写明原因；`Sema.zig`
  两处发射注释同步。find/verify/replace 三态逐位等价；锁步门 `arms` 195→194 是预期（该臂不再映射成员读）。

### E. try_ptr 覆盖结项（`3ed2195e` 用例 + `ea14ddaf` 台账）

- **原记录被实测推翻**：gdb 断点计数（Debug stage3，9 条臂各一断点跑完整编译）显示既有正例
  `tests/try-ptr-cross-yield.zig` 已命中 **8/9** 臂（collect 1、borrow 82、extra 3、visit 3、survey 1、
  plan 1、lowerTries 1、emitter 1）。
- **唯一 0 命中的 `assertChildren`（`:2481`）结构性不可达**：`assertLowered` 走**发射后**体，try 在那里
  已被 stand-in（flag + payload + 内联错误路）取代；值 try 兄弟臂用 `tests/zfn-try-call.zig` 复核同样 0。
  两臂保留（将来扁平体真留下 try 时会正确枚举子体，而不是被 `else` 当叶子）。
- **新增行为覆盖** `tests/try-ptr-station-operand.zig`（44 行）：try_ptr 的操作数**由站结果派生**
  （`e = z_call maybe(n)` → `&(try e)`，`TryPtr.ptr` 指向 pass 写过的帧槽），payload 指针再跨一个 z_call
  站。实测 AIR：`is_non_err_ptr` / `unwrap_errunion_payload_ptr` 作用在该帧槽地址，指针经 store/load
  跨站。首跑 PASS ⇒ **形状本已正确，缺的是覆盖而非行为**。

### F. R3-23：决定与两步规划入档（`bfb57d97`，仅文档）

- 事实（报告条目）：`sw: switch (x) { .a => continue :sw .b }` 的 AIR 是 `loop_switch_br` 容器 + case 体尾
  `switch_dispatch(%26, 新操作数)`；`visit` 没有该臂 ⇒ 参数改写与分配器改写先后放弃 ⇒ 全函数 decline，
  报文却点名无关的存活伪指令（`z pass could not lower z_yield: emit_shape`）。
- 调研新增两条依据：锁步门 `ACK_ABSTAIN` **已声明** `switch_dispatch` 为唯一"读真操作数"的有意弃权
  ⇒ (i) 的报文表可由门交叉校验；两个改写现场都持有失败指令的 tag ⇒ (i) 极小。另：`declineMark` 是
  **先到先得**，`.emit_shape` 会先占位 ⇒ (i) 必须先定"**输入事实优先于 pass 阶段**"的口径。
- (ii) 的 AIR 契约（上游取证）：`loop_switch_br` 的操作数是**可写槽**——x86_64 `airLoopSwitchBr` 把操作数
  存进该指令自己的 tracking，`airSwitchDispatch` 写槽后**回到该 switch 的分派点重分派**；
  `Air/Liveness.zig:96-97` 的 loop 分析把 `switch_dispatch` 的目标按循环目标处理。`switch_dispatch` 用
  `br` 字段：`block_inst` = 目标 `loop_switch_br` 的**指令 Index**（结构），`br.operand` = 新操作数（真 Ref）。
- **用户令**：先 (i) 后 (ii)，两步都要做；本轮只入账。规划（(i) 6 步 + (ii) 落地形状/难点/门/测试计划）
  在 `docs/review-report.md` 的 R3-23 条目；活台账同名节只留活状态与指针。

### G. 三处记账收口（`fe934bc3`）

- `tests-bug/README.md`：状态行 `31 files (2026-09-14)` → **`0 files (2026-10-16)`**；**G3 标 closed**
  并附逐名核对（34 个 z_call 名字 **34/34 已在 `tests/`**，`tests-reject/`/`tests-probe/`/本目录 0 剩余）；
  死指针 `docs/zpass-open-issues.md item 24`（编号已退役）改为节名 `非标量值跨挂起`。
- `docs/zpass-open-issues.md:91` 新增实名节「`switch ... continue :label` 在 z_fn 体里被拒 —— 待办」。
- `docs/zpass-roadmap.md:9-10` 删去"没有已知的形状缺口"，改为"没有已知的**静默错值**"+ 唯一形状缺口；
  §2 加待办一行。
- 另：Pass D 的 scratch（`work/tmp/passd/`、`work/log/passd-audit-all/`）已被清理 ⇒ 报告里对它的引用
  加注"探针/日志需按记录的形状重建"（`docs/review-report.md:787`）。

## 关键机理 / 裁定

- **R3-22 的教训**：同一 word 的两个读者解读不同，靠位编码巧合才没炸；契约（doc）必须与发射端一致，
  读端宁可"不读"也不要"猜"。修后该臂不读任何 word ⇒ 陷阱消失（不是把误读删掉了事）。
- **"覆盖"的口径**：断点计数是"这些臂今天是否被走过"，不等于覆盖率；断言族对已被降级掉的 tag
  结构性不可达（`assertChildren` 的 try/try_ptr 两臂），保留是防御而非死码。
- **R3-23 (i) 的口径**：decline 原因按"输入事实优先于 pass 阶段"；用户报文只讲源级构造；报文表与
  锁步门 `ACK_ABSTAIN` 交叉校验防漂移。
- **R3-23 (ii) 的契约**：`loop_switch_br` 操作数是可写槽（dispatch 写、头部读）；`block_inst` 是 Index
  ⇒ 结构字段不参与改写（与 z_call 尾字同纪律：walk 只读 `br.operand`，目标经 plan 的 label 映射解析）；
  槽是 **loop-carried** ⇒ spill 判定是硬点。
- **包线**：`max_body_nesting = 256` 已落地（`.nest_depth` 专属报文）；再往上抬的前置是 **R3-21**
  （宽度代价：400 臂 72s / 700 臂 354s vs 同形 plain 3.4s）。
- **探针缺口**：Pass D 的 scratch 已清，报告点名的探针需按记录形状重建（R3-23 (i)/try_ptr 复跑同理；
  try_ptr 的计量脚本与输出也随 scratch 一起没了，见 §下一步）。
- **命名纪律（沿用）**：全称 `pseudo-instruction`、短称 `pseudo`，标识符一律 `pseudo`/`Pseudo`，
  不发明缩写；历史档不改写。
- **发布五项**（tag / 产物 / 版本串 / 发布说明 / 上游关系）继续封存，等用户发起。

## 下一步

1. **首选：R3-23 第一步 (i) 诊断口径**——6 步在 `docs/review-report.md` 的 R3-23 条目（记录 tag →
   优先级口径 → 报文 → 门交叉校验 → reject 钉 → 文档收尾）；预计一个会话内闭环。
2. **随后：R3-23 第二步 (ii) 真支持**——设计规划已入档；动手前先把 **loop-carried spill** 的交界面
   想清楚（pc 槽是同构先例），再补 walker 臂与发射形状。
3. **R3-21（等用户排期）**：loop 祖先链预计算（同时修宽度代价）+ `body_of`/`pos_of` 按体缓存；需用户
   给验收目标；它是抬包线 >256 的前置。
4. 发布五项封存（用户主动发起）。
5. 可选清理：dated 会话档 56 档/311 行旧词（纯机械）；`work/tmp/` scratch。
6. R2-15 保持观察；R2-17 register 维持暂缓；死文档/死注释/死函数继续扫。

## 关键文件锚点（当前树）

- `docs/review-report.md`（931 行）：R3-22 处置 `:812`；R3-23 决定 + 两步规划 `:842` 起；
  「2026-10-16 — try_ptr 通路覆盖实测（结项）」`:907`；Pass D 证据目录注记 `:787`。
- `work/zig-src/src/z_lower.zig`：`DeclineReason`/`declineMark` `:68`/`:78`；`.@"z_call"` 走查臂
  `:2106`；`br`/`switch_dispatch` 有意弃权注记 `:2033-2037`；`PseudoKind`/`wantPseudoTag`
  `:3192`/`:3193`；两个改写 decline 点 `:7587`（参数）/ `:7646`（alloc）。
- `work/tools/check-walk-lockstep.py`：`ACK_ABSTAIN`（`switch_dispatch` = 唯一"读真操作数"的弃权）。
- `tests/try-ptr-station-operand.zig`（新，44 行）；`tests/try-ptr-cross-yield.zig`（参数形）；
  `tests-reject/rej-spawn-skip-ctx-none.zig`（R3-20 钉）。
- `docs/zpass-open-issues.md:91`（新实名节）；`docs/zpass-roadmap.md:9-10`；`tests-bug/README.md:24`
  （状态行，G3 结项在其 `:221`）。
- 指纹/stamp：`work/zig-src/build/stage3/.source-stamp`；构建入口 `./work/build.sh`。

## 建议回读顺序（回家后快速上手）

1. 本档 §关键机理 + §下一步。
2. `docs/review-report.md` 的 R3-22 条目、「try_ptr 通路覆盖实测（结项）」节、R3-23 条目（含两份规划）。
3. `docs/zpass-open-issues.md:91` 与 `tests-bug/README.md`（状态行 + G3 结项）。
4. `git log --oneline 7e4b8e62..HEAD`（本轮 15 个提交）。
