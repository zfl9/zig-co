# z_lower.zig 逐行精读台账（归档快照）

> 2026-10-28 从 `docs/review-zlower.md` 冻结：本档是逐行精读的过程记录，D/U 编号只作历史索引。
> 现行裁定与重开判据在 `docs/open-issues.md` §2／§2.1；差异处置批次在
> `docs/archive/2026-10-28-upstream-diff-review-dispositions.md`。

本轮目标：把 `work/zig-src/src/z_lower.zig`（起点 8535 行 / 122 个顶层 fn）**逐行**读完并收口。
这是本轮唯一的记录处，**不再往 `review-report.md` 追加**（那份报告已冻结并移入 `docs/archive/2026-10-18-review-report.md`，其中的 `R2-`/`R3-` 编号属冻结历史）。

## 开轮背景

- 起点提交 `f2f54d45`，编译器指纹 `919f54d9`，水线：正向 539/539 · reject 16 门 · 单测 64/64 · 探针 8/8。
- 上一轮（已归档 review report 的 R2）只把 `z_lower.zig` 读到"骨架印象 + 若干区域深读"，明确声明
  **Part 17 展开链、Part 18/19 发射器主体未逐行**；其后又有大批落地（稠密序号 + `switch` 分派、
  ②④⑥ 稠密化、verify 支配树重写、宽度上界删除、包线 1024），这些都没被逐行复查过。
- 本轮按**固定行区间**切单元推进，不按文件里的 Part 编号组织（Part 号只在需要指路时提）。

## 方法与纪律

- **单元切分**：每单元 300–700 行；大函数（`emitPlan` 1063 行、`expandSpawnOne` 441、泛型 `Walker` 431、
  `emitDriveSequence` 239）先按其内部注释分段，再定为子单元。
- **覆盖判据**：单元读完 → 覆盖表标 ✅（附读到的提交）→ 结论写进本文件（"无发现"也要写）。
  没记录的读等于没读。
- **十面镜子**（每单元重复）：① 边界（extra 偏移/切片长度/索引算术）② 读写对称（append↔decode）
  ③ 所有权与生命周期（借用是否跨 append、谁分配谁释放）④ 失败路径（try/decline/OOM/锁释放）
  ⑤ 不变量与断言（前件是否由上游保证、debug-only 空隙）⑥ 注释与实现一致（含 doc 指针、spec 节号）
  ⑦ 可移植性（宽度假设、指针宽度、endian）⑧ 死码与重复（残留能力、空壳 banner）
  ⑨ 命名与形状（不透明代号、缩写、`str_X`、`ctx/_ty/_ref/_ns` 族）⑩ 性能形状（循环内查表/分配，要实测）。
- **九条横切链**（纵读之外另做，抓"生产者—消费者不一致"）：帧布局链、站点生命周期、pc 链、操作数链、
  六个 pseudo 的全生命周期、拒绝门（对"合法程序零拒绝"逐条给依据）、extra 编解码索引表、锁与并发、spec 追溯。
- **发现命名**：用"症状＋机理（＋用例文件名）"实述，**不用 `R4-01` 这类代号**（`AGENTS.md` 命名纪律）。
- **首列语义**：源码改动的行写落地的那笔**提交**；验证/结论行的落地标识可以是它产生的**树指纹**
  （8 位前缀，例：D168 `45b8f877…`）；无代码改动写 `—`／`无代码改动`／`未做（原因）`。两者用
  `git cat-file -e <8位>^{commit}` 区分：不认即指纹。指纹可用 `work/tools/source-stamp.sh` 的
  `zig_co_source_fingerprint` 在该提交的 worktree 上复算 —— 2026-10-26 四个值（`45b8f877`／
  `750f72f1`／`afc2e802`／`333ce50f`）已由办公室从 detached worktree 复核一致。
- **证据**：能机器化的一律挂门或探针；可疑处先 `tests-probe/` + `work/run-probe.sh`，确认后带断言转正 `tests/`；
  临时仪器用 `ZIG_CO_AUDIT_*` 开关，**用完删净并核指纹复原**。
- **路径口径**：条目按**当时**的树记录；`tests-probe/`、`tests-fail/`、`work/tmp/` 里的临时形状在转正、改名或
  删除后不再回改，按主题在 `tests/`、`tests-reject/` 或 git history 里找；活文件以当前树为准。
- **暂停条件**：任何单元一旦暴露"结构性模式"问题（例如 extra 编码不一致），**立即停止纵读**，先全仓扫同类形状，
  扫完再回队列——否则同类问题会在后面重复撞见。
- 本文件只做记录；发现要改源码时另开独立提交（测试即规约：先探针、后修复、带钉子）。

## 覆盖表

| 单元 | 行区间 | 区域（就近函数/结构） | 状态 | 读到（提交或指纹） |
|---|---|---|---|---|
| U1 | 1–260 | 文件头、导航图、布局常数、`TaskHead`/`resolve` | ✅ 已读 | `f2f54d45` |
| U2 | 261–876 | AIR reader helpers、`BodyCursor`/`BodyRef`、`ice`/`gateFail`/`assertAlways`、prologue/terminal 自检族 | ✅ 已读 | `3a1ee53a` |
| U3 | 877–1372 | `BaseRefs`/`actorRetTyOf`/`verifyBody`/`pcSlotType`/`FrameLayout`（含 5 个单测）/帧访问小件 | ✅ 已读 | `936ae9fd` |
| U4 | 1373–1662 | `zLowerFnBody` 三路由与残余判定、`countZPseudos`/`firstResidueTag`、`surveyBodyMembers` | ✅ 已读 | `372f484c` |
| U5 | 1663–1804 | 空壳 banner、comp 小件、`decodeStationSite`、`ZSite` | ✅ 已读 | `429b8374` |
| U6 | 1805–2401 | 泛型 `Walker` + `RefWalker` | ✅ 已读 | `fa6dc949` |
| U7 | 2402–2639 | `ZSnapshot` + assert 自校验族 | ✅ 已读 | `c0e96436` |
| U8 | 2640–3164 | `InstTable`/`UsersIndex`、`Survey`、`expandDrive`、`decodeDriveChain` | ✅ 已读 | `dd5142a1` |
| U9 | 3165–3403 | `emitDriveSequence` | ✅ 已读 | `c78bdf5e` |
| U10 | 3403–3784 | resume/cancel 展开（含 `expandCancelOne`） | ✅ 已读 | `9adc356a` |
| U11 | 3785–3818 | `expandSpawn` 入口、`spawnSkip` | ✅ 已读 | `4c448dd0` |
| U12 | 3819–4260 | `expandSpawnOne` | ✅ 已读 | `413f1368` |
| U13 | 4261–4557 | `LowerWriter` + 发射助手 | ✅ 已读 | `ef6014c5` |
| U14 | 4558–4923 | `OrderWalk` | ✅ 已读 | `baba8daa` |
| U15 | 4924–5189 | `lowerTries` | ✅ 已读 | `2e44bee4` |
| U16 | 5190–5450 | `spillAnalyze` + `allocStaysOnStack` | ✅ 已读 | `19ea26d5` |
| U17 | 5450–5867 | 槽/操作数自检助手（`blockStaysOnStack`、payload window 两表、`dataHoldsRef`、`scanUnreportedRefs`、`auditPrintedOperands`） | ✅ 已读 | `09847030` |
| U18 | 5868–6092 | `planBuild`、`planAudit`、`PseudoTarget`、`storeDeliveryOk`、`directDeliveryOk`、`walkUser`、`relinkSiteArgs`、`placeReads` | ✅ 已读 | `62ab4926` |
| U19 | 6093–7072 | `surveyBodyRef`、`Emitter` 全 struct（字段、`emitStation`、`emitBody` 与全部助手）、`blockTargets`/`branchTargetBlock`/`switchBodyTargets`、`VerifyVisibility` | ✅ 已读 | `4ef6df51` |
| U20 | 7073–7400 | `dominatorIntervals`、`intersectDominators`、`verifyEmittedBody` | ✅ 已读 | `ee96ba5a` |
| U21 | 7400–7472 | `resolveIesUnion`、`zFnTaskType`、`naturalPtrType`、`lowerBody` | ✅ 已读 | `75611cae` |
| U22 | 7473–7781 | `emitPlan` 前段：plan 层、scope gate、隐藏参数切分、`@task` 改写、站点解码、投递分级、块/局部/产出收集 | ✅ 已读 | `d97700ea` |
| U23 | 7782–7849 | `emitPlan` 跨挂起分析：`OrderWalk`/drain 走、`spillAnalyze` 调用、child 槽并集、`loop_switch_br` 收集 | ✅ 已读 | `5d90cc30` |
| U24 | 7850–8535 | `emitPlan` 突变点→发射：帧梯级、前导材料、四族 use 改写、`placeReads`、入口分派、`Emitter` 驱动、提交 | ✅ 已读 | `08cc6263` |

第二轮（处置增量复核，档位 C）另起章节，见文末；U25–U61 的覆盖记录也在文末，完整清点见状态节的 62/62。

## 状态（2026-10-27 刷新）

- **覆盖**：**62/62** 行覆盖表全部 ✅（`z_lower.zig` 现 **10822** 行；U1–U61 ＋ 上游残差 ＋ U37+ 六个面）。
- **发现**：D1–**D181** 连续无缺号，**每条都有处置行或裁定行**（处置表每行可检索；D116 这类“记录不计修”
  也有行，写作 `—（不计修）`）。
- **疑点**：Q1（失败身份分桶）已裁定并写进 `docs/zpass-policy.md`，站点普查完成；Q2（钩子签名跨阶段信任）以
  spawn-meta 横切关闭（`Zcu.z_ctx_validated` ＋ 三处 `ice`）。
- **按裁定保留的待办**：**无**。三处常被误读成待办的地方写在这里：
  - **D102**（`-Dversion-metadata=` 空串 ⇒ 带尾点的版本串）：用户 2026-10-24 明示“今日不可达，不处理” ⇒
    本条保持**记账**，不排活。
  - **D45／D46**（跨线程帧 miss）：D132 复核确认**两条都已关闭**（D45 的第二次证伪：主队列单线程；D46 取
    A′ 已落地）。D46 段尾那句“仍开放”已追加订正行。
  - **D32／D34 的 OOM 故障注入**：属**口径声明**（OOM 无法确定性触发），不是欠账。
- **记录级观察**：44 段，均显式标注“不算发现”。原“需要时再归拢”的三条已于 D133 逐条处置（一条改实述、
  一条量化后归性能弧、一条结案）。D23 的 tests 族已于 2026-10-20 全清（`tests*/` 与 `tests-reject/README.md`
  的最后 45 处 spec 节号引用改成实述），`check-spec-refs.py` 的基线随之**排空**（0 处）。

## 发现

分级：`缺陷`（会错/会崩，要修）· `文档漂移`（注释/导航与代码不符）· `冗余与死码` · `疑点`（需裁定才能定性）。

### D1 `Part 4` 是空壳 banner，导航图仍承诺内容 · 文档漂移 · 低危

- 现象：导航图（`z_lower.zig:19`）写"Part 4: classified rejection gates"，但 1663 行的 banner 下一行直接是
  Part 9 的 banner，**该节 0 行内容**。
- 机理：原先长在这里的 `ResumeRegion`/`RegionPatch` 一族随旧路退役被 `4ad44e51` 删除（`git log -L 1660,1668` 可证），
  banner 与导航图条目没跟着走；真正的"拒绝门"助手（`ice`/`gateFail`/`assertAlways`）如今在 493–514 行，
  位于 Part 2 的区间里。
- 处置建议：删掉空 banner 与导航图那一行，或把导航条目改指 493–514（二选一，看是否仍想保留 Part 号作稳定标识）。
- **2026-10-19 处置（Batch A）**：删掉空壳 banner 与导航条目；“rejection gates” 并入 Part 2 行（`ice`/`gateFail`/`assertAlways` 确在 493–514，属 Part 2 区间）。Part 号不再承诺连续，无 Part 4。
- **2026-10-23 处置（根因，`a247dac7`）**：“不再承诺连续”只治了症状：再把 10 个 banner 排开看，被删掉后
  留下空号的是 **4–8、11、12、14（九个）**——导航图仍在列它们，读者无法从中分辨“这里本来有东西”与
  “这里什么都没有”。同时那句“Part 号作为稳定标识”的理由已院空：全文件**没有任何一处**用“Part N”
  互相引用（grep 可证）。于是整体改成**语义小节名**，导航图重复同一串名字，并加门
  `check-section-map.sh`（闸 22 → 23）：导航图与 banner 的内容与顺序必须一致、名字不得重复、每节至少
  含一个声明（最后一条正是 D1 的形状）。旧编号 → 新名对照（历史记录里的“Part N”按此表读）：

  | 旧 | 新 |
  | --- | --- |
  | Part 2 | AIR reader, setters and rejection gates |
  | Part 3 | Pass entry, frame layout and prologue |
  | Part 9 | Child call and union helpers |
  | Part 10 ＋ Part 13 | Station decoding (ZSite)（两节合一） |
  | Part 15 | Operand walker: find, replace, verify |
  | Part 16 | Self-verification asserts |
  | Part 17 | 拆为 Body survey and its index tables / Drive chain decode and expansion / Pseudo-instruction location and write-back / Resume, cancel and spawn expansion |
  | Part 18 | LowerWriter and emission helpers |
  | Part 19 | 拆为 Plan layer: tag sets, plans and analyses / Plan build and audit / Emitter / Emitted-body verification / Lowering entry and plan walk / Emit plan |

### D2 "the ~60 `@ptrCast` sites" 计数已陈旧 · 文档漂移 · 低危

- 现象：`z_lower.zig:31` 的布局 pin 注释称本文件有 "~60 @ptrCast sites"，实测 **29** 处（`grep -c`）。
- 机理：pin 的前提（`Air.Inst.Index`/`Ref` 均 4 字节，u32 extra 与它们互转）仍成立，只是历次重构（②④⑥ 稠密化、
  游标化）把站点数砍掉了一半多；注释里的数字没人跟着数。
- 处置建议：改成不带数字的表述（"the `@ptrCast` sites that reinterpret …"）或写下当前数与"随重构变化"的提示。
- **2026-10-19 处置（Batch A）**：改为不带数字的 "the `@ptrCast` sites in this file reinterpret …"；pin 的论证不变。

### D3 `lowered_leaf` / `lowered_comp` 的区分没有读者 · 冗余与死码 · 记录级

- 现象：两个标志只在 `zLowerFnBody` 内被写（1427）、被读一次（1493 的 `claimed = lowered_leaf or lowered_comp or lowered_actor`）；
  区分二者的 `is_leaf_shape` 只另外喂给 rollback 日志文本（1434–1440）。
- 机理：leaf/comp 是旧"纯转发合成器/叶子"两条路的簿记；发射器合并成一条后（代码注释自己写着"One flat emitter owns
  every z_fn body … differ only in which bookkeeping flag the caller reads afterwards"），这个区分对**决策**已无影响，
  真正被引用的只是两条 rollback 日志字符串（普查工具在读）。
- 处置建议:要么把两个 bool 合成一个 `claimed_shape`(日志文本保持不动),要么在字段注释里点明"区分只为日志/台账"。
- **2026-10-19 处置（Batch B）**：字段 doc 点明“leaf/comp 的区分只喂 rollback 日志文本；决策一起读两个 flag”（保留双 flag，不合并）。
- **2026-10-20 处置（随两相流水线合并，至此全清）**：三并一 —— `lowered_leaf`/`lowered_comp`/`lowered_actor` →
  `ZFnRecord.lowered`，`is_leaf_shape` 删除，rollback 日志并为一条 `zassert z_fn rollback func=…`。前一笔
  “保留双 flag”由此取代。顺带核实了上一笔里“普查工具在读日志字符串”的说法：`work/tools/`、`work/*.sh` 与
  `tests*/` 都没有 grep 这三条串（只有 `docs/zpass-policy.md` 的日志词表引用，已同步改写成单条）。

### D4 `BodyRef.at` 无任何调用者 · 冗余与死码 · 低危

- 现象：`z_lower.zig:452` 定义 `fn at(self: BodyRef, idx: usize) Air.Inst.Index`（doc 写 "Random access through the live base … one element out, no slice held"），
  全仓 0 引用（`grep -rn '\.at('` 只命中 InternPool 的 `Bytes.at`；`BodyRef.at` / `"at"` 亦零命中）。
- 机理：游标化（`BodyCursor`）+ `range()` 落地后，随机访问入口没人再用；它还是唯一**没做边界检查**的访问器
  （`get()`/`range()` 越界都走 `ice`，`at` 直接切片索引，ReleaseFast 下越界是未定义读）。
- 处置建议:删除("不留死能力");若确要保留,则必须补上与 `range` 同级的边界 `ice`,否则它与本文件"安全网不依赖构建模式"的纪律冲突。
- **2026-10-19 处置（Batch B）**：删除 `BodyRef.at`（0 调用者）——本文件不留未边界检查的访问器；`get`/`range` 仍是仅有的入口。

### D5 `assertHookIsLastTouch` 的扫描范围比注释口径窄 · 文档漂移 · 低危

- 现象：唯一调用点（868 行）传 `tail_start = outer_else_len + hook_slot_len`，即**跳过钩子自己的两个槽**
  （ctx 字段指针 + 钩子调用），于是 `arm[tail_start..]` 今天只剩一个 join `br`；`br` 不在被检 tag 列表里
  （`else => continue`），所以该断言当前的"可触发面"= 将来有人在钩子后插入触碰任务的指令。
- 机理：它是一条**回归绊线**（形状被钉住），但注释说的是"钩子之后 pass 不再触碰任务内存"这一更宽的契约——
  跨臂、以及终端序列之外（驱动循环、帧回收路径）的触碰都不在覆盖内。
- 处置建议：把注释口径收窄为"本臂内、钩子之后"；"钩子是否真为 pass 最后一次触碰任务"另立横切项，
  在帧/任务链（U9/U14）复看。
- **2026-10-19 处置（Batch A）**：注释收窄为“本臂内、钩子之后”。跨臂/终端序列之外的“最后一次触碰”是设计层命题（挂在钩子语义与运行时），本断言不承担；不再作为本台账的待查项。

### D6 `verifyBody` 的容器集合比它自己的文档、以及所有同类遍历都窄 · 自检覆盖 · 中低危

- 它是"AIR 自我描述一致性"的绊线（每个构建模式都跑，`zLowerFnBody` 出口 1482 + 展开轮 3074/3794 共 3 处调用），
  但 `switch` 只处理 `block`/`loop`/`dbg_inline_block`/`cond_br`/`try`，**漏 `try_cold`、`try_ptr`/`try_ptr_cold`
  以及 `switch_br`/`loop_switch_br` 的 case/else 体**。
- 四套遍历同一份“容器集合”的实测对照：

  | 遍历 | block/loop | dbg_inline | cond_br | try | try_cold | try_ptr(_cold) | switch_br | loop_switch_br |
  |---|---|---|---|---|---|---|---|---|
  | `verifyBody`（936） | ✓ | ✓ | ✓ | ✓ | ✗ | ✗ | ✗ | ✗ |
  | `collectBodyTaggedIn`（563） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
  | `Survey.walkBody`（2969） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
  | `Walker`（2114 一带） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

- 影响面：这些窗口在别处仍被读（survey 的 `fits` 自会核界、walker 也会读 operand），所以不是静默读坏；
  但这个自称“每个构建模式都跑”的绊线在它们身上**不生效**，与文档口径（"still describes itself consistently"）不符。
- 待与 U20（`verifyEmittedBody`）对一下：发射器自造的入口分派就是一个 `switch_br`，它的 case 体是否在 U20 那边覆盖。
  **2026-10-19 回答（U20 单元记录）**：入口分派的 case 体逐条是 `z_br(target)`、else 是 `unreach`，`blockTargets`/`switchBodyTargets` 恰好把这些 case 边加进支配图，`VerifyVisibility` 也随之覆盖 ⇒ 那一类窗口在 U20 的验证器里已盖；`verifyBody` 自身容器集合偏窄这一点不受此影响。
  处置建议：要么把容器集合扩到与 survey 一致，要么把文档口径收窄为"pass 就地重写的容器"。
- **U7 补强（读 assert 家族时的对照）**：`verifyBody` 的漏法是 `else => {}`，**完全静默**（不报也不记）；
  而它的同类解码器 `assertChildren`@2522 是它的**严格超集**（六族：block/loop、dbg_inline_block、cond_br、
  try/try_cold、try_ptr/try_ptr_cold，逐条偏移与 Air.zig 声明对得上），且 `assertChildren` 的两个调用者
  （`assertLowered` 的 BFS 2474-2483、`assertEmitOrder` 2620-2635）都先显式展开 `switch_br`/`loop_switch_br` 的 case ＋ else
  ⇒ 成功路径的自检把这两类容器盖全了，`verifyBody` 是唯一的刺头。
  风险面因此更具体：`verifyLoweredAir` 是**展开轮之间**的绊线，它漏掉的窗口正是下一轮 expansion 的搜索会走进去的窗口
  （走进去就没有诊断，只有野读）。处置建议收敛为一条：让 `verifyBody` 复用 `assertChildren` ＋ 同样的 switch 展开
  （一处改动既补 D6，又消掉一份重复的容器解码器）。
- **2026-10-19 处置（审计/诊断批次）**：
  `verifyBody` 改为复用 `assertChildren`——固定槽容器与成功路径断言共用同一个解码器（不再各写一份），本函数原有的
  窗口边界检查随之统一为 `ice("container {s} %{d} does not decode")`（tag + 下标即诊断）；switch 臂按
  `assertLowered` 的同款展开递归。容器集合由此补齐 `try_cold`/`try_ptr(_cold)` 与两类 switch；`extra_len`/
  `singleBodyWindow` 在本函数不再使用（后者其余三处调用不变）。未做故障注入：属“不该发生”不变式，且加宽后的
  绊线在 539 正向 + 63 拒收上无假阳性。

### D7 `pc_ptr_ref` 一名两义（类型 ref vs 字段指针值 ref） · 命名 · 低危

- `BaseRefs.pc_ptr_ref`（881）与 `emitFrameAccess(..., pc_ptr_ref)`（1282）指的是 **`*pc_ty` 类型 ref**；
  而 `emitEntryDispatch(..., pc_ptr_ref, pc_ty, ...)`（1345）的实参是 `frame_access.pc_ptr_idx.toRef()`（**字段指针的值 ref**）。
  两者都是 `Air.Inst.Ref`，写反了编译器不报错。
- 命名镜纪律(`_ty`/`_ref` 区分类型与值)正是为这类情形设的;建议把其中一个改名（如 `pc_field_ptr`）。
- **2026-10-19 处置（Batch B）**：`pc_ptr_ref` → `pc_ptr_ty_ref`（工具整档重命名，两个“类型 ref”实体统一同名）；`emitEntryDispatch` 的形参单独改 `pc_field_ptr`（值 ref）。注：工具是整档重命名、无法只改一个实体；该形参在函数内只出现两次（签名+使用），改后全档 `pc_field_ptr` 恰 2 处。

### D8 只写在 comptime 剪掉分支里的 `@yield`/`z_call` 使 z_fn 落入“无路由认领”缝隙 · 合法性＋诊断 · 中危

**症状**：`z_fn` 的声明过得了前端的“必须含 z_call 或 @yield”门（AstGen 是词法扫描），但若那个
`@yield`/`z_call` 落在 comptime 剪掉的分支里，AIR 里就一枚伪指令也没有；而 `zLowerFnBody` 的路由条件数的是
AIR 标签（`(yield>0) != (call>0)` / 驱动三件套 > 0），于是三条路由全不认领：既不 lower（无 frame ty），
也不报错（`countZPseudos` 为 0）。真正暴露出来时已经隔了两层，消息指向错误的对象。

**实证**（两个探针已入 `tests-probe/`，`./work/run-probe.sh zfn-pruned` 可复现）：

- `zfn-pruned-yield.zig`（plain fn 里 `@spawn` 它）：`debug(z_lower)` 给出
  `func … is_z_fn=true pseudos call=0 spawn=0 yield=0 resume=0 cancel=0 task=0`（零伪指令，且无 `plan func=` 行 = 没 lower），
  紧跟 `spawn skip: the child registered no frame type`，用户看到的是
  `17:5: error: z pass could not lower z_call: spawn_shape`（钉在 spawn 处，名字却是 z_call）。
- `zfn-pruned-yield-actor.zig`（由已被认领的 z_fn 去 spawn 它）：报错落在被认领者声明处，`decline=spawn_shape`；
  同时证明了**残余陷阱没漏**：残留伪指令把计划拖到 decode 失败 ⇒ `claimed=false` ⇒ 走到报告分支，
  没有被 `claimed` 豁免掉（这是我原本担心的另一个方向，实测不成立）。

**根因形状**：“这个 z_fn 体没有悬停点”这件事没有一条通道在管：前端只管拼写，pass 只管 AIR 标签，中间没有守门人。

**处置选项**（需裁定；按 spec 第 11/56–58 行的口径，`leaf: 含 @yield` 是**源码级**规则 ⇒ 本探针的写法合规 ⇒
现状违反“合法程序零拒绝”）：

1. **降级修复**：路由一的条件放宽为“驱动三件套为 0 且 is_z_fn”即认领（零站点的 leaf 首次驱动即跑到终态，语义自洽）；
   需先确认发射器能吃下无站点 body。好处：程序真能跑；代价：混用组合的“未被认领”兼底会变弱（但混用已被前端拒，属另一层防线）。
2. **诚实地拒**：`zLowerFnBody` 末尾补 `if (is_z_fn and !claimed and residue == 0)` ⇒ 报
   `z_fn must contain z_call or @yield`（指回真正该指的声明）；最小改动，但仍拒一个 spec 口径算合规的程序。
3. 前端收紧不可能：AstGen 不做常量求值，无从知道分支会被剪。

**可行性补充（顺读 U5 时所得，直接影响上面选项 1 的成本）**：`planBuild` 的站点循环前有一段注释（7608–7615）写着
“A z_fn body is an actor whatever it holds … even a body with no station and no yield has to be laid down with the
prologue and the tail that marks the task done. Station-less actors arrive here once a spawn-only body is claimed
… so the shape is admitted rather than declined; a body that the emitter still cannot carry rolls back at its arm
and leaves a pseudo for codegen.” ⇒ **发射器这一侧已经明确接纳"零站点 body"**（spawn-only actor 就是走这条），
而且"载不动就回滚留伪指令"= 响亮失败。选项 1 的主要不确定项因此从"发射器能不能吃下"降级为
"谁来接上这条路由 + 混用兼底怎么保"。

**诊断面的另一半**：`spawnSkip` 的 35 处具名理由只进 `log.debug`，用户消息里一律坍缩为 `spawn_shape`；
`decline_detail` 的 switch 也只给 `.survey`/`.plan_audit`/`.walk_unsupported` 三族填详情，`spawn_shape` 打 `-`。
相邻的 `.plan_audit` 是把理由字符串带进消息的——这条不对称在本例里直接造成了误导。

- **2026-10-19 处置（选项 1 ＋ 兜底，指纹 `7cfe3a33`）**：按用户裁定落地，两处改动：
  - **认领路**：路由一的条件加 `pseudos_none`（`yield`/`call`/`spawn`/`resume`/`cancel` 五个计数全 0；与
    `countZPseudos` 数的正是同一族，`z_task`/`z_task_ty` 是值形伪指令、不在此列）⇒ 按 leaf 认领（`is_leaf_shape`
    同条）。理由：前端判**源码形**、路由判 **AIR**，两侧都看不到对方的事实；发射器早已接纳零站点 body
    （spawn-only actor 就是这条，`planBuild` 站点循环前的注释写明），而“无 call 可转”的体没有 compositor 语义
    ⇒ 记作 leaf（源码里到底是 `@yield` 还是 `z_call` 被剪掉，到这一步已不可知，也不需要知道）。
  - **兜底**：收尾新增 `unclaimed_empty`（`residue == 0 && is_z_fn && !claimed && decline != .none`）——
    道路跑过且 decline 了、回滚后的体又一枚伪指令都没有时，按已记 decline **在声明处**报错；报文主体由
    `@tagName(kind)` 抽成 `subject`（有残留点名残留标签、无残留点名 “this z_fn”），残留那一路的措辞与
    `gateFail("residue without a residual tag")` 断言均未动。
  - **证据**：两探针由 REJECT（`z pass could not lower z_call: spawn_shape`，钉在 spawn 处）转 PASS 并**加强**转正：
    `tests/zfn-pruned-yield.zig`（`done == 7`，首驱即终态）、`tests/zfn-pruned-yield-actor.zig`（已被认领的 body 去
    spawn 它、跨挂起点持子任务句柄、真驱动并取回子任务结果 ⇒ `done == 7`）。debug 日志现为
    `func … is_z_fn=true pseudos call=0 spawn=0 yield=0 resume=0 cancel=0 task=0` 且**无** `decline step=`、**无**
    `zassert … rollback`（= leaf 路认领成功）。
  - **未做故障注入**：兜底分支在实测的四种形状里造不出来（全部降级成功），与 D32/D34 同口径；它的用途是“将来
    发射器再出现类似缺口时别再静默”，这一点写进了代码注释。
  - **水线（指纹 `7cfe3a33`）**：正 **550/550**（+2）、拒 63/63 ＋ 16 闸、单元 64/64、perf 探针 8/8；
    读数**逐字不变**（无新增追加者 ⇒ 借出审计仍 `59 impure scopes`、walk lockstep 仍 `extra_rows=34`）。
  - **活文档**：当时的路线图（`zpass-roadmap.md`，已退役）头部“最后一个形状缺口”改成三个（本笔之前已收两个：switch 臂 `494ecbb2`、
    零宽 switch `afb3de26`）；`z-guide.md` §5 标题补一句“合法形状的拒绝缺口已无已知项（台账 D17/D8）”。
- **2026-10-20 后续（路由合并为两相，行为不变，指纹 `7b88dbfc`）**：按用户裁定的流水线模型，把 `zLowerFnBody` 的
  三条互斥路由改成**两相**——相一（`driver_pseudos = spawn + resume + cancel > 0` ⇒ `expandDrive`＋`expandSpawn`，
  **所有**函数，普通函数到此为止）、相二（`is_z_fn` ⇒ `lowerBody` **一律**跑，`@task()` 的 bitcast 改写就在其中）。
  `pseudos_none` 特例随之删除（“z_fn 一律 lower”直接涵住它），三个 lowered 标志并成一个 `lowered`（见 D3）。
  回滚语义不变：z_fn 的快照在**相一之前**取（展开产物随体一起回滚），普通函数照旧不取（就地展开、失败即编不过，
  残留报告已足以失败）；`snapshot` 缺失而走到 restore 属内部不变量违反 ⇒ `ice`。
  - **自检当场抓到的错**：第一版“禁用混用”的 ICE 写成 `call > 0 && yield > 0`，把 `@spawn`＋`@yield` 的**合法**体判成
    ICE（编译器 panic，`zfn-pruned-yield-actor` 回归）。原因：`@spawn` 的内建 `z_call` 就在 AIR 里（`Air.ZSpawn.call`），
    并非展开才出现。判据改为 `z_call_count > z_spawn_count`（每个 spawn 恰好一枚内建 call ⇒ 差额即源码拼出来的 call），
    并补 `call < spawn` 的 ICE 兜住这条结构事实；更正后全套 551/551 只崩零次。
  - 水线（指纹 `7b88dbfc`）：正 **551/551**（新增 `tests/zcall-pruned-callee.zig`：组合子 `z_call` 调零站点体、
    体内普通 `defer`、终态 `@cancel` 是 no-op 三条断言）、拒 63/63 ＋ 16 闸（`rc=0`）、单元 64/64、探针 8/8；
    读数只动一处：术语锚点 **83 → 82**（词表 `leaf`/`comp` 两行合成一行，属预期）。`--debug-log z_lower` 抽查四个
    形状（零站点 leaf、spawn＋yield 的 actor、双角色 callee、普通函数多任务）均为 0 decline／0 zassert／0 ICE。
  - **活文档**：`zpass-policy.md` 的日志词表由“三条 rollback 串、按路由区分”改为单条 `zassert z_fn rollback func=…`；
    `zpass-glossary.md` 的“五域”表改为“两相 ＋ 两族展开”，`leaf`/`comp` 明确降为形状词（不再是 lowering 路由）。

### D9 `assertLowered`/`assertChildren` 的 "switch arms v1 skipped" 末行与实现不符 · 文档漂移 · 低危（含对 U4 记录的一次更正）

- **更正**：U4 记录曾据这行文档推出"残留伪指令若落在 switch 臂里，计数报告与 `assertLowered` 都看不见"。
  读实现后**撤回**：`assertLowered` 的 BFS 显式展开 `switch_br`/`loop_switch_br`（2474-2483，每个 case body ＋ else），
  `assertEmitOrder` 同样递归进去（2620-2635）并在每个成员上跑残留检查（7 条 `z_*` 标签，2580 一带）
  ⇒ 落在 switch 臂里的残留会被 `assertLowered` 判 false ⇒ 不认领 ⇒ 走报告分支。原述风险不存在。
- 剩下的实情：`assertLowered` 文档头（2449-2455）与 `assertChildren` 文档（2522-2523）都写 "switch arms v1 skipped
  (under-coverage documented)"。对 `assertChildren` 而言"不处理 switch"是**分工**（调用者先展开），说 "under-coverage" 误导；
  对 `assertLowered` 而言该行已被实现推翻（它作为入口确实覆盖）。
- 另：本版本 AIR **没有 prong**（`Air.zig` 里 `prong` 零命中；`SwitchBr{cases_len, else_body_len}` ＋
  `Case{items_len, ranges_len, body_len}`）⇒ "所有臂"就是 case ＋ else，不存在第三种被漏掉的臂。
- 处置：删掉或改正这两行文档。D6 与 D9 因此**不再同族**：D6 是真覆盖缺口，D9 只是注释滞后。
- **2026-10-19 处置（Batch A）**：`assertLowered` 的 "switch arms v1 skipped" 删除（入口确已覆盖）；`assertChildren` 的改为“switch 臂由调用者展开，本函数只答容器 tag”（分工如实陈述）。

### D10 `decodeStationSite` 把解析结果写进局部变量，site 字段仍是解析前的类型 · 死赋值＋意图不明 · 低危

- 1743 构造 `ZSite{ .child_r_ty = child_r_ty }`（此时是伪指令 `ty_pl.ty`，推断错误集形式）；
  1771–1772 解析成功只赋给**局部** `child_r_ty`，此后局部再无读者（本函数内 `child_r_ty` 只出现在 1720/1743/1771/1772）⇒
  返回的 site 里那一位**始终是解析前的值**。
- 下游读 `site.child_r_ty` 的共 8 处：`naturalPtrType`（6243/7947）、`frame.appendLocal`（7955）、`abiSizeSema`（7965）、
  `hasRuntimeBits`（7709）、void 判定（7692）、`directDeliveryOk` 的同一性比较（7703，实现在 6006）、`station_ty`（8353）。
- 今天的可观察后果：`directDeliveryOk` 的同一性比较对"推断错误集 callee"恒假 ⇒ 直接投递快路不生效，
  落到 7712 注释写明的 slot 落路（**这正是它自己的兜底**，所以不错）；槽位/指针类型以"解析前"形式 intern，
  在现有用例里与解析后 layout 等价。
- 两种读法（需裁定）：(a) 那是一次**门**（"resolved memo 必须存在"，miss = decline），字段本就该保持伪指令自己的类型
  （AIR 使用点的类型同一性要求如此）⇒ 删掉 1772 那行局部赋值、把注释写成"只做门"；(b) 本意是写回字段 ⇒ 改成
  `site.child_r_ty = resolved_r_ty`，但那样直接投递快路在这些形状上会变活，必须重跑水线并专门核对使用点类型同一性。
- 倾向 (a)：三个 `zfn-inferred-errset-*` 用例今天全绿且走的是 slot 落路，说明字段的"原始形式"已被下游当作类型真理在用。
- **2026-10-19 处置（数据模型批次）**：选 (a)。`resolveIesUnion` 只当门（`== null` 即 decline），删掉写回局部的死赋值并把 `child_r_ty` 降为 `const`；注释写明字段保留伪指令自身的类型（AIR 使用点建在其上的同一性），推断错误集 callee 仍走它的 slot 落路。

### D11 `compChildCall` 第 2/3 个形参名字与 ABI 顺序错位 · 命名 · 中危（换序即静默 ABI 错）

- ABI 顺序有据：AstGen "append unnamed hidden parameters to the z_fn tail (actor ABI: task/frame/result)" +
  "The last one is result: ?*anyopaque"（`is_optional = i == z_hidden_param_count - 1`）；
  被调侧按位置取用（7539 注释 "Hidden parameters follow the user parameters (task, frame, result)"，7559–7562 逐个认领）。
- 而 `compChildCall` 的形参名是 `(task_ref_arg, child_result_ref, null_ref_arg)`，实际调用点（6449–6458）传的是
  `(task_arg_ref, child_any, result_arg)` —— `child_any` 是**子帧**指针的 `*anyopaque` 化（6421–6423），
  `result_arg` 才是**结果投递**（`?*anyopaque`；只在 void R 时恰好是 typed null，所以 `null_ref_arg` 这个名字看着还挺像）。
- 危险形状：三个形参同为 `Air.Inst.Ref`，照名字"纠正"顺序不会编译报错，只会把子帧指针当结果投递指针传给子 actor。
  与 D7（`pc_ptr_ref` 一名两义）同族：类型同形的参数/字段名与职责不一致。
- **2026-10-19 处置（Batch B）**：`child_result_ref` → `child_frame_ref`（子帧指针 `*anyopaque`）、`null_ref_arg` → `result_ref_arg`（结果投递 `?*anyopaque`），工具整档重命名（各 2 处，均在函数内）。

### D12 `decodeStationSite` 的 decline 出口跳过 `errdefer`，泄漏两个站点列表 · 失败路径 · 低危

- `site.args`/`site.ptypes` 的两处 `appendSlice`（1747–1748）之后仍有 `return null`：
  1752 循环守卫、1775 推断错误集未解析、1785 帧类型缺失（`ensureFuncBodyUpToDate` 失败那条在 catch 里返回，同样越过后半段）；
  `errdefer`（1745）只在 `try` 失败时生效，这些**普通 `return null`** 不收尾。
- 影响面实测：全仓两遍扫描（errdefer + 后续普通 return 的=**1** 个候选，就是本函数；
  局部 ArrayList 无 defer/errdefer 且有普通 return = **0**）⇒ 不是结构性形状。
  且 `decodeStationSite` 今天只有 7602 一个调用者、每个 z_fn body 只有一次 lower 尝试 ⇒
  decode 失败必然走到"残留伪指令 ⇒ 报错"，所以泄漏被限制在**本来就失败的编译**里。
- 修法（纯重排，Δ行为为零）：把两处 `appendSlice` 挪到最后那个 decline 检查之后（其间无人读 `site.args/ptypes`），
  或加 `var keep = false; defer if (!keep) { …deinit… }`。
- **2026-10-19 处置（Batch B）**：两个 `appendSlice` 挪到函数尾（所有 null 出口之后）；errdefer 仍覆盖 OOM。行为逐位不变。

### D13 `Walker(comptime SemaPtr: type)` 的只读实例从未被实例化 · 死能力＋文档漂移 · 低危

- 全仓只有 `const RefWalker = Walker(*Sema);`（2254）；`Walker(*const Sema)` **零实例化**（`grep "Walker(\*const"` 全仓 0 命中，
  连 `const X = Walker(*const Sema);` 这种别名也没有）。于是 `read_only`（1823）在**每一个**实例化里恒 false，
  `writableRef`/`writableExtra` 的 null 分支（1859/1863）与 `slot` 的 "replace on read-only walker" 分支全是不可达代码。
- 文档（1818-1821）说 "FindWalker (*const Sema) is structurally write-incapable"，而 `FindWalker` 这个名字**全仓已不存在**：
  `docs/sessions/2026-09-17-handoff-evening.md:369` 记着它当死码被一并删过（当时的 8 处 `.find` 后来全改成 `RefWalker`）。
- 处置选项：①删掉泛型参数与 `read_only` 及两处 null 分支，`sema: *Sema` 写死；
  ②保留机制并**真的**用它（把 8 处 `.find` 与 1 处 `.collect` 换成只读实例，让"不写"由类型强制，
  `.replace` 的 ctx 在这些调用点本来就传不进去）。倾向 ②：这三类调用点不该写，用类型表达比用注释表达强。
- **2026-10-19 处置（数据模型/防御批次三）**：选 ②，并顺带修掉 doc 名漂移（`FindWalker` ⇒ `RefReader`）。新增
  `RefReader = Walker(*const Sema)`；八处 `.find` 与一处 `.collect` 的宿主函数改用只读实例，另把 `assertEmitOrder`
  （`.verify` 只读，同“不写”族）一并归入，避免留“一个只读站点仍是可写实例”的半状态；`walkUser` 改为对实例类型泛型。
  改后 `RefWalker` 只剩五处 `.replace` 站点（`lowerTries`、`placeReads`、`emitPlan` 三段改写）⇒“不写”由类型强制：
  在只读实例上写 `.replace` 拿不到可变地址，编译期就报错；`slot` 里 “replace on read-only walker” 仍当空地址到达时的响亮兜底。
  语义零变化（三种只读 ctx 都不读 `ptr`）。指纹 b516c3c9；539/539、63/63＋16 闸、64/64、探针 8/8，读数逐字不变。

### D14 `emitPlan` 序言改写处的注释称 "RefWalker declines the `z_*` operand shapes"，今天不成立 · 文档漂移 · 低危

- 原文（8164-8166）："Uses are redirected at the prologue material (a frame slot pointer, or the caller's result
  location) before any label or dispatch lands, since `RefWalker` declines the `z_*` operand shapes."
  引入提交 = `93b941b6`（"extend the flat emitter with the leaf-side shapes"）。
- 今天的实情：`visit` 对**每一条** `z_*` tag 都有臂 —— `z_yield`/`z_task`/`z_task_ty` 在 ty_op 组、`z_resume`/`z_cancel` 在 ty_pl+Bin 组、
  `z_spawn`/`z_call` 专臂、`z_br`/`z_label`/`z_condbr` 各自成组；锁步门把 `visit` 覆盖的全部 `z_*` 标为 fork-owned，
  只要求它们在上游 liveness 里不可达；abstain 分区只有 4 条 wasm/work_group tag（见下）。
  经验侧同向：带局部变量＋`@yield`/`@spawn` 的用例大量存在且必经这三段改写循环，若真拒绝就全部 decline。
- 处置：把理由换成真理由（三段改写的 replacement 都是**序言材料** ⇒ 支配所有站点位置 ⇒ 可以全表改写；
  spill 的 load 不是 ⇒ 只能给被走的那个站点），或删掉该分句。
- **2026-10-19 处置（Batch A）**：换成真理由（序言材料先于所有体位置 ⇒ 其 replacement 支配所有读者 ⇒ 可全表改写）。

### D15 `.z_spawn` 的四槽解码与 `Air.ZSpawn` 的六字段＋尾随实参不符，且没有任何门钉住两侧 · 仪器盲区 · 中低危

- 事实：`Air.ZSpawn{allocator, call, alloc, ctx_value, init_fn, init_args_len}` + 尾随 `init_args_len` 个 init 实参
  （Air.zig:1328-1343）；而 `visit` 的 `.z_spawn` 臂只走 `payload..payload+3`，注释也只列四字段（2179-2197）。
- 消费路径对账（说明今天为何不炸）：`expandSpawn`（3785）在 `emitPlan` **之前**跑（1452-1454 的顺序）；
  `expandSpawnOne` 从 live extra 读 `init_fn`（+4）/`init_args_len`（+5）与尾随实参（+6，3846），
  把 init 实参**拷进**新 `.call` 的实参表（4125 `appendCall`，布局 = `Air.Call{args_len}` ＋ refs，4303-4315）
  ⇒ 改写阶段按 `.call` 臂走的正是这份**副本**；`init_fn` 是函数值 ref（`slot` 视作空槽）；
  被拒的 spawn 留伪指令 ⇒ `declineMark(.spawn_shape)` 响亮报出。所以漏走的两个槽**今天不需要**走。
- 没被覆盖的是"以后"：这四槽是全仓**唯一**在 `visit` 臂里手写固定偏移 extra 解码、却没有 `EXTRA_TABLE` 行的形状
  （三条已登记的 visit 行 = aggregate/assembly/shuffle）；锁步门的"臂无行即失败"只作用于 `extra()` 的臂（`extra_prongs`），
  而 `scanUnreportedRefs`/`dataHoldsRef` 的漏引用兜底只扫**载荷窗口**（`payloadWindow`）⇒ extra 里的漏引用结构上扫不到。
  于是 `Air.ZSpawn` 的字段顺序/数量若被改（本仓自有结构，最容易被顺手改），没有门会响，只能靠用例碰巧覆盖。
- 处置选项：①把这段解码搬进 `extra()`（像 `.call` 那样）并加 `ZSpawn` 行 —— 但门的固定结构行要求臂读到的偏移**恰等于**
  `Air.zig` 声明的 Ref 偏移集（{0,1,2,3,4}），搬过去要么连 `init_fn` 槽一起走（无副作用），要么给门加"允许子集"策略；
  ②只加行 + 让门对 visit 臂也做固定偏移检查；③最小：补注释写清"槽 4/5 与尾随实参为何无需走"（上面的消费路径论证），
  并在门自己的文档里写明这条边界。
- **2026-10-19 处置（数据模型/防御批次二）**：选 ③（最小）。`visit` 的 `.z_spawn` 臂注释改写为机制陈述：本臂只解前四槽（spawn 以值携带的部分）；`init_fn` 与尾随实参由扩展读取（它在任何 plan 走查之前跑，把实参拷进新 `.call` 自己的表 ⇒ 由 `.call` 臂走），被拒 spawn 留伪指令并响亮失败（残留检查或 `spawn_shape` decline）；`init_fn` 是函数值，`slot` 视作空槽。注释同时写明边界：这是 `extra()` 之外唯一的手写固定偏移 extra 解码，走查锁步门只钉 `extra()` 臂（无行，载荷窗口扫描也够不到 extra）⇒ `Air.ZSpawn` 字段重排不会触发任何门；收窄方向是把解码搬进 `extra()` 并登记行。门自己的 docstring（`check-walk-lockstep.py` 的 `extra_agreement`）同步写下该边界与收窄方向。选项 ①（搬进 `extra()` ＋加行）仍待裁，另立一笔。
- **2026-10-19 处置（D15①）**：解码搬进 `extra()`，走 `Air.ZSpawn` 声明的五个 Ref 槽
  （写为**字面**偏移 0..4；循环变量偏移会被门当成尾随约定），`visit` 臂只剩一句 `walker.extra(tag, payload, ctx)`
  转发；门加 `ZSpawn` 行（`{0, 1, 2, 3, 4}`，门自己从 `Air.zig` 推期望集再比对 ⇒ 行与声明互相钉住），
  `extra_rows` 33→34。零行为变化：成功编译里不可能遇到活的 `z_spawn`（残留 ⇒ 失败），且函数值槽在三种只读 ctx
  下都答 `ok=true / found=false`；`init_fn` 是函数值 ⇒ `slot` 读作“无可读”。尾随 init 实参仍不走，理由写在臂注释里
  （扩展在任何 plan 走查前把它们拷进新 `.call` 表；被拒 spawn 响亮失败），门 docstring 的 Boundary 段同步改写为规则
  （新出现的手写解码必须搬进 `extra()` 或让门就地读）。指纹 f20f6870；539/539、63/63＋16 闸、64/64、探针 8/8，
  除 `extra_rows` 外读数逐字不变。**D15 至此全清**（③ 注释＋① 机制）。

### D16 失败路径上的孤儿分配（`ZSnapshot.capture`、`verifyEmittedBody`） · 失败路径 · 低危

- `ZSnapshot.capture`（2415-2424）连续三次 `try gpa.dupe` 装进返回的结构体字面量，**没有 `errdefer`**：
  第二次或第三次失败时前面那两次的分配泄漏，调用者只拿到错误。
- `verifyEmittedBody`（7225 起）同类：四处 `gpa.alloc/dupe`（7237/7311/7318/7320）无 `errdefer`。
- 全仓扫描（函数体内 `= try gpa.(dupe|alloc|create)` 出现 ≥2 次）：命中 **3** 个 —— `capture`（3 次）、
  `verifyEmittedBody`（4 次）、`decodeStationSite`（= D12）；有 `errdefer` 的 `dominatorIntervals` 是正确样板。
- 触发面是 OOM（编译本就要失败）或已失败的 decline 路径 ⇒ 影响是"失败时的孤儿分配"，不是产物正确性；
  与 D12 同类，建议一并处置（补 `errdefer`，或先分配进局部变量再组装返回值）。
- **2026-10-19 处置（Batch B）+ 更正**：`capture` 改为先入局部（前两次分配各跟一个 errdefer，第三次失败后已无后续可失败点）。**verifyEmittedBody 那一半不成立**：四处分配（现 7237/7311/7318/7320）下一行都有 `defer gpa.free`，而 defer 在错误返回时同样执行 ⇒ 不存在孤儿分配；该半条撤回。

### D17 drive/spawn 伪指令落在 switch 臂里 ⇒ 搜索看不见 ⇒ 合法程序被拒且报文只说 unknown · 合法性＋诊断 · 中危

- **症状**：`@resume`/`@cancel`/`@spawn` 的 AIR 指令直接落在 `switch` 臂体（`switch_br`/`loop_switch_br` 的 case 体或 else 体）时，pass 报
  `z pass could not lower z_resume: unknown`（spawn 一族报 `... z_call: unknown`，即 `@spawn` 内层 call 的名字）⇒ 合法程序被拒，且报文没给任何理由。
- **机理（代码级）**：drive/spawn 的伪指令搜索 `findUnskippedRec`（3435）只递归 main ＋ `singleBodyWindow`（block/loop/dbg_inline_block）＋ cond 双臂；
  switch 臂**不进**（3423 的文档自认 "switch-arm payload multi-branches stay out for now (residue preserves the baseline)"）。
  定位器 `locatePseudoRec`（3481）同窄且有意一致（"Reach has to match the search that handed over the target"）。
  因为**搜索从没看见**这些伪指令，`expandDrive` 的 `skipped` 是空的 ⇒ 连 `.drive_shape`/`.spawn_shape` 都不会标（只在 `skipped.count() != 0` 时才标，3086/3802）⇒
  残余报告落 `.none` 分支 ⇒ 报文 "unknown"（1497-1556 那段 switch）；drive 侧也没有 spawn 那样的 `spawnSkip` 日志 ⇒ 日志里一行线索都没有。
- **证据（5 个探针，`tests-probe/`）**：

  | 探针 | 结果 |
  |---|---|
  | `resume-in-switch-arm`（形状） | REJECT `z_resume: unknown` |
  | `spawn-in-switch-arm`（形状） | REJECT `z_call: unknown` |
  | `resume-in-if-arm`（对照） | PASS |
  | `spawn-in-if-arm`（对照） | PASS |
  | `resume-in-catch-body`（对照） | PASS（`catch` 降为 `is_err` cond ⇒ 正好落进 cond 臂）|

  ⇒ 机制就卡在 **switch 臂**这一条上（不是"非单体容器"这一大类），而 `@yield`/`z_call` 落在 switch 臂的用例今天全绿（`tests/cancel-switch-station.zig`、
  `tests/switch-continue-case-suspend.zig`）——它们走的是自己的 walk／站点机器，不过这个搜索。
- **与台账的关系**：2026-09-07 快照（`docs/sessions/2026-09-07-handoff-l2-nested.md`）与 2026-09-08 账本都记过"switch 臂不进"，但**活文档**里没有：
  当时的路线图（`zpass-roadmap.md`，已退役）头部写着"**无已知形状缺口**"，`z-guide.md` §5 写着拒绝清单"全部有 `tests-reject/` 用例钉子"——两句今天都不成立。
  而 spec（`zpass-final.md`:73）把"完成探测 = 用户 `switch (task.state)`"写成推荐写法，把 `@resume` 放进该 switch 的臂里正是最自然的组合。
- **影响面**：plain 与 actor 两条路由共用这一个搜索（1452-1453 / 1475-1476 调 `expandDrive`/`expandSpawn`）⇒ 同一缺口；
  发射侧**不拦**（survey/plan/emitter 都覆盖 switch 臂 —— 见 D6 的对照表）⇒ 缺的只是"搜索＋回写"这一段。
- **精确缺失项（U12 复核）**：walker 的 `.z_spawn` 臂走 `+0..+3` 四槽（allocator/call/alloc/ctx_value）；
  漏的是 `+4 init_fn`（ref）与 `+6..` 尾随 init 实参（ref）；`+5 init_args_len` 是计数（本就不该走）。
  成功展开后伪指令已被改写（`z_spawn` → `wrap_errunion_payload`）、init 实参已进普通 `.call` 实参表 ⇒ walker 那时会走它；
  被拒 spawn 则伪指令留存 ⇒ 整体被拒 ⇒ 盲区目前只存在于"尚未展开的活伪指令"这一瞬态。
- **修法方向**：① 搜索与定位一起扩到 switch 臂（`unwrapSwitch`/`iterateCases` ＋ else），回写侧需要 switch 载荷重建
  （cond 的类比已存在：`condArmOf` 读 ＋ 重指 `pl_op.payload`；switch 的 per-case 体在同一段 extra 里，重建整段载荷并重指 payload 即可，
  与既有 `switch ... continue :label` 真支持用的是同一族手段）；② 顺手补诊断：收尾时若“应收”的伪指令仍有残留就标具名理由
  （别只在 `skipped` 非空时才标），这样至少不会落成 "unknown"。
- **2026-10-19 处置（support，指纹 `4e8bb88e`）**：按①支持落地，四段一起改：
  - **搜索**：`findUnskippedRec` 增 `.switch_br`/`.loop_switch_br` 臂 —— 逐个 case 体与 else 体递归
    （`view.unwrapSwitch(inst).iterateCases()`，与 survey/发射器同一族读取）；`findUnskipped` 文档同步删掉
    "switch-arm … stay out for now"。
  - **定位**：`locatePseudoRec` 同增；落点带 `case_idx` ⇒ `Arm` 增 `.case_body`/`.switch_else`、`PseudoLoc` 增 `case_idx`
    （`sameBody` 一并比较 case：两个 case 是不同的体）。
  - **读回**：新 helper `switchArmOf(sema, owner, case_idx?)` 成为 switch 臂的唯一读取处（`null` 读 else 体）；
    `surveyBodyMembers` 的 `.case_body`/`.switch_else` 两臂改为调它（原内联实现搬进 helper），`ownerBodyOf` 增两臂。
  - **回写**：新 `writeSwitchBody` —— switch 的体长内联在“它后面每一个臂”之前，改一个体必须整段重建：hint 袋逐字复制
    （分支数不变 ⇒ 权重仍指同一条边）、每个 case 的 items/ranges/body、被改臂按新长度、else 体殿后，然后重指
    `pl_op.payload`（`setPayload` 增 `.switch_br`/`.loop_switch_br` 两臂）。先 size 再保留、写阶段全 `AssumeCapacity`。
- **证据**：两个形状探针由 REJECT 转 PASS 并转正，且各加强为可观测：
  - `tests/resume-in-switch-arm.zig`：四种臂形状（单值/值列表/区间/else）各放一个 `@resume`，同一 payload 被重建四次；
    七个运行期选择各验 `done == 3`。
  - `tests/spawn-in-switch-arm.zig`：每臂 spawn 不同 limit，七个选择各验该臂自己的值 ⇒ “没被改的臂仍在”可直接观测。
  - `tests/resume-in-label-switch-arm.zig`：labeled switch 两臂各一个 `@resume` ＋ `continue :sw` 回边 ⇒ 覆盖
    `loop_switch_br` 载荷与操作数存活。
  - 三个对照探针（`resume-in-if-arm`、`spawn-in-if-arm`、`resume-in-catch-body`）仍 staged（转正后可当对照）。
- **水线（指纹 `4e8bb88e`）**：正 **548/548**（+3）、拒 63/63 ＋ 16 闸、单元 64/64、perf 探针 8/8；读数只动一处：
  借出审计 `impure scopes` 58 → **59**（新增追加者 `writeSwitchBody`）。

### D18 `dropFrameKeys` 在未持锁的情况下改 `z_frame_ty_of` · 锁与并发 · 中低危

- `Zcu.z_frame_ty_of` 的声明写明了纪律（`Zcu.zig:188-190`："Registered on successful lowering; callers skip when missing. **Guarded by comp.mutex**"）。
  全档其它访问点都持锁：`actorRetTyOf` 916、`decodeStationSite` 1781/1783 与 `z_expand_active` 1754-1767、
  `expandSpawnOne` 3887/3905 与 3891-3904（带显式 unlock→等待→再 lock 的守卫舞步）、`z_actor_ret_ty` 3199/4037、
  注册点 8505/8506、cancel-drain 接线契约 8519。
- 唯一例外（除了终止阶段的 `Zcu.deinit`，那是单线程析构）：`dropFrameKeys`（2643）的两行 `swapRemove`（2646/2648）**无锁**；三个调用点（1439/1463 的 actor 路由回滚、
  7466 的 `lowerBody` 回滚）都在分析线程里，挂点 `Zcu/PerThread.zig:3040` 直调 `zLowerFnBody`（若那里已持锁，
  同函数里那些持锁读取就会自锁死——而它们不锁死）。
- 并发来源就写在同文件里：`expandSpawnOne` 的注释（3909-3911）"other threads may be expanding a spawn of their own,
  so the tables are only touched again under the lock" ⇒ 多线程分析下两函数会同时 lower，而
  `z_frame_ty_of.put`（8505）可触发 rehash ⇒ 与无锁 `swapRemove` 相撞是数据竞争（表损坏/丢项/崩溃）。
- 影响落点：该表缺失一律走 decline（"callers skip when missing"）⇒ 用户面上多是**偶发形状拒绝**或编译器崩塌；
  尾险是表被撕碎后 `get` 返回一个错的 frame 类型索引（那就不是拒绝而是布局错了）。`owner_nav` 这把键还被同容器的多个 z_fn 共享
  （8506 也按它写）⇒ 竞争面不止"自己的那把键"。
- 修法:两行 `swapRemove` 包进 `zcu.comp.mutex`(与其它访问点同形);`dropFrameKeys` 无递归、无等待，不存在自锁死风险。
- **2026-10-19 处置（Batch B）**：两行 `swapRemove` 包进 `zcu.comp.mutex`（`defer unlock`）；三个调用点（1439/1463/7466）都在锁外，无自锁死。

### D19 驱动层（resume/cancel）失败的诊断面几乎为零 · 诊断面 · 低危

- `decodeDriveChain`（3105-3150）每个失败出口都静默 `return false`；`expandCancelOne`（3697-3779）全函数**零日志**；
  `expandResumeOne` 仅两条且不含理由（`resume decode-fail pseudo=%{…}` / `resume inner-fail pseudo=%{…} t=%{…}`）；
  `expandDrive` 的 `skipped` 记账也不记日志（全区间 3000-3602 零 `log.`）。
- 对比同族：`decodeStationSite` 每个出口都 `log.debug("decline step=…")`；`expandSpawnOne` 有 35 处 `spawnSkip("<具名理由>")`。
- 后果：形状失败时唯一线索是收尾的 `decline=drive_shape`（或 D17 那种 `unknown`），排查时看不到"哪一步、为什么"；与 D8 的诊断面观察、D17 的"报文没理由"同一族。
- 顺带：那两条 resume 日志的 `pseudo=%{}` 多一个 `%`（U6 记录的 10 处 `%` 之一，包含 U4 的 3678/3682）⇒ 渲染成 `pseudo=%1234`。
- **2026-10-19 处置（审计/诊断批次）**：驱动层补具名日志：`decodeDriveChain` 三个出口 →
  `decline step=drive-task-not-ptr|drive-task-head|drive-pseudo-loc`（各自带上 pseudo 与相关类型/链址）；
  `expandResumeOne` 两条改为 `decline step=resume-decode|resume-inner`；`expandCancelOne` 两个出口补
  `cancel-decode|cancel-inner`；`expandDrive` 的 skipped 汇总补
  `decline step=drive-skip skipped={}`。日志里的 `%{}`（指令下标前缀）与全档既有风格一致，未动。

### D20 `condArmOf` 的形参域宽于它的语义（`.body` 静默取 else 臂） · 形状与命名 · 低危（潜在）

- `Arm = enum { body, then_body, else_body }`（3407）同时服务 `PseudoLoc`（确实需要 `.body`）与 `condArmOf`（3529）：后者只判 `arm == .then_body`，
  其余一律借 **else 臂** ⇒ 传入 `.body` 不报错而是静默取错臂。
- 今天唯一调用点（`ownerBodyOf` 3593）带 `arm != .body` 前置守卫 ⇒ 不可达；但写侧（`writeBodyAt`）对 `.body` 有显式分流，两侧守卫不对称。
- 与 D4/D7/D11 同族（"类型/名字应当把契约收窄到合法域"）；修法：`condArmOf` 收一个 `{ then_body, else_body }` 窄枚举（或加 `assertAlways`）。
- **2026-10-19 处置（数据模型批次）**：新增 `CondArm{then_body, else_body}`，`condArmOf` 改收窄枚举（switch 穷尽，`.body` 在类型上不可达）；`ownerBodyOf` 按三值 `Arm` 显式分派，保留“cond 臂必有 owner”的 `.?` 语义。

### D21 `spawnSkip` 注释里"日志行就是调用点"不成立 · 注释与实现一致 · 低危

- 原句（3804-3807）："The caller can only record that a pseudo-instruction was skipped, … so the refusal has to
  name itself where it happens. **The line in the log is the call site because this function is inlined.**"
- 前半句成立（拒绝确实在发生处自己报名）；后半句不成立：`defaultLog`（`lib/std/log.zig:145`）只打
  `level_txt ++ "(z_lower): " ++ format`，**从不打印源位置**，而 `std.log` 全档也不捕获 `@src()`（grep 零命中）。
- 实测（本单元）：`zig build-exe tests-probe/zfn-pruned-yield.zig … --debug-log z_lower` 的渲染行 =
  `debug(z_lower): spawn skip: the child registered no frame type`——没有 file:line。
- 结论：辨识"哪一步"的负载完全在**理由文本**里（有些理由干脆就是被守卫表达式的源码文本），与 `inline` 无关；
  `inline` 仍有意义(省一次调用、且 Debug 才活),但不像注释说的那样决定归因。修法：删掉末句或改成"理由文本就是现场证据"。
- **2026-10-19 处置（Batch A）**：末句改为“理由文本是唯一记录”（日志无 file:line，实测同前）。

### D22 `expandSpawnOne` 的 callee `.func` 解包无守卫（同族两处都有） · 形状与防御一致性 · 低危（实测不可达）

- 3888：`const owner_nav = ip.indexToKey(interned_index).func.owner_nav;`，其中
  `interned_index = callee_value.toIntern()`、`callee_value = resolveValue(inner call 的 callee 操作数)`。
- 同族两处都有显式守卫：同文件 1734（`decodeStationSite`）`if (ip.indexToKey(interned_index) != .func) return null;`；
  Sema `zUserRetTyOfCallee` `if (ip_key != .func) return sema.fail(block, src, "z_fn callee must be a function", .{})`。
- **可达性实测**（`work/tmp/zfn-fnptr-spawn.zig` ＋ stage3，comptime 已知的 z 类型指针当 callee）：
  `error: z_fn callee must be a function`（指向 callee 实参处）——Sema 先拒，pass 根本没跑到 ⇒ 今天不可达。
- 修法（择一）：补一行同款守卫（`!= .func` ⇒ `spawnSkip("…")`），或把"依赖 Sema 的 callee-kind 门"写进注释。防御一致性，不是活缺陷。
- **2026-10-19 处置（数据模型批次）**：补同款门：`indexToKey(...) != .func` ⇒ `spawnSkip("the spawn callee is not a function value")`（在锁内返回，defer 解锁；与 1734 站点解码器同形）。今天不可达（Sema 先拒），纯防御一致性。

### D23 源码注释引 doc/spec 节号（5 处） · 注释与实现一致 · 低危

- 4466：`// cases (conventions 7.1: reserve once, then write with `Assume` calls only).`
  而 `docs/conventions.md` 确有 `### 7.1 air_extra 借用纪律`（内容与此处规则一致）⇒ 引用**准确**，但方向是**源码→doc**，正是被禁的那个方向。
- 同形先例已清过：已归档 review report 的 R2-24（`CMakeLists.txt:42` 引 `conventions.md §6` 等）在 `c598665a` 全数改为 rationale 内联（"与‘源码注释不引 doc’同精神"）；本处是同一扫除的漏网。
- **家族成员（本单元补齐；当时报的条数 3 是错的，见下一条更正）**：`5235` 的 `Spec 1.1 asks for non-scalar values across suspends`、
  `5250` 的 `Spec chapter 4 asks for exactly this: …` —— 指向的是规范（`docs/zpass-final.md`）而非 doc，指针形态相同（节号会随规范改版而漂移）；
  其余源文件（含上游）只有“the language spec / C99 spec”这类泛指，无项目节号引用。
- **更正（U17，2026-10-19）**：上面“全档 grep 只有这 3 处”**不成立** —— 那条 grep 是**大小写敏感**的（只搜大写拼写），
  漏掉两处小写 `spec chapter 4`：`5564`（`allocUseIsPlainAccess` 的“the conservative side of spec chapter 4 is to promote”）与
  `7899`（`emitPlan` 的“On-demand promotion (spec chapter 4)”）。全档实计 **5 处**：4466 / 5235 / 5250 / 5564 / 7899。
- 修法：五处都改为语义实述（前两处把“非标量也要跨挂起”“访问不离开声明段即免帧”直接写成句子）；
  **可追溯锚点去留待裁**：spec 引用同时是"spec 追溯"链的证据形式，若裁定保留，建议在台账里统一登记而不是留在源码。
- **2026-10-19 处置 + 第二次更正**:全档实计 **13 处**,不是 5 处--上次更正只搜了大写 `Spec` 与小写 `spec chapter`,漏掉小写 `spec section 5.1/5.5`、`spec sections 4/6.1`、`5.5.1/5.5.5`、`spec 5.5.4` 与 `ruling of 2026-09-17`(大小写敏感教训**第二次**命中同一处计数)。全表:732(D5 注释)/ 802 / 3057 / 3210 / 3691 / 3721 / 4466 / 5235 / 5250 / 5547 / 5564 / 6274 / 7899;`work/tools/*` 另有 3 处:`gen-shape-matrix.py:12`(`docs/zpass-final.md section 2 section 6`)、`gen-shape-matrix.py:22`(conventions 2.5)、`run-reject.sh:43`(`docs/conventions.md §9`)。**全部改为语义实述**(Batch A 一并清完,含 tools)。追溯锚点按"登记在台账"处理--对应关系:732→spec §5.1;802/3057/3691→§5.5;3210→§4/6.1 驱动配对;3721→§5.5.1/5.5.5 端点门;4466→conventions §7.1 air_extra 借用;5235→spec §1.1;5250/5547/5564/7899→spec §4 按需提升;6274→spec §5.5.4 取消守卫。
- **2026-10-19 第三次扩展（新站点集，待裁）**：本轮扫到 `tests*/` 里 **126 处** spec 节号引用（其中 61 处是 `rewrite-mixed-zfn.py` 生成的同句文案，该工具的生成串已同步改成 "the one-primitive rule"）。涉及节号：1.1（压倒多数）、1.2、1.3、5.2、5.5、5.5.1/5.5.5、5.5.3、5.5.4；另有 `zpass-final.md` 直引 3 处（含 `tests-bug/README.md` 的行号引用 `:53`）。建议映射：1.1→the one-primitive rule；1.2→the result-type rule；1.3→the spawn-return rule；5.2→compulsory rewind；5.5→the cancel rule；5.5.1/5.5.5→the endpoint rules；5.5.3→the cooperative-cancel rule；5.5.4→the cancel-guard rule；`zpass-final.md` 直引→按语义实述。是否执行待裁定。
- **2026-10-19 用户裁定**：tests 这一族“先记录、低优先级，后面再处理”——本条目保持待办，不阻塞现行批次。
- **2026-10-20 处置（回家机，`09fa5a79` ＋ `55585f38`）**：按“随触碰改”的口径切了第一批 —— `tests/` 里 62 处同一句
  `// Spec 1.1 forbids mixing z_call and @yield in one body…` 改成点名规则（`the spec's z-element classification …`），
  61 处同形 ＋ `arraylist-local-cross.zig` 的变体按三行块整体重排（最长新增行 98 列；纯注释 ⇒ 正例不动）。
  同时把“别让新引用再长回来”落成机制：`work/tools/check-spec-refs.py` 扫 `tests*/**/*.zig` 的 `Spec N.N` 引用，基线
  `work/tools/spec-refs-allowlist.txt` 按 `(<path>, <section>)` 登记并写明每处靠的是哪条读法，**双向失败**（新引用 ⇒ FAIL；
  基线条目已无对应引用 ⇒ FAIL，逼着删）；门接在 `run-reject.sh` 的术语锚点之后（**16 → 17 闸**）。余额
  **45 处 / 37 对**：§1.1 must-contain 17 · §1.1 mix-ban 4 · §1.1 声明期 R 1 · §1.2 1 · §5.2 1 · §5.5 族 11 · reject 侧 4，
  随触碰继续收。阴性/阳性对照均实测（新引用、作废条目、重复条目、基线缺失各 exit 1；命中条目 exit 0）。
  水线：正 553/553、拒 63/63 ＋ 17 闸 `rc=0`、单元 64/64、探针 8/8，指纹 `e896741e`。
- **2026-10-20 全清（第二批，同一台机）**：余下 45 处一次性改成实述 —— `§1.1` 的 must-contain 族写“a z_fn body
  must contain / needs a z element”，mix 族写“mixing the two is banned / the mix guard”，声明期 R 族写“a z_fn's
  return type must be resolvable at its declaration”；`§1.2` 写“no Result gate applies to a z_call callee”；
  `§5.2` 写“compulsory rewind for a compositor”；`§5.5` 族分别写“canceling=true settles .canceled”（终态）、
  “setting an already-set flag returns without driving”（幂等）、“the leaf senses the flag through `@task()`”（协作）、
  “the done road checks the task's cancel flag / the defers still run / the station result is not read”（取消守卫）。
  另清 `tests-reject/README.md` 两处（活索引，非历史）。基线文件排空（只留说明头），门读 0 处仍绿；
  水线：正 553/553、拒 63/63 ＋ 17 闸 `rc=0`（`spec refs OK: 0 occurrence(s)`）、单元 64/64、探针 8/8。
  **D23 至此关闭**。

### D24 `LowerWriter.append` 零调用者（唯一入口是 `appendInstIndex`） · 死码 · 低危

- 4267：`fn append(writer: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Ref { return (try writer.appendInstIndex(inst)).toRef(); }`。
- 全档 `writer.` 接收者里的 `.append(` 命中 = **0**（45 个 `.appendInstIndex(`）；`LowerWriter` 的六个构造点（3208/3602/3703/4042/4948/7855）局部名全是 `writer`，
  而 `*LowerWriter` 形参名也全是 `writer`（689/780/1283/1303/1325/1346/1671/6057）⇒ 不可能藏在别的接收者名下。
- 与 D4(`BodyRef.at`)同族:两个访问器只有一个被用；都属"不留死能力"应删项。
- **2026-10-19 处置（Batch B）**：删除 `LowerWriter.append`（0 调用者；`appendInstIndex` 是唯一入口）。

### D25 `FlatPlan.sites` 的排序括注与 `OrderWalk` 自身的 doc 矛盾 · 注释与实现一致 · 低危

- `FlatPlan.sites` 的 doc（4576-4578）："Suspend sites (z_yield and z_call) in emission order: body id order, then body position."
- 但 `OrderWalk` 的 doc（4744-4749）与实现（`walk` 在父 body 的成员循环里对每个容器**立即递归**）都说明：子 body 的成员排在父 body 的后续成员**之前**
  ⇒ 真实次序是发射序（父/子交叉），不是“先 body id 再位置”的字典序。
- 事实基础：body 0 = main（最低 id），其子 body 的 id 必更大（survey 在遇到容器时 `addBody`）⇒ 按字面读，"父 body 里排在容器之后的站点"会被排到"容器内部站点"之前 ⇒ 与发射序相反。
- 影响：纯文档（`sites` 的次序只用来发 `cont_label`/`site_rank`，pc 的写侧与分派侧用同一份 ⇒ 自洽；`pcSlotType` 也与次序无关）。
  修法：括注改为 "the emitter's layout order: a container's child bodies come before the member that follows it"。
- **2026-10-19 处置（Batch A）**：括注改为发射布局序（容器的子体先于其后父成员）。

### D26 `use_segs` 的元素自 `047f1840` 起无人读（列表退化成布尔） · 死码 · 低危

- 5207/5222/5224：`use_segs` 只被 `append` 与 `items.len == 0` 使用（另有每 def 一次的 `clearRetainingCapacity`）⇒ 实际上是个“有任意 use 需要槽”的标志。
- 历史（`git log -S use_segs` 只有两笔）：`047f1840`（"park a cross-suspend value at its definition and reload it at each use"）**删掉了它唯一的消费者**
  ——`std.mem.sort(u32, use_segs.items, …)` ＋ 按段去重后写 `spill.stations.items[segment - 1].load_defs` 的循环——但保留了变量与其填充。
- 影响：功能上无害（`len` 语义正确），但同一段会被重复 append（`len` 不是去重后的段数，将来若当计数用会踩坑）
  ⇒ 建议改成 `var needs_slot = false;`（纯重排，行为逐位不变）或在原处注释用途。
- **2026-10-19 处置（Batch B）**：`use_segs` → `needs_slot` 布尔（工具重命名 + 三处使用改判：`clearRetainingCapacity`/`append`/`items.len==0` 换成 `= false`/`= true`/`!needs_slot`，`deinit` 随之删除）；行为逐位不变（门禁全绿）。

### D27 `lowerTries` 的重指循环对每对 (try, user) 走两遍 walker · 性能形状/冗余 · 低危

- 4986-5000：先 `walkUser(.find = inst)` 判成员性，再 `walkUser(.replace = …)` 改写 ⇒ 同一遍走两次。
- `.replace` 自己就报 `found`（1885-1891：命中 ⇒ `.{ .ok = true, .found = true }`；未命中 ⇒ `found = false`）✓
  ⇒ 成员性判定可以直接取 replace 的结果，`!found` 时才做 `dataHoldsRef` 诊断 ⇒ 语义等价。
  站点拷贝的重指规则（`relinkSiteArgs`：“只有刚刚改写的那个 site 才吃 replacement”）与调用次数无关 ✓。
- 影响：try 密集形状的 plan 审计成本翻倍（E1 未把 try 列为热点形状，故低危）；改后需差分对照自检。
- **2026-10-19 处置（数据模型批次）**：删掉前置 `.find`，直接用 `.replace` 的 `found` 判定成员性（未命中不写、命中即改写），`!found` 时才跑 `dataHoldsRef` 诊断；try 形状的用户遍历由两遍降为一遍。

### D28 `allocStaysOnStack` 的 doc 无空行接在 `AllocDemote` 的 doc 后 ⇒ 函数无 doc、枚举背两段 · 注释与实现一致 · 低危

- 5248-5260（原文已核）：两段 `///` 直接相邻（中间无 `///` 空行）⇒ Zig 视为**一段**文档、挂在 `const AllocDemote`（5261）上；`fn allocStaysOnStack`（5274）自己没有 doc。
- 语义上第一段（"Whether a local may keep its stack home…"）讲的是**函数**，第二段（"Why a local was refused a stack home…"，以 `Whether`/`Why` 对举）讲的是**枚举**
  ⇒ autodoc 把两条混在一起、函数反而无说明。全档只此一处（`grep '^/// Why '` 唯中）；修法：两段之间插一行 `///`，或把第一段移到 `fn` 上方。
- **2026-10-19 处置（Batch A）**：两段 doc 拆开——枚举背 "Why" 段，函数背 "Whether" 段（第一段移到 `fn` 上方）。

### D29 `dataHoldsRef` 首句描述的是已被删掉的逐字节步进 · 注释与实现一致 · 低危

- 5685-5687 的首句："The byte step, rather than a word step, keeps a reference inside a packed payload from slipping past"；
  而函数体（5702）按 `@alignOf(Air.Inst.Ref)` 步进，且**紧随其后的函数内注释**（5692-5701）明确记着逐字节扫描会接受“跨字段拼接的匹配”——"which is what a loop with many locals produced once its AIR was built for ReleaseFast"（一次真实误报）⇒ 与首句正好相反。
- 修法：删掉首句的那半句（"The byte step… slipping past;"），保留对齐步进的理由（函数内那段已完成论证）。
- **2026-10-19 处置（Batch A）**：删掉 "The byte step…" 半句，保留对齐步进的理由。

### D30 三处 `dataHoldsRef` 自检在门后打不到，却对每条非 user 指令跑一次扫描 · 死码/性能形状 · 低危

- `allocStaysOnStack`（5326-5334）与 `pseudoReadsStayInRun`（5405-5412）的 `!found ⇒ dataHoldsRef ⇒ reportMissedRef` 臂，在 `spillAnalyze` 走通之后**不可能**在 body 内命中：
  `buildUsersIndex`（5163）对任何被 `scanUnreportedRefs` 标记的 in-body 指令直接 `return false` ⇒ `emitPlan` 在 7823 就 decline，7908/7945/8003 根本到不了。
- 剩给这条臂的只有 out-of-body/合成指令（扫描标记全部指令，门只查 in-body；奶 `lowerTries` 在 7795 追加的 stand-in，且今日没有能命中它们的操作数）
  ⇒ 即便命中，那也是不参与发射的死指令，`log.err` 在这里是误报噪声；而同一事实早已在扫描期报告过（5750，带 user/target/word）。
- 代价却落在正常路径上：两处的 `!found` 分支对**每 alloc/每 pseudo × 每条指令**都要跑一遍对齐字扫描 ⇒ O(locals × 指令数) / O(pseudo × 指令数)（E1 的四个热点形状里没体现，属可省成本）。
- 处置候选（待裁）：(a) 删两处臂，注释写明“门已在 5163 decline，这里靠它”（与 5145-5147 的既有措辞一致）；
  (b) 若想保留“这里再响一次”的防御，用 `unreported_ref[inst_idx]` 做 O(1) 判定替代逐字扫描。
- **补记（U17，2026-10-19）：第三处 = `blockStaysOnStack`（5508）**，同一形状（`!found ⇒ dataHoldsRef ⇒ reportMissedRef`
  ＋ `return false` 保守降级），且代价面最大：它在 `emitPlan` 的**每值容器**循环（7889）里每个容器跑一趟全指令走查
  （`for (0..inst_count)` ⇒ 每容器 × 每条指令一次 `walkUser` ＋ 一次对齐字扫描）⇒ O(容器数 × 指令数)。
  可达性同上（in-body 命中已在 7823 decline；只剩 out-of-body/合成指令能命中，命中即误报噪声）；处置候选同 (a)/(b)。
- **2026-10-19 处置（数据模型批次）**：选 (b) 的**精确版**。三处 `!found` 先查 `unreported_ref[user_idx]`
  （含越界守卫），命中才跑原来的目标精确 `dataHoldsRef` ＋ `reportMissedRef` ⇒ 语义不变（两边在同一份
  未变的 data 上判定：命中 ⇒ 扫描期必已标记）；热路径上的逐字扫描被 O(1) 查表取代。`dataHoldsRef` 的 doc
  增“可达性”段记录该前提；三处签名与四个调用点同步加参数；`.missed_ref` 理由（spec §3.1 判据⑥）未动。

### D31 行话清扫未清完：源码 1 × `oracle`，活跃 doc/工具多处 `harness`/`golden` · 文档/语言纪律 · 低危

- 背景：`conventions.md` §8（2026-10-18，`60cba0b9`）禁用借来的英文行话（例子里点名 `oracle`/`golden`/`harness`），自检口径是“连云一起 grep”；
  那笔共改 10 个文件（3 篇文档、3 个测试、2 个工具脚本、1 篇会话档、`docs/README.md`），之后没人再跑过 §8 的那条 grep。
- 实测残留（活跃集；冻结档 `docs/sessions/**` 与 `docs/archive/2026-10-18-review-report.md` 不计）：
  - `oracle`：`work/zig-src/src/z_lower.zig:5826`（`auditPrintedOperandsGated` 注释）。写入时间 2026-09-21（`dacd719b`）**早于** §8
    ⇒ 属**清扫漏网**，不是违规写作；但它是源码树里唯一的残留，恰好就是 §8 举的那个例子。
  - `golden`：`work/tools/zig_source_ast_cli.zig` 10 处（含**标识符** `GoldenFile`/`GoldenDirectory`、测试名里的 checked-in golden、输出串 golden refreshed）、
    `work/tools/README.md` 2、`work/tools/run-zig-source-ast.sh` 1、`work/run-reject.sh` 1、fixture 文件名/内容 3（`work/tools/testdata/zig-source-ast-golden*.{zig,json}`）。
  - `harness`：`docs/conventions.md` 3（`191`/`197` 是散文；`66` 是**运行时输出串** `HARNESS-ACCOUNTING-ERROR`，由 `work/run.sh:458` 发出）、
    `work/run.sh` 2（1 条注释 ＋ 该串）、`work/tools/gen-shape-matrix.py` 2、`tests/panic-zfn-noreturn.zig:10`（注释）。
- 两类要分开裁：(a) **散文/注释**（可直接改写成实述，如 the golden fixture → “基准 JSON 夹具”、the harness judges a case by exit status → “跑套件的脚本按退出码判定”）；
  (b) **标识符/字符串/文件名**（`GoldenFile`/`GoldenDirectory`、`HARNESS-ACCOUNTING-ERROR`、`zig-source-ast-golden.json`）——改名要同步 fixture、工具、文档与检出门，属机械但跨文件的改动。
- 另：§8 自己的正文（`docs/conventions.md:191/197`）也用了 `harness`，与同节禁令不一致（改写为“跑套件的脚本”即可）。
- 处置建议（待裁）：要么把 §8 的口径收窄为"只约束新写文本"（承认存量是历史），要么补一次清扫（散文先行，标识符/文件名另开一笔）。
- **2026-10-19 部分处置（Batch A）**：`oracle` 1 处改写（z_lower 5825 → "the audit's evidence"）；`harness` 全退——散文改述（conventions.md 191/197、run.sh 使用说明、gen-shape-matrix.py 21/437、tests/panic-zfn-noreturn.zig:10），运行时串 `HARNESS-ACCOUNTING-ERROR` → `SUITE-ACCOUNTING-ERROR`（run.sh:458 + conventions.md:66 同步；无外部消费者），未改 §8 规则文本与自检命令里的词。**`golden` 一系整体留待裁定**：散文、标识符（`GoldenFile`/`GoldenDirectory`）、输出串与 fixture 文件名一并改名才有意义，半改会留下“一名两制”（避免再次命中 AGENTS 的“一个东西一个名字”纪律）；范围已列出（`work/tools/zig_source_ast_cli.zig` 10 处、README 2、run-zig-source-ast.sh 1、run-reject.sh 1、fixture 3）。
- **2026-10-19 处置（数据模型/防御批次三）**：`golden` 一系整体改名（原子一笔）。标识符经改名工具：`GoldenFile`→`BaselineFile`、`GoldenDirectory`→`BaselineDirectory`、`GoldenZigVersion`→`BaselineZigVersion`、`golden_{input,second}_source`→`baseline_*`、`golden_json`→`baseline_json`、`error.GoldenDescribesAnotherZig`→`error.BaselineDescribesAnotherZig`（推断错误名无声明，用 `--allow-undeclared`）；散文/串：`ZIG_SOURCE_AST_ACCEPT_GOLDEN`→`…_BASELINE`（唯一消费者在本文件，无外部引用）、refresh 输出行、测试名 "checked-in golden"、三个脚本与 README 的 the golden fixture；夹具经 `git mv` 改名，基线 JSON 由工具自带 refresh 重生成（路径、`source_length` 2163→2165 / 211→213 与全部字节 span 随之更新，不手改）。**比原盘点多出三处**：`GoldenZigVersion`、`error.GoldenDescribesAnotherZig`、`ZIG_SOURCE_AST_ACCEPT_GOLDEN`——原盘点用 `\bgolden\b` 词界，漏了驼峰与大写下划线形态（第三次吃 grep 口径的亏；行话自检要连大小写变体一起扫）。验证：`run-zig-source-ast.sh test` 在设与不设 refresh 变量两种跑法下都 16/16；活跃集（排除 vendor/upstream 与冻结档）已无 `golden`。

### D32 `planAudit` 的 owner 检查不可达；成员读不出的 body 在两处被静默跳过 · 死码/审计口径 · 低危

- `planAudit`（5935-5938）：`surveyBodyMembers(...) orelse continue` 把该 body 的 br/repeat 扫描**和**随后的 fall-through/owner 检查一起跳过；
  而 `body_info.owner orelse return “child body without an owner container”`（5955）恰恰想在 owner 为 null 时响，但 `surveyBodyMembers`（1606）
  对 owner 为 null（非 drain）已经先 `return null` ⇒ 那句检查**永远打不到**。
- `planBuild`（5886）同款 `orelse continue`：该 body 的成员一个不扫 ⇒ 其中的 `z_call` 站点既不进 `sites` 也不进 `cont_label`；
  `planAudit` 的“每一个 survey yield 有 continuation”只兜住 `z_yield`（`survey.yields`），而 `cont_label.count() == sites.len`（5912）与标签账仍自洽 ⇒ **审计不响**。
  今天不会静默发错：`survey.complete` 已排除降级走查（fits_* 逐个挡过，scope gate 前无 append），emitter 的 `bodyRef` 同样返回 null ⇒ `emitBody` 早退 false（上层 decline）。
- 也就是说，null 只可能来自注册 bug（如 case idx 对不上、owner 未记）；此时审计应响而不是跳过——它自己的 doc 写着 “reported rather than papered over”。
- 处置候选（待裁）：(a) `planAudit` 对 null members 直接返回失败串（它只遍历 tabled body，null 即异常）；
  (b) owner/fall-through 检查提到 lookup 之前（或删掉并注明由 `surveyBodyMembers` 的 null 表态）；(c) 两处直接 `gateFail`（更响，先确认没有合法 null 场景）。
- **2026-10-19 处置（审计/诊断批次）**：选 (a)＋(b) 合并——`planAudit` 的成员读取改为
  `orelse return "tabled body without readable members"`（它只遍历已登记的体，null 即注册 bug，按其 doc
  “reported rather than papered over”报告）；owner/fall-through 检查提到成员读取**之前**，使该条在成员不可读时
  也会跑到。`planBuild` 的 skip 保留（它没有失败通道），注释写明由 `planAudit` 兜住。选 (a) 而非 (c) `gateFail`：
  与 Q1 的“decline＋具名原因”一侧一致，且不必等 Q1 裁定。同样未做故障注入（触发面是注册 bug）。

### D33 `.br, .switch_dispatch` 注释说 `memberOperands` 按名跳过 `block_inst`，实际是按类型 · 注释与实现一致 · 低危

- 2111：`// exactly the operand member; `memberOperands` skips that field by name.` —— `memberOperands`（1902-1922）只对 `field.type == Air.Inst.Ref` 的字段递归，
  全程没有任何按名判断；`block_inst` 是 `Index` 字段，因**类型**被跳过。读者会去找一个不存在的名字检查。
- 改法（一行）：把 by name 写成 by type（只有 `Air.Inst.Ref` 字段是操作数）。
- **2026-10-19 处置（Batch A）**：注释改为按类型跳过（`memberOperands` 只访问 `Air.Inst.Ref` 成员，`block_inst` 是 `Index`）。

### D34 `planAudit` 未核 `cont_label` 的键集等于 `sites`，而入口分派处用 `.?` 直接解包 · 审计口径/潜在 trap · 低危

- `planAudit`（5912）只核 `cont_label.count() == sites.len`；`site_rank` 有逐站点的 `orelse return`（5917），`cont_label` 没有对应物，
  `survey.yields` 的检查只保证 `z_yield` 有 continuation ⇒ **`z_call` 站点的 containment 从未被证明**。
- 下游 `dispatch_ids.append(plan.cont_label.get(site).?)`（8428）对缺失键是 **panic**（trap），不是 decline——对比 `emitStation`（6368/6459）的 `orelse` 优雅 die。
- 今天 `planBuild` 在同一循环里给每个 site put 两者的键，实际不可能缺；这是**证明力缺口**，一行即闭合：对 `plan.sites` 加一条 `cont_label.contains` 检查（返回 `site without a continuation label`）；或把 8428 改成 `orelse` decline。
- 与 D30/D32 同形：自检没有覆盖下游 `.?` 的前提。
- **2026-10-19 处置（审计/诊断批次）**：站点循环补一条 `cont_label.contains(site)` 检查，返回
  `"site without a continuation label"`（`count()` 只对总数，不对键集）；`emitEntryDispatch` 处的 `.?` 加注释
  写明已由 `planAudit` 证明。

### D35 `.loop` 臂注释把“循环体必以 `repeat` 收尾”归功于 survey，实际没有这条检查 · 注释与实现一致 · 低危

- 6661-6662：`// The tail of a loop body is a `repeat`, so a fall-through would repeat; the survey already rejects a body that ends any other way.`
  —— 全档没有“循环体必须以 `repeat` 收尾”的检查：`walkBody` 只登记 body/child/yield，`planAudit` 把 `.loop_body` 放进豁免臂
  （`.main, .block_body, .loop_body, .drain_body => {}`），`OrderWalk` 只递归。
- 真正的不变量来自上游 Sema（`zirLoop`（5701-5714）：body 以 noreturn 终止则并入外层，否则补一枚 `repeat`）⇒ 不存在“survey 拒绝”一说。
- 影响：今天靠上游构造保证（AIR 的 body 都以终结指令收尾），所以把 fall-through 定义成回边是安全的；但注释指错了守卫者，
  将来若把“`.loop_body` 收尾检查”当作已存在，就正好漏掉“非 `repeat` 的 fall-through 静默成回边”这一档。
- 处置候选（待裁）：(a) 把注释改成"上游 AIR 保证循环体以 `repeat` 或 noreturn 终结"；(b) 在 `planBuild`/`planAudit` 补一条"`.loop_body` 末员是 `repeat` 或 noreturn 终结"检查，把假设变成机制。
- **2026-10-19 部分处置（Batch A）**：注释改成机制陈述（"Sema 只以 `repeat` 收尾；noreturn 体并回外层"）。选项 (b)（pass 侧补检查）**仍待裁**——本轮不动逻辑。
- **2026-10-19 处置（数据模型/防御批次二）**：选 (b)，且用强判据“`repeat` 收尾”而非弱判据“任一终结指令”：Sema 只在非 noreturn 收尾时留下 `.loop_body`（noreturn 体并在外层 ⇒ 根本没有 `loop` 指令），各改写只在成员表内替换、不动尾员 ⇒ 末员非 `repeat` 无合法来源。`planAudit` 对每个 `.loop_body` 查末员（空 ⇒ `loop body without a tail`；非 `repeat` ⇒ `loop body without a repeat tail`）；发射器 `.loop` 臂注释同步指向该检查。零假阳性：539/539 全过；分支可达性由与发射器同源的 `childBodyId(inst, .loop_body)` 保证——找不到该体就 decline，而循环用例全绿 ⇒ 新分支在这些编译里真的跑过。

### D36 `ZSite.ptypes` 装的是全量参数类型，doc 与消费点都只用到“用户实参前缀”这层含义 · 数据模型/注释 · 低危

- `decodeStationSite`（1750）把 `callee_info.param_types` **整份**存进 `ptypes`，而 `args` 只存去掉 hidden 的用户实参（1730）；两 list 长度不等，
  `emitStation`（6394/6439 两处）用 `ptypes.items[arg_pos]`（arg_pos 走 `args`）取值 ⇒ 依赖“用户参数在前、hidden 在尾”这条**没写下来的**不变量
  （上游把 hidden 当 `trailing_undefs`：`Sema.zig:7915`，今天成立）。
- `ZSite` 的 doc 只写“the user arguments with their parameter types”，既没写“ptypes 是全量”，也没写配对靠前缀；`site_users.len != param_types.len - hidden` 这条检查也只是间接。
- 后果面：若哪天参数表重排（或 hidden 换成前置），`emitStation` 会把 hidden 的类型当成某个用户参数的类型去 store 实参——不同宽的类型会被发射期验证逮住（响），
  但**同宽的**类型错位不会（例：`*Task` 与用户指针参数同宽）。属脆弱配对。
- 处置候选（待裁）：(a) `ptypes` 只存用户前缀（`[0 .. len - z_hidden_param_count]`），让 1:1 靠构造成立（唯一消费点就是这两处循环，改动极小）；
  (b) 保留全量但在 doc 写明"全量、hidden 在尾、只消费前缀"，并加一条长度断言。
- **2026-10-19 处置（数据模型批次）**：选 (a)。`ptypes` 只存用户前缀
  （`[0 .. len - z_hidden_param_count]`；上游已有 `param_types.len >= z_hidden_param_count` 与
  `site_users.len == param_types.len - z_hidden_param_count` 两条检查），`args[i]`↔`ptypes[i]` 由构造成立；
  `ZSite` doc 同步改写。
- **2026-10-19 部分处置（Batch A）**：doc 写明全量 + hidden 在尾 + `args[i]` 对 `ptypes[i]`（选 (b) 的 doc 半）。选项 (a)（只存用户前缀）**仍待裁**——是否要动数据模型。
- **2026-10-22 订正（本条已全清）**：上一行（“(a) …仍待裁”）写于 (a) 落地**之前**，与本条更早的
  “**2026-10-19 处置（数据模型批次）**：选 (a)”及现状代码矛盾。实测 `z_lower.zig:1885-1890`：`ptypes`
  只 `appendSlice` 用户前缀（`[0 .. param_types.len - z_hidden_param_count]`），`ZSite` 的 doc 也写
  “both lists carry the user prefix … argument i pairs with `ptypes[i]` by construction”。
  所以 (a) 已落地，尾行作废 —— 两行同日而成，追加顺序把一个已完成的选项留成了假待裁（见 D93）。

### D37 `lowerBody` 的 doc 把 `dropFrameKeys` 的理由说成“部分尝试可能已经注册过”，但注册只在成功路径，decline 前不可能留下键 · 注释与实现一致 · 低危

- `emitPlan` 里写 `z_frame_ty_of` 的只有 8505-8506 两处，且之后只剩 `log.debug`（8509）与 cancel-drain 的 `ice`（8529），没有 `return false`；
  `emitPlan` 的唯一调用点是 `lowerBody`（7462），同一函数的重入又被 `z_expand_active` 挡住（1754、3891）⇒ “部分尝试已注册”这条理由不成立。
- 真正会留下键的是“成功后被外层回滚”：`lowerBody` 返回 true、但 `assertLowered` 失败（1429-1441、1455-1465），那次注册由调用方 1439/1463 的 `dropFrameKeys` 删掉
  （`ZSnapshot` 的 doc 也写明 globals 由调用方显式清）。
- `lowerBody` 里这一次是**无害兜底**（`swapRemove` 缺席键返回 null），且让“每次失败都清”的局部性成立。处置候选（待裁）：(a) 只改注释为“成功后被外层回滚会留下键，这里兜底清一次”；
  (b) 删掉这里的调用、清理由全交调用方（不推荐：入口自包含性变差）。
- **2026-10-19 处置（Batch A）**：改述为“注册只在成功路；这里清键让 'decline 即未注册' 不依赖尾段走向”（选 (a)，保留兜底调用）。

### D38 `resolveIesUnion` 把 `errorUnionType` 的 OOM 折进 `null`（与“未解析”同路）· 失败路径/诊断 · 低危

- 7415 是全档唯一的 `catch null`；`pt.errorUnionType` 的错误集只有 `Allocator.Error`（`Zcu/PerThread.zig:3594`）⇒ 内存不足被当成“推断错误集未就绪”。
- 两个调用点都会把它报成“未解析”并 decline：`decodeStationSite` 的 `decline step=ies-unresolved`（1771-1776）与 `emitPlan` 的同名步（7519-7523，注释还写着 decline loudly while it is still open）——
  decline 本身是安全方向（回退旧管线），但 OOM 被吞掉、诊断指向错误事实，且与同族 `naturalPtrType`（原样传播 OOM）不一致。
- 处置候选（待裁）：把签名改成 `Zcu.SemaError!?Type`（两处调用点都能传播错误，`pt.errorUnionType` 用 `try` 即可）；或至少把 OOM 与“未解析”在日志里分开。
- **2026-10-19 处置（指纹 `7c5ec123`）**：签名改 `std.mem.Allocator.Error!?Type`（`pt.errorUnionType` 的错误集就只有它），
  `catch null` 换成 `try`；两个调用点各加一个 `try` ⇒ `decodeStationSite` 的 `ies-unresolved` decline 与 `emitPlan`
  的同名步都不再吞 OOM（内存不足照常上抛；`Zcu.SemaError` 含 `OutOfMemory`）。doc 合并为一段：`null` = 集合仍未收口
  （decline，不猜）；OOM 传播，与同族 `naturalPtrType` 一致 ⇒ “unresolved” 报文只再指向它真正观察到的事实。
  未做故障注入（OOM 无法确定性触发，与 D32/D34 同口径）；水线（指纹 `7c5ec123`）：正 545/545、拒 63/63 ＋ 16 闸、
  单元 64/64、探针 8/8，读数**逐字不变**（错误路径改动，正常编译不经过）。

### D39 `yield_count` 只写不读（死代码）· 死码 · 低危

- 7584 声明、7600 自增，全档再无引用；同段真正的产出是 `yield_slot_req`/`value_free_yields`（7764-7770）。
- 处置候选(待裁):删掉声明与自增(纯删、无副作用);若原意是给某道闸计数（例如"有 yield 无站点"的形状），则要接上真正的消费者。
- **2026-10-19 处置（Batch B）**：删掉 `yield_count` 声明与自增（同段的 `z_yield_count` 是另一个标识符，仍在路由判定里使用）。

### D40 drain 体对主 body 为根的收集一律失明 ⇒ 合法形状被整体 decline（文案只到 `emit_shape`）· 结构/行为 · 中危

- 机制：AstGen 在 `z_call` 处把作用域内的普通 defer 克隆成 drain 体（`AstGen.zig:10443` 的 `zEmitSiteDrain`），drain 成员不被任何 body 引用（`Zcu.zig:370` 的 doc：a body rather than a span / referenced by no body）——**不是**任何容器 payload 的一部分。以 `getMainBody()` 为根的收集/搜索因此看不到它们：`collectBodyTagged(.z_task)`（7572）、`collectBodyTaggedIn(..., .loop_switch_br)`（7848）、`findUnskipped`/`locatePseudoBody`/`locatePseudoRec`（3419/3596）。
- 两处已由探针证实（探针本身是合法程序，探针矩阵判 REJECT）：
  - `tests-probe/drain-labeled-switch.zig`：defer 内的带标签 switch（R3-23 (ii) 已支持的 `loop_switch_br`）⇒ `z pass could not lower z_call: emit_shape`；`--debug-log z_lower` 显示 `decline step=body-walk-loop-switch-slot`（drain 副本不在 `loop_switch_insts` 里、没有帧槽）。
  - `tests-probe/drain-task-query.zig`：defer 内的 `@task().canceling` ⇒ 同样拒绝；debug 日志 `decline step=body-walk-tag tag=z_task`。
- 同机制、未实测：drain 内的 `@spawn`/`@resume`/`@cancel`（`findUnskipped` 找不到 ⇒ 残留 ⇒ 具名 decline；`countZPseudos` 计这三个、故意不计 `z_task`/`z_task_ty`，见 1546-1549 的 doc）。
- 症状面：无静默错编译（发射器与残留闸都会拒），但 (i) 合法程序不可编译；(ii) 用户可见文案只到 stage 兜底 `emit_shape`（或把残留的 `z_call` 当主语），真正原因只在 debug 日志。
- 处置候选（待裁）：(a) 这三处收集/搜索改为按 `survey.bodies` 枚举（survey 已拥有含 drain 在内的全部体，成员经 `surveyBodyMembers` 读）；`loop_switch_insts` 的两个消费者只做“分配槽/建 map”，顺序无语义，`.z_task` 改写是原地写、天然幂等；(b) 若 drain 内伪指令/带标签 switch 本就不打算支持，加一道显式体型闸，把“偶然拒绝”变成具名契约；(c) 至少让文案命名 drain 里的构造（`walkAbstainNote` 同类）。
- **2026-10-19 处置（D40(a)，部分处置）**：两处**收集**不再是“主 body 为根”：`collectBodyTagged` 改为枚举
  `survey.bodies`（含 drain），成员经 `surveyBodyRef`/`surveyBodyMembers` 读，删掉手写递归 `collectBodyTaggedIn`
  与随之变死的 `bodyOf`（容器布局知识归 survey 一份）；`loop_switch_insts` 与 `.z_task` 改写共用它，结果仍按索引排序。
  读数**逐字相同**（正 539/539、拒 63/63＋16 闸、单元 64/64、探针 8/8），只是两个原来被整体拒的合法形状现在可编译：
  `drain-labeled-switch`、`drain-task-query` 从 REJECT 转 PASS，已按探针转正纪律移入 `tests/`，并补上“drain 跑在取消臂上”
  的可观测断言（全局计数器）：带标签 switch 必须在 drain 里走完两臂（操作数经帧槽回写），`@task().canceling` 必须指名 drain 所属任务。
  **未处置的另一半（第三处搜索）**：drain 内的 `@spawn`/`@resume`/`@cancel`。实测三探针
  （`tests-probe/drain-{spawn,resume,cancel}.zig`）仍是 `decline step=body-walk-tag tag=z_spawn|z_resume|z_cancel`
  ⇒ 用户可见 `emit_shape`，残留 `pseudos=2`。它与前两处的机制不同：伪指令站点是经**容器载荷**回写的，drain 没有容器，
  成员地址在 `zcu.z_drain_ranges` 里——要支持就得让 `PseudoLoc` 能指名 drain 并在同一把锁下重写该表（还要让 `ZSnapshot`
  覆盖该函数的 drain 条目以保住回滚），故另立一笔，待裁。（本节 (c) 的“文案命名”也已随此笔待裁：现在仍只到 `emit_shape`。）
- **2026-10-19 处置（D40(a) 的另一半，至此全清）**：伪指令搜索与写回都覆盖 drain。
  - 搜索：`findUnskipped`／`locatePseudoBody` 在主 body 树之后扫 `zcu.z_drain_ranges` 里本函数的 drain（持 `comp.mutex`
    读，成员是本次分析自己的 `air_extra`，无需拷贝）；直属成员记为 `PseudoLoc{ arm = .drain_body, drain_site = site }`，
    容器内嵌套的仍走原递归。`PseudoLoc` 增 `drain_site`，新增 `sameBody`（两个 drain 都无 owner 容器，身份靠 site）。
  - 读/写：`ownerBodyOf` 的 drain 臂经 `drainRangeOf` 取该 site 的 range；`writeBodyAt` 的 drain 臂经 `writeDrainBody`
    把替换体 **append-only** 写进 `air_extra`，并在同一把锁下把 site 的表项重指过去（与容器体重写一样把旧成员留作孤儿）。
  - 回滚：`ZSnapshot` 增 `drains`，捕获/还原本函数的 drain 表项（AIR 先还原、表项后还原：表项指向的正是刚还原的
    `air_extra`）；`copyFuncDrains` 成为该表的唯一读取者（`Survey.run` 也改用它，签发顺序、`drain_body_base + i` 映射不变）。
  - 自检：`verifyLoweredAir` 的根增加 drain（扩展会重写 drain，描述自洽的 tripwire 必须够得到它）。
  - 证据：三个探针 `drain-{spawn,resume,cancel}` 由 REJECT 转 PASS，已按转正纪律移入 `tests/` 并补上取消臂可观测断言
    （drain 里 spawn 并驱动自己的子任务；resume 跨挂起点读到的任务局部变量并驱完子任务；cancel 后读到刚置起的标志），
    全部通过；修复前读数：`decline step=body-walk-tag tag=z_spawn|z_resume|z_cancel`、残留 `pseudos=2`、文案 `emit_shape`。
  - 水线（指纹 043ffdf3）：正 541/541（drain- 子集 5/5）、拒 63/63＋16 闸、单元 64/64、探针 8/8；读数仅
    `audit done: 0 findings (58 impure scopes)` 变化（57→58，新增的 `writeDrainBody` 是追加者），其余逐字不变。
  - (c) 文案一并收束：被拒的伪指令现在由扩展循环先记 `drive_shape`/`spawn_shape`，不再只落到 `emit_shape`。
  - 更正（同日，转正后复跑）：三个 drain 探针移入 `tests/` 后全量正例为 **544/544**（余读数不变）。

### D41 `loop_switch_br` 的零宽操作数：pass 给 void 操作数发帧槽并 store 它，提交后后端 panic · 结构/行为 · 低危（形状上游本就致命）

- 机制：`loop_switch_br` 的操作数类型在 7871-7879 直接取自 `typeOf(pl_op.operand)` 并 `frame.appendLocal`；操作数是 void 时（合法 Zig：`sw: switch (@as(void, {})) { else => ... }`）槽是零宽字段，而发射器的头部 store（6796 `appendStore(slot_ptr, switch_operand)`，此时 `switch_operand == .void_value`）与 `switch_dispatch` 的 store（6872）都 store 一个 void 值 ⇒ 后端 `airStore` → `resolveInst(.void_value)` → `lowerValue(.void)` 命中 `unreachable`（`codegen/llvm.zig:3721`），编译器 panic（rc=134）。
- 复现（staged 探针，探针矩阵实测 CRASH）：`tests-probe/void-switch-operand.zig`（z_fn 形状，断言终止后 `done == 1`）⇒ 崩在 `codegen/llvm.zig:9991 airStore`；日志里 `emit func=… bodies=6 sites=1` 说明 plan/audit/verify/排空契约全过、pass **提交成功**，即“发射了后端不接受的 store”。
- 对照（分类证据）：同一形状放进普通函数（`tests-probe/void-switch-plain.zig`）同样 CRASH，只是撞在后端自己的 void 操作数守卫（`llvm.zig:6631 airSwitchBr` 的 `else => unreachable`）；原版 system Zig 0.15.2 对同一程序也崩溃（rc=139）⇒ **该形状上游本就致命**，不是本 pass 引入。由此“decline”不是可用处置：decline 会原样留下 `loop_switch_br`，后端照样 panic。
- 本 pass 侧可行的处置：**support**——零宽操作数不开槽、不发头 store/载入/比较（void switch 没有 case 项，头只需落到 else 体，发射器把自己的 `switch_br` 展平成 `z_condbr` 链，后端不会再看到 `loop_switch_br`），`switch_dispatch` 也不 store、直接跳回头；这样 z_fn 里的该形状可编译，普通函数的上游缺口另记。
- 完整性旁证：同类零宽值在 station 结果与 yield 上都有专门路（U22：零位结果无消费者时放行、否则 decline；零宽 yield 进 `value_free_yields`），`blockStaysOnStack`/投递分级也都有闸；只 `loop_switch_br` 这一路直接按类型开槽。具名零宽结果类型（`Result = struct{}`）实测可正常降级（rc=0），所以问题只在 `void` 这个值本身。
- **2026-10-19 处置（support，指纹 `b1a0830e`）**：按 **support** 落地，范围限定在“零宽操作数 ＋ 无 case 项/区间”这一形状（
  `switch (@as(void, {}))` 正是它，void 也不可能带 case 项）：
  - 帧布局对零宽操作数**不开槽**（`operand_ty.abiSize(zcu) == 0` ⇒ 跳过 `appendLocal` 与 `loop_switch_slot.put`）；
  - 槽指针签发循环同样跳过（`loop_switch_slot.get` 缺席 ⇒ `continue`，不建 `loop_switch_ptr` 条目）；
  - 发射器头部臂无槽时**不发头 store、不发回载**，只落 head label（case 项/区间非空则具名 decline
    `body-walk-loop-switch-zero-width`——零宽类型不可能以这种方式被 switch，属防御分支）；
  - `switch_dispatch` 臂无槽时只发一条回跳分支（原 `body-walk-dispatch-slot` 的恒成立前提随之消失）。
  - 非零宽形状**走原路**：槽、头 store、回载、比较链、dispatch store 一处未动。
- **证据**：探针 `void-switch-operand` 由 CRASH(rc=134) 转 PASS，已转正为 `tests/switch-continue-void-operand.zig` 并**加强**
  （`else` 体进三轮 ⇒ 回边丢了会返回 1 而非 3；实测 `done == 3`）；`void-switch-plain.zig` 留在 `tests-probe/` 作上游致命对照
  （同一形状在普通函数里仍崩 `airSwitchBr`，原版 system Zig 同崩 ⇒ 缺口在上游，与 pass 无关）。
- **水线（指纹 `b1a0830e`）**：正 **545/545**（新增用例）、拒 63/63 ＋ 16 闸、单元 64/64、perf 探针 8/8；
  其余读数**逐字不变**（无新增追加者 ⇒ 借出审计仍 `58 impure scopes`；walk lockstep 仍 `extra_rows=34`）。

### D42 `airViewOf` 返回的 `Air` 是值拷贝：跨搬移保留它会读到已释放的 extra 缓冲 · 结构/生命周期 · 中低危（首次踩中即崩溃）

- **症状**（D17 实现期）：`writeSwitchBody` 第一版在“保留量之前”取视图、之后继续用同一个 `UnwrappedSwitch` 遍历 case ⇒ 编译期崩塌：
  `Air.zig:2206` 的 `items_len` 切片越界（读到的 case 头是垃圾）。加上 `control_flow` 的 `.switch_br` 臂后崩在 `setPayload`，
  补上后又回到 `items_len` 越界，两次都是“同一个视图跨了一次可能搬移存储的操作”。
- **机理**：`airViewOf(sema)`（357）返回 `Air{ .instructions = slice, .extra = sema.air_extra }` —— `Air.extra` 是
  `std.ArrayListUnmanaged(u32)` **值拷贝**（ptr+len）。`ensureUnusedCapacity` 一旦搬移，拷贝里的 ptr 指向已释放缓冲
  （Debug 填 0xAA ⇒ `items_len` 变成垃圾）。`UnwrappedSwitch`/`CaseIterator` 只持有 `*const Air`，所以“视图有效窗口”=
  “从取视图到下一次可能搬移存储之前”。注意这个坑与“临时值寻址”无关：把视图存成具名局部**仍然**崩（实测过）——
  真正要重取的是视图本身。
- **通读结果**：全档其余 `view.unwrapSwitch`/`extraData` 调用点（891、1522、2474、2625、3036、4974、销毁点若干）都在窗口内
  （取视图后只读、随即转成 `BodyRef`/偏移句柄或就地消费）；`writeSwitchBody` 是唯一跨保留量持有视图的地方。
- **2026-10-19 处置**：结构已按上述窗口落地（与 D17 同一提交）：先 size → 保留 → **重新取视图** → 写阶段全 `AssumeCapacity`；
  函数注释写明“视窗”规则，并注明“跨 append 用旧视图读旧 payload 的偏移是安全的（偏移都在旧长度内），但读不到新追加内容”这层边界。

### D43 已失败的编译仍以 `log.err` 打 `pseudo residue: …`，用户自己的错误旁多出一条像内部错误的行 · 诊断面 · 低危

- **2026-10-20 新增（复核 Q1 时实测）**：z_fn 体内**任何**普通错误都会多打一行
  `error(z_lower): pseudo residue: func=… pseudos=2 decline=spawn_shape detail=- (already failing)`，然后才打用户自己的
  `error:`。最小复现：`work/tmp/rej-typeerr-in-zfn.zig`（体内 `const x: u32 = "not a number";`）；`@task().entry = …`
  的拒降报文同样是这个顺序。
- 机理：残留检查在 `zcu.failed_analysis` 非空时走 `log.err`（本意是“让陈旧失败在日志里可见”），但 `failed_analysis`
  装的是**用户**的错误 ⇒ 每个“z_fn 里写错一行”的编译都附带一条读起来像编译器 bug 的行；`log.err` 不受
  `--debug-log` 门控，用户必然看到。
- 与政策冲突：`zpass-policy.md` 的 “Diagnostics” 一节把 `pseudo residue: …` 列为 **log.debug 条件行**（always-on
  只剩 operand 审计与借用告警），代码里的 `log.err` 是历史遗留。
- 处置候选（待裁）：(a) 该分支降回 `log.debug`（推荐：用户错误已由 Sema 报，`--debug-log z_lower` 仍看得到）；
  (b) 保留 `log.err` 但改文案点明“该编译已失败，残留只是记账”；(c) 只在失败层不含用户诊断时 `log.err`
  （需区分失败层，成本高于收益）。
- **2026-10-20 处置（D43 关闭，取 (a)）**：该分支改 `log.debug`，注释写明理由（分支成立即意味着**用户**错误已记录，
  用户正要读它；always-on 通道会在其旁多出一条编译器口吻的行）。`zpass-policy.md` 的 condition-line 条目补一句
  “已失败分支同样保持 debug”，免得下次有人把它当“失败就该响亮”的例子搬回去，那里本就没有第二条诊断可加。
  - 实测：`work/tmp/rej-typeerr-in-zfn.zig` 不带 flag 时 `pseudo residue` **0 行**（只剩用户自己的 `error:`）；
    `--debug-log z_lower` 时 **1 行**，门控契约成立。
  - 否 (b)(c) 的理由：`failed_analysis` 里只会是用户诊断（前端自己的失败同样经此通道），"区分失败层"没有可靠判据；
    (b) 仍是 always-on，违反策略表的闭集。
  - 副作用检查：全仓无闸 grep 该行（`check-pseudo-residue.sh` 锚的是后端 backstop 文案
    `was not lowered by the z pass`），拒降注释匹配数不变（`matched=64 uncovered=0`）。
  - 水线（指纹 `e1bf72ab`）：正 553/553、拒 63/63 ＋ 16 闸（`rc=0`）、单元 64/64、探针 8/8。

## 疑点

### Q1 编译器自身不变量被违反时，处置方式不统一（decline vs `ice`/`gateFail`）

- `TaskHead.resolve` 的三处调用点都把"Task 头与布局常数不符"（本编译器自己的 bug，不是用户程序不支持）当作
  **decline** 处理：3139 `orelse return false`（形状谓词）、3935 `spawnSkip("TaskHead.resolve: task head fields
  no longer match the layout constants")`、7634 `log.debug("decline step=task-head")` + `return false`。
- 但同类"自己写下的不变量"在别处是**响亮崩溃**：`z_body_ret_ty` 查不到走 panic（`zUserRetTypeOf` 单点）、
  `bodyRefOf` 越界走 `ice`、`firstResidueTag` 空走 `gateFail`。而 U1 的文档注释自己宣称 "A mismatch fails lowering loudly"。
- 结果：布局漂移最终以"该函数不支持（NYI）"的诊断呈现给用户，而不是"编译器 bug"。都需要裁定：
  ① 保持"decline + 指名原因"（编译器不崩、有诊断）；② 改成 `gateFail`/`ice`（明确这是编译器 bug）。
- **2026-10-20 用户裁定（至此关闭）**：按"**谁能修**"分桶，不看检查放在哪一段——
  **内部不变量 → `ice`**（用户无从触达，优雅拒降会把排查方向引到用户程序上）；**用户可写的形状 → 具名
  decline**（可诊断、可修，`false` 或 `declineMark` ＋declaration 处的具名报文）；**编译器自证失败 →
  `gateFail`**（gate 保证的不可能性；与 `ice` 同属响亮族，`gateFail` 内部就是走 `ice`）。写进
  `docs/zpass-policy.md` 的 “In-process failures: which identity a failure gets” 一节，此后新检查自带桶、不再逐次议。
  - 一处需要我解释的边界：`assertLowered`/`assertChildren`/`assertEmitOrder` 这组**自身产物自检**保留
    "回滚＋declaration 处具名失败"（非 panic），理由是回滚已还原出干净体、定位诊断仍可给出，且一个坏体不
    掩盖其余编译单元；若裁定要求它也 panic，是 3 处调用点＋3 个 fixture 的独立小改。
  - 由此 Q1 首段那三处 `TaskHead.resolve` 调用点按本桶应移位（布局漂移＝编译器自己的 bug ⇒ `ice`），
    属**站点普查式**改动（14 处 `ice` / 18 处 `gateFail` / 7 处 `declineMark` / 171 处 `return false` 逐站
    定桶），排为独立后续批次，不在本轮混入。
- **2026-10-20 站点普查（Q1 后续批次，机械一遍，至此关闭本条目）**：`z_lower.zig` 四类出口逐站定桶（口径：行内代码，
  排除定义行与注释；计数与下方表格一致）。

  | 族 | 站点 | 定桶 | 复核结论 |
  |---|---|---|---|
  | `ice` | 17 | 内部不变量 ✓ | prologue 播种 3、`setPayload` 游标 2、`bodyRefOf` 1、`verifyBody` 2、`assertHookIsLastTouch` 1、`zLowerFnBody` 4、ctx 两处 2、`emitPlan` splice 1、`gateFail`→`ice` 1 |
  | `gateFail` | 18 | 编译器自证 ✓ | 全部是“上面几行刚保证的查表必中”：drain 区间、switch 臂/else、body 槽、label block、pass 自己的表 |
  | `declineMark` | 7 | 用户可写形状 ✓ | 5 处形状谓词 ＋ `assertLowered` 失败后的 `emit_shape`（裁定明确保留非 panic 自检） |
  | `return false` | 171 | 形状/保守分析 ✓（3 处移到 `ice`） | 88 处在 8 行内无名，逐个复核后全是谓词（`prologueSeedsField`/`tagIn`/`contains`/`isBodyMember`/`suspendInLoopBody`/`fieldIsNamedContainer`）或递归传播（`walk`/`emitBody`/`assertEmitOrder`/`assertLowered`/`emitStation`/`lowerTries`/`spillAnalyze`/`decodeDriveChain`），首个 `false` 处已在更上层具名 |

  **移位（唯一明确错桶）：`TaskHead.resolve` 的三处消费点** —— 3177（`decline step=drive-task-head`）、
  4215（`spawnSkip("… no longer match the layout constants")`）、8018（`decline step=task-head`）。头类型由编译器自己的
  `lib/std/ztask.zig` 声明，用户无法移动字段、改类型、换变体序 ⇒ 属内部不变量。改在数据模型层：`TaskHead.resolve` 返回
  `!TaskHead`（非可选），每个漂移点直接 `ice` 并点名（缺字段／字段挪位／类型不符／union 未解码／变体缺或挪位／entry 非指针），
  三个消费点退化为一句 `try`；两个 decline 标签与只剩它用的 `variantMatches` 助手一并删除。
  - 证据：漂移无法从用户程序构造（`@Task()` 是内建），按 D32/D34/D8 惯例**不做故障注入**，故 panic 分支无测试；正例由
    553 例里所有 spawn/drive 路径踩过。中途做过一次变异构建（把 `z_task_field_canceling` 临时改成 4，不提交）确认新检查
    不是死代码，随后还原重建，指纹 `9ceaef4b` 与变异前逐字一致。
  - 水线（指纹 `9ceaef4b`）：正 553/553、拒 63/63 ＋ 16 闸（`rc=0`；`decline` 标签少两个属预期）、单元 64/64、探针 8/8。
    收尾时两处注释（`untagged union … must decline` → `must stop`）重写后指纹 `e896741e`，正例与拒降按新指纹重测全绿；
    单元/探针测在语义相同的 `9ceaef4b` 上。
  - 保留的观察点（已核实用户可达，不改）：8018 之前的 `site_of.count() != 0 and task_ty_opt == null` →
    `decline step=task-ty`。泛型 z_fn 的 declaration 分析返回 poison 类型，`zRecordUserRetTy` 对 poison 直接返回、不登记
    task 类型，而该体同样可能带站点 ⇒ 用户可达，decline 正确。

### Q2 终端钩子的签名校验完全依赖 Sema 的旧结论（跨阶段假设）

- `resolveTerminalHook`（616 行附近）按名字（`on_finish`，先 `pub_decls` 后 `priv_decls`，镜像 `Sema.lookupInNamespace`）取函数值，
  直接铸 `.ptr{ .base_addr = .{.nav = hook_nav} }`，注释写明"Sema already validated the signature and queued the body"。
- 但 pass 侧**不复查**该符号是不是函数、参数/返回是否符合钩子契约：如果将来出现一条新的 actor 生成路径
  （或某条路径的 ctx 类型没经 `@spawn` 站点的校验），这里会照常发出一条 ABI 不对的直接调用，属"静默错"类。
- 待核：Sema 的钩子校验是否覆盖**所有**能产生 actor body 的路径（含根 actor、`@spawn` 只出现于别的函数、
  泛型/自定义 Result 的 ctx）；结论落进"六个 pseudo 全生命周期"横切的 spawn-meta 一栏。
- **2026-10-20 spawn-meta 横切（至此关闭）**：把"一次 spawn 依赖的事实"逐条列出，标注生产者、消费者、证明方式与漂移后果。

  | 事实 | 生产者 | 消费者 | 证明 |
  |---|---|---|---|
  | 每编译唯一 ctx 类型 | `zGetTaskTypes` 从 `zcu.root_mod` 取 | 全部 actor 生成 | 结构（单一 root）。实测两模块各声明 `ZTaskContext` 时非根模块的声明被忽略，报错仍按根 ctx 的 `Result` 判 |
  | `init` 签名 | `zGetTaskInfo`（函数、首参 `*@This()`、返回 void、无 comptime、非泛型变参）＋ `zirZCtxInitArgsTy` 定第 4 参元组类型 | `expandSpawnOne` 用 `&task.ctx` ＋尾随实参建调用 | 声明期校验 ＋ 站点元组类型；钉子 `tests/spawn-ctx-init-*.zig` 3 例 |
  | `on_finish` 签名 | 同上（两参 `*@This()`/`*@Task()`） | `resolveTerminalHook` → `appendTerminalHookSlot`（`{&task.ctx, *Task}`） | 原先只有注释里的"信任" ⇒ 本轮变结构（见下） |
  | 头五字段名→索引、`state`/`ActorRet` 变体序 | —— | 分派、尾返回、头初始化 | pass 自证（`TaskHead.resolve`）／Sema 证（`zGetActorRetTy`） |
  | `Result`/`ResumeArg` | spawn 站点精确类型比较；`zirZResumeArgTy` | 帧 result 槽、yield 载荷 | Sema 证；拒降钉子 `rej-spawn-result-errset-*` |
  | 隐参 ABI（`*anyopaque, *anyopaque, ?*anyopaque`，位置约定） | `AstGen.z_hidden_param_count = 3`（两端共用同一常量） | `emitPlan` 按位置绑定；`expandSpawnOne` 回填末三槽 | 结构（单一常量＋位置约定）。**残余**：task↔frame 互换需协调改两处且两者类型相同，无廉价检查；记录不为此加半吊子断言 |

  **Q2 的答案：没有缺口。** 钩子校验不依赖 `@spawn` 站点，而是**每个 z_fn 声明**都会经过：`funcCommon` 里
  `zRecordUserRetTy` →（非泛型 poison 时）`zGetTaskInfo` → 校验并（本轮起）发布 `zcu.z_ctx_validated`；
  而 ctx 每编译唯一，所以"校验过的那份"就是 pass 将要调用的那份。真正缺的是**这条链没有任何结构性记录**：
  注释说"Sema already validated"，但没人证明它跑过。本轮把它补成可检查的不变量：
  - `Zcu.z_ctx_validated`：Sema 的 task-info 慢路径在 `init` 与 `on_finish` 双双通过后写入（`void` ctx 亦写）；
  - 三处断言：`zLowerFnBody`（每个 z_fn 体：槽已写，存在性）、`resolveTerminalHook`（ctx 类型相等）、
    `expandSpawnOne` 建头 ctx 字段前（相等）。都是 `ice`（Q1 口径：内部不变量）。
  - **自检抓到的一处脆弱**：第一版在 `zLowerFnBody` 里从 `zcu.z_task_ty` 的字段表反推 ctx 类型，撞上
    inferred-error-set 的 spawn 重入分析（`resolveInferredErrorSet` → 体分析，此时 `Task` 实例化尚未落字段表）
    ⇒ `fieldType` 拿到 `.none` 断言崩，6 例回归。改为存在性检查 ＋ 两个消费点各自比相等，既不依赖该时机也覆盖同一事实。
  - 新钉子 `tests/ctx-on-finish.zig`：三条终态路径（resume 观察到的 finish、spawn 首驱内完成、协作取消）各断言
    钩子只跑一次且看到正确 tag。此前 `on_finish` **零测试**，这条信任链从未被正例踩过。
  - 水线（指纹 `4f42e0d8`）：正 **553/553**、拒 63/63 ＋ 16 闸（`rc=0`，锚点 82/stale 0）、单元 64/64、
    探针 8/8；其余读数逐字未变。
  - **2026-10-22 上段“每个 z_fn 声明都会经过”的发布者已被 D66 处置取代**（`01bb6438`，见 D66 处置）：
    `funcCommon`/`zRecordUserRetTy`/泛型实例三处只登记 task 类型，钩子校验改由**创建/驱动 task 的站点**（`@spawn`
    等）承担。"没有缺口"的结论不变，理由更直接：pass 下降的每个 actor 体都由某次 `@spawn` 造出，而那次分析的
    钩子校验在体被分析之前就已完成；三处 `ice` 断言一字未动。

## 单元记录

### U1（1–260）文件头、导航图、布局常数、`TaskHead`

读法：全文逐行 + 交叉核对（`grep` 调用点/构造点、`git log -L` 追空壳来源、`grep -c` 复算注释里的数字）。

已核清（无问题，留证）：

- 文件头三项契约（责任、挂点、次序）与实现一致：挂点确在 `Zcu/PerThread.zig:3038`（`analyzeFnBodyInner` 尾部，
  Sema 活着、AIR 已定稿、Liveness 未起）。
- 布局 pin 的前提成立：`comptime` 断言 `@sizeOf(Air.Inst.Index) == 4`、`@sizeOf(Air.Inst.Ref) == 4`。
- `z_hidden_param_count` 取自 `std.zig.AstGen.z_hidden_param_count`（单一真相，编译器内的副本不会漂移）✓；
  声明为无类型 `comptime_int` 的理由（同时适配 u32/usize 上下文）成立 ✓。
- `max_body_nesting = 1024` 的注释与包线决策一致（256 时实测 128 层可降/129 层拒；两层/源级的换算；
  "宽度不设界"有 400 臂探针为据；"这是 fail-fast 政策不是悬崖"）✓。
- `TaskHead.resolve` 确实按**名字**解析每个保留字段、按布局常数逐一比对索引，并校验
  `alloc_align`/`alloc_size` 为 `u32`、`canceling` 为 `bool`、`entry` 为指针、state 联合的五个变体按名字对上常数 ✓
  （含"先 `resolveFields` 再取 tag"的理由：ReleaseFast 模块里联合可能还没解析开）。
- `z_task_seeded_head_fields` 有意排除 `ctx` 并写明理由（零尺寸载荷有地址无字节，单独由覆盖断言接管）✓。
- `DeclineReason` 六个变体全部有构造点（`.survey` `.plan_audit` `.walk_unsupported` `.emit_shape`
  `.spawn_shape` `.drive_shape`），"首因粘住 + 后来者只留 breadcrumb"的 `declineMark` 与注释一致 ✓；
  `spawnSkip` 把原因打进日志并解释"为什么在调用点记录"（函数内联，日志行就是调用点）✓。
- `Zcu.zig:48` 的测试锚点带说明（它让 `z_lower` 进单测图，删了会静默掉 10 个测试）✓。
- 注释里引用的 `zGetActorRetTy` 真实存在（`Sema.zig:6933`，`ztask.zig:37` 也以导航引用指向它）✓。

发现：D1、D2、D3。疑点：Q1。

### U2（261–876）AIR reader helpers、`BodyRef`/`BodyCursor`、`ice`/`gateFail`/`assertAlways`、prologue 与终端自检族

读法：全文逐行 + 交叉核对（`Air.zig` 的形状清单、`grep` 调用点、对 `set_union_tag`/`body_len` 逐一比对）。

已核清（无问题，留证）：

- **body 携带者清单完整**：`collectBodyTaggedIn` 处理 `block`/`loop`/`dbg_inline_block`/`cond_br`/`try(_cold)`/
  `try_ptr(_cold)`/`switch_br`/`loop_switch_br`；对照 `Air.zig` 的 `body_len` 清单（`Block`/`DbgInlineBlock`/`CondBr`/
  `SwitchBr`+`Case`/`Try`/`TryPtr`）**逐项对上**，且 0.15.2 已无 `catch_switch`（`grep` = 0）⇒ 无遗漏体。
- **`set_union_tag` 的 payload 形状**（`bin_op.lhs` = 联合指针）与 `Air.zig:636` 的文档、`LowerWriter.appendSetUnionTag`（4398）
  三方一致 ⇒ `prologueSeedsField` 的解码正确；`struct_field_ptr` / `struct_field_ptr_index_0..3` 两种形状也都解了（与注释一致）。
- **`BodyRef` 的两条承重不变量**（append-only、不跨回滚）实现无误：`get()` 同时查 `end > items.len` 与
  `items.len < extra_len`（回滚绊线）；`range()` 建游标前先按活体长度核对；`bodyRefOf` 用饱和减法 + 对齐检查 + 越界 `ice`；
  `borrowBody`/空 body 的退化形态都按文档处理。
- **`airViewOf` 按值拷贝 `Air`**（`extra: std.ArrayListUnmanaged(u32)` 是值类型）⇒ "每次调用重建、绝不跨 append 持有"
  这条纪律确有其事、且是唯一的合法性依据（门 `check-air-view-liveness.py` 报 0 条）。
- `assertPrologueSeeded` 的"不设 bitmask"理由成立（参数槽数无上界，超过 63 位移位在无安全检查下是未定义）；
  3 个调用点（4178 task 头 / 4181 帧 / 6407 setup 前导）——覆盖是否穷尽留给帧布局横切（U3/U9）。
- `emitTerminalSequence` 的 `outer_else: [6]` 容量推演精确（取消臂 3 + 钩子最多 2 + join 分支 1 = 6），
  所有写入下标都在界内，`outer_else[0..len]` 切片恰好覆盖已写元素。
- `resolveTerminalHook` 的"零指令"说法成立：函数值在 AIR 里是 interned `.ptr`（`base_addr.nav`），
  解析只是查名 + 铸引用；签名/排队交给 Sema（见 Q2 的待核）。
- `fieldPtrBase` 对三种字段指针形状的 base 解码与 `assertPrologueSeeded` 的第二处重复解码保持一致；
  未知 tag 走 `gateFail`（与 Q1 的"何种不变量该崩"呼应）。

发现：D4、D5。疑点：Q2。

### U3（877–1372）`BaseRefs`、`actorRetTyOf`、`verifyBody`、`pcSlotType`、`FrameLayout`及其单测、帧访问小件

读法：全文逐行 + 四套遍历的容器集合对照 + 调用点/签名核查（`appendFieldPtr`/`appendOptionalPayload` 等参数序）。

已核清（无问题，留证）：

- **`pcSlotType` 的推导与钉子**：pc 是密序号（入口 0 + 恢复点 = rank + 1），最大值 = site_count ⇒ 边界
  0/255→u8、256/65535→u16、65536→u32 都有单测钉住；与入口分派的构造对得上（
  `dispatch_ids = [0] ++ cont_labels`，case 值必然落在窄槽里）。
- **`FrameLayout` 的组纪律**：单调 rank（`assertAlways`）、`appendPc` 必须开表、一个 child、组起只在首次设定；
  `localBase()` 在无 locals 时是**全函数**（落回 `pc_end + param_count`，有单测）；`audit()` 的边界断言
  （起点单调、已存在的组非空、缺席组起点为 0、child 不压前一组且非空）与注释逐条对得上，
  而且**生产路径真的会跑**（`emitFrameLayout` 里 8042 调用，另 3 处单测）。
- **`requireSlotAlign` 是 max 叠积**（不是覆写），两个生产调用点对应"超对齐局部"（7930）与"子区对齐"（8035）两种由来；
  `tupleType` 把 `field_aligns` 传给 `getTupleType`（schema 那一改）✓；`deinit` 三张表都释放，生产实例有 `defer`（7859）。
- `BaseRefs.derive` 确实是纯 intern-pool 值；`actorRetTyOf` 的锁/门（null = 非 actor）与 doc 一致。
- `verifyLoweredAir` 共 3 个调用点（`zLowerFnBody` 出口 1482 + 展开轮 3074/3794）；深度越限**静默返回**（留给 walker 报，与注释一致）。
- `emitFrameAccess`/`emitParamLoad`/`emitResultPointer`/`emitEntryDispatch` 的实参顺序逐一对过 `LowerWriter` 定义
  （`appendFieldPtr(ty, base, field)`、`appendOptionalPayload(ty, operand)`）：四个调用点都**类型实参在前、操作数在后**，无误。
- `walkAbstainNote` 不是死码而是**锁步门的锚点**：`check-walk-lockstep.py:abstain_wording_tags` 直接解析它的标签集，
  要求与 walk 实际 abstain 集相等（当前四条 GPU tag 就是被承认的全集）；
  今天所有标签都映 `null` ⇒ `zLowerFnBody` 里 `|note|` 分支不可达，消息统一走 "unsupported instruction {tag}"，
  这正是 doc 说的 `null` 语义 ✓（不是发现）。

发现：D6、D7。疑点：无新增（Q2 待 spawn-meta 横切）。

记录级观察：

- 单测 `frame layout accepts a repeated rank and refuses to move backwards` 实际只钉了 rank 值，
  **没有验证"拒绝后退"**（`assertAlways` 会 panic，Zig 测试不易捕获）——名字比测试内容大；不算缺陷，但别把名字当反证。
- `appendSlot` 向三张并列表依次 append，第二/三次 append OOM 时表会短一截；调用方在 OOM 上一路返回错误、
  `FrameLayout` 是局部变量随 `defer` 释放，所以无泄漏/无跨次使——纸上成立，记为已核。

记录级观察（不算发现，供后续统一处置时参考）：

- `actorFieldRef` 的名字与 doc 只说 "ActorRet tag value"，但 `emitTerminalSequence` 里也用它给 **state 联合的 tag 枚举**取值
  （`actorFieldRef(pt, tag_ty, z_state_*)`）——两个枚举共用同一助手，名字只覆盖了一个。
- "block + body" 写入没有助手：`addExtra(Air.Block)` + `ensureUnusedCapacity` + `appendSliceAssumeCapacity` +
  `setPayload` 这套四步在 7 处手写（838/863/3275/3583/3756/3769，以及 `setMainBody` 4551 的变体），
  而 `LowerWriter` 已有 `appendCondBr`/`setMainBody` 这种近邻形态；可考虑一个 `appendBlockBody`。
- `BodyRef.get` 的 `off + len` 在 32 位宿主上有理论溢出（需 extra 近 2^32 词 ≈ 16 GB，实际不可达）：记录不改。

### U4（1373–1662）`zLowerFnBody` 三路由与残余判定、`countZPseudos`/`firstResidueTag`、`surveyBodyMembers`

读法：全文逐行 + 路由条件与 AstGen 门的集合对算 + 两个探针实测（D8）+ 被调定义回查（`lowerBody`/`assertLowered`/`bodyRefOf`/`Slot`）。

已核清（无问题，留证）：

- **三条路由对前端门的覆盖面**：合法 z_fn 的 AIR 必落在 {yield>0} ∪ {call>0} ∪ {驱动三件套>0} 里，
  只有 comptime 剪枝那一缝例外（D8）；两非零（混用）若真到了 pass，`claimed=false` + `residue≠0` ⇒ 会被报，不会静默。
- **计数扫描的两个 `assertAlways`**（z_yield/z_task 只能在 z_fn 体内）与前端门对得上：
  `zNoteYield`/`zNoteCall`/`zCheckInZFn` 都在 AstGen，而 z_fn 不可 inline ⇒ 内联不可能夹带它们。
- **“已失败”分支真的是活路**：两个探针都把它跑了出来（`error(z_lower): pseudo residue: func=… (already failing)`
  + `return error.AnalysisFail`），`failed_analysis`／`transitive_failed_analysis` 双查与 `decline_tag/detail` 格式化都对。
- `countZPseudos` 与 `firstResidueTag` 的标签集逐项一致（有意排除 `z_task/z_task_ty`，理由与后端确实带这两个臂一致）；
  文档“只在计数非零时调用，返回 null = 两次扫描分歧”与 `gateFail` 接法对。
- **`surveyBodyMembers` 的分派是闭集**：`Survey.Slot` 十个变体全覆盖（`.main`→null、`.drain_body` 走小范围、
  `.block/loop_body`→Block、`.then/else_body`→CondBr、`.try_body` 按 owner tag 分 `try`/`try_ptr(_cold)`
  且 else 支走 `gateFail`、`.inline_body`→DbgInlineBlock、`.case_body`/`.switch_else`→unwrapSwitch+iterateCases）；
  末尾那条重复的 `.drain_body` 臂是响亮的不可达断言，不是漏网。
- `bodyRefOf` 的偏移换算自带“不落活表就 ice”（指针差 + 对齐 + 越界三查，下溢用 `-|` 防先崩），
  所以 `surveyBodyMembers` 里“在借出点就转成偏移句柄”的纪律是被**响亮强制**的，不只靠自觉。
- `view = airViewOf(sema)` 全函数只取一次同是纪律：“持有 view 时不得 append”是那行注释的负载前提（U2 已核 view 是按值拷贝）。
- plain fn 路线确实**没有快照**：它只做原地/追加式展开，残留由出口检查报（探针一证明这条路真的会报），与注释自述一致。

发现：D8、D9。疑点：无新增（Q2 待 spawn-meta 横切）。

记录级观察：

- **冗余快照层**：`lowerBody`（7454）自己 `ZSnapshot.capture` 一次，而它的**两个调用者也都持有快照**
  （plain 路线那份因调用前无任何变更而完全重余，actor 路线那份则真罩住了 `expandDrive`/`expandSpawn`）。
  `ZSnapshot.capture` 是全量复刻 tags+datas+extra ⇒ 每个被 lower 的 body 多付一次整份 AIR 拷贝；
  而 `emitPlan` 的自述是 “Both run under the caller's snapshot” ⇒ 按注释口径，该拥有快照的是调用者。
  失败路径上 `dropFrameKeys` 也被两处各调一次（幂等 swapRemove，无害）。
- 三条路由写作三个并列 `if` 而非互斥分支，互斥性靠前置条件（路由一显式要求驱动三件套为 0）而非控制流；
  以后加第四条路由时这是最容易被破的点，先记下。
- P4 空壳 banner（D1）就在本单元末尾（`surveyBodyMembers` 之后）。
- 原定 U5 起点（`compChildCall` 1663）的头部已在本单元顺读时扫过，正式归入 U5。

### U5（1663–1804）`compChildCall`、`maxUnionTy`、`decodeStationSite`、`ZSite`

读法：全文逐行 + 隐藏三参数 ABI 的三方对账（AstGen 规则 / 被调侧按位置取用 / 调用点实参）
+ `ZCall` payload 与 Sema 构造处逐字对照 + 泄漏形状全仓两遍扫描 + 下游消费者清单。

已核清（无问题，留证）：

- **参数次序三方一致**：`compChildCall` 先追用户实参再追隐藏三件套（1682–1685），`decodeStationSite` 取前 `len-3` 为 `site_users`（1730），
  Sema 建伪指令时 `args_len = args_len + z_hidden_param_count + bound_args` 且方法接收者由 `analyzeCall` **前置**
  （Sema 7827–7835）；AstGen 把隐藏参数追加在尾部、最后一个是 `?*anyopaque` ⇒ 前端、解码器、pass 重建三边的约定完全一致。
- **`ZCall` payload 形状**：`items[payload]` = args_len、`items[payload+1]` = 内层 `.call` 索引（Sema 7828–7843 的
  "payload = Call{args_len} + one trailing word holding the inner `.call`'s instruction Index"）⇒ 1726 的 `payload + 1` 有据。
- `compChildCall` 的容量账：`ensureUnusedCapacity(len+3)` 后恰好追 `len+3` 个（循环 len + 三个 `appendAssumeCapacity`）；
  `@intCast(usize→u32)` 的上界来自 u32 号空间里的 extra 字，不可能溢出。
- `maxUnionTy` 全仓只有一个调用者（7838，跨站点共享子槽）；"相等取先到者"⇒ 与访问顺序无关；
  对齐不由它管（由 `requireSlotAlign` 叠积，U3 已核两个调用点）。
- **decode 与 synthesis 分离**：借出的 `call_arg_refs` 在 1747–1748 就被拷进 site 自己的表，
  之后才发生嵌套分析（`ensureFuncBodyUpToDate`）；且 `sema.air_instructions/air_extra` 是 **Sema 实例字段**，
  嵌套分析用另一个 Sema ⇒ 挪不动本函数的后备存储。
- **守卫块的加解锁配平**：入口 lock → 显式 unlock（等待期必须放手，注释写明"其契约就是返回时无锁"）→
  重新 lock → `swapRemove` → 块 `defer unlock`；循环守卫提前 `return null`（仍持入口锁，defer 收尾）与等待失败路径
  （先 re-lock 再 remove 再 return）都配平；与 `expandSpawn` 里同一段形状一致。
- `decodeStationSite` 的十条 decline 都是"不猜"：伪指令/内层标签不是预期、`extra_idx < 3`、
  `param_types.len < 3`、实参个数不等于 `len-3`、`comptime_bits != 0`、callee 不是 func、解析拿不到值、
  IES 未解析、帧类型缺失 —— 每一条都只返回 null。
- `resolveIesUnion` 对非 error_union / 非推断集原样返回 ⇒ 这条门对普通 callee 是零成本。

发现：D10、D11、D12。疑点：无新增。

记录级观察：

- 1706 的 "Shared by the top-level scan and the catch-join admission" 今天只有 7602 一个调用者：
  话不算错（catch-join 侧读的是同一张 `site_of` 表，口径自然一致），但措辞给人"两个入口"的印象。
- `decodeStationSite` 用 `sema_mut: *Sema` 入口 + `const sema: *const Sema = sema_mut;` 只读别名的写法清晰
  （唯一可变用点是 `resolveValue`）。
- 站点的十个 decline 出口都在报错前打了 `log.debug("decline step=…")`，与调查时用的 `--debug-log z_lower` 用法对得上。

### U6（1805–2401）泛型 `Walker`、`RefWalker`、枚举完备性门与三个单测

读法：全文逐行 + 三份门的口径逐项对读（`check-walk-lockstep.py` 四个检查、`air_source_facts.py` 的地面真值、
`check-operand-audit.py` 的正则口径）+ 12 处 `visit`/`walkUser` 调用点按模式分类 + `ZSpawn` 布局与消费路径对账
+ Air.zig 逐条自述抽样。

已核清（含仪器）：

- **这单元的正确性主要是被门钉住的，不是读出来的**。实跑两门（只读源码，不动指纹）：
  `walk lockstep OK: tags=222 visit=218 live=222 extra_rows=33 abstain=4`；
  `air data lockstep OK: tags=222 narrow=35 overrides=35 cited=8 arms=195`（与包线读数逐位相同）。
  - `member_agreement`：`visit` 每个 tag 走的 `Air.Inst.Data` 成员必须与上游 liveness（`analyzeInst`）自己走的成员相同；
    地面真值 = Air.zig 每条 tag 的 "Uses the `X` field." 自述（`air_source_facts.py` 从 AST 读，不吃注释以外的猜）。
    抽样 10 条全部相符（`switch_dispatch`→`br`、`shuffle_*`/`aggregate_init`/`try_ptr`/`assembly`→`ty_pl`、
    `vector_store_elem`/`atomic_load`/`reduce`/`prefetch`→ 同名成员）。
  - `extra_agreement`：`extra()` 的每个非 skip 臂必须有行；固定结构行把两侧的 Ref 偏移钉成**相等**；
    非 Ref 字段类型只允许 `KNOWN_SCALAR_TYPES`。
  - `trailing_agreement`：四条尾随约定（call 实参表 / aggregate 元素 / asm 引用 / shuffle 操作数）按"链"钉：
    两侧的计数词与长度取值函数（`args_len`/`arrayLen`/`vectorLen`）以及两个 run 的先后顺序。
  - `body_tag_agreement`：拥有子体的 tag 在三侧一致（Air.zig 声明 `body_len` 的 extra / survey 注册的体 / 发射器容器表）。
  - `fork_owned`：`visit` 覆盖的每个 `z_*` tag 必须在上游 liveness 里**不可达**（它们的臂依赖这一点）。
  - abstain 分区恰好 = 4 条 wasm/work_group tag（`ACK_ABSTAIN` 各附理由），且 `walkAbstainNote`@1361（U3 已读）
    的措辞集必须与它**相等** —— 多一条少一条都失败；`VACUOUS_SKIP` 记明 `inferred_alloc*` 是"visit 覆盖但 liveness 不可达"。
- **语言级门（不依赖工具）**：`comptime { collectUnenumerated(...) }` 对 `Air.Inst.Data` 每成员反射，
  凡反射走不到的 Ref（嵌在 struct 字段下的）或**未列名**的 Index 容器字段都 `@compileError`；
  `container_fields` 两行各附读者名，读者 `brNamesContainerLive`@5430 与 `assertEmitOrder`@2571 都真实存在；
  `mentions()` 的 kind 列表故意穷举（未知 kind = 编译失败，而非"当作不含"）⇒ 上游新增字段会在编译期被拦下。
- **`slot` 四模式语义**：`.find`（比对，不复用早停）／`.verify`（`contains` 未命中 = 悬挂引用 ⇒ ok=false + 日志）／
  `.collect`（追加，OOM ⇒ ok=false，注释写明"宁可 decline 也不丢边"）／`.replace`（`ptr` 为空 ⇒ ok=false + 日志）。
  `toIndexAllowNone` 判据是 **bit31**（Air.zig:1179：bit31=1 才是指令 ref；`.none`=maxInt(u32) 与 interned ref 都返回 null）
  ⇒ 文档"类型/常量 ref 自动排除"与"`.none` 是合法空槽"两句都成立，而 asm 的"返回值输出槽 = `.none`"
  （Sema:17881 `arg.* = .none`）正是靠后者，这条 `.none` 处理是有承重的。
- **`writableExtra` 的 `@ptrCast`**：`Air.Inst.Ref` 是 `enum(u32)` ⇒ `*u32 → *Air.Inst.Ref` 同尺寸同对齐；
  且 `read_only` 是 comptime 常量 ⇒ const 侧的分支在语义分析前就被剪掉（注释自述与此相符）。
- **`visit`/`walkUser` 纪律逐点核对（16 处外部调用点）**：`.find` 8 处全走 `walkUser`（含 `scanUnreportedRefs`、
  `brNamesContainerLive`、`loop_body_of` 家族）；`.collect` 1 处走 `walkUser`；`.replace` 5 处里 2 处走 `walkUser`
  （其中 `relinkSiteArgs`@6035 紧随其后，把**该站点自己的**计划副本改成 replacement）；`.replace` 3 处在 `emitPlan` 内
  **直接用 `visit`**，但每个都补了"遍历 `site_of` 全表改写 `site.args`"＋`dataHoldsRef` 兜底 ——
  三条的 replacement 都是**序言材料**（参数帧加载 / 槽指针 / 调用方结果位置），序言支配所有站点位置，所以"改全表"安全；
  而 spill 的 replacement 是**用点处**的 load ⇒ 只能给被走的那一个站点（`relinkSiteArgs` 的 doc 正是这条），
  两种做法各自自洽。`.verify` 2 处只用 `visit`（verify 不写，无需站内实参）。
- **`visitStationArgs` 的唯一调用者是 `walkUser`@6024**：doc "不并进 `visit`，因为形状驱动的 pass 是按更窄的操作数视图写的"
  与 `visit` 的 `.z_call` 臂"伪指令自己不拥有操作数"互证。
- **`assembly` 臂的 extra 布局与 Sema 写侧逐步对上**（Sema:17934-17968）：
  `[Air.Asm 头][out_args…][args…][输出约束串][输入约束串][asm 源]` ⇒ `ref_count = outputs_len + inputs_len`、
  起点 `asm_extra.end`、`.none` 输出槽合法。
- **`aggregate_init` 计数**：`Type.arrayLen` = `InternPool.aggregateTypeLen`（struct/tuple/array/vector 四种，其余 `unreachable`）
  ⇒ 注释"counted by the aggregate type"与实现精确一致。
- `visitStationArgs` 的早退（非 `.z_call` ⇒ ok=true）与内层 call 实参表的解码与 U5 的 `decodeStationSite` 同源。
- 两个单测是真门也是阳性对照（`=0` / `nested` 构造 `=1`）；`narrow window` 的两条见下（定义不在本单元）。

发现：D13、D14、D15。疑点：无新增。

记录级观察：

- **`%` 前缀有两族，清扫时必须分开**：`log.err("printer renders …%{d}…")`（5842/5851）里的 `%` 是**必需的** ——
  `check-operand-audit.py` 的 `MISS`/`PAST_AIR` 正则按渲染后的 `%\d+` 匹配；
  而另外 8 处（1874/952/2592/2611/2616/3678/3682/8529）的 `%` 会被**原样打印**（`std.fmt` 不认 `%`），
  其中 `ice("body member %{d} out of range (air len {d})", …)` 同行混用 `%{d}` 与 `{d}`，是笔误候选。
  100 处 `log.debug` 里 10 处带 `%`。
- 窄窗口的两条单测（2383-2400）测的是 `payloadWindow`/`narrow_window_tags`，而两者定义在 5578/5600（跨 ~3200 行）；
  功能上有 `check-air-data-lockstep.py` 兜着，位置本身只影响阅读。
- `extra()` 与 `visit` 的 `.z_spawn` 臂用位置名（`first_ptr`…`fourth_ptr`、`first_result`…、`bin_pair` 内的 first/second）
  而非角色名；四处"member + extra 合并"臂（`.select`/`.mul_add`、`.atomic_rmw`、call 家族、`.vector_store_elem`）结构完全同形，
  可并成一个助手。
- `UnenumeratedFieldReport.items` 容量 16 且满了静默丢弃（`len` 仍非 0，comptime 诊断只报 `items[0]`）⇒ 无害，但"静默截断"与文件其余处的响亮风格不同。
- `scanUnreportedRefs`@5725 与 `dataHoldsRef`@5690（U17 单元）是 walker 的**差分伙伴**：前者按 `payloadWindow` 扫**载荷**、
  用 `walkUser(.find)` 反问 walker，答不上就 `log.err` 并让两个 verify 家族 decline；
  `dataHoldsRef` 的注释还留着"不对齐扫描会把两字段尾巴拼成一个 Ref（ReleaseFast 下多局部变量触发过）"的战例。
  这条伙伴关系只覆盖**载荷**，extra 里的漏走只能靠 walker 自己走对 —— D15 正是踩在这条边界上。

### U7（2402–2639）`ZSnapshot`、`assertLowered`、`assertChildren`、`assertEmitOrder`

读法：全文逐行 + 容器解码逐条对 Air.zig 声明 +"所有臂都盖到"的专门验证（含 prong 存在性）+
两门之间的分工（中间绊线 vs 成功路径）+ 全仓长度收缩点扫描 + 全仓"多分配无 `errdefer`"扫描。

已核清：

- **回滚契约**：`ZSnapshot.capture/restore/release`；`restore` 那两行是全仓**唯一**的长度收缩
  （grep 只有 2429/2431，另有 4497 是一条 assert）⇒ 文档 "restore is the only length shrink" 实测成立，
  U2 的 `BodyRef` 不变量（句柄不可能跨过收缩）由此闭合；`@memcpy` 的前缀安全（live ≥ snapshot）同由这条保证；
  extra 是**全量**拷贝（含隐藏槽回填与 main_block 槽），与 doc 自述一致。
- **先验证再提交**：`emitPlan` 末尾的顺序是 `auditPrintedOperands`（进程内操作数审计）→
  `verifyEmittedBody`（8490-8500，**无条件**）→ `setMainBody`（8501，提交）；所以 `assertEmitOrder` 那句
  "真支配违规交给 verifier"有具体去向，不是空头支票；而调用者随后的 `assertLowered` 检查的是**已提交**的发射体
  （`setMainBody` 重指 `Air.ExtraIndex.main_block`，U2 已记过的助手）。
- **残留标签集**：`assertEmitOrder` 查 7 条（`z_yield`/`z_task`/`z_task_ty`/`z_spawn`/`z_resume`/`z_cancel`/`z_call`），
  **排除** `z_label`/`z_br`/`z_condbr`（它们是发射器的终态标签，必须留）；与 `countZPseudos` 的 5 条（路由判定用）不同是分工。
- `br.block_inst`/`repeat.loop_inst` 只查全集成員（对应 `container_fields` 两行）；`seen` 单调不清空（doc 自述 + 上述 8490 兜底）。
- **深度与宽度**：深度上限与发射器同用 `max_body_nesting`（注释写明更紧的上限会把发射器愿意铺的形状当成员缺口）；
  宽度**无界**（B8）——BFS 每轮重读 `bodies.items.len`，注释把"宽度界 = 变相的形状检查"写清了。
- **`assertChildren` 六族偏移逐条对上 Air.zig 声明**：`DbgInlineBlock{func, body_len}` ⇒ `body_len` 在 payload+1、body 在 +2；
  `Try{body_len}`；`TryPtr{ptr, body_len}`；`CondBr{then_body_len, else_body_len}`；block/loop 的 `[body_len][body]`。
- **OOM 语义**：`bodies`/`defined`/`seen` 的 `try … put` 把 OOM 传成错误（编译失败），不是 decline；
  各种 ref 越界一律 `return false`（= 回滚 ＋ 响亮拒绝）。
- `assertLowered` 读 `main_block` 槽后的两道守卫顺序是必要的（先保证 `extra_items[main_idx]` 可读，再判窗口长度），不是重复。

发现：D6 补强（处置建议具体化）、**D9 更正（撤回 U4 记录里的推论）**、D16（新增）。疑点：无新增。

记录级观察：

- `assertLowered` 对 `main_len == 0` 会 `return false`（守卫 `main_idx + 1 >= len`）；实际不可达（emit 前置 `empty-main` decline），
  保守方向正确。
- 三个自检入口的"成员唯一性"有意不查（`verifyLoweredAir` 头注释：段重放会把一个值重新列在多条路上，重复成员是常态）——
  口径写清了，不是遗漏。
- `capture` 的冗余与 U4 记的"冗余快照层"是同一处，处置时一并看（U4 观察：plain 路线那份全重余、actor 路线那份真罩 `expandDrive`/`expandSpawn`）。

### U8（2640–3164）`dropFrameKeys`、`InstTable`、`UsersIndex`/`UsersCursor`、`Survey`、`expandDrive`、`decodeDriveChain`

读法：全文逐行 ＋ 被调定义回查（`parentBody`、`locatePseudoBody`、`findUnskipped`、`setMainBody`、`condArmOf`）＋
容器集合与 D6 对照表互对 ＋ **5 个探针实测**（D17）＋ `Air.try`/`catch` 的降级形状查证（错误假设被实测推翻一次）。

已核清：

- `dropFrameKeys`：两把 key（func 与 owner_nav）都 swapRemove ✓（"layouts belong to rejected bodies" 口径）。
- `InstTable`：`unset = maxInt(u32)` ＋ `get` 越界/null 同义 ⇒ 调用者免检界；`setFresh` 的"第二claimant 响亮失败"正是 ⑥ 依赖的"成员枚举不含子孙体"
  那条性质的执行点（U6 记过）；`reset` 一次 sizing ＋ 全表 memset。
- `UsersIndex`/`UsersCursor`：`add` 对越界索引**静默丢弃**、`usersCursor` 走"每次重读活表"的游标（借用铁律的产物）；
  文档把"build 之后发射器还会 append"（越界即"无 user"）写清了。
- `Survey`：`Slot` 十变体 × `walkBody` 的容器集合**全**（block/loop、cond_br、try/try_cold、try_ptr/try_ptr_cold、
  `switch_br`/`loop_switch_br` 的 case ＋ else、dbg_inline_block）—— 与 D6 对照表里 `Survey.walkBody` 那一行一致；
  `fits` 无溢出；`mark` 首因粘滞；`isLive` 的"被取代的 Sema 槽"判据（`body_of` 不含且 < `orig_inst_count`）✓；
  drain 表在 comp 互斥下**拷出**（"只有副本在解锁后仍有效"，`ZDrainRange` 是按值拷）；`drain_body_base + i` 对应关系 ✓；
  loop ancestry 一趟填完（`assert(parent < body_id)` 由 `addBody` 的"父先分配"保证）；
  尾部 flat 自审（任何 `.z_yield` 没进表 ⇒ `mark(.audit)`）；`nest_depth` 在 `addBody` 里 +1、`walkBody` 门口判 `max_body_nesting`
  （注释自述 "the site that enforces it"）—— 与包线同一常数。
- `expandDrive`：每轮先 `verifyLoweredAir`（与 U7 的"重写后立刻体检"同口径）；`skipped` 防重试 ⇒ 终止性由"每轮消费一个伪指令"保证；
  收尾 `skipped.count() != 0 ⇒ .drive_shape`；两条路由（plain / actor）共用同一实现。
- `DriveDecode`/`decodeDriveChain`：伪指令 `Bin{t, arg}` 两个 ref 直读 extra（Sema 建、pass 不改载荷 ⇒ 安全）；
  `task_ptr_ty` 必须 pointer（否则 `return false`）；`resolveFields` ＋ `resolveLayout` **两次都要**（注释给了原因：cancel 取 state 联合的字节对齐指针需要 union 对齐）；
  `TaskHead.resolve` 失败 ⇒ false（Q1 记的三处之一）；`ctx_ty = fieldType(z_task_field_ctx)`；
  "decode 期只读（不许 append）"这条纪律写在注释里，且实现（`locatePseudoBody` 的只读递归）确实遵守。
- `expandDrive`/`expandSpawn` 的调用点：1452-1453（actor 路由）与 1475-1476（plain 路由）—— 缺口因此同源（D17）。

发现：**D17**（新增）。疑点：无新增（`decodeDriveChain` 的注释把可达集合写得比实现窄，已归入 D17 的顺手订正）。

记录级观察：

- 伪指令标签集在全档有六份不同的名单，收口时要逐一对上（横切链"六个 pseudo 全生命周期"）：
  `countZPseudos`/`firstResidueTag` 5 条（路由/残留，有意排除 `z_task`/`z_task_ty`）、`wantPseudoTag` drive 2 ＋ spawn 1、
  `assertEmitOrder` 7 条（含 `z_task`/`z_task_ty`）、另有三处（4637 / 5759 / 6904，分属 U13/U17/U19）待读。
- D17 的探针实测也把"`@spawn` 失败时用户看到的是内层 `z_call` 的名字"钉了下来（`firstResidueTag` 按指令序取第一个残留；
  `z_spawn` 包着内层 call，call 在前）。
- `Survey` 的 drain 拷贝与 `decodeStationSite` 的守卫块是 pass 里少数锁点，横切链"锁与并发"到时一并收口。
- 本单元的探针找工作花了两次试错（`const` 常量把 switch comptime 折叠、`var` 未变更被拒）—— 形状探针必须让分支值**运行期**可见，
  否则测的不是目标形状（已写进探针注释与 README）。

### U9（3165–3403）`emitDriveSequence`

读法：全文逐行 ＋ 三条跨层核对（Sema 的 panic 合成、`.resuming` 读写两侧、共享表访问的锁纪律）＋ 合成序列的发射次序推演。

已核清：

- **发射次序就是 `synthesized` 的次序**：[state 指针, load, get_union_tag, cmp_eq] → **guard block**（其 body 就是那条 cond_br）→
  `set_union_tag(.resuming)` →（非零宽时）payload store → 帧偏移推导 → result 槽 → entry load ＋ 三参 call → `cmp_eq(actor_yielded)` →
  outer block → 终局序列。⇒ "先查态、后改态"（panic 路径不碰 task）✓；guard 的 join 臂就是 block 自己（`br` 跳出块）✓；
- **guard 的官方语义对齐**：`want_safety = optimizeMode ∈ {Debug, ReleaseSafe}`；坏臂 = `safetyPanic` 调用 ＋ `unreach`
  （注释给了理由：裸 `.unreach` 在 LLVM 层只有 `unreachable`，`call panic; unreachable` 才留）——这正是 Sema `analyzeUnreachable` 的形状；
  `@setRuntimeSafety` 的函数级细分未支持（注释已声明，偏保守）；`backendSupportsFeature(.panic_fn)` 或 builtin 缺失时降级为裸 `.unreach`（不留死能力）✓；
  `funcSetHasErrorTrace(owner, true)` 与 Sema 的同类合成一致（Sema:8921/27934 同一步），`ensureFuncBodyAnalysisQueued(panic_fn)` 保证体已排队 ✓。
- **ABI 三方一致**：`call(entry, task, frame, result)` 与 U5 核过的隐藏三参数次序逐位一致；`Air.Call{args_len=3}` ＋ 3 个 extra ref ✓。
- **`.resuming` 读写两侧对称**：写 = 3283-3293（tag ＋ 按 `z_state_resuming` 取 payload 槽）；读 = 6314-6339（yield 点物化）与 8399（帧播种）
  ⇒ 同一 variant 常量贯穿三处，而变体号本身由 `TaskHead.resolve` 的 `variantMatches`（:247）钉住 ✓；写入前必过 guard ⇒ 不会在错态上写 ✓。
- **帧偏移推导**：`alignForward(S, A) = ((S-1) | (A-1)) + 1`（or 形；`A ≥ 1` ⇒ 无下溢；task 类型至少有 state 字段 ⇒ `S-1` 无下溢）；
  S 取 `task_ty.abiSizeSema`（拿的是 task 类型的 size，不是帧的）✓；"只存对齐、偏移两侧各算"的理由写在注释里（读回偏移会留两份布局定义；按帧类型重算不可能，
  因为 task 类型按签名共享而帧不共享）✓。
- **`setPayload`** 只接受载荷型容器 tag（block/loop/dbg_inline_block/cond_br/try）⇒ guard block 用 `.block` 合法 ✓；
  `appendCondBr` 写全 `Air.CondBr` 三字段（含 `branch_hints = .{}`）⇒ 与 Air.zig 声明（两长 ＋ 一个 hints word）一致，
  pass 自己的解码器用 `extraData` 自动含第三字 ✓；**重写**既有 cond_br 时 hints 被保留（`writeBodyAt` 3624/3639）✓。
- `emitTerminalSequence` 的两个调用点正是它文档说的两条终局路（drive 3393 / spawn 首驱 4226）；
  `with_canceling` 语义与两路差异（spawn 首驱看不到 canceling）一致 ✓。

发现：**D18**（新增）。疑点：无新增。

记录级观察：

- **合成的 cond_br 恒不带 branch hint**（`appendCondBr` 的 `branch_hints = .{}`）：guard 的坏臂本该是 `.cold`
  （Sema 对等价的 `if (!c) unreachable;` 会先置 `sema.branch_hint = .cold`），plan 的再入臂同理。只影响布局/优化，不影响语义；
  而重写路径已保留原 hints ⇒ 只有"新造"的这几处是 `.none`。
- `emitDriveSequence` 的第二个 `catch return null`（`task_ty.abiSizeSema`，3324）发生在**已 append 若干指令之后**：
  这些被丢弃的合成指令留在 AIR 里（不是任何 body 的成员）。actor 路由有快照 ⇒ 回滚回收；plain 路由不回滚，
  但任何 skip 都会以残留伪指令收尾 ⇒ 编译必然失败 ⇒ 只存在于失败编译里（与 D16 同族，只是资源是 AIR 槽不是堆），
  且这些槽都是形状完整的指令，不会制造 `isLive` 注释里那种“陈旧 Data”危险。
- `owner_nav` 是**共享回退键**（8506 也按它注册 ⇒ 同容器多个 z_fn 互覆；lookup 是 instance → owner_nav 两级）：
  设计上 miss ⇒ decline，`review-report:711` 已把三级回退核过；这里只记"共享"这一性质供锁与并发链收口参考。
- `synthesized` 的所有权在函数头注释里写明（"exp ownership transfers, never deinit"）⇒ 拼接由调用者完成（U10/U11 收口）。
- 帧内三个类型 ref（`bytes_ptr`/`state_ptr`/`result_ptr`）与 spawn 一侧重复构造：都只是 interning 出来的类型 ref，不 append、不占指令位，故不记重复码。

### U10（3403–3784）resume/cancel 展开

读法：全文逐行 ＋ 四条跨层核对（Sema 的载荷构造、Air.zig 的伪指令声明、`Survey` 的深度约定、walker 的载荷访问）＋ 插入/回写路径的借用次序推演。

已核清：

- **载荷三方一致**：Air.zig 文档（`ty_pl` ＋ `Bin`，lhs = task、rhs = arg，结果 void）↔ Sema `zirZResumeCancel`（`.lhs = t`、`.rhs = coerce(resume_ty, arg)`、`ty = void`）
  ↔ `decodeDriveChain` 的两个原始字（`[payload]`/`[payload+1]`）✓。分工也清楚：Sema 管**类型同一性**（`typeOf(t) != info.task_ptr_ty` 严格相等则报 `expected '*@Task()'`）
  与 `ResumeArg` 强制转换，pass 只查指针 tag ✓（注释"Sema already coerced arg to ResumeArg"成立）。
- **搜索与定位同形**：`findUnskippedRec`/`locatePseudoRec` 的容器集合（`cond_br` 双臂 ＋ `singleBodyWindow` 单体容器）与深度递增逐行同形，
  两侧同用 `max_body_nesting`；且与 `Survey` 的深度约定**逐位对齐**（`Survey.run` 主体 = 0、`addBody` 里 `nest_depth + 1`、`walkBody` 门口 `> max_body_nesting` ⇒ `.nest_depth`）
  ⇒ 不存在差一，`findUnskippedRec` 注释里"the search has to reach at least as deep"精确成立（开关臂缺口见 D17）。
- **插入语义**：`spliceAtLoc`（3651）在 `location.pos` **之后**插入，调用者随后 `clobberPseudo` 把伪指令**原地**改成 `.dbg_empty_stmt`/`.no_op` ⇒
  净效果 = "伪指令槽留为空操作 ＋ 合成序列紧随其后"✓；该 tag/data 组合由 `code_cited_window_tags` 的 `dbg_empty_stmt → no_op` 行与数据锁步门钉住（Sema 的 `addNoOp` 同形）；
  驱动伪指令结果类型为 void ⇒ 无值使用者 ⇒ 原地换 tag 不破坏任何使用点 ✓。
- **`PseudoLoc` 是位置句柄**：解码期算出，合成只 append 指令与 extra、**不动 owner body 的成员**（新容器自带 body）⇒ `pos` 到 `spliceAtLoc` 仍精确 ✓；
  多伪指令同体时由每轮 `decodeDriveChain` 重算位置 ✓（`skipped` 保证失败者不被重选）✓。
- **`writeBodyAt`**：cond 路径整臂替换 ＋ **hints 保留** ＋ 头部字数取自 `@typeInfo(Air.CondBr).fields.len` ✓（预留后才借 `other_arm`，注释写明了理由）；
  `.body` 路径分流到 `setMainBody`/`writeOwnBody`；`writeOwnBody` 对 `dbg_inline_block` 保留 `func` ✓；`.block` 与 `.loop` 共享 `Air.Block{body_len}` ⇒ 写侧只写 `Air.Block` 对两者都合法 ✓。
- **`singleBodyWindow`**：覆盖 `.block`/`.loop`/`.dbg_inline_block`，4 个调用点（955 `verifyBody`、3463 搜索、3516 定位、3562 `ownBodyOf`）✓。
- **cancel 形状逐条推演**：外层 `if (is_canceling) 跳出 else {…}`；else 内读 state、`is_terminal = (done || canceled)`、
  `gate = if (is_terminal) 跳出 else { canceling = true; <drive> }`；两臂都 `br` 到各自的 block，gate block 之后那条 `outer_else_br` 离开外层臂 ✓——
  与端点门注释逐句对上：**终态不动**（不置位、不驱动）、挂起态置位并驱动、瞬态落到 drive guard 报误用 ✓；置位在 drive 之前（ActorRet 才看得到）✓；
  两个新 block 都走"占位 payload 0 → 全部合成成功后才 `setPayload`"⇒ 失败路径不留形状不完整的容器 ✓。
- **失败路径**：decode/inner 失败 ⇒ `skipped.put` ＋ 收尾 `declineMark(.drive_shape)` ⇒ 残留 ⇒ 响亮拒绝；伪指令不 clobber ⇒ 不静默丢能力 ✓。
- **walker 侧一致**：`visit`/`extra` 把 `z_resume`/`z_cancel` 归入"ty_pl ＋ Bin extra"组 ⇒ 载荷里的两个 ref 都被走 ✓（正面对照 D15 的 `.z_spawn` 只走前 3 槽）。

发现：**D19、D20**（新增）。疑点：无新增。

记录级观察：

- `setMainBody`（4549）/`writeOwnBody`/`writeBodyAt` 的 reserve-then-copy 语义只在**输入不是 AIR 借出切片**时成立：
  今天三个调用者（3605/4249/8501）传的都是本地 `ArrayList` ⇒ 安全 ✓；其中只有 `writeBodyAt` 的 cond 路径把这条要求写进了注释，另两处没有 —— 收口时值得写明。
- `writeBodyAt` 的 `.body` 分流里，`owner == null`（主体）与 `owner != null`（单体容器）走两个写手，而读侧 `ownerBodyOf` 是同一个分流 ⇒ 读写对称 ✓。
- `expandCancelOne` 在 `store_true`/前缀三件套已 append 后仍可能 `return false`（`emitDriveSequence` 返回 null）⇒ 丢弃的合成指令留在失败编译里（与 U9 的同名观察合流）。
- 全档的**原地 tag 改写**共四处（`setTag` 7575、`clobberPseudo` 3668、`expandSpawnOne` 4253/4255），后三处都同时改 data（`no_op`/`ty_op`）✓——
  "改 tag 必改 data"这条纪律 3/3 成立（`dbg_empty_stmt` 的 data 是 `no_op`，由 `code_cited_window_tags` 行 ＋ 数据锁步门钉住）；
  但只有一处走 `setTag`，而它不管 data ⇒ 配对规则没有单一出口，可考虑一个成对的改写助手。
- cond 臂的偏移算法有两份：`condArmOf`（3529）与 `writeBodyAt` 内部的 `cond_extra.end (+then_len)` 直接计算
  —— 与 D6 族的"容器布局重复解码"同源，处置时可一并看。

### U11（3785–3818）`expandSpawn` 入口与 `spawnSkip`

读法：全文逐行 ＋ 与 `expandDrive` 逐行同形对照 ＋ 调用点回查（1450-1478）＋ 一次实测（D21）。

已核清：

- `expandSpawn` 与 `expandDrive` 同形：每轮 `verifyLoweredAir` → 搜一个未跳过的伪指令 → 失败入 `skipped` → 收尾
  `declineMark(.spawn_shape)`（drive 侧是 `.drive_shape`）；搜索用 `findUnskipped(sema, .spawn, …)`（只找 `z_spawn`）✓。
  两个循环是全档**唯一**的两处 `while (true)`（3070/3790）✓。
- **调用点与顺序无关性**（1450-1478）：actor 路由在快照内依次 `expandDrive`→`expandSpawn`→`lowerBody`；plain 路由无快照。
  调用点注释的两条声明逐句与实现对上——① 顺序无关：drive 只碰 `z_resume`/`z_cancel` 且从 task 头取 actor 地址，
  spawn 只改自己的伪指令（`z_spawn`→`wrap_errunion_payload`、内层 `z_call`→`dbg no-op`，4253-4256）；
  ② 终止性：每轮必消费一个伪指令（成功→tag 没了，失败→进 `skipped`）⇒ 单调递减、无需上限。
- `spawnSkip`：全档 35 处调用点**全部**是 `return spawnSkip("…")` 形态（grep 排除定义行后零例外）✓，
  且全部落在 `expandSpawnOne`（3829-4107）✓ ⇒ 它是该展开器的私有助手。
  实参是 comptime 格式 ⇒ ReleaseFast 下 `logEnabled(.debug, …)` 为假（`default_level = .info`），整条调用与理由串在编译期消失 ✓；
  本工具的 stage3 恒 Debug ⇒ 日志活着 ✓。

发现：**D21**（新增）。疑点：无新增。

记录级观察：

- 两个循环各 7 行、逻辑同形（连注释都自认 "The same tripwire the drive loop runs"），差异只有标记形状与分派函数
  ⇒ 提一个 `expandLoop(kind, reason, expander)` 可省一份；但两者各自只有 7 行、理由/分派不同，保持现状也可接受（不记发现）。
- `expandSpawn` 的 doc 在函数体上方三行（3781-3784）：分工（alloc 裁决 ＋ 头初始化 ＋ 首调 ＋ 状态分支）与"每步不合就跳过、残留交给 codegen"
  的口径 ✓；doc 开头写 "in plain fns"，而 actor 路由（1453）也调它——同族的 1468 注释已把分工写明（"an actor body with the same pseudos is claimed above"）⇒ 只算措辞，不记发现。

### U12（3819–4262）`expandSpawnOne`

读法：全文逐行（三段）＋ 载荷三方对照（Sema 的 `Air.ZSpawn` 构造 / Air.zig 声明 / walker 四槽）＋ 隐藏三参数 ABI 的上游对照
（AstGen 注释、Sema 的 undef 占位、本函数的回填）＋ 一次实测（D22）。

已核清：

- **载荷三方一致（六字段 ＋ 尾随）**：Sema 写 `Air.ZSpawn{allocator, call, alloc, ctx_value, init_fn, init_args_len}` ＋ 尾随 init 实参（8205-8218）；
  本函数按 `+1 zcall / +2 alloc / +3 ctx / +4 init_fn / +5 init_args_len / +6.. args` 解码 ✓；`+0 allocator` 故意不读 ✓。
- **隐藏三参数 ABI 三方一致**：AstGen（4442-4450）"actor ABI: task/frame/result"、最后一个是 `?*anyopaque`、其余 `*anyopaque` ✓；
  Sema 写 `undef` 占位（注释"the pass backfills" ✓）；本函数回填 `arg_ref_count-2 = task`、`-1 = frame`、`+arg_ref_count = result` ✓✓
  ⇒ **D11 的 ABI 结论得到正面证据**（`compChildCall` 的 2/3 号形参名字反了：第二是帧、第三才是结果）。
- **Plan-B 分配助手**：Sema 建 `spawn_alloc(alloc, 0, 1)`（len=0、align=1 占位）＋ 本函数回填 `alloc_call_payload + 2 = total`、`+3 = alloc_align`
  ⇒ 助手形参顺序 (allocator, len, align) 与回填位置对上 ✓；`align=1` 而非 0 的理由 Sema 写明了（`Alignment.fromByteUnits` 对 0 断言）✓。
- **同一 body / 次序校验**：四次 `locatePseudoBody` ＋ owner/arm 相等 ＋ `alloc < inner < zcall < pseudo` ✓，
  与 Sema 的臂结构（ok arm 里 `sa_mem`(alloc unwrap) → inner call → z_call → z_spawn）逐位对上 ✓。
- **拼接点**：`task_init_pos = max(alloc_pos, 同 body 用户实参位置)`、`param_pos = inner 位置`，且必须 `task_init_pos < param_pos` ✓；
  注释给了理由（slice 实参在调用前才 materialize `array_to_slice`，锚在 alloc 上会把 store 放到它读的指令之前；跨 body 的实参由外层支配 ⇒ 不约束）✓。
  ctx-init 实参天然在 fork 之前（Sema 在 `block` 里解析）⇒ 落外层 body、支配 ok arm ⇒ 不参与计算也安全 ✓；
  任何失配都会被 `verifyEmittedBody` 的支配检查拦成响亮 decline ✓。
- **序言内容与覆盖断言**：取消位=0、state=`.spawning`、entry=bitcast(callee)、alloc_align/alloc_size（两个 u32 头字段）、ctx（store 默认值 **或** call `init`）、pc=0、每个参数槽 store ✓；
  随后两次 `assertPrologueSeeded`：头字段清单 = 可选 ctx（仅当 `ctx_size>0 && init_fn==.none`）＋ `z_task_seeded_head_fields`；帧 = `param_count` ✓（与 U1/U2 口径一致）。
  ctx 用 `init` 建成时该字段不在清单里，理由写在注释里（覆盖检查只读 store，而这条是用调用建的）✓。
- **结果槽**：void ⇒ 类型化 null（注释给了理由：未类型化 `.null_value` 直接进 call 实参会让 LLVM `lowerValue` 炸）✓；
  非 void ⇒ `&state.done` → bitcast `*anyopaque` → `wrap_optional` ✓（与 actor 侧从 `state.done` 写回同一槽）。
- **入口字段**：`bitcast(entry_ty, inner call 的 callee 操作数)` —— 把 actor 地址擦除进 task 头，drive 侧再从那里读（U9 已核）✓；间接 callee 也能这样 bitcast（本设计不依赖 `.func`）✓。
- **`[*]u8` 与 `ptr_add`**：注释里"`*u8`（`.one`）会发双索引 GEP（当成指向数组）"有上游代码为证——`codegen/llvm.zig` 的 `airPtrAdd`：`.one` → `{0, offset}`，`.c/.many` → `{offset}` ✓。
- **EXP-B 与收尾改写**：`cmp_eq(inner 结果, ActorRet.yielded)` ＋ outer block ＋ `emitTerminalSequence(with_canceling = false)` ✓（与 TerminalSeq 文档一致：首驱看不到 canceling）；
  `z_call → dbg_empty_stmt/no_op`、`z_spawn → wrap_errunion_payload(ty = spawn EU, operand = task)` ✓——注释"OOM 错误路在 Sema"与 Sema 的 join（err arm 自己 wrap）一致 ⇒ spawn 值恒为 ok ✓。

发现：**D22**（新增）。疑点：无新增。

记录级观察：

- 四次 `locatePseudoBody` ＋ 每个实参一次 ⇒ 单次展开 O((4+args)×body) 的线性陈列扫描；与普查"spawn 密集形状前端主导"一致，记为形状。
- 隐藏参数槽的 AIR 类型是 `*anyopaque`（AstGen 的声明），而回填的是 `*Task`/`*anyopaque`/`?*anyopaque` ⇒ slot 0 的类型与形参声明不同；
  能成立的前提是 LLVM 层指针统一为不透明 `ptr` 且 AIR 侧不查实参类型 —— 记下这条隐含前提。
- `init` 调用的实参个数没有与 `init_fn` 的形参做交叉校验（Sema 的 `init_args = alloc(info.init_param_tys.len)` 保证 ✓）；
  对比内层 call 有 `arg_count < z_hidden_param_count` 这类显式形状检查 ⇒ 防御不对称（低价值，可补一条）。
- `init_fn_ref == .none and init_args_len != 0` 只查了一个方向：`init_fn` 存在但实参个数为 0 是合法的（只有接收者）✓；反过来由 Sema 保证 ✓。
- `frame_ptr_idx`/`frame_typed_idx` 的 anyopaque 往返（擦除再取回）与 U9 drive 侧的取回对称；`entry_val_idx` 的 bitcast 与 drive 侧的 load 对称。

### U13（4261–4558）Part 18 `LowerWriter` ＋ 发射助手

读法：全文逐行（296 行）＋ 三处**跨层布局对照**（`Air.Call` 的单字头、`Air.SwitchBr` 的 hint 袋与 case 尾随、`Air.Block`/`Air.CondBr` 的尾随），
对照对象是 `Air.zig` 的声明、两处**规范写侧**（Sema 14408 的 switch 写侧、Sema 7838/8178 的 call 写侧）与两处**读侧**（`unwrapSwitch`/`getHintInner`、`iterateCases`），
另做了一次调用点普查（45 个 `.appendInstIndex` ＋ `.append(` 接收者全量清单）。

已核清：

- **`switch_br` 载荷账三方一致**：`hint_bags = (n + 1 + 9) / 10`、`case_words = Case.fields.len + items_len + ranges_len*2 + body_len = 5`、
  `payload_words = SwitchBr.fields.len + hint_bags + n*case_words + 1`（尾随 else）✓，与写侧 `divCeil(cases_len + 1, 10)` ＋“头 → 袋 → case → else”的顺序逐位对上 ✓；
  读侧 `getHintInner` 是 3 位/袋、10 袋/字、索引域 `0..=cases_len`（`getElseHint` 用 `cases_len`）⇒ 袋数公式的 `+1` 就是 else 提示 ✓；
  `iterateCases` 的 [Case, items, ranges, body] 顺序与 `appendZSwitchBr` 的追加顺序逐字对应 ✓。
- 那条 `assertAlways(len == first_word + payload_words, "switch payload got a gap")` 是本档少见的**空隙**自检（注释给了理由：载荷按连续字读，中间留空比错值更糟；既有门只看容量与尾部边界）✓。
- **`case_jumps` 先建数组再写载荷**：理由是避免在载荷中途增长 `air_extra`（插进去的 z_br 载荷会落在 case 中段）；带 `defer free` ✓。
- **`Air.Call` 单字头**：`Air.Call = struct { args_len: u32 }`（Air.zig）⇒ `addExtra(Air.Call{…})` 之后紧接尾随实参的布局与 `appendCall` 的写法一致 ✓；
  与 Sema 的两处 `Air.Call{ .args_len = … }` ＋尾随写法同形 ✓（`z_call` 那头是 `args_len + z_hidden_param_count + bound_args`，D11 的语境）。
- **`appendCondBr` / `setMainBody` / `appendZLabel` / `appendZBr` / `appendZCondBr`**：头＋尾随的布局与 `Air.zig` 声明一致 ✓；
  `branch_hints = .{}`（合成 cond_br 全 `.none`）与 U9 记录同一处 ✓；`setMainBody` 是 `Air.ExtraIndex.main_block` 槽的**唯一**写点（4554；唯一读点 = `assertLowered` 的 `main_idx` 2452）✓。
- **45 个入口的 tag/union 配对**逐条读过（`ty_pl`/`ty_op`/`pl_op`/`bin_op`/`br`/`un_op`/`ty`/`no_op`）✓；其功能正确性另有全线证据：每条 actor 都走终局序列（cmp_*/bool_*/sub/ret）、
  每个 plan 都走 z_label/z_br/z_condbr、提升用例覆盖 alloc/field_ptr/store/load ✓。
- **`appendZSwitchBr` 的越界注释成立**：pc 的写点只有两处（entry 写 0、恢复写站点后一位），与 U3 的 `emitEntryDispatch` 构造（`dispatch_ids = [0] ++ cont_labels`，case 值域 `0..=cont_labels.len`）互证 ✓。
- **`caseExtraItems`** 用 `inline for` 逐字段加宽（理由：`Case` 无保证内存布局）✓；今天三字段都是 u32 ⇒ 同值 ✓。

发现：**D23、D24**（新增）。疑点：无新增。

记录级观察：

- 多处双空行（4277/4280 之间、4413 前、4430 前）疑似删函数残留，纯风格，不记发现。
- `hint_bags` 袋里放的是 3 位 `BranchHint`（不是覆盖度），全零 = 全 `.none` ✓；注释“The pass emits no branch hints”与 U9 记录一致。
- `appendCall` 的注释把“不重新推导”的理由写清了（Sema 已解析 callee、已强转实参，第一个调用者是 ctx 的 `init`）✓；隐式前提：实参个数与 `init_fn` 形参个数一致（U12 观察已记）。
- `setMainBody` 的 `addExtra` 先增长再 `appendSliceAssumeCapacity(body)` ⇒ 只在 `body` 不是 `air_extra` 借出切片时成立（U10 已记的同一口径；今天唯一调用者传本地 `ArrayList`）✓。

### U14（4558–4923）Part 19 前言：`FlatPlan`、标签集与 `comptime` 审计、`SpillPlan`、`OrderWalk`、`countReads`、`noteAllocStore`

读法：全文逐行 ＋ 结构性核查（标签集与 `Air.Inst.Tag` 枚举的审计关系、`OrderWalk` 的下降集合 vs `container_tags`、`record` 两张表的语义 vs `InstTable` 契约）
＋ 消费点普查（`registerValue`/`emitsNothing`/`readsNothing`/`kept_void_tags`/`countReads`/`isBodyMember`/`noteAllocStore`/`unreported_ref` 全量 grep）＋ 一次自我纠错（先把 `FlatPlan.unreported_ref` 疑为死字段，全量 grep 后否定）。

已核清：

- **`FlatPlan` 七张表 ＋ 两个标量**的语义与不变量：body 0 = pc 基址 = label 0；`cont_label` 一经发出不再移动；`site_rank` = 稠密位次、pc 存 rank+1；`pc_ty` 窄化；
  `after_label` = 容器后一位（break 与落穿共用）；`loop_body_of` 供 `repeat`；`try_lowered` 供 flag/payload 对；`label_count` "稠密于 [0, label_count)" ✓。
  与 U3 的 `emitEntryDispatch`（`dispatch_ids = [0] ++ cont_labels`）与 U9/U10 的驱动侧互证 ✓。
- **标签集与 `comptime` 审计**：`tag_count = 222` 与 walk-lockstep 门的 `tags=222` 一致 ✓；审计把四类错误变成编译错误
  （集合重复 / 子集漏项 / 两集相交 / `Air.Inst.Tag` 增员未归位）✓；`container_tags`（10 个）与 `OrderWalk.walk` 的下降臂逐条对上，
  且 `else` 臂留了“未来新容器”的响亮 decline ✓；`non_register_tags`（24 个）与 `registerValue`/`readsNothing`/`emitsNothing`/`kept_void_tags` 的消费点核对 ✓。
- **`SpillPlan`** 五字段（defs/ty_of/slot_of/users ＋ 判据 doc：数据流而非形状）✓；`users` 由 `buildUsersIndex` 用 `unreported_ref` 拒收“走的边不全”的指令 ✓
  （其 doc 明说这条检查“不可达但保留”："keeping it is what keeps it that way"）。
- **`OrderWalk`**：`record` 的两次 `set` 与 `order.append` 的次序（pos = append 前的长度）✓；`seg_of` 语义（严格在其前的站点数 ⇒ 站点自身属于它结束的那一段，5381 的 doc 再确认）✓；
  两张表稠密于“walks 开始时的指令范围”、后追加的指令 `get` 得 null（= `InstTable` 的越界语义）✓；`walk` 对 try 的处理（记录 flag/payload 对、再走 `try_body`，try 自身不记录）✓；
  `z_yield`/`z_call` 同时进 `order` 与 `stations` ✓。
- **`countReads`**：唯一调用者 7696（站点投递规则）✓；按“命名该 def 的指令数”计（不是操作数出现次数）✓；三态返回（!ok ⇒ `markWalkUnsupported` 响亮；
  !found 但载荷持有 ⇒ `reportMissedRef` 响亮；否则跳过）✓ —— 正是 U6 记的“差分伙伴”在计数路径上的兑现 ✓。
- **`noteAllocStore`** 五个调用点（station-param/block-value/ret-deliver ×2/spill-def）✓；只看 `rhs` 是 `alloc` 的 store 且只打日志 ✓。

发现：**D25**（新增）。疑点：无新增。

记录级观察：

- `childBodyId`/`childBodyIdAux` 是 `survey.bodies` 的线性扫描（每容器 O(B)）；`Emitter` 又有一份自己的 `childBodyIdAux`（6185）⇒ 同一查找写了两遍、两处都是线性
  ⇒ O(容器×body) 形状；E1 读数（四形状前端主导）说明它不是热点，记为形状。
- `record` 用 `set`（后写胜）而非 `setFresh`（重用即响亮）；重复访问由 `assertEmitOrder` 的全局 `seen` 兜住（U7 已核），故不算缺口。
- `isBodyMember`（O(全体成员)）唯一调用者是 `no_segment` 规则里的 `log.debug` 实参 ⇒ ReleaseFast 下整条调用编译期消失（`logEnabled(.debug)` 为假）；
  这条日志本身是普查仪器（同一规则只打一次，注释写明理由），与 D19 的“驱动层零日志”不矛盾（那是另一子系统）。
- `tagIn` 是 comptime 展开的线性链（最长 24 次比较），每个热循环里对每条指令都要问一次；四条形状的 E1 读数说明它可以接受。
- `non_register_tags` 不含 `z_label`/`z_br`/`z_condbr`（z_lower 自造、plan 建立时不存在的三类）⇒ 分类表对“自造终止子”留白；
  今天唯一消费者（5210 收集 spill def）在它们出现前跑完 ⇒ 无影响。
- `unreported_ref` 全量 grep：填充 7499、消费 2501/2627/2629/2634（`assertEmitOrder`）、5163（`buildUsersIndex`）、5205（`spillAnalyze`）、7347（`verifyEmittedBody`）
  ⇒ 字段 doc 的“两族 verify”说法成立。我一度疑其为死字段，全量 grep 后否定（口径记录：`head -8` 的截断差点造成误报）。
- 失败编译里的孤儿指令又多一族：`lowerTries` 追加的 flag/payload 对不属于任何 body
  （`isBodyMember` 的 doc 正是为此写的 "a stand-in is appended to the AIR but belongs to no body"）⇒ 与 U9/U10/U12 记的“丢弃的合成指令只存在于失败编译”合流。
- 单元边界 4923 落在 `lowerTries` 的 doc comment 与函数头之间（行政切分，函数实读在 U15）。

### U15（4924–5189）`lowerTries`、`LivenessSubject`、`parentBody`、`commonLoopBody`、`subjectRedefinedBefore`、`useIsLoopCarried`、`stationRunsAfterUse`、`buildUsersIndex`

读法：全文逐行 ＋ 跨单元语义核对（把 `useIsLoopCarried` 的两个半边与 `spillAnalyze`/`allocStaysOnStack`/`pseudoReadsStayInRun`/emitter 四个调用点合起来推演，含四组构造反例）
＋ 历史核查（`use_segs` 用 `git log -S` 追到消费者被删的那笔）＋ walker 契约核对（`.replace` 是否自报 `found`）。

已核清：

- **`lowerTries`**：先收集再改写（"No appends while a body slice is borrowed" ✓）；每个 try 的 `data`/`operand`/`result_ty` 都在本 try 的视图里各读一次（`use_after_growth` ✓，视图按值取 ✓）；
  `try_ptr(_cold)` 走 `is_non_err_ptr`/`unwrap_errunion_payload_ptr`（理由：plain tag 会把指针类型交给 codegen 而被拒 ✓）；flag/payload 对记进 `plan.try_lowered` ✓；
  第二段把消费者重指到 payload（`!ok` ⇒ `markWalkUnsupported` 响亮；`!found` 且载荷持有 ⇒ `reportMissedRef` 响亮 ✓ = 与 `countReads` 同款三态 ✓）。
- **`LivenessSubject`**：两变体同载荷、靠 tag 区分“值（单一定义）”与“局部（每次 store 都是一次重新建立）”✓ 与 doc 逐句对上 ✓。
- **`parentBody`**：`survey.body_of.get(owner)` ✓；入口 body 与 drain body 无 owner ⇒ null ✓（drain 由取消机制进入，注释写明 ✓）；全档只此一份（2922 的调用是同一个自由函数 ✓）。
- **`commonLoopBody`**：两条预计算链的锁步上移（深度大者先上；等深不同节点 ⇒ 必互不为祖先 ⇒ 随意上移 ✓ 终止性有界 ✓）；
  与“逐对爬 owner 链”等价，注释自认动机是 per-query 的 O(链长) 被 per-pair 调用放大 ✓（与普查结论一致）。
- **`subjectRedefinedBefore`**：`.value` 半边 = `body_of(def) == body_id && pos_of(def) < use_pos`（成员性 ＋ 位置比较，“`setFresh` 让成员性可以这样拼写” ✓）；
  `.local` 半边扫本 body 成员找 `store/store_safe` 且目的操作数正是该 alloc ✓；“子 body 的写不算”与 `surveyBodyMembers` 只读本 body 成员的性质一致 ✓（并引 `tests/loop-carried-local.zig` 第二形状 ✓）；
  只认同址 store ⇒ 经字段指针/`memset` 的写不算 ⇒ 保守方向 = 保留槽 ✓。
- **`useIsLoopCarried`/`stationRunsAfterUse`**：次序（先廉价半边）、“站点在 use 之后且共享 loop body”⇒ 若 subject 在本 body 内、use 之前被重新建立 ⇒ 不算 loop-carried（每轮重算 ⇒ 不必跨挂起 ✓）✓；
  `stationRunsAfterUse` 的两个调用点 = `useIsLoopCarried`（5112）与 5514（另一处保守侧 ✓）；`useIsLoopCarried` 的四个调用点 = 5221/5357/5417/8285 ✓。
- **`buildUsersIndex`**：一次遍历建索引 ✓；`seg_of.contains` 过滤掉“不属于任何 body”的指令 ✓；`unreported_ref` 命中 ⇒ 响亮 decline（doc 自认不可达但保留："keeping it is what keeps it that way" ✓）；
  `!ok` ⇒ 日志 ＋ `markWalkUnsupported` ✓；同指令内重复操作数去重（理由：布局侧按 user 发一次 load，不按 mention ⇒ 重复边会变成重复 load/重复计数 ✓）✓。
- 越界/未填一律按“不存在”（`InstTable` 契约）与两张表的稠密范围一致 ✓。

发现：**D26、D27**（新增）。疑点：无新增。

记录级观察：

- **`useIsLoopCarried` 的语义推演（四组）**：(1) def 在 loop 外、use 在 loop body 且 station 在其后 ⇒ 线性段相等而 loop 半边为真 ⇒ 留槽 ✓（第二个迭代的 use 跨过第一个迭代的 station ✓）；
  (2) def 与 use 同 body 且 def 在前、station 在 use 后同 loop ⇒ loop 半边被重定义屏障否掉 ⇒ 不留槽 ✓（每轮重算 ✓）；
  (3) def 在 station 之后、use 在其前（同 body）⇒ 对 `.value` **不可能**（use 的操作数必须支配 use ⇒ 同 body 内不允许“先用后定”）⇒ 不构成缺口，对 `.local` 由 `.different_segment` 兜住；
  (4) `while { l = 1; use(l); station; }` ⇒ 屏障成立 ⇒ 不留槽 ✓（每轮写先于读 ✓）。
  结论：两半边 ＋ 段比较对合法 AIR 是全覆盖的，误判方向都是“多留槽/多帧字节”✓。
- `spillAnalyze` 的早退（`station_count == 0`）在**建索引之后**，注释给了理由（后面的布局/挂站 pass 也要这份索引与它的 walk 检查）✓。
- `buildUsersIndex` 的去重是 O(k²)（k = 操作数个数，很小）✓；`spillAnalyze` 的类型白名单显式列 `.error_union` 并引 "Spec 1.1" 作依据（已入 D23 家族）。
- `allocStaysOnStack` 的 `AllocDemote` 七变体与 `fired`/`first` 记账（首个原因对外、其余只进日志）是普查仪器口径：本单元只为语义把它的调用形状顺读，逐行归 U16。
- `lowerTries` 追加的 flag/payload 不属于任何 body（`isBodyMember` 的 doc 正是为此写的），与 U9/U10/U12 记的“丢弃的合成指令只存在于失败编译”同族。

### U16（5190–5450）`spillAnalyze`、`allocStaysOnStack`（含 `AllocDemote`）、`pseudoReadsStayInRun`、`brNamesContainer(Live)` ＋ 单测

读法：全文逐行 ＋ 跨函数契约核对（`buildUsersIndex` 的标记门 ↔ 两处 `dataHoldsRef` 自检的可达性；`scanUnreportedRefs` 的标记时点 ↔ 7499 的 append 前后次序；walker 的 `visitStationArgs` 到底看什么）
＋ 两处“负结果”核实（bit31 极性、`carried: kind=` 取值面）。

已核清：

- **`spillAnalyze`**：`station_count` 早退在建索引之后（理由在注释 ✓）；对每个 register-value 定义枚举其 user（`usersCursor` ✓），线性段比较 ＋ loop-carried 兜底（U15 的四组推演 ✓）；
  `noreturn`/`void`/类型白名单三道闸（白名单含 `.error_union`，依据写字在旁 ✓）；`ty_of` 与 `defs` 同进同退（消费者按 `ty_of` 取类型 ✓）；OOM 直接上抛（调用者整函数 decline ✓）。
- **`AllocDemote`/`allocStaysOnStack`**：七变体语义与覆盖（`no_segment`/`station_arg`/`visitor`/`missed_ref`/`different_segment`/`loop_carried`/`use_shape`）✓；
  `fired`＋`first` 的不变量（每个 `insert` 都带 `if (first == null) first = …` ⇒ `fired` 空 ⟺ `first` 空 ✓）；“第一个原因对外、其余只进日志”与普查口径一致 ✓；
  `site_of` 站点实参预检（`.station_arg` 短路，比扫描更早给出标签 ✓，`toIndexAllowNone` 天然跳过 comptime 载荷 ✓）；
  `walk` 失败在“已有决定”后 `break :scan`（注释写明：不能再把降级翻成编译错误 ✓）；`user_seg` 缺项时只在该原因“决定对外标签”时打日志（普查计数不被重复行污染 ✓）；
  `reportMissedRef` 用 `log.err` 的理由写明（ReleaseSmall 下 `warn` 会被丢 ✓）；`demote` 出参在每个 false 出口都被写 ✓。
- **`pseudoReadsStayInRun`**：`run_seg = seg_of(pseudo) + 1` 与“伪指令记在它结束的那个段”一致 ✓；判定 = 每个读都在同一 run（段相等）且不 loop-carried ✓；
  `!ok` ⇒ false（此处没有“已完成决定”，与 `allocStaysOnStack` 的有意吃错不同 ✓）；doc 说明两类带结果的伪指令都走它 ✓；`carried: kind=pseudo` 与另两处 `kind=container`（5515）/`kind=spill`（8286）是三值判别器 ✓。
- **`brNamesContainer(Live)` ＋ 单测**：只认 `.br`；目标（投递 = 写槽）与操作数（读值）两条 ✓；`data.br` 访问在 tag 检查之后 ✓；
  测试五例（目标/操作数/无关分支/comptime 载荷/非 `br`）✓ = 真阳性对照；拆出纯函数作单测锚点（注释写明 ✓）。
- **次序事实**：`scanUnreportedRefs`（7499）在任何 append 之前（7508 有明写的 scope gate）；`lowerTries`（7795）→ `spillAnalyze`（7823）→ `allocStaysOnStack`（7908）→ `pseudoReadsStayInRun`（7945/8003）✓。

发现：**D28、D29、D30**（新增）。疑点：无新增。

记录级观察：

- **负结果 1**：`dataHoldsRef` 的括注 "(`Air.Inst.Ref.toRef`, bit 31 set)" 与 `Air.zig` 的编码**一致**（`Inst.Index` = `fromTargetIndex` = `(1<<31)|index`；`toIndexAllowNone` 判 `>>31 != 0`）⇒ 不是陈旧句（原本疑为发现，核实后撤回）；同一事实也是站点实参预检能跳 comptime 载荷的原因 ✓。
- **负结果 2**：`carried: kind=` 有三个真实取值（pseudo 5418 / container 5515 / spill 8286）⇒ 非死字段 ✓。
- 两处 `dataHoldsRef` 自检的**代价形状**：`allocStaysOnStack` 对每条“没提到该 alloc”的指令、`pseudoReadsStayInRun` 对每条非 user 指令都跑一次对齐字扫描 ⇒ 分别 O(locals × 指令数) / O(pseudo × 指令数)（见 D30）。
- `allocUseIsPlainAccess`（5549，U17 范围）只为语义顺读：`.load`/`.dbg_var_ptr`/`.dbg_var_val` 算读，`.store(_safe)` 只在目的操作数是该 alloc 时算访问，原子族有意在外 ✓。
- `walkUser` 的“站点实参”半边 = `visitStationArgs`（2011）：只对 `z_call` 伪指令、且只看它**内层 call** 的载荷操作数 ✓（不是 plan 的 `site.args` 快照，walker 也没有 `sites` 字段）
  ⇒ `allocStaysOnStack` 的 `.station_arg` 预检与它互补（预检看 plan 的快照）：两处合并检查后，子帧参数里的本地地址既不会被漏掉，也能拿到具名原因 ✓。
- 单元边界 5450 落在 `brNamesContainer` 的单测里；本单元实读到 5477（单测收尾）＋顺读 `blockStaysOnStack` 头部作上下文（逐行归 U17）✓。

### U17（5450–5867）`blockStaysOnStack`、`allocUseIsPlainAccess`、payload window 两表、`dataHoldsRef`、`reportMissedRef`、`scanUnreportedRefs`、`zpass_tags`/`audit_skip_tags`、`auditPrintedOperands(Gated)`

读法：全文逐行 ＋ 跨单元契约核对（`scanUnreportedRefs` 的标记 ↔ `buildUsersIndex` 的门 ↔ 三处 `dataHoldsRef` 自检的可达性；
`payloadWindow` 窗口表 ↔ `check-air-data-lockstep.py` 的两张表与 walker 臂；`brNamesContainerLive` 的“写侧不是 use” ↔ `blockStaysOnStack` 的两条补路）
＋ 计数与界复算（`tag_count` 钉、`narrow_window_tags` 35 行、`code_cited_window_tags` 8 行、窗口越界算术）
＋ 负结果核实（`scanUnreportedRefs` 对 `!ok` 不标记、窗口窄于 needle 时早退、`payload_window` 默认值与 union 大小的关系）。

已核清：

- **`blockStaysOnStack`**：段锚定**不在容器自身**（doc 写明理由：容器是“站在打破它的 body 之前的头部”，它自己的段是最早那段 ⇒ 要求在段里读会拒掉“只活在更晚单一 run”的槽 ✓）；
  use 的三条来源（walker 报的 use、`brNamesContainerLive` 的目标/操作数、`pseudo_target` 的 `.block` 投递）与四条判定（`!ok` ⇒ false、`stationRunsAfterUse` ⇒ false、`seg_of` 缺项 ⇒ false、`common_seg` 不等 ⇒ false）✓；
  投递段 `seg_of(site) + 1` 与 `pseudoReadsStayInRun` 的 `run_seg = seg_of(pseudo) + 1` 同口径 ✓；有意**不带重定义屏障**的理由写在 doc（投递是该循环自己叫不出名字的写，猜一个正是屏障要防的错）✓；
  调用点 7889 在 `value_blocks` 循环里（每值容器一次）✓；`walker` 在循环外复用一个（`.find` 只读 ✓）。
- **`allocUseIsPlainAccess`**：`.load`/`.dbg_var_ptr`/`.dbg_var_val` ⇒ 读；`.store`/`.store_safe` 只在 `bin_op.lhs` 解出该 alloc 时算访问（`toIndexAllowNone` 让 comptime 目的地址自然落 false ⇒ 保守提升 ✓）；原子族有意在外（理由写在旁 ✓）。
- **`payload_window` 表族**：`air_data_payload_bytes = 8` ＋ comptime 逐 member 检查 `@sizeOf ≤ 8` ＋ comptime tag 稠密性检查（表按下标索引的前提）✓；
  `tag_count = 222` 由 comptime 块（4694）钉住 `Air.Inst.Tag` 的 enum 字段数（不符即 `@compileError` 要求“place the new tag” ✓）；`narrow_window_tags`（35 行）与 `code_cited_window_tags`（8 行，逐行带 writer 出处注释）合出 `payload_window`；
  `payloadWindow(tag, available) = @min(available, window)` ⇒ 窗口永不越过读到的字节数 ✓；“表里没有的 tag 保留满窗”（注释写明：上游新增 tag 不会被误窄化）✓；
  门侧核对：`check-air-data-lockstep.py` 从 `Air.zig` 自己那句 “Uses the `X` field.” 反推 `expected`（35），与两张表逐行比对、再与 walker 臂的 member 比对（本轮实跑 `narrow=35 overrides=35 cited=8` ✓）⇒ doc 里 “re-derives / compares / fails when either drifts” 每个动词都对得上 ✓。
- **`dataHoldsRef`**：窗口内按 `@alignOf(Air.Inst.Ref)` 步进 ＋ needle = `target.toRef()`（bit31 置位）⇒ 只会命中真引用 ✓；`payload_len < needle.len` 早退（`no_op` 之类零尺寸 member 的窗口直接答 null ✓）；
  `word` 出参 = 字节偏移（`log` 报的就是它）✓；命中者都落在自检臂里（D30 家族）。
- **`reportMissedRef`**：`log.err`（理由写明：ReleaseSmall 下 `warn` 被丢）✓；字段 user/tag/target/word 足够定位 ✓。
- **`scanUnreportedRefs`**：一次扫描、`errdefer` 释放 ✓（调用者两处：2499 `assertLowered` 的 `defer gpa.free`、7499 `FlatPlan.deinit`）；逐指令 × 窗口内对齐字解码（`toIndexAllowNone` 跳过 interned ✓）＋ `>= live_count` 跳过越界 ✓；
  `!found.ok` 或 `found.found` ⇒ 不标记（前者 = walk 弃权、函数已在别处 decline；后者 = walk 已报）✓；`marked` 的消费侧都带 `inst_idx < len` 界（2610/5163/7347）⇒ 其后 AIR 增长不会越界 ✓。
- **`zpass_tags`/`audit_skip_tags`/`auditSkips`**：两组与 `container_tags` 的相交检查进 comptime（`auditTagSetsDisjoint`）✓；`audit_skip_tags = {br, repeat}` 的依据（全量审计只报这两个、且命中全是块/循环目标 ⇒ 渲染不是操作数表）写在注释 ✓；
  `auditSkips` 三段（本 fork 标签、渲染非操作数的两 tag、容器族）与“容器渲染会走 pass 正在改写的 extra 跨度 ⇒ 曾段错误”的理由一致 ✓。
- **`auditPrintedOperands(Gated)`**：`comptime` 包住 `build_options.enable_debug_extensions`（release 里整段消失）＋ env 门（`ZIG_CO_AUDIT_AIR_OPERANDS`，5798）✓；每轮重取 `airViewOf` 并**长度变了就停**（注释：陈旧视图会解引用已释放内存 —— `aaff3802` 那类事故的教训进了工具 ✓）；
  `%` 扫描跳过 `%tN`/`%bN`/自身 `%N`，越界渲染单独计数（注释写明“报出来比跳过好，数字留档”）✓；每次渲染后逐引用问 walk，`!ok` 或 `found` 跳过 ✓；收尾两行日志区分“无分歧/有分歧”✓。

发现：**D31**（新增；D23 与 D30 各补一条更正/补记）。疑点：无新增。

记录级观察：

- **`blockStaysOnStack` 是 D30 家族的第三处**，且代价面最大（每值容器 × 全指令范围），已并入 D30 补记。
- **D23 的条数是错的**：全档实为 5 处（当时 grep 大小写敏感，漏了两处小写 `spec chapter 4`），已在 D23 加更正。
- **§8 的行话清扫只做了半程**（源码 1 处 `oracle`、活跃 doc/工具多处 `harness`/`golden`）：D31 记了完整清单与“散文 vs 标识符/文件名”的分裁建议。
- 负结果（留证）：`payload_len` 的两种取值面（窄 member 4 / 满窗 8）都不会让对齐步进越窗；`payload_window` 的默认值（8）不依赖 `@sizeOf(Air.Inst.Data)`——后者更小时由 `@min(available, …)` 兜住 ✓；`dataHoldsRef` 与 `scanUnreportedRefs` 的 needle 同源（都走 `toRef()`）⇒ 两个扫描不会对同一字节给出相反判定 ✓。
- 单元边界：5867 落在 `auditPrintedOperandsGated` 与 `planBuild` 之间；实读到 5872（`planBuild` 头部两行）作 U18 上下文 ✓。

### U18（5868–6092）`planBuild`、`planAudit`、`PseudoTarget`、`storeDeliveryOk`、`directDeliveryOk`、`walkUser`、`relinkSiteArgs`、`placeReads`

读法：全文逐行 ＋ 跨函数契约核对（`surveyBodyMembers` 的 null 语义 ↔ 两处 `orelse continue` ↔ `planAudit` 的 owner 检查；
`FlatPlan.label_count` 初值 1 ↔ 标签账；`pcSlotType(sites.len)` ↔ pc 值 `rank + 1`；`PseudoTarget` 三形状 ↔ 分类器与投递点；
`placeReads` 的“load 落在用点” ↔ 两个消费点）＋ 负结果核实（`readsNothing` 跳过不冗余、`br.block_inst` 跳过打不到、`user == def` 不可达）。

已核清：

- **`planBuild`**：label 0 预留给入口 body（`FlatPlan.label_count` 初值 1 ✓），其余 body 各取一个；`loop_body_of` 只在 `.loop_body` 槽登记（owner 为循环容器）；
  body 0 的成员直接取视图，其余经 `surveyBodyMembers` 读回（doc 的“本趟不 append，借来的切片稳定”与 7506 的 Scope gate 注释一致 ✓）；
  每个容器成员取 `after_label`，每个 `@yield`/`z_call` 伪指令成员进 `sites`/`site_rank`/`cont_label`；`pc_ty = pcSlotType(sites.len)`——最大 pc 值 = len（rank+1），`<= maxInt` 的分界正确（255→u8、256→u16）✓。
- **`planAudit`**：九项检查逐条对账 ✓；标签账恒等式（`label_count = 1 + (body 数 - 1) + 容器数 + 站点数` 与三项之和相等）与键不重复（成员唯一；put 覆盖会被 count 发现）✓；
  `site_rank` 的 rank 检查与 doc “pc store 与 dispatch case 同源于该 index”一致 ✓；edge resolution 覆盖 br → `after_label`、repeat → `loop_body_of`、非 main/block/loop/drain 子体 → owner 的 `after_label` ✓。
- **投递三件套**：`PseudoTarget` 三个形状与分类器（7649+）逐点对上（`uses == 1 and all_reads == 1`、store 只看 `bin_op.rhs`、void 子结果免投递、`.store` 进 `dropped_store`）；
  `directDeliveryOk` 三臂穷尽（新变体会编译报错 ✓）；`.result`/`.block` 的类型同一性用 intern 比较，`.store` 走 `storeDeliveryOk`（指针性、非 volatile、子类型同一）✓；
  `.store` 的 doc 与 6880（store 被 drop）＋ 6257-6259（发射期 “read now”）一致——union 保的是**指令索引**，不是那条 store ✓。
- **`walkUser` / `relinkSiteArgs` / `placeReads`**：`visit` + `visitStationArgs` 的 ok/found 合并与弃权短路 ✓；`relinkSiteArgs` 只改本站点快照、非索引 ref 跳过 ✓（与 689-695 行记录的 16 处调用点纪律一致）；
  `placeReads` 的三条跳过（self、`readsNothing`、`br.block_inst == def`）逐条判定 ✓，一个 user 一个 load ✓，弃权时 `markWalkUnsupported`（6082）并返回 false ✓；
  “load 落在用点”经两个消费点验证：`appendWithReads`（6201）与 `emitBody` 成员循环（6499）都在成员**之前**插入 loads ⇒ 同 body/同臂，任何 join 绕不过 ✓。

负结果（留证）：

- `readsNothing` 跳过**不冗余**：walker 的 `.collect` 仍会报 `dbg_var_val`/`dbg_var_ptr` 的读（`no_read_tags` 只说明发射器不读），删掉会让记录名的读被改写而指令又不发射。
- `br.block_inst == def` 跳过在 `memberOperands` 只走 `Air.Inst.Ref` 字段的前提下**打不到**（UsersIndex 由 `.collect` 建成），属防御；且 `def` 是寄存器值，不会是容器索引。
- `user == def` 不可达（SSA 无自读）。

发现：**D32、D33、D34**（新增）。疑点：无新增。

记录级观察：

- 覆盖表的 U18 标签（`planBuild` / `planAudit`）漏了同段其余六个实体，已在表里补全。
- `planAudit` 的 fail 串经 `declineMark(.plan_audit)` 成为用户可见原因（7501-7503），与 R3-23(i) 的“命名构造”口径一致：串本身指出计划哪一处不符 ✓。
- 三处 `placeReads` 调用点（8335 值容器、8360 站点、8407 挂起点）都在 prologue 里发 slot 指针、再用 loads 改写用点；`appendWithReads` 服务非成员 stand-in——两个消费点的完整性留给 U19（Emitter）复核。
- 单元边界 6092 落在 `placeReads` 收尾与 `surveyBodyRef` 之间；本单元实读到 6097（`surveyBodyRef` 头两行）作 U19 上下文 ✓。

### U19（6093–7072）`surveyBodyRef`、`Emitter`（字段、`emitStation`/`emitBody` 与全部助手）、`blockTargets`/`branchTargetBlock`/`switchBodyTargets`、`VerifyVisibility`

读法：全文逐行 ＋ 字段/契约对账（`Emitter` 每个字段的 doc ↔ 消费点；`done_id`/`yield_id`/`next_label` = `plan.label_count`/+1/+2（8454-8456）；
`station_stack`/`block_stack` 的“读不跨 run” ↔ 7862-8000 的梯子与 8325/8355 的 `placeReads`；`drains_used` ↔ 8511-8531 的 ice 契约；
`blockTargets` 的“laid-down 体里唯一的 switch 是入口分派” ↔ `emitEntryDispatch` 的 `appendZSwitchBr`（1345）＋ `emitBody` 把用户 switch 展成 `z_condbr` 链）
＋ 负结果核实（`ptypes` 前缀配对、`isValueCarrier` 的 `ty_pl` 对 br 可达的容器都成立、两处重定向都同步改 `site.args`）。

已核清：

- **`surveyBodyRef`**：0 → 主 body；其余走 `surveyBodyMembers` ✓（null 语义与 U18/D32 同源）。
- **`Emitter` 字段**：`child_ty` 空 = leaf（emitStation 无它即 decline）✓；`task_ty` 空只进 cancel guard 的 gateFail ✓；
  `station_stack`/`block_stack`（entry-zone alloca，读留在产出的 run 内）与 `station_slot`/`block_slot`（帧槽）两路 ↔ 梯子（7940-7960）与 `placeReads` 的 `slot_ptr` 选择 ✓；
  `drains_used` 的唯一消费者是 8511-8531：每个计划站点若在 `zcu.z_drain_ranges` 里有非空区间却未被 splice，则 `ice`（不是 decline）✓；`drains_used.append` 只在 `emitCancelGuard`（6308）✓。
- **`SlotPtr`/`blockPtr`/`deliveryPtr`**：帧 `field_ptr` 每次用点新建且需 append，栈 alloca 由规划器发一次（`needs_append=false`）；
  `deliveryPtr` 的 `.block` 只在 `needs_append` 时 append ✓；两级都 miss ⇒ gateFail ✓；`.store` 读 `bin_op.lhs` 是发射期“read now” ✓。
- **`emitCancelGuard`**：唯一调用点 = `emitStation` 尾（6486），后者唯一调用点 = `z_call` 臂（6609）；因此“每个站点的 done 路都过 guard”成立 ✓；
  drain 体以 `join = done_id` 递归发射（6307）并登记 `drains_used` ✓；`z_condbr(cancel_load, drain|done, cont_label)` 的布局与“cancel 切尾、drain 排在 done 前”一致 ✓。
- **`emitYieldRejoin`**：唯一调用点 = `z_yield` 臂且只在 `yield_slot` 档（6642）✓；payload 路径 `.resuming` 与头部检查一致 ✓。
- **`emitStation`**：setup（child frame 指针、pc=0、每个实参 store ＋ `noteAllocStore`）＋ `assertPrologueSeeded` ✓；
  `emitLabel(cont_id)` 后**重新取** child frame 指针、从子帧参数槽重读实参（支配理由在注释里，与 `verifyEmittedBody` 的可见性规则同路）✓；
  `compChildCall` → `cmp == yielded` → pc store = `rank + 1` → `z_condbr(cmp, yield_id, guard_label)` → guard → 调用方 `emitLabel(after_label)` ✓。
- **`emitBody`**：全部显式臂逐个与注释对上——block/inline 内联后落 join；cond_br 展成分支（两臂 fall-through 用外层 join，与 AIR 的“body 以终结指令收尾”一致）；
  try 用 stand-ins（flag=1 ⇒ 跳 cont，fall-through 进错误体）；z_call；z_yield（pc store → park → cont → 仅 slot 档 rejoin）；
  loop（join = body 自身 label，见 D35）；repeat；br（值容器 store／站点与 yield 跳过 store）；ret（站点/yield 已有写，其它源才 store）；
  switch（先收集 case 计划再发射，避免 air_extra 挪动；item/range 两路保持 first-match；`loop_switch_br` 的 head store→label→load）；
  switch_dispatch（store operand → `z_br` head）；store（`dropped_store` 丢弃）；默认臂（容器 decline、`trap`/`unreach` 落地即止、`inferred_alloc`/`z_*` decline、其余落指令＋`def_store`）；
  尾部 `join orelse` 或 `z_br(join)` ✓。
- **`blockTargets`/`branchTargetBlock`/`switchBodyTargets`**：后继规则（z_br→1、z_condbr→2、入口分派→每个 case 体＋else、ret/unreach/trap→无、否则落到下一块）；
  未知 id ⇒ `gateFail`（响）✓；入口分派是 laid-down 体里唯一的 `switch_br`（`emitEntryDispatch` 用 `appendZSwitchBr`；用户 switch 已展平）✓；
  case 体从 `air_extra` 读取、嵌套 switch 递归、未知指令继续扫 ✓。
- **`VerifyVisibility`**：`contains` 四支（pos 缺 → false；同块 → 位置早于用点且非 `z_label`；用点块不可达 → true；可达 → 区间包含）逐条与 doc 对得上 ✓。

发现：**D35、D36**（新增）。疑点：无新增。

记录级观察：

- `after_label` 对 `cond_br`/`switch_br`（含 `loop_switch_br`）也会分配，但这两族的发射臂用 `join`，从不落这枚 label；无消费者 ⇒ 只是计划层多发的 id（不进分派表、无 `z_br` 指名），无害。
- 四处 site 检查（cond_br 条件、switch 操作数、switch_dispatch 操作数、br 操作数）中只有 `br` 那条是活的（直接投递的站点 br 刻意不重写，必须跳过 store）；其余三条在 `placeReads` 覆盖全部带值站点/挂起点之后不可达，属防御。
- 两处重定向（参数 8120-8137、alloc 8181-8195）都同步改写 `site.args` 的计划副本 ⇒ `noteAllocStore` 那条“store-of-alloc”路径今天不应出现（它是诊断，只 `log.debug`）。
- 单元边界：6092 落在 `placeReads` 与 `surveyBodyRef` 之间；本单元实读到 7075（`dominatorIntervals` 头部）作 U20 上下文 ✓。

### U20（7073–7400）`dominatorIntervals`、`intersectDominators`、`verifyEmittedBody`

读法：全文逐行 ＋ 跨件核对（`VerifyVisibility.contains` 的四支 ↔ 支配树的哨兵与可达标记；`blockTargets` 的后继完备性 ↔ 入口分派的 case/else 体形状；
`appendZSwitchBr` 造的 case 体（每 case 一枚 `z_br`、else 一枚 `unreach`）↔ `switchBodyTargets` 的解析；`pos_of` 的重复检查 ↔ label id 的唯一性假设；
LLVM 后端 `zGetLabelBlock`/`airZLabel`（`codegen/llvm.zig:6130-6185`）↔ 验证器的 `label_block` 解析）＋ 负结果核实。

已核清：

- **DFS（后序/RPO）**：显式栈帧的 `frame` 指针只在 `frame.edge += 1` 之前使用，`append` 顶掉旧内存后不再触碰 ✓；未访问才压栈（state 0）、回溯记后序并置 2 ✓；入口最后完成 ⇒ `post[post_len-1] == 0` ✓；`rpo_index` 只在可达块上有意义，`intersectDominators` 的实参都先过 `idom[pred] != unset`，而 idom 只对 post 里的块赋值 ⇒ 未初始化槽不会被读 ✓。
- **CHK 定点**：每轮从 RPO 第二项起（入口按定义为 0）；self-loop 跳过（它的 idom 就是自己，未定）；未定前驱跳过；只在前驱已定时取首值/求交；`settled` 保持到一轮无变化 ✓；`intersectDominators` 的爬升链只经过已赋值块、根在 0，且 `rpo_index` 是可达块上的双射（等值则同块）⇒ 不会死循环也不会踩哨兵 ✓；与注释一致：重复迭代使结果不依赖可归约性。
- **子 CSR ＋ 区间**：`child_start` 只数 `idom != unset` 的块（入口不作子）✓；`children` 容量 = `child_start[count]` ✓；区间走动 `tin[0]=0`、子块 `tin=++timer`、回溯 `tout=timer-1` ✓ ⇒ `tin[D] ≤ tin[B] ∧ tout[B] ≤ tout[D]` 成立 ✓；不可达块保持哨兵（`VerifyVisibility` 的 doc 明说没有区间测试能匹配它）✓；内存全部 defer 释放，唯一返回的 `reachable` 由调用方 defer deinit ✓。
- **后继完备性（支配图的边源）**：`blockTargets` 落空 → 下一块（末块有 `block + 1 < starts.len` 守卫，不会写越界目标）✓；`ret` 族/`unreach`/`trap` 无后继 ✓；入口分派（laid-down 体里唯一的 `switch_br`）的 case 体由 `appendZSwitchBr` 造成每 case 一枚 `z_br(target)`、else 体一枚 `unreach` ⇒ `switchBodyTargets` 恰好给每个 case 补边、else 无边 ✓（case 体落空会让图少一条边，属不安全方向；今天由 `appendZSwitchBr` 的构造排除）。
- **支配检查**：`pos_of` 先查重（同一指令第二次落地 ⇒ decline `emit-verify-duplicate`）⇒ 后面的区间断言只需面对唯一落地 ✓；`unreported_ref` 的越界判定（`inst_idx < len`）覆盖发射期新增指令不在计划扫描里 ✓；`.verify` 的失败信号就是 `slot` 的 dangling 分支返回 `ok=false`，`markWalkUnsupported` 记因、诊断扫描再报第一个不可见候选（store 形状另打 ptr/value 两枚）✓；同块规则是“位置更早且非 `z_label`”✓；用块不可达 ⇒ 全部可见（与旧的逐块可达测量同义）✓。
- **对齐检查**：帧派生槽指针（`struct_field_ptr` 且基址 == `frame_base`）与结果指针（`result_ptr` = `ResultPointer.insts[1]`，即 `emitResultPointer` 在 1331 造的 bitcast）都必须等于 `naturalPtrType(pointee)`；`naturalPtrType` = `ptrType(.{child})`（默认 flags ⇒ `*T`、自然对齐、可变），与 8098 的帧指针、`expandSpawnOne` 在 4008 用的 `singleMutPtrType`（`Zcu/PerThread.zig:3555`，与 `naturalPtrType` 字面同构）同型 ✓；注释声明的两个例外（帧基址强转本身不查；另一条帧转换路径按同一处取型）与实情一致 ✓。
- **负结果**：
  - 重复 label id 不会让验证器（`label_block.put` last-wins）与 LLVM（first-mention 合并）的差异在同一体上漏检：能走到支配阶段的重复只能是“重发了一个不落地任何指令的 body”（原指令重复会被 `emit-verify-duplicate` 先拦下），被顶替的块只含一枚 label、不定义任何值，两种模型对支配关系的回答一致；若真出现“两个不同 body 共用一枚 id”的计划层 bug，验证器的模型也不比 LLVM 宽（第二个区域的用点看不到第一个区域的定义，除非第一块支配它）。
  - `pos_of.reset` 在发射完成后按 `air_instructions.len` 定尺，`InstTable.set` 有 `assert(index < len)` ⇒ 越界是响的（不是静默）；`edges`/`branchTargetBlock` 只会写入 `label_block` 里的块（< block_count）与 `block+1` ⇒ `pred_start[target + 1]` 不会越界 ✓。
  - `body.len == 0` 的早退不会发生（`z_main` 至少有一枚帧强转），但早退本身安全 ✓。

发现：**无**。疑点：无新增。

记录级观察：

- `dominatorIntervals` 的两处 DFS（可达与区间）复用了同一个 `frames`（第一处结束时必为空）✓；`cursor` 也被 preds/children 两段复用（各自先 `@memcpy` 初始化）✓。
- 覆盖表“读到提交”的约定 = 读该单元时的 HEAD；U18/U19 行此前都写着 `09847030`（沿用了上一行的值），本轮改成各自的实际基线（`62ab4926`、`4ef6df51`），U20 记 `ee96ba5a`。仅状态表，不改历史记录。
- 本单元范围内有两条 >110 列的行（7272 注释 136 列、7387 日志 118 列）；全档 >110 列的现有 119 行，属既有风格欠账，不单列发现。
- 文档措辞：`verifyEmittedBody` 的 doc 第三条说“no slot pointer the body dereferences”，实际范围只是帧派生槽指针与结果指针（栈 alloca 的指针按自己的分配类型对齐，任务帧的 `*anyopaque` 转换在 3347/4136 按同一处取型）；注释比 doc 精确，属松表述而非错断言。

### U21（7400–7472）`resolveIesUnion`、`zFnTaskType`、`naturalPtrType`、`lowerBody`

读法：逐行 ＋ 注册/读取两侧对账（`z_fn_task_types` 的写点全在 `Sema.zig`：7063/7064、9040/9047、10825、10867/10868；`z_frame_ty_of` 的写点只有 `emitPlan` 的 8505-8506，删点 `dropFrameKeys`（2646-2648）；
`ZSnapshot` 的 globals 清理契约 ↔ `lowerBody` 与 `zLowerFnBody` 的双重清理）＋ 跳文件镜像（`Zcu.zUserRetTypeOf`（`Zcu.zig:4081-4095`）与 `zFnTaskType` 是同一把三键查找；
`resolvedErrorSetUnordered`（`InternPool.zig:2415`）的写点 `setResolvedErrorSet`（`Zcu/PerThread.zig:3014`，值来自 `ies.resolved`）与 Sema 自己的读点 36538/36582）。

已核清：

- **`resolveIesUnion`**：非 error union、非推断集 → 原样返回（幂等）✓；推断集 → 读 `iesFuncIndex` 对应函数的 post-body 记忆 `resolvedErrorSetUnordered`，`.none` ⇒ null（decline）✓；`Type.fromInterned(resolved)` 与 Sema 自己的消费方式一致（写点存的就是错误集类型索引）✓；payload 从原 union 取 ⇒ 只换错误集 ✓。
- **`zFnTaskType`**：三键顺序（实例 func → `owner_nav` → `generic_owner.owner_nav`）与 `Zcu.zUserRetTypeOf` 逐行同构 ✓；锁覆盖全部查表（`funcInfo` 是 `toFunc` 取值拷贝、不取锁，无自锁）✓；miss = null，由调用方决定（7625 处仅 `site_of.count() != 0` 时才必需）✓；Sema 写点都同时写 func/owner（或 nav）键，泛型实例由第三键兜底 ✓。
- **`naturalPtrType`**：`pt.ptrType(.{ .child })` 与 `singleMutPtrType`（`Zcu/PerThread.zig:3555`）字面同构 ⇒ “自然指针”= `*T`、可变、按 pointee 自然对齐、默认地址空间 ✓；26 处调用点（含 U20 验证器的 7300）全部按同一形态取型 ✓。
- **`lowerBody`**：`ZSnapshot.capture`（全量拷贝 tags/datas/extra）→ `emitPlan` 成功即返回（`defer release`）✓；失败时先 `declineMark(.emit_shape)`（首因保留，具体原因不被覆盖）→ `restore`（长度回缩 ＋ 内容回拷）→ `dropFrameKeys`（2646-2648：func 键 ＋ owner_nav 键）✓；OOM 路径不进 restore（传播错误、整个分析作废），与 `ZSnapshot` 的设计一致 ✓；调用方在“成功但 `assertLowered` 失败”时另行 restore + dropFrameKeys（1429-1441、1455-1465）✓。

发现：**D37、D38**（新增）。疑点：无新增。

记录级观察：

- `naturalPtrType` 的 doc 有一处断行错位（“...yields a naturally / aligned address. Promising less than the / address offers...”），纯样式。
- 同一族 doc 详略不一：`Zcu.zUserRetTypeOf` 写明 Locks `comp.mutex`，`zFnTaskType` 只写键序（代码锁着）；非缺陷，可顺手补齐。
- `naturalPtrType` 的 doc 说验证器 rejects any frame-derived pointer that still asks for byte alignment，实际判据是“必须恰好等于自然指针”（过对齐、改 const、换地址空间同样拒），方向保守；与 U20 记录里那条松表述同源。
- 单元边界：7400-7402 是 `verifyEmittedBody` 的尾巴（U20 已读）；本单元实读到 7472（`emitPlan` doc 头）作 U22 上下文 ✓。

### U22（7473–7781）`emitPlan` 前段：plan 层、scope gate、隐藏参数切分、`@task` 改写、站点解码、投递分级、块/局部/产出收集

读法：逐行 ＋ 视图生命周期核对（`view` 的 `instructions` 何时失效、`getMainBody` 为何仍可用）＋ 生产/消费两侧核对（`z_hidden_param_count`（= 3，`AstGen.zig:95`）与隐藏参数序、`station_slot_req`/`yield_slot_req`/`value_blocks`/`alloc_insts`/`ret_ptr_insts` 的下游消费者、投递分级 ↔ U18 的 `directDeliveryOk`/`storeDeliveryOk`）＋ 与 `lowerTries` 的交互（原地改写 vs 追加）。

已核清：

- **视图纪律**（7478-7481 的注释为真）：`airViewOf(sema)` 拷的是 `instructions` 快照与 `extra` 的 ArrayList 结构；`lowerTries`（7795）只 `appendInstIndex` 两枚内联载荷 stand-in（`.is_non_err` / `.unwrap_errunion_payload`，数据走 `un_op`/`ty_op`），**不写 `air_extra`** ⇒ `view.extra` 的缓冲区与长度都还有效，7848 的 `view.getMainBody()`（只读 `extra` 里的主 body 列表）安全；指令读取一律走 `tagOf`/`dataOf`（live）或现场 `airViewOf`（`collectBodyTagged` 内部就是现场取）✓；`view` 的读点只有 7492/7533/7848 三处，且 7480 定义后再无赋值（const 绑定）✓。
- **plan 层闸**：`survey.run` → `!survey.complete` 带原因 decline（7493-7496）；`planBuild` → `scanUnreportedRefs` → `planAudit` 字符串 decline（7500-7504）——三道都在 scope gate 前，且都不动 AIR ✓。
- **scope gate 序**：7506 之前无 append（survey/plan/scan 只读）；gate 之后的 `decodeStationSite` 只 append 自己的 `args`/`ptypes`（U5 已核），`resolveIesUnion` 只 intern 类型，`task_ty.resolveFields` 分析的是别的函数 ⇒ 直到 `lowerTries` 前 `air_extra` 不增长 ✓。
- **隐藏参数切分**：`z_hidden_param_count = 3`，顺序 user… → task → frame → result（7537-7563）；`arg_count < 3` decline；按 `seen` 计数保证 `task_arg`/`frame_arg`/`result_arg` 必被赋值（`user_count + 3 == arg_count`）；多出的参数不存在（ABI 常数保证）✓。
- **`@task` 改写**：`collectBodyTagged(.z_task)`（递归收集、按索引排序）→ 原地改 tag 为 `.bitcast`、operand 换成 `task_arg`（7568-7579）；发生在 survey/plan/`unreported_ref` 扫描**之后**——两侧 operand 槽都被 walker 上报（`.ty_op.operand` 是 Ref 字段）⇒ 不会让 `unreported_ref` 出现假阳性 ✓；原地改写不动成员表 ✓。
- **站点解码**：全 body 扫描（7593-7606），member 不可读即 decline `body-members`（7594-7596）⇒ 后面几处 `orelse continue`（7719 等）已成死防御；`decodeStationSite` 失败带 `decline step=decode` ✓；`site_of` 的 defer 释放 `args`/`ptypes` ✓。
- **Task 布局闸**：`zFnTaskType` 命中则 `resolveFields` + `TaskHead.resolve`（7627-7636）；有站点无 task 类型 ⇒ decline `task-ty`（7639-7642）；有带值 yield 无 task 类型 ⇒ decline `yield-task-ty`（7778-7781）✓。
- **投递分级**（7649-7717）：`uses` 只数三种投递形状（br 的 `operand`、ret 的 `un_op`、store 的 `rhs`——store 的地址不算，注释明说）；`uses == 1 and all_reads == 1`（`countReads` 跳过 walker 会丢弃的读者）才走直投；`directDeliveryOk` 过了才 put `pseudo_target`，`.store` 另 put `dropped_store`；void 子结果提前 continue（无投递、无槽）；零位结果只在无消费者时放过、否则 decline `pseudo-use`；其余进 `station_slot_req`。与 U18 的 `directDeliveryOk`/`storeDeliveryOk` 契约一致 ✓；`target.?` 只在 `uses == 1` 时求值 ✓。
- **块/局部/产出收集**：`value_blocks` = 非 void/非 noreturn 的 `.block`/`.loop`/`.dbg_inline_block`（7718-7735，注释解释了 loop 走 break 投递、noreturn 无存储）；`alloc_insts`/`ret_ptr_insts` 分列；`.z_yield` 按 `ty` 有无运行时位分到 `yield_slot_req`/`value_free_yields`（7752-7774）✓。

发现：**D39**（新增）。疑点：无新增。

记录级观察：

- `uses` 扫描与 `countReads` 都是 O(站点数 × 指令数)（7694/7698）；这里用不上 `UsersIndex`，因为它要等 `order_walk` 的 `seg_of`/`pos_of`（7800-7806，在 `lowerTries` 之后）才建；站点数大时属已知成本形状，与 R3-21 的包线测量同族，待后续实测再定。
- `value_blocks` 的段落注释只说 Every non-void `block`，switch 处的注释补上了 loop/inline；代码与两处注释合起来是完整的（非发现）。
- `arg_count` 只校验下界（`< 3`）；多出用户参数外的参数会造成“用户/隐藏”边界平移，但 `z_hidden_param_count` 是 ABI 常数、Sema 侧同源，属上游不变量。
- 单元边界：本单元读到 7781（yield-task-ty 闸的 `return false`），7782 起是 U23 的跨挂起分析 ✓。

### U23（7782–7849）`emitPlan` 跨挂起分析（只读）

读法：逐行 ＋ 调用序核对（谁先建表、谁后 append）＋ 产出/消费者两侧核对（`seg_of`/`pos_of` 的读者、`spill.*`、`child_ty_max`/`child_slot_align`、`loop_switch_insts`）＋ drain 可达性专项 ＋ 对疑点写探针实测。

已核清：

- **`OrderWalk` 初始化与释放**（7790-7798）：`try_lowered` 直接指向 `plan` 的 map（`plan` 是 emitPlan 局部、此后无搬移）；`defer order_walk.deinit()` 在第一条失败路径（`lowerTries`）之前 ⇒ 表在“空”与“已 reset”两种状态下 deinit 都安全 ✓。
- **表尺寸纪律**（7800-7805）：`order_inst_count` 取在 `lowerTries` 之后——它 append 的唯一东西是两枚内联载荷 stand-in，且此后 walks 只记录 Sema 期成员与这两枚 ⇒ `InstTable.set` 的 `index < len` 断言不可能响 ✓；`InstTable.get` 对越界与 unset 都答 null（2658 的 doc 把“表外索引”定义为 superseded 槽或后加的 stand-in）⇒ 发射器自己 append 的 load/store 一律缺席，调用方无需自检边界 ✓。
- **decline 链**（7794/7808/7819/7828）：`try-lower` → `order-walk` → `order-walk-drain` → `spill-type`，每条都 `log.debug` 带 step；`OrderWalk.walk` 自身不设 reason ⇒ 走到 `DeclineReason` 的既定兜底（68-82 的 doc：发射器带不动的都归 `emit_shape`，由 `lowerBody` 漏斗标记）✓ 设计使然，不是丢诊断。
- **顺序走与 try 臂**：`walk(0)` 先记成员再递归子体；`seg_of` = 该指令**之前**的站点数（站点自身在 append `stations` 之前记录）✓；`.try` 臂先记 `flag`、再记 `payload`、后走 error road，与发射器 try 臂（6570-6605 的先读 payload 后 condbr）顺序一致 ✓。
- **drain 显式走**（7814-7821）：drain 成员不被任何容器引用（`Zcu.zig:370`），不显式走就既无 order 也无 segment；走完之后 drain 成员的 seg = 主 body 全部站点之后 ⇒ `spillAnalyze`（U16 已核）把 drain 对主 body 值的读取算成后段使用并给该值分配槽——正是取消臂要的位置 ✓。失败为 `order-walk-drain` ✓。
- **`spillAnalyze` 调用**（7823-7827）：`plan.unreported_ref`（U17 产物）传入；站点数为 0 时仍先建 `UsersIndex`（doc：placement 也用它）✓。
- **child 槽并集**（7829-7837）：`maxUnionTy`（1691）只比 `abiSize`、等大留先者（与访问序无关），对齐由 `child_slot_align.max(site.child_ty.abiAlignment)` 另取；`site.child_ty` = 子帧类型（1777 设置；6377/6382 消费）⇒ 注释的“按最大子帧定尺寸 + 取最严对齐”与实现一致 ✓；无站点时 `child_ty_max == null`、align 保持 `.none` ⇒ 不建槽（注释：leaf 的并集 absent 而非 empty）✓；两者在同一循环里配对，不会错位 ✓。
- **`loop_switch_insts` 收集**（7846-7848）：`collectBodyTaggedIn(view.getMainBody(), .loop_switch_br)` 在突变点前、`view` 的 extra 仍有效（U22 已核）✓；下游 7877-7880（每枚一个帧槽）与 8308-8313（建 `Emitter.loop_switch_ptr`，`get(inst).?` 只对刚填的指令求值）都只吃这批指令 ✓。

发现：**D40**（新增）。疑点：无新增。

记录级观察：

- D40 的专项仓库扫描（结构模式）：主 body 为根的“收集/搜索”共三类（见 D40），其余按体枚举的分析（`Survey`/`planBuild`/`planAudit`/`OrderWalk` 含 drain 走/`spillAnalyze`/`buildUsersIndex`/`scanUnreportedRefs`/`countReads`）都覆盖 drain ✓ —— 修法方向应统一到“按 survey 体枚举”，而不是逐个补洞。
- 探针落在 `tests-probe/`（合法程序、带断言）：修好之后应提升到 `tests/`；修复前它们是探针矩阵里的 REJECT 项（`./work/run-probe.sh drain-`）。
- 单元边界：本单元读到 7849（突变点横幅），7850 起是 U24 的“突变点 → 发射”✓。

### U24（7850–8535）`emitPlan` 突变点 → 发射（最后一格）

读法：按“突变点之后的每一笔写都必须在某个体里被摆下”这条主线核对（帧字段 ↔ 槽表 ↔ `z_main` 前导 ↔ 发射器成员钩子），再逐段核消费者与不变量；对可疑的零宽值路径用 stage3 直接编译实测，并在普通函数里做对照。

已核清：

- **前导写序**：`BaseRefs.derive`（7851）不写 AIR；帧梯级顺序 = pc → params（按 `user_args` 序）→ locals（loop_switch 槽 7879、块槽、alloc 槽、station 槽、yield 槽）→ spills（8030）→ child（8034）→ `tupleType`（8037），与 `FrameLayout`/`frame.audit`（8042）的组序一致；`requireSlotAlign` 只在“声明对齐 > 类型自然对齐”时记（alloc 7929-7931、child 8035）✓。
- **栈层先发**：`blockStaysOnStack`（7889）/`allocStaysOnStack`（7908）/`pseudoReadsStayInRun`（7945/8003）命中时在入口区发 `alloc` 并 `z_main.append`（只发一次——“`needs_append=false`”的由来），其余进帧槽；每个名字恰属一层（块、alloc、station、yield 各自二选一，零宽 yield 另走 `value_free_yields`）✓。
- **前导材料与支配**：`alloc` 先于 `.arg`（`arg` 是位置无关定义，后端不要求它打头），随后 `emitFrameAccess`（8105）的 `casted_idx`/`pc_ptr_idx`、结果指针、参数载入、各槽 `field_ptr`、入口分派与 `z_label(0)` 全在主体成员之前 ⇒ 前导值支配其使用 ✓；`z_main` 的表头被 `Emitter` 初始化复制、`emitBody` 之后靠 `z_main = emitter.body` 收回（期间不再读 `z_main`）✓。
- **四族 use 改写**：参数（8136-8166）、alloc 与 ret_ptr（8167-8245）、spill（8246-8295）都走“先改 `site.args` 副本、再 `walkUser(.replace)` 全表、再 `dataHoldsRef` 复核”；`inst_count` 取自各族起手处（后加材料不含跨挂起操作数，注释明说）；spill 读侧走 `use_loads`（发射器成员钩子 6497-6498 摆下）+ `relinkSiteArgs`，且与 `spillAnalyze` 用同一条 loop-carried 子句（8277-8283）✓。
- **`placeReads` 四路**（块 8308 / station 8339 / yield 8386；直投 yield 用 state union 的 resuming 载荷指针，与驱动器写入同一惯用法 ✓）：槽指针栈层直接给 `alloc` 指令、帧层另发 `field_ptr` 并进 `z_main`；`placeReads` 给每个读者追加 load 进 `use_loads` 并改写操作数 + `relinkSiteArgs`（`br.block_inst == def` 的交付跳读跳过 ✓）。
- **入口分派**（8416-8426）：`dispatch_ids = [0] + plan.sites 序的 cont_label`，与 `pc = rank+1`（U19）及 `pcSlotType` 容量一致；`emitEntryDispatch` = `load pc` + `switch_br`（越界 `unreach`）✓。
- **驱动与提交**：`Emitter` 标签三元组 `done/yield/next = label_count(+1/+2)`（8430-8468）✓；`emitBody(0, null)`（8476）之后双尾 `ret done/yielded`（8481-8485）；`auditPrintedOperands`（8491）→ `verifyEmittedBody`（8492，含 `rp.insts[1]` 与 `unreported_ref`）→ `setMainBody`（8501）→ 双键 `z_frame_ty_of`（8505-8506）→ 排空契约 `ice`（8508-8534）✓；失败都走调用方快照 ⇒ decline 不留痕 ✓。
- **顺序无关性实测**：被调 z_fn 声明在调用者之后（`tests-probe/zcall-child-declared-later.zig`，PASS）⇒ 站点解码拿到的子帧类型来自分析顺序而非源码顺序 ✓。

发现：**D41**（新增，实测复现 + 对照）。疑点：无新增。

记录级观察：

- 诊断 census（投递/块槽/yield/帧字节与填充）无条件跑，且 `abiSizeSema` 会顺带把相关类型的布局解析掉；它们只写 `log.debug`，但“诊断”这层现在也在影响编译期成本与布局解析时机（与 R3-21 的测量同族），需要时再归拢。
- 零宽值的另两面（均实测）：`Result = void` 走 `void_result` 短路（无结果指针、无 store）；具名零宽类型 `Result = struct{}` 可正常降级（rc=0）；而匿名 `struct {}` 结果会在 `@spawn` 处被类型身份闸拒绝（`@spawn target must return Result ...`）——都不是本 pass 的缺陷，记作零宽类型在 z_fn 结果位上的既有行为。
- 单元边界：本单元读完 `emitPlan` 到文件 8535（函数尾）；`z_lower.zig` 的 24 个单元至此全部读完 ✓（发现 D1–D41、疑点 Q1/Q2 待统一裁定）。
  （2026-10-20 补：裁定已全部落地，D42/D43 亦已入账；当前状态见文件顶部“状态”节。）

---

# 第二轮：处置增量复核（档位 C，2026-10-20 起）

## 开轮依据

第一轮（U1–U24）读的是 `f2f54d45`..`08cc6263` 之间的 `z_lower.zig`：`git diff f2f54d45..08cc6263 -- z_lower.zig`
为空，即 24 个单元读的是同一份 **8535 行**文本。现行文件 **8958 行**，相对该基线：

| 读数 | 值 |
|---|---|
| 增删行 | **+934 / −511** |
| hunk 数 | **187** |
| 被触碰的顶层声明 | **58** |
| 其中逻辑改动 ≥5 行者 | **39**（这 39 个函数的现行总行数 **5125**，占全文 57%） |
| 落地提交 | **18 笔**，全部是上一轮发现/疑点的处置 |

改动集中处（现行行区间）：`TaskHead` 198–293 · `bodyRefOf` 538–555 · `verifyBody` 905–943 · `zLowerFnBody`
1332–1552 · `ownerBodyOf` 3775–3799 · `Emitter` 6490–7338 · `emitPlan` 7883–8958，另有 D17/D40 的伪指令搜索
族（`locatePseudo*`/`findUnskipped*`/`write*Body`）与 `ZSnapshot`/`PlanAudit`/`Walker` 的自检面。

**为什么必须复查**：这些落地之后没有一行被逐行读过，而"落地即缺陷"有实证——两相流水线的混用守卫第一版
（`call>0 && yield>0`）把合法的 `@spawn`＋`@yield` 判成 ICE，根因是判据写成了"存在性"而不是"差额"。所以第二轮的
判据不是"再读一遍 8958 行"，而是：**改动是否真的实现了处置行声称的事，且只改了该改的地方**。

## 方法与纪律（相对第一轮的变化）

- **单元按函数切，不按行区间**：上一轮的 U1–U24 边界已被这 934 行整体挪动，沿用会切在函数中间。
- **五问取代十面镜子**（十面仍挂在 ①③④⑥ 上，只是入口不同）：
  1. 目的：对应哪条台账处置（或哪条纯重构弧）？
  2. 只覆盖声称的路？同一判定在别处（兄弟路径）有没有漏改？
  3. 新契约：谁调用、失败怎么走、错误集/返回值是否被所有调用点消费？
  4. 自检有效性：`ice`/`gateFail`/`assert*` 的前件是否**真由上游保证**，而不是"今天不可达"？
  5. 锚点：处置声称的用例/探针是否覆盖该分支的**失败路径**？
- 发现续号 **D44 起**，仍用“症状＋机理＋用例文件名”实述；发现先入账、后统一处置。
- “读到提交”一列记**代码树指纹**（第二轮全程同一棵树；指纹与水线绑定，跨机可比）。
- 档位 C 的下半段（z 栈扩面：`Sema.zig` 的 z 面、`Zcu.z_ctx_validated`、`lib/std/ztask.zig`）排在 U36 之后。

## 处置 ↔ 落地提交对照

行数不再写进标题：这张表只追加，写死的计数是最先腐烂的那一位（曾是“18 笔”，实际 72 行）。

| 提交 | 台账归属 | 触碰的声明（本文件） |
|---|---|---|
| `e93ead69` | D8（路由侧）/ 两相流水线 | `zLowerFnBody`、`log`、`ZFnRecord` |
| `e7caa363` | D8 主体（认领剪枝） | `zLowerFnBody` |
| `59c9d24c` | D43 | `zLowerFnBody` |
| `16a38f71` | Q2 | `TerminalSeq`、`resolveTerminalHook`、`zLowerFnBody`、`expandSpawnOne` |
| `96d596df` | Q1 | `TaskHead`、`variantIndexByName`、`decodeDriveChain`、`expandSpawnOne`、`emitPlan` |
| `494ecbb2` | D17 / D42 | `setTag`/`setPayload`/`firstResidueTag`/`surveyBodyMembers`/`emitDriveSequence`/`findUnskippedRec`/`locatePseudoRec`/`condArmOf`/`ownerBodyOf`/`write*Body` |
| `8c2a7a64` | D40（drain 侧） | `ZSnapshot`、`ownerBodyOf`、`expandSpawnOne`、`verifyLoweredAir`、`collectUnenumerated`、`findUnskipped`、`locatePseudoBody`、`writeOwnBody`、`lowerBody` |
| `211d500b` | D40 配套重构 | `bodyRefOf`、`surveyBodyRef`、`emitPlan`、`setPayload` |
| `afb3de26` | D41 | `Emitter`、`emitPlan` |
| `3dc3d379` | D38 | `resolveIesUnion`、`decodeStationSite`、`verifyEmittedBody`、`emitPlan` |
| `80334419` | D35(b) | `planAudit`、`Emitter`、`Walker` |
| `59b3cfa4` | D19 | `verifyBody`、`planAudit`、`decodeDriveChain`、`expandResumeOne`/`expandCancelOne`/`expandDrive`/`planBuild` |
| `66008c48` | D18 / D4 / D24 / D26 | `dropFrameKeys`、`spillAnalyze`、`ZFnRecord`、`BodyRef`、`LowerWriter`、`compChildCall`、`decodeStationSite`、`Emitter` |
| `ecc1bc43` | D15① | `Walker` |
| `1845a090` | D13 | `Walker`、`RefWalker`、`ZSite`、`countReads`、`buildUsersIndex`、`scanUnreportedRefs`、`auditPrintedOperandsGated`、`verifyEmittedBody` |
| `5dc240d2` | D36 / 站点类型配对 | `decodeStationSite`、`lowerTries`、`condArmOf`、`ownerBodyOf`、`expandSpawnOne`、`payloadWindow`、`blockStaysOnStack`、`PseudoLoc` |
| `73290590` | 命名（switch 视图） | `OrderWalk`、`Emitter` |
| `12bdd494` | D9/D14/D25/D28/D29/D33/D37 注释批 | 25 个声明（纯注释） |
| `d5f17fdb` | D47 | `Survey`（`drain_bodies`/`run`）、`Emitter.drainBodyFor`、`planWalk` |
| `7faae793` | D48 | `Air.isZResidueTag`/`isZPlantedTag`/`hasZTag`、`countZPseudos`/`firstResidueTag`/`assertEmitOrder`、`llvm.zig` 的残留拦截 |
| `3e63feb1` | D48 后续（纯排版） | 10 处伪指令标签清单改按因果排序，超长守卫折行（指纹 `e7200aa4`） |
| `20342bb7` | D54 | `expandSpawnOne`（两点插入的落空自检） |
| `1efed6e6` | D55 | `allocStaysOnStack`（错误路改 `try`，与 D51 统一） |
| `56c86d3d` | D56 | `FlatPlan.sites`／`planBuild` 的 doc 改实述（站点顺序＝体扫描顺序） |
| `cf48611d` | D57/D58 | 四处"第二条路"注释改实述；`emitCancelGuard` 的"每个站点"改成 `z_call` ＋ 驱动尾巴 |
| `10548a68` | D59 | 支配区间补三条单测（菱形／环＋自环／无前驱块），单元 66→69 |
| `27c95fcf` | D60 | `LayoutSignature.verify` 补写扫描范围与另一半的归属（`spill_defs` 比对） |
| `f2ec7007` | D61 | 两处标记把"第一次 AIR 增长"说错位（分节头写 read-only、Mutation point 写首次改写） |
| `e904d5ca` | D62 | 八处注释把已退役的形驱动管线当活概念（"第二条路"/"shape-driven passes"）（指纹 `8f327130`） |
| `84c5155f` | D63 | `LayoutSignature.verify` 的五条自比换成展开合成物白名单（机证） |
| `a35356f7` | D64/D65 | 两处 z 槽位（`z_task_ty`/`z_ctx_validated`）的发布论证改实述；修一处换行残留的重复词 |
| `7c982d6b` | D67 | `zirZDeferDrain` 的锚点改为入口取 ＋ 体后自查（跳文件禁令变成 Sema 侧断言） |
| `730c7a56` | D68 | `TaskHead.resolve` 补证 `entry` 的三元签名与返回类型 |
| `01bb6438` | D66 | 声明期只登记 task 类型（拆掉钩子校验的自指循环）＋ `z_fn` 钩子报在自身声明上 |

**2026-10-22 补表（上游文件审计半轮）**：D69–D89 此前只在各单元正文里记过，处置表没有行；下面按各节正文与 `git log -S` 取证补齐，供下一个人对号。

| 提交 | 发现 | 处置 |
| --- | --- | --- |
| `1f3d2a10` | D69 | `nosuspend` 定为「纯标记」并写进 `docs/z-guide.md` §4（裁定 (b)：不改上游 langref） |
| `ecd14c33` | D70 | liveness 豁免的注释改成三种 z 标签各自的机制 |
| `920947c3` | D71/D72 | 六个后端兜底臂注释统一实述；`zTerminatorFollowedByLabel` 补 `switch_dispatch` 一臂 |
| `12fafaf4` | D73/D74 | `Type.fmt` 渲染 `z_fn (`；`z_user_ret` 改 `machine_ret_ty`；`isZFn` 注释按实现改写 |
| `a35356f7` | D75 | 两个任务类型槽的发布论证改实述（读者/时机/无锁理由） |
| `08fd195b` | D76 | 五张 z 侧表的锁理由从「多线程分析」改成本仓的单线程事实 |
| `bfb4363d` | D77/D78 | guard 词汇表补 `@Task` 并补两钉；residue 门先重读消息点、覆盖谓词加反向匹配 |
| `f1f7fd7f` | D79 | `tests-reject/README.md` 的处置表按现行 67 例重写；该表已于 2026-10-27 删除，见 D79 处置补记 |
| `99eb0861` | D80 | 13 个活测试的注释不再声称「z_fn 推断错误集被拒」（该限制已毕业） |
| `d7dea0bc` | D81 | 借用审计退役两条锚在 `bodyOf(` 上的死规则，并把锚点钉住 |
| `d4dda88e` | D82 | `rename-identifiers.py` 新增 `--verify-sweep`：重命名后扫全仓证明旧名消失 |
| `305fd298` | D83/D84 | 私有 `RUN_ROOT` 的最新运行链接改为相对路径；过滤零命中从 exit 0 改 exit 2 |
| `e9e36480` | D85 | 构建指纹扩到全部构建输入（936 文件；旧范围漏 C++ 源/头/配置） |
| `43b7bc5e` | D86 | `on_finish` 是 `z_fn` 时同一诊断报两次：机理候选与决定性实验入账（未改行为） |
| `355bb2d6` | D87 | 上游文件里四处注释改掉已退役的阶段划分与旧计数 |
| `dc4a16f2` | D88/D89 | D88：四条用户可达的 z 诊断无钉（含探针形状）；D89：operand audit 的独立性声明对 z tag 不成立 |
| `27802b4d` | D90 | `.zon` 里出现 `z_call` 的 ICE：注释改成实述（行为当时维持上游 parity） |
| `4ff3d236` | D86 | `zGetTaskInfo` 拆外壳 ＋ `zcu.z_ctx_validation_failed`：钩子校验失败只报一次（实测机理：两个独立体各调一次，非重入） |
| `b076f977` | D88 | 补三条 `rej-spawn-ctx-*` 钉子；guard 词汇表加 `ZTaskContext`（清单 35 → 45，gaps 仍 0） |
| `c148bb3f` | D90 | `ZonGen` 的 `.@"z_call"` 从 `unreachable` 改为点名拒绝（比上游好，不是与上游不同） |
| `6da3f01d` | D86/D90 钉子 | 新门 `check-zon-z-keywords.sh`（三 fixture，含阳性对照）与 `check-duplicate-diagnostics.sh`（同一错误行出现两次即 FAIL），均已挂进 `run-reject.sh` |
| `fed451c3` | D89 | operand audit 的 docstring 改实述：z tag 的打印臂也来自本 fork，两侧同源 |
| `f54c5f63` | D91 | 保留字段护栏的 doc 把“交给别的函数”当逃逸——实测不成立（按基址类型判），改写成“类型擦除 / 绕过 `storePtr2`” |
| `fa5751bf` | D92 | 台账 U39 的“三处登记都过 `zGetTaskInfo`”过期；U39 加日期行，理由改由可达性承担 |

**2026-10-22 补表（盘点发现的第二个缺口）**：D44–D46、D49–D53 有日期处置却无行，五个提交号按 `git log` 取到：

| 提交 | 发现 | 处置 |
| --- | --- | --- |
| `048bcdd3` | D44(a) | 两条注释改成规则实述，源码不再出现 `docs/` 或 `*.md` 指针（指纹 `e06f068c`） |
| `96ea217e` | D44(b) | 新增源码侧门 `check-source-doc-refs.py`（闸 17 → 18） |
| `02afcb6e` | D45 | 跨线程帧缺失的疑问关闭（分析单线程 ⇒ 那条路不存在），只订正措辞 |
| `3f29899b` | D46 | 帧先发布再展开 spawn 站点，`@spawn` 自/互 spawn 不再被扩展守卫拒；新增递归钉 |
| `fa65779d` | D49–D53 | 伪指令定位与写回族：`abiSizeSema` 改为上抛、三处注释实述、`spliceAtLoc` 补不可达断言 |
| `85eddd5a` | D93 | D36 的尾行“选项 (a) 仍待裁”作废（(a) 已落地，代码为证）；只订正记录 |
| `85eddd5a` | D94 | 盘点发现 28 条无行：8 条第二轮的已补（本表上半），20 条第一轮只有批次名，待办 |
| `1f9a08a2` | D95 | operand audit 跳过全部 z tag（实测 `tag=z_*` 零条）：docstring 与现状反向 |
| `615580de` | D95 处置 | 跳过集窄到标签类；修后 z 渲染 0→38、分歧 0；新门限：`z_condbr` 零渲染即 FAIL（合成转录验证有牙） |
| `1f9a08a2` | D96 | 判词已收回（2026-10-22 用户裁定设计如此）：行为不动，只要把理由写进不钉清单 |
| `63e53aa8` | D97 | `llvm_only` 矩阵的 `else` 让上游新增后端特性默认开启；候选是 comptime 断言或意图单测 |
| `bffc33c9` | D97 处置 | 改用 comptime 断言（反射 `Feature`）：未分类的 `*_backend`/`*_linker` 直接编不过；三组副本变异验证有牙 |
| `22ae2f4c` | 评估 #4（`assertions_on` 零读数） | 新门 `check-ir-verifier.sh`：旗标恒真、不在任何 `#if` 内、两个 `VerifierPass()` 均被它门住；闸 20 → 21 |
| `63e53aa8` | D98 | 已收回（2026-10-22）：`ice` 为 z_lower 私有且前缀指名 z_lower；上游无 ICE 助手，`panic` 合其惯用法 |
| `63e53aa8` | D99 | allowlist 六条理由是散文，一条也没引到具体拒降例；候选：引 `rej-*` ＋ 门断言存在 |
| `3e079545` | D108 | 读 drive 时消掉三处重复（`actorRetTyOf`、单一 state 指针、`abiSizeOrFail`）；线性流契约的结构化改法待排 |
| `f81a51f5` | D108 (a) | 合成拆成五个步骤，每步自持它造的指令与 `append`；`emitDriveSequence` 263 → 36 行；前置 ref 下沉 ⇒ `DriveRefs` 候选作废 |
| `61f2563a` | D109 | `PlanRun` 成为计划层的名字：35 个位置参数 → 7（5 个是 `run`）；`SpillPlan.slot_of` 的 9 行搬出／搬回由 `reset()` 取代（槽号原地存活）；`emitPlan` 362 → 326 行 |
| `931a1ccf` | D110 | spawn 合成拆成四个步骤（head／ctx／frame／result），各自自持 ref 与 append；编排保留顺序敏感的四段；303 → 141 行；三 sink 的 append 序列逐条不变 |
| `5ed80bf1` | D111 | `emitChild` 把块／内联块／循环三臂的四步协议收成一处；落点差异由 slot 自己命名；`emitBody` 343 → 312 行；decline 日志文本逐字不变 |
| `bfb74f97` | D112／D113 | 措辞表抽出为 `reportDeclineAtSource`（switch 体逐字节未动，reject 钉住的文案逐字再现）；`verifyLoweredAir` 在回滚路径上的理由补到调用处；`zLowerFnBody` 226 → 185 行 |
| `db14b2fe` | D114 | `FlatPlan.unreported_ref` 写明标记覆盖规划时的 AIR、越界即豁免、以及为何按构造成立 |
| `095061ed` | D115 | 槽指针对齐规则抽出为 `verifySlotAlign`（4 参数，规格进 doc）；`verifyEmittedBody` 176 → 143 行；终态与已测树 `8858e78b` 逐字节相同 |
| —（不计修） | D116 | 三段 census 是门锚点（`check-delivery-ladder.py` 任一层 0 槽即 FAIL），保持与各自阶梯同处 |
| —（订正，无代码改动） | D117 | “加日志级别早退”不成立：本编译器的日志级别是**运行期**过滤（`main.zig` 的 `--debug-log` scope 列表），comptime 谓词在 Debug 下恒真（省不下）、在 release 下恒假（会把 census 编掉） |
| `9d6ea333` | D118 | `emitSpills`／`emitDispatchSlots` 补 doc，写出“会 walk 的 prologue 步骤答 `!bool`”这条规则；纯注释，抽样 `spill` 17/17、`switch` 39/39 |
| —（纯文档） | D119 | 台账核查：三行“指纹冒充提交”就地订正、三行缺失行补齐、两表列头改为实述；D 编号与 U 表均连续 |
| —（本笔纯注释） | D120 | 九张 z 表的写者／读者／锁矩阵首见天日（新工具 `zcu-table-census.py`）：一条真缺口——`zCallReaches` 的锁前件无任何 doc 写，已补；其余八项有据不改 |
| —（本笔纯注释） | D121 | 六条 Sema→pass 发布/消费边的“谁保证先发布”首次成表：全有 miss 语义，无缺口；唯一硬断言（`z_drain_ranges`）与唯一反向边（`ensureFuncBodyUpToDate`）的规矩各自记录 |
| —（本笔纯注释） | D122 | 回滚对称性普查：39 个外部写点收敛到四类全局状态，四类全部对称，无第五处；两层 snapshot 与双重 `dropFrameKeys` 是幂等换防御；`z_frame_ty_of` 模板键的三处注释订正（原“永不被下游复用”在多实例下不成立） |
| —（新增门，无源码改动） | D123 | 发射顺序自检的三层分工首次成表；两处容器枚举相距五千行无门钉住 → 新门 `check-body-container-lockstep.py`（门行 20 → 21，三份变异各自红）；顺手清闸数口径（以 `run-reject.sh` 的门行为准） |
| —（门补强，无源码改动） | D124 | 订正 D123：容器枚举是三份（`container_tags` 是兜底那份，缺失最静默）；门加到三处全等，新增两份变异；闸数口径落进 `run-reject.sh` 顶部 |
| `726c5010` ＋ 本笔 | D125 | 六张 tag 表交叉矩阵：两条语义关系（`kept_void ⟂ emitted_nothing`、`dbg_arg_inline ∉ no_read`）无牙 → 两条 comptime 断言＋两份变异各自红；`emitBody` 兜底臂 doc 补“三条接力”；水线表从 `05cc22e1…` 刷到 `726c5010…` 并按实测重写读数 |
| `d2a7770c` ＋ 本笔 | D126 | 第三类（188 tag 补集）普查：doc 的“留在寄存器里”对副作用类为假 → 改写成“补集＋`tag_count` 兜底＋可见性检查兜底”；`audit_skip_tags` 与另两表的关系经权衡后**决定不设断言**（会阻止合法设计）并记明理由 |
| `c0fd05f4` ＋ 本笔 | D127 | `non_register_tags` 24 个成员的落点矩阵：17 具名臂 ＋ 7 具名拒绝 ＋ **0 透传**；“落点必须有名字”没门 → 新门 `check-tag-placement.py`（闸 21 → 22，两份变异各自红）；`kept_void_tags` doc 补边界（不是“所有无值 tag”） |
| `c0fd05f4` ＋ 本笔 | D128 | 同一张门的反向：臂 37 = container 10 ＋ non_register 24 ＋ 3 例外（`store`／`store_safe`／`switch_dispatch`，各带理由）；四条判据＋五份变异；顺手修掉门自己的假阳性（`std.debug.assert` 被当成两个 tag） |
| `ba4ee2b2` ＋ 本笔 | D129／D130 | `assertEmitOrder` 的结构引用清单漏了 `switch_dispatch`（同形状：`br.block_inst`）→ 加进同一检查，四腿**全量**证明零拒绝；同时说明“终结符不终止走查”为何不是遗漏；`non_register_tags` 改按机制分组（每组一行理由） |
| `f9b8ac68` ＋ 本笔 | D131 | 结构引用清单收进谓词 `structuralRefTag`／`structuralRefTarget`（清单只剩一处，比门更根本）；`verifyEmittedBody` 的 tag 知识四处清单普查；`blockTargets` 的隐式前提（输出体里没有源控制流）写进 doc；Δ0：四腿全量与上一棵逐项相同 |
| `ed60f541` ＋ 本笔 | D132 | D45／D46 逐条对**代码**复核：两条都已关闭（`processOneJob` 唯一调用点仍 `Id.main`、`z_expand_active` 零命中、两个 spawn 递归正例在册）；D46 段尾“仍开放”追加订正行；D76 同族四处 `concurrent` 措辞改成“本线程栈更深处的分析” |
| `ed60f541` ＋ 本笔 | D133 | 三条记录级观察逐条处置：`emitStation` 的 “child counter” → “child's pc slot”（假描述）；`countReads` 的二次项**量化**为 1100 站点 × 4418 AIR ≈ 486 万次 `walkUser`，收敛要改投递分级结果 ⇒ 归性能弧；诊断 census 结案（D117 已裁定 comptime 早退不可行） |
| `ed60f541` ＋ 本笔 | D134 | 坏味道六维普查（新仪器 `zlower-smell-census.py` ＋ 普查档）：大函数 20／长参数 8／深嵌套 5／长行 107／缺 doc 102／逃生口 88；DRY 真候选 5 对（drain 体枚举样板 4 份）；一致性三项均为有意分工；**一条真发现**：`emitBody` 的 18 个具名 decline step 用户不可见（待裁定） |
| `7c8255a4` ＋ 本笔 | D135 | D134 三条处置：`emit_shape` 带 step 名＋`Emitter.declineStep`（日志与报文同一变量，26 处；mutation 证词 `z_yield (mutation-probe)`）；`DrainBodies` 迭代器（`z_drain_ranges.iterator` 5→1，`capture` 签名收窄）；只补 `verifyBody`／`maxUnionTy` 两个 doc（另四个的契约已在返回 struct 上） |
| `b02bc076` | D108 改名 | `driveActorInner` → `emitDriveSequence`（无 outer、新家族四个兄弟同前缀）；全仓活引用一次扫完，`--verify-sweep` 无残留 |
| `4d8de9b1` | D108 (b) | `Sema.wantSafetyByMode` 成为模式级判据的唯一家（Sema 两份 ＋ pass 一份 → 一）；差异留在调用点；新单测钉四模式，unit 69 → 70 |
| `adb87eaf` | D99 处置 | 每条条目必须有可重跑的 pin（`tests-reject/…` 或用例外的 `source:…has(…)`），门逐条验；六条共 10 pin，摘要多一列 `pins=10` |
| `adb87eaf` | D100 | 做 pin 时发现：词汇表漏 `std.ztask` 一族（四条守卫在门外，含 `@Task()` 链上的四条）；两个候选待裁 |
| `d617c409`／`251da6f0`／`9e996f62` ＋ 本笔 | D136 | diff review 三条处置落地：删 AIR 层 `z_task_ty` 死 tag（9 个后端臂 ＋ 5 处 `z_lower` 列举，`tag_count` 222→221，单元测试从断言不可能状态改为断言真实状态）；`spawn_shape`／`drive_shape` 加载荷**只喂日志**（`@tagName` 使报文与钉文一字未变，四腿读数逐项相同）；三条 port note 落到现场（标量 `select`／tuple 零位字段不是 z 特有／删 `Zir.zig` 裸文档引用）。**附带一条判词订正**：R6-30 “`declineStep` 只盖住一半”不成立（四十处手写日志本来就不 mark，报文由 9 个外层 mark 点按构造命名） |
| `283db9a0`／`cd57da33`／`bca1f5f2`／`c7569934` ＋ 本笔 | D137 | P0 四条（会碎或指错方向的）：R5-01 `airSaveErrReturnTraceIndex` 的 0 路注释改写（两层判断：模块级 `error_tracing` 发射 vs 函数级 `has_error_trace` 安装；0 是死值；判词 中→低）；R3-02 `lowerDebugType` 的 tuple 分支为零位字段 forward（与 `lowerType`／`structFieldOffset` 三处一致；**探针写不出来**，靠一致性论证）；R2-02 `AstRlAnnotate` 拆三臂（`type_only` 取代 `none`，`@spawn` 用循环下标避免越界）；R1-01 `build.zig` 拒绝空版本元数据（实测空串 exit 1） |
| `fda8f00f`／`bf3f9305` ＋ 本笔 | D138 | P1 六条守卫补齐（同一形状：机制已对、隔壁没用）：`FrameLayout.audit` absent-locals 三条等式（R6-02，唯一能抓 `param_count` 偏短）；`UnenumeratedFieldReport` 溢出改 `@compileError`（R6-10）；`Survey.run` 两处 `debug.assert` → `assertAlways`（R6-11）与三张 drain 表长度等式（R6-12）；`emitBody` 两条 comptime 成员关系搬进七断言 comptime 块（R6-24，RF 不再丢）；**新门** `check-terminator-arms.py`（R5-04，闸 22 → **23**，两方向变异各自红；数字订正：11 处 consult 而非 12） |
| `f277528e` ＋ 本笔 | D139 | P2 七条（判据不在现场，全注释）：R5-02 删最后一处 `(review section 8)` 裸引用；R5-03 `llvm.zig` 唯一 panic 旁说明为何不用 `ice`；R5-05 “the one” → “one of the three”；R5-06 `Air.isZResidueTag` doc 写清 9 处 backstop（**不加门**：漏改会 panic 而非静默，与 R5-04 相反）；R6-01 per-body 前提写在计数器旁；R6-03 ctx 豁免改为指向 `emitSpawnCtx`（**否决机器化**：那里的无条件 `appendCall` 已由构造保证，再查一遗等于两个真相）；R6-25 兜底补上 `check-tag-placement.py` 里那句被引用多轮的判据 |
| `0bd84055` ＋ 本笔 | D148 | **全文注释普查（2,772 行注释、183 个 ≥5 行注释块、15 批逐块核对）—— 5 个发现，全部处置**。方法：先跑五个机械维度（backtick 符号存在性＝**0**、符号 above/below 方向＝**0**、与下行共享内容词的冗余＝1 假阳性、注释引用的 7 个仓库路径＝**全在**、97 条结构计数陈述筛出），再按 `awk` 提取的注释块分批人工读并核对代码。**发现**：① `max_body_nesting` 注释仍用 256/128/129 自我论证，而常量早已是 1024——`0006f9f4` 把实测写进了提交信息却没写进注释；② “Views rebuild on every call” 孤零零躺在 `PrologueSlots` 上方，讲的是 `airViewOf`；③ borrow 规则写 “see audit script” 不指名文件；④ `SpawnSite` 把 `ZSpawn` 的字段写成 `zcall`（真名是 `call`，`zcall` 是那个 `z_call` 指令索引的局部变量）；⑤ `verifySlotAlign` 结尾称“frame 自身对齐是记录在案的未决事项”——台账里没有这条记录，代码里 `alloc_align = max(task, frame)` 与 `frame_start = alignForward(...)` 早已做了，L5301 还明写 padding 已安排。①②③ 一笔、④⑤ 一笔。（④⑤ 与 D147 的这一笔分开：口径是“一笔一件事”。）**仪器第四次假阳性**：按“符号 + above/below”查方向时，`frame`/`body`/`visibility` 这些普通英文词被当成符号，报出 9 条全部为假；收紧到只认 backtick 后归零。**注释质量结论**：逐块核对下来，除上述 5 处，其余 178 个块的契约描述都与代码一致，包括若干自带“前提不在现场”声明的块（`emitSpawnCtx` 写明若那个调用搬出 prologue 就要回来改） |
| `cc892575`（代码未变，水线不动） | D147 | **`visit` 该不该拆 —— 结论：不该；四处样板消除 —— 试过后回退**。`visit` 361 行里约 **290 行是 tag 标签行**（一个臂列几十个 tag，每行一个），真正的代码约 70 行；20 个臂是**同一个动作**（把这个 `Data` 成员里的 Ref 交给三态操作）作用在不同布局上，而 `emitBody` 的臂是二十种**不同动作** —— 前者拆是“把一个动作切成二十份”，后者拆是“给每个动作一个名字”。分组依据是 `Air.Inst.Data` 联合体成员（物理布局不是职责），拆开就破坏“一个 Data 成员 ↔ 一个臂”这条唯一查找线索，注释的锚点也是它下面那串 tag。**顺带发现的真重复**：`aggregate_init`／`assembly`／`shuffle_one`／`shuffle_two` 四处几乎逐字的累积循环，抽成 `walkRefTable(base, count, ctx)`，构建过、558/558 也过 —— 但 `check-walk-lockstep.py` **FAIL**：四处各报 “`aggregate row without a decoding visit arm`”、“`ours visit reads []`, pin says `['ty_pl.payload+elem_idx']`”。原因：该门的 `TRAILING_TABLE` pin 的是 **`visit` 臂体里 `items[...]` 的表达式链**（`trailing_chains()` 扫臂体），读取搬进 helper 后臂体只剩一次调用、`count` 还是运行时值，门再也无法静态确认读了哪些槽 —— 而那正是门存在的目的（walk 读错槽＝静默错值）；门的边界文档早已写明这条规则。⇒ **回退**。教训：**那四处重复不是疏忽，是判据的载体**；消除重复之前先问“这重复是否正被某个门当作判据读”。另记：为本轮判断写的行数探针**连续错两次**（先把 209 个 tag 标签行当成 209 个臂，再把标签行算进前一臂的体，于是“41 行的大臂”其实是一行调用），最终结论靠读完全部 361 行得到 —— **“该不该拆”这种判断不该交给行数统计** |
| `cc892575` ＋ 本笔 | D146 | **`emitBody` 拆分（321 → 136 行，8 → 6 层）**。七个 20–40 行的大臂（`cond_br`／`try` 族／`z_call`／`z_yield`／`repeat`／`br`／`ret` 族／`switch_dispatch`）抽成同名方法，switch 变成一张“哪个 tag 归哪个方法”的表。**纯搬移**：方法体＝臂体换缩进，三个原本 fall-through 的臂改成 `return true`；四个 decline、label 分配顺序、发射顺序全部不动。**门是这次的头号风险**：`check-body-container-lockstep.py` 靠臂体文本里搜 `emitChild`/`emitBody`/`emitSwitch` 判“这个 tag 是否展开 body”，臂体一抽走就会把 `cond_br`/`try` 读成不展开（正是该门防的那类静默错误）⇒ 改为跟进**一跳**委托。**一跳不是全图，且试过递归后回退**：递归会顺着 `emitCallArm → emitStation → emitChild` 把 `z_call` 判成容器（`emitStation` 铺子体入口是全站点共用的机器）⇒ 门的区分力归零；一跳的语义是“这个臂把活交给的助手是否展开”，与“tag 是否携带 body”对齐。变异验证：删掉 `emitCondBrArm` 里两处 `emitBody` ⇒ 门 FAIL 并点名 `cond_br`。**停在 6 层是有意的**：剩下的深度全在 fallback 臂（所有无专臂的 tag 的落点），抽它需要三态返回区分“继续走”与“到此为止”，绕的弯比省下的两层更贵。另修正一处自己写错的 doc：`emitCallArm` 里“取号再传”的理由是 `emitStation` **自己也**从同一计数器取号（`guard_label`），不是“免得回 plan 里读” |
| `8e4c3123` ＋ 本笔 | D145 | **S4 判定 ＋ 横扫 ＋ 一个死字段**。横扫：三个新检测器跑遍我们改过的 16 个文件（113k 行），`small copies`／`orphan docs` **全 0**，含 `AstGen.zig`（14,431 行，z 方言改动最密）；上游命中（`llvm.zig` 19、`Sema.zig` 8、`Zcu.zig` 2）全部核过是上游形态——`llvm.zig` 那 19 对里 fork 新增函数 0 个。S4：字段-方法矩阵（24 字段/16 方法）判定 `Emitter` **不是**阶段混住（八个字段被 5–8 个方法读＝一个阶段的宽上下文），但测出 `result_ty` **零读者**（死字段，`5a0ee0ac` 已删）。探针第一版有 bug（`span()` 用全局 `masked` 收 region 内偏移）⇒ 伪造出“10 个字段无读者”的整齐假结论 ⇒ 记下判据：**结果太整齐就怀疑仪器** |
| `1ed7d8bf` ＋ 本笔 | D144 | **第二轮坏味道普查的三条处置**。S1 孤儿文档（`99346af4`）——`Emitter.body` 上挂着 6 段、`loop_switch_head` 上 5 段，字段早搬到 `PlanTables`／`Layout` 而文档留在原地；10 段各归其位，其中“read straight out of the task payload”一段不属于任何 `PlanTables` 字段而是 `Layout.yield_direct`（按字段配会配错成 `yield_slot`，那是相反的两件事）。S2 重复查找（`8c37e853`）——`childBodyId`/`childBodyIdAux` 在 `OrderWalk` 与 `Emitter` 逐字两份（Jaccard 1.00），合并到 `Survey`，14 调用点，净减 13 行；两份此前躲过普查是因为 duplication 节有 12 行地板。S3 命名（`cbd1bc4e`）——`optional_anyopaque_ptr_ty`→`opt_anyopaque_ty`，2 行；`rename-identifiers.py` 按设计拒绝“合并到既有名”。处置后 `orphan docs: 0`、`small copies: 0`；四腿 558/558、70/70＋23 闸、12+1、70/70 |
| `69089d14` ＋ 本笔 | D143 | **处置弧自我 review**（19 笔逐笔复审，不是再审上游）：12 笔实质改动中把每条注释的**可验证声称**对代码——`structFieldOffset` 零位 forward ✓、`SemanticVersion.parse` 拒 trailing dot ✓、`Builtin.zig:58` 的 `catch unreachable` ✓、`PerThread.zig:3043` 的空表 defer ✓。**无 bug**。两处记录：（1）我审门 `check-terminator-arms.py` 时误判 `DIRECT_ARM` 单行限制是缺口，变异后门立即点名——**门比审它的人以为的严**；（2）`ca6057a8` 的 set 注释只讲渐近收益，未讲常数成本反而高（drain 站点今天极少），已补。格式化 232 文件用**逐文件去空白哈希**验证，唯一差异是 trailing comma |
| `2b9c9a7b` ＋ 本笔 | D142 | P5 六条（杂项）——**28/28 OPEN 清零**：R1-02 CMake 依赖改 `rev-parse --absolute-git-dir` 并两处合一（不存在的依赖路径在 CMake 里是**静默无依赖**，不是错误）；R1-03 `EmittingLlvmModuleRequiresLlvmBackend` 降为 backstop；R1-04 **实测推翻起草假设**——`-fno-libllvm -femit-bin` 在上游走 self-hosted 能编，fork 报 `EmittingBinaryRequiresLlvmLibrary`，是**两个结果**而非同一结果早一步；R2-05 `z_call` 臂改转调（NOTE 里那句承诺变成结构）；R2-06 `zFnTopOrFail`；R3-03 删 `machine_ret_ty` 冗余写入，**删除前提经查证**（`AstGen.zig:4185` 拒无体 z_fn）；R6-31 `drains_used` 改 set；R6-35 写清锁的**边界**（表定义处已有规则，缺的是为何不扩散） |
| `1393a685` ＋ 本笔 | D141 | P4 两条（fmt 规约与卫生）：R2-03 `parser_test.zig` 补 5 条往返测试（344→349），覆盖 `z_fn` 声明/指针类型与 `z_call` 的三种形状；变异使 `z_call` 从错误 token 渲染 ⇒ 三条测试红，仪器被验证。R2-04 `tests/` 210/559→**0**（无 token 变化，558/558 仍绿），顺手清 `tests-reject`/`tests-probe`。**两个陷阱**：`zig test` 默认读 `zig env` 的 `std_dir`（构建快照）而非源码——改 `work/zig-src/lib` 再跑就是在测上一次构建；`fmt --check <dir>` 把不可 parse 的钉文文件（`rej-call-zmodifier.zig`）报成格式问题，必须逐文件数 |
| `20a48994` ＋ 本笔 | D140 | P3 三条（报文与命名契约）：R6-18 `spawnSkip*` 的 29 处 reason 从源码条件文本改为症状名（“条件的副本是代码的第二个陈述”）；R6-08 `.survey(else)`／`.emit_shape` 的括号改冒号——统一方向由钉文与 `tests/` 注释共同决定（它们本来就写的冒号）；R6-13 三个非 ICE 的 `assert*` 重命名（`checkLowered`／`checkEmitOrder`／`childrenOf`，第三个实为解码器），命名纪律写进 `assertAlways` doc。**重命名扫全仓时两个门各自报红**，正是纪律的现场验证 |
| `5e035077` | D100 处置 | 裁定 (a)：词汇表加 `std[.]ztask`，实测 45→**51** 条（比候选多两条）；六条全部 allowlist ＋ pin（五条 source、一条 `tests/actor-ret-encoding.zig`）；新 pin 形式 `pin: tests/…` |
| `12bdd494` / `66008c48` / `5dc240d2` / `59b3cfa4` | D94 处置 | 第一轮 20 条发现逐条考古到四笔提交（批次名→提交表＋逐条证据表补在下节）；批次名不再不可检索 |
| `c8b9d0e7` | D101 | 构建系统 delta（`build.zig` ＋ `CMakeLists.txt`，+103/−32）从未以代码身份审过；补逐 hunk 表（含四条有意无钉的理由）＋ 新门 `check-build-config.sh`（闸 21 → 22） |
| `c8b9d0e7` | D102 | `-Dversion-metadata=` 空串 ⇒ `0.15.2+ztask.`（非法 build metadata）；今天不可达，一行候选待裁 |
| `a247dac7` | D1 根因处置 | 10 个 Part banner 改语义小节名（剩 9 个空号，导航图仍在列它们；而那套编号已无任何引用者）；新增门 `check-section-map.sh`（闸 22 → 23），导航图 ↔ banner 内容与顺序、重名、空节三项可检 |
| `2db36e6d` | D103 | 退役旧 lowering 路时删光 `Survey.isLive` 的六个调用点却留下方法（4 行）与两处 doc 指针；尺寸普查测得 243 个函数里唯一零引用者；候选：删方法＋改 doc（与 `emitPlan` 切分同批重建） |
| `7c8a0259` | D104 | 系统 `zig fmt` 把 13 处 `.@"z_call"` 去引号 ⇒ 构建在 `Zir.zig`／`ZonGen.zig` 解析失败；改用 `./zig fmt`（fork 关键字表）；同笔修掉 `Walker` 成员体 450 行的 4 格偏差（自 `2096951c`）；`check-build-config.sh` 改用 `$ROOT_DIR/zig` |
| `13727253` | D103 | 删除零引用的 `Survey.isLive`（4 行）与只被它读的 `orig_inst_count` 字段；`body_of.reset` 容量就地取 `sema.air_instructions.len` |
| `9fdbe239` | 拆分 | `emitPlan` 1,134 → 957：`PlanTables` ＋ `planTables`（站位解码 / 交付策略 / 容器表 / 存储表） |
| `53682685` | 拆分 | `emitPlan` 957 → 750：`Layout.init` ＋ `childSlotSummary`（帧布局与“谁不占帧”的判定） |
| `df1e5f07` | 拆分 ＋ D105 | `emitPlan` 750 → 634：`rewriteFunctionStorage`；同笔修 `audit-borrows.py` 把参数当返回的误报（只读返回类型，三份变异验证） |
| `f4acc38d` | 拆分 | `emitPlan` 634 → 429：`CrossSuspend`（溢出物化 + 派发槽指针 + 三种交付读改写，10 参 `placeReads` 缩成 6 参方法）＋ `reportFrameBytes` |
| `47fb6e77` | 拆分 | `emitPlan` 429 → 396：`Params` ＋ `splitParams` ＋ `rewriteTaskPseudo`（三个 `undefined` 局部变有名结构） |
| `6839758e` | D106（B） | `emitPlan` 396 → 387：`BodyPrologue` 合并 11 参自由函数与 13 字段结构；`redirectUses`/`loadRedirect`/`payloadStatePointer`；`placeReads` 10 参→3；`BodyParams`/`lowerTaskPseudo`/`loads_by_user`/`store_by_def` |
| `d576f75e` | D106（C1） | `emitPlan` 387 → 362：`Emitter` 13 个转发字段换 `tables`/`layout` 指针（34→23 字段），`emitPlan` 9 个别名消失 |
| `2c7ba4f4` | D106（C2） | `SpillPlan.users` → `OrderWalk.users`（全 pass 反向边索引），`spillAnalyze` 取 `*OrderWalk` |
| `906ece8b` | D107（a） | `expandSpawnOne` 480 → 306：解码半变 `SpawnSite.decode`（`?SpawnSite`、拒绝先于分配、三列表归 `deinit`） |
| `96e6e5fa` | D107（b） | `decode` 138 行无嵌套：子帧查找 → `resolveChildFrameType`（互斥协议一个家）；三种拒绝共一行 `spawnSkipLog`；工具认 `inline fn` |

**2026-10-23 补表（第一轮 20 条，逐条考古）**：D94 说这 20 条“只有批次名”，而批次名在 git 里不可检索。
逐条核到提交后，真正的结构是：**20 条落在 4 笔提交上**——缺陷不在修复本身，而在“批次 → 提交”这层映射
从未写下来。先把映射写下来（批次名从此可查），再逐条列证据。

| 批次名（处置行原文） | 提交 | 批次内的发现 |
| --- | --- | --- |
| `Batch A`（注释与文字） | `12bdd494` | D1 D2 D5 D9 D14 D21 D23 D25 D28 D29 D31 D33 D37 |
| `Batch B`（代码清理与死码） | `66008c48` | D3（注释半）D4 D7 D11 D12 D16 D18 D24 D26 D39 |
| `数据模型批次` | `5dc240d2` | D10 D20 D22 D27 D30 D36 |
| `审计/诊断批次` | `59b3cfa4` | D6 D19 D32 D34 |
| `U20 单元记录` | 非提交：D6 在 U20 的交叉回答；落地在 `59b3cfa4` | D6（回答半） |

| 发现 | 提交 | 核到的证据 |
| --- | --- | --- |
| D1 | `12bdd494` | `-S'Part 4: classified rejection gates'`：空 banner 与导航条目同笔删除 |
| D2 | `12bdd494` | `-S'~60 @ptrCast'`：计数改成不带数字的表述 |
| D3 | `66008c48` ＋ `e93ead69` | Batch B 在字段 doc 点明“只喂 rollback 日志”；两相合并把三 flag 并成 `ZFnRecord.lowered` |
| D5 | `12bdd494` | hook doc 从“钩子之后 pass 不再触碰”收窄为“在承载它的那条臂内” |
| D6 | `59b3cfa4` | `verifyBody` 改为复用 `assertChildren`；窗口边界统一为 `container {s} %{d} does not decode` |
| D7 | `66008c48` | `pc_ptr_ty_ref`（类型 ref）与 `pc_field_ptr`（值 ref）拆名 |
| D10 | `5dc240d2` | `child_r_ty` 降 `const`；判据改为 `resolveIesUnion(...) == null`，写回局部的死赋值删除 |
| D11 | `66008c48` | `child_result_ref` → `child_frame_ref`、`null_ref_arg` → `result_ref_arg` |
| D12 | `66008c48` | 两个 `appendSlice` 挪到所有 null 出口之后（errdefer 仍只盖 OOM） |
| D16 | `66008c48` | `ZSnapshot.capture` 前两笔分配各跟 `errdefer`；`verifyEmittedBody` 半条已证伪并撤回 |
| D20 | `5dc240d2` | 新增 `CondArm{then_body, else_body}`，`condArmOf` 改收窄枚举 |
| D21 | `12bdd494` | 末句改为“the reason text is the only record of the step” |
| D22 | `5dc240d2` | 补 `!= .func ⇒ spawnSkip("the spawn callee is not a function value")` |
| D23 | `12bdd494` | `-S'conventions 7.1'`、`-S'Spec chapter 4'`、`-S'Spec 1.1'` 三条引用同笔清零 |
| D27 | `5dc240d2` | 删前置 `.find`，改用 `.replace` 的 `found` 判成员性（用户遍历两遍降一遍） |
| D30 | `5dc240d2` | 三处 `!found` 先查 `unreported_ref[user_idx]`，逐字扫描降为 O(1) 查表 |
| D31 | `12bdd494` | 源码最后一处 `oracle` 改成 `the rendering` |
| D32 | `59b3cfa4` | `planAudit` 成员读取改 `orelse return "tabled body without readable members"`；owner 检查提到读取之前 |
| D34 | `59b3cfa4` | 站点循环补 `cont_label.contains` ⇒ `"site without a continuation label"`；`.?` 处注记已证 |
| D39 | `66008c48` | `yield_count` 声明与自增同笔删除（`z_yield_count` 是另一标识符，未动） |

考古方法记一笔，便于复核：先用 `git log -S'<该处置必然动到的串>'` 收窄到候选（如 `-S'pc_ptr_ty_ref'`、
`-S'Part 4: classified rejection gates'`），再 `git show <候选> -- src/z_lower.zig` 里看那条 hunk 是否就是处置
描述的改动。二十条全部一次命中，说明当初的修复确实各归一笔——缺的只是这层映射。

**2026-10-24 补表（台账核查）**：把台账本身当代码查了一遍（D1–D118 编号是否连续、每行“提交”能否解析、
U 表是否连续）。结果：编号无缺（核查时 131 条条目 = 118 个编号 ＋ 13 个“处置／续”小节；本节自己即第 119 个）；U1–U61 连续
（多出的 `U37+` 是显式补充行）。三处缺口按下表补齐；另有三行把**构建指纹**写进了“提交”列，已就地订正
（`e7200aa4`→`3e63feb1`、`8f327130`→`e904d5ca`、`e06f068c`→`048bcdd3`，原指纹留在括号里）；两张表的
末列头也改为实述“读到（提交或指纹）”——第二轮的行本来就记指纹（见上文“读到的提交：`e5e9d86b`（指纹）”），
一个列头两种含义正是核查时最容易读错的地方。

| 提交 | 发现 | 处置 |
| --- | --- | --- |
| `80334419` ＋ `ecc1bc43` | D15 | 有日期处置却无行：`visit` 的 `.z_spawn` 臂注释写清“只解前四槽”的机理边界（③，`80334419`）；解码搬进 `extra()` 并登记门的 `ZSpawn` 行（①，`ecc1bc43`；`extra_rows` 33→34）（指纹 `f20f6870`） |
| `fa65779d` | D50 | 有日期处置却无行：四处“残留 ⇒ codegen `todo()`”改成实述（pass 侧 decline、codegen 侧 `zPseudoResidue`） |
| `fa65779d` | D52 | 有日期处置却无行：`emitDriveSequence` 的“按 actor 签名键控”改成实述（每次编译一种 `@Task()`，帧属于实例） |

## 覆盖表（第二轮）

| 单元 | 行区间 | 函数 | 状态 | 读到（提交或指纹） |
|---|---|---|---|---|
| U25 | 1-460 | Part 1 banner、布局常数、`structFieldIndexByName`/`variantIndexByName`/`TaskHead`、Part 2 头、`PrologueSlots`/`assertPrologueSeeded`/`prologueSeedsField`、`airViewOf`/`tagOf`/`dataOf`/`dataPtrOf`/`setTag`/`setPayload`、`BodyRef` 头 | ✅ 已读 | `e896741e` |
| U26 | 460–958 | `BodyRef`/`BodyCursor`、`ice`/`gateFail`/`assertAlways`、`TerminalSeq`/`resolveTerminalHook`、`assertHookIsLastTouch`/`emitTerminalSequence`、`verifyLoweredAir`/`verifyBody` | ✅ 已读 | `e06f068c` |
| U27 | 960–1690 | `FrameLayout`/`FrameAccess`/`ParamLoad`/`ResultPointer`/`EntryDispatch`、`zLowerFnBody`（两相＋D8＋残留）、`countZPseudos`/`firstResidueTag`、`surveyBodyMembers`、`compChildCall` | ✅ 已读 | `1d397fa0` |
| U28 | 1690–2450 | `decodeStationSite`、`ZSite`、`Walker`（spawn 记录解码 / loop 尾判据）、`collectUnenumerated` | ✅ 已读 | `1d397fa0` |
| U29 | 2450–3160 | `ZSnapshot`、assert 族、`Survey`、`expandDrive`、`decodeDriveChain` | ✅ 已读 | `d5f17fdb` |
| U30 | 3337–4185 | `emitDriveSequence`、`Arm`/`PseudoLoc`/`sameBody`/`CondArm`、`findUnskipped(Rec)`、`locatePseudo{Body,Rec}`、`condArmOf`、`singleBodyWindow`/`ownBodyOf`/`writeOwnBody`、`drainRangeOf`/`ownerBodyOf`/`writeDrainBody`/`writeSwitchBody`/`writeBodyAt`、`spliceAtLoc`/`clobberPseudo`、`expandResumeOne`/`expandCancelOne` | ✅ 已读 | `3e63feb1` |
| U31 | 4216–4726 | `expandSpawn`、`expandSpawnOne` | ✅ 已读 | `e5e9d86b` |
| U32 | 4726–6290 ＋ 6543+ | 标签集与 comptime 审计、`TryLowered`/`FlatPlan`、`OrderWalk.walk`、`lowerTries`、三条晋级判据（`spillAnalyze`/`allocStaysOnStack`/`blockStaysOnStack`/`pseudoReadsStayInRun`）、`payloadWindow`、`scanUnreportedRefs`/`dataHoldsRef`/`auditPrintedOperands*`、`walkUser`/`placeReads`/`collectBodyTagged` | ✅ 已读 | `93ba0a83` |
| U33 | 6290–6600 | `auditPrintedOperands*`、`planBuild`（标签/站点/join）、`planAudit` 十条理由、`PseudoTarget` 与 `storeDeliveryOk`/`directDeliveryOk` | ✅ 已读 | `56c86d3d` |
| U34 | 6600–7460 | `collectBodyTagged`、`Emitter` 全体助手、`emitCancelGuard`/`emitYieldRejoin`、`emitStation`、`emitBody` 十四臂 | ✅ 已读 | `d6d3404b` |
| U35 | 7460–8060 | `blockTargets` 族、`VerifyVisibility`、`dominatorIntervals`/`intersectDominators`、`verifyEmittedBody`、`resolveIesUnion`/`zFnTaskType`/`naturalPtrType` | ✅ 已读 | `c0200f73` |
| U36 | 8132–8372 | `planBegin`、`orderWalkFor`、`LayoutSignature`（capture/verify）、`planWalk` | ✅ 已读 | `9acc76f6` |
| U37 | 8372–8900 | `emitPlan` 前半：计划层→站点解码→投递三档→容器/局部/产额槽→跨挂起分析 | ✅ 已读 | `dd20e838` |
| U38 | 8900–9504 | `emitPlan` 后半：帧定稿与发布、spawn 展开＋签名核对、序言、体展开、派发、尾巴、`verifyEmittedBody` 回填 | ✅ 已读 | `8f327130` |
| U37+ | z 栈扩面 | `Sema.zig` z 面、`Zcu.z_ctx_validated`、`lib/std/ztask.zig` | ✅ 由 U39–U43 覆盖（办公室）；本机对账见 U54 | `f5fe060c` / `87deb7f6` |
| 上游残差 | `src/**` ＋ `lib/std/**`（除 `z_lower.zig`） | 34 个文件、+3343/−82 的 z hunk：钉子在不在（门/语料/结构） | ✅ 已读 | `dc4a16f2` |
| U39 | Sema 6931–7530 | `zGetActorRetTy`、`zEvalGenericRetTy`、`zRecordUserRetTy`、`zUserRetTyOfInnerCall`/`zUserRetTyOfCallee`、`zSpawnResultAgree`、`zGetTaskTypes`、`zGetTaskInfo`（钩子校验）、保留字段护栏、`zFailIfComptime` | ✅ 已读 | `f5fe060c` |
| U40 | Sema 7530–8010 | `failZFnOrdinaryCall`、`zirZYield`、`zirZDeferDrain`、`zirZTask`、三个类型节点、`zirZResumeCancel`、`zCallRecordEdge`/`zCallReaches`、`zCallExpand`、`zirZCall` | ✅ 已读 | `f5fe060c` |
| U41 | Sema 8010–8240 | `zirZFieldCall`、`zirZSpawn`（join 骨架、OOM 臂、ctx 两种形状、错误迹） | ✅ 已读 | `f5fe060c` |
| U42 | Sema 交叉面 | 隐藏参数、`funcCommon` 注册、`analyzeCall` 的 z 分支、IES 影子实例、强制门 | ✅ 已读 | `f5fe060c` |
| U43 | `Zcu` ＋ `std` | `Zcu` 的 z 槽位/表、`lib/std/ztask.zig` | ✅ 已读 | `87deb7f6` |
| U44 | AstGen z 面 | 两个保留字、隐藏形参、分类扫描、五个原语与排水发射、ZIR 载荷/打印 | ✅ 已读 | `61934309` |
| U45 | AIR 支撑面 | `Air.zig` 标签与查询、`print.zig`、`types_resolved`、`Legalize`、`Liveness`/`Verify` | ✅ 已读 | `1f3d2a10` |
| U46 | 后端面 | `codegen/llvm.zig` 的 z 处理与残渣回退、五个被裁后端 ＋ C 后端的回退臂、`-fno-llvm`/`-ofmt=c` 的裁剪行为 | ✅ 已读 | `4a44a205` |
| U47 | 类型身份面 | `InternPool` 的 `is_z_fn` 与两处实例化传递、`Type.isZFn`/`actorAbiHiddenStart`/`fmt`、Sema 声明期返回改写 | ✅ 已读 | `e4f78767` |
| U48 | 状态面 | `Zcu` 的 z 边表/单例生命周期与锁、pass 调用点、单线程事实、回滚与发布-撤回 | ✅ 已读 | `67eb2857` |
| U49 | 门禁面之一 | `run-reject.sh` 校验电池、注解检查、guard 覆盖与 allowlist、pseudo-residue 门、两道锁步门的谓词自检 | ✅ 已读 | `564d6f7e` |
| U50 | 门禁面之二 | 环形携带／投递阶梯／调度形状／操作数审计／借用审计的锚点与门限面 | ✅ 已读 | `449a5e2c` |
| U51 | 纪律工具之一 | 源码索引／表达式事实／CLI 模式与基线夹具、重命名工具的不变量与覆盖面 | ✅ 已读 | `84a6ddb7` |
| U52 | 引擎面 | `run.sh` 的判词/绿集/记账不变量、崩溃判定、陈旧指纹、缓存隔离与运行纪律 | ✅ 已读 | `f28eb820` |
| U53 | 构建面 | `build.sh` 的两种深度与成功才写戳、`source-stamp.sh` 的指纹范围与陈旧判定 | ✅ 已读 | `dd487fce` |
| U54 | z 栈对账（本机） | U39 三条承重结论逐条实测 ＋ 保留字段护栏五形状探针 ＋ `zSpawnResultAgree`/`zEvalGenericRetTy` | ✅ 已读 | `b003f45e` |
| U55 | 3436–3825 ＋ 747–860 ＋ 4293–4322 | `expandDrive`／`DriveDecode`／`decodeDriveChain`／`emitDriveSequence`／`emitTerminalSequence`／`spliceAtLoc`／`clobberPseudo` | ✅ 已读 | `3e079545` |
| U56 | 9835–10160 ＋ 5865–5948 ＋ 6889–6964 ＋ 8575–8700 ＋ 8821–8834 ＋ 9089–9103 | `emitPlan` 的计划层（五张表与重建路）＋ `planBegin`／`PlanRun`／`planWalk`／`planTables`／`lowerTries`／`planAudit` | ✅ 已读 | `61f2563a` |
| U57 | 4837–4977 ＋ 4604–4836 ＋ 4979–5230 | `expandSpawnOne` 全文、`SpawnSite.decode`（含两处按索引后填的结构保证）、四个新合成步骤 | ✅ 已读 | `931a1ccf` |
| U58 | 7702–8044 | `emitBody` 全文：二十个臂与控制流交接（容器臂、`cond_br`、`try` 族、`br`／`ret`、switch 两臂、`trap`／`unreach`、尾 join） | ✅ 已读 | `5ed80bf1` |
| U59 | 1380–1605 ＋ 2827–2900 ＋ 2773–2820 ＋ 937–1010 ＋ 3023–3033 ＋ 75–101 | `zLowerFnBody` 全文、`assertLowered`、`ZSnapshot`、`verifyLoweredAir`／`verifyBody`、`dropFrameKeys`、`DeclineReason`／`declineMark` | ✅ 已读 | `bfb74f97` |
| U60 | 8441–8616 ＋ 8618–8700 ＋ 7950–8010 | `verifyEmittedBody`、`blockTargets`、`dominatorIntervals`／`VerifyVisibility`、`verifySlotAlign` | ✅ 已读 | `095061ed` |
| U61 | 9277–9496 ＋ `blockStaysOnStack`／`allocStaysOnStack`／`pseudoReadsStayInRun` | `Layout.init` 全文（13 步：组序、五条阶梯、三段 census、spill、child、tuple） | ✅ 已读 | `095061ed` |

## U25 记录（1–460）

范围：Part 1 banner（D1 后的形态）、布局常数族、`structFieldIndexByName`、`variantIndexByName`、`TaskHead`
（Q1 后形态）、Part 2 头、`PrologueSlots`/`assertPrologueSeeded`/`prologueSeedsField`、`airViewOf`/`tagOf`/
`dataOf`/`dataPtrOf`/`setTag`/`setPayload`、`BodyRef` 头部与其不变量注释。

结论：**TaskHead 族的 Q1 改造实现与处置行一致**——`resolve` 返回 `TaskHead`（不再 `?`），六次
`fieldIndex(...)` 各自 `orelse ice(...)`、索引漂移 `ice` 点名双方值、类型断言（`u32`/`bool`/tagged union/
pointer）全部改 `ice`，`variantMatches` 已删（`variantIndexByName` 直接返回索引，比较在 `resolve` 内做，
标签与常量同时出现在报文里）。三处消费点（`decodeDriveChain`、`expandSpawnOne`、`zLowerFnBody` 的存在性检查）
都不再有 `orelse` 分支——与"头类型由编译器自己的 `lib/std/ztask.zig` 声明 ⇒ 漂移是编译器 bug"一致。
`resolveFields` 仍在 `unionTagType` 之前（只有解析过的 union 才有标签），注释与实际顺序相符。

### D44 源码注释又引 doc 文件（两条）· 注释与实现一致 · 低危

- **症状**：`197` 行 `` (`docs/zpass-policy.md`, "In-process failures") ``、`1480` 行
  `` 见 `docs/zpass-policy.md` ("Diagnostics") ``。两条都以"doc 文件＋节名"代替规则本身。
- **机理**：这正是 D23 裁定过的形状（源码注释不引 doc，规则写进注释），但 D23 只做了一次性人工横扫、
  没配门；两条都由处置落地时新写（`96d596df` 的 Q1、`59c9d24c` 的 D43），所以同一形状随新代码长回来。
- **处置候选**：(a) 两条改实述（与 D23 同形）；(b) (a) ＋ 新增源码侧门（扫 `work/zig-src/src/z_*.zig` 注释里的
  `docs/` 与 `*.md`），把"别再长回来"变成机械判据——第一轮的 `check-spec-refs.py` 就是 (b) 的先例。
- **2026-10-20 处置（取 (a)，指纹 `e06f068c`）**：两条都改成规则实述，源码不再出现 `docs/` 或 `*.md` 指针
  （`grep -n "docs/\|\.md\b" work/zig-src/src/z_lower.zig` 无输出）。197 行改为"分歧本身才是 bug，decline 会
  把 'not supported yet' 报给不该被指责的代码"；1480 行改为"这是条件行而非诊断，故留在 debug 日志后；
  要常开就得自配门"。水线：正 553/553、拒 63/63 ＋ 17 闸 `rc=0`、单元 64/64、探针 8/8（`docs/zpass-open-issues.md`
  的"现行水线"已同步到 `e06f068c`）。
- **候选 (b) 未取**：源码侧的 `docs/`/`*.md` 指针门（加则 17 → 18 闸）等你裁。
- **2026-10-21 候选 (b) 落地（闸 17 → 18，撤回“未取”）**：你裁“上”，并明确“以后不要再出现此类回归”。
  新门 `work/tools/check-source-doc-refs.py` 接在 `run-reject.sh` 的 spec-refs 门之后（两条是同一规则的两面：
  测试注释不引节号、源码注释不引 doc 文件）。判据不是“出现 `docs/` 字样”：上游文件真会引它自己的文档
  （`docs/LangRef.html`、`docs/protocol-v2`、`docs/pack-format` 等 22 处都在上游代码里），所以门改为“点到了
  **本仓 `docs/` 里存在的 `.md` 文件名**”，范本从 `docs/` 目录运行时现取（198 个）→ 对上游零误报，对 z 面全覆盖
  （含上游共通文件里的 z 注释）。两个范围地板防“扫了个空而全绿”：`docs/` 里无 `.md` ⇒ FAIL；`z_lower.zig`
  不在扫描集 ⇒ FAIL（扫 171 个源文件）。三道自测：① HEAD 干净（rc=0）；② 把 D44 的两条历史形状与一个
  只有文件名的形状（`zpass-final.md`）同时注回 `z_lower.zig`，门同时点名三行；③ 坏 root 与空 `docs/`
  分别触发 scope/docs 地板。源码零改动，无需重建；水线重测在新指纹 `5b7ae684…`：正 **555/555**、
  拒 63/63 ＋ **18** 闸 `rc=0`（`source doc refs OK: 0 occurrence(s) over 171 source file(s), 198 doc(s)`）、
  单元 64/64、探针 8/8。

### 记录级观察（U25，不算发现）

- `fieldIndex` 与 `structFieldIndexByName` 只差在"断言 expected"这一层，名字没体现；读 `_ = fieldIndex(...)`
  时容易当成纯查找。（未改，记录备查。）
- `TaskHead.resolve` 每次调用做 6 次名字线性扫描 ＋ 一次 5 元素 variant 表构造；头只有 6 个字段、
  调用点在每个 actor 体一次，成本可忽略，故不引入缓存。
- `setPayload` 的 tag 集与读者侧 payload 编码逐一吻合（`block`/`loop`/`dbg_inline_block` ⇒ `ty_pl`；
  `cond_br`/`@"try"`/`switch_br`/`loop_switch_br` ⇒ `pl_op`），`try_ptr` 虽走 `ty_pl` 但不是容器、从不被改写；
  9 处调用的目标 tag 全在集合内（796/821/3351/4059/4072 为 block，3751/3757/3878/3938 为容器 owner）。

## U26 记录（460–958）

范围：`BodyRef`/`BodyCursor` 全族、`borrowBody`/`bodyRefOf`、`ice`/`gateFail`/`assertAlways`、`appendFieldPayload`/
`actorFieldRef`、`TerminalSeq`、`resolveTerminalHook`、`appendTerminalHookSlot`、`fieldPtrBase`、`assertHookIsLastTouch`、
`emitTerminalSequence`、`BaseRefs`/`actorRetTyOf`、`verifyLoweredAir`/`verifyBody`。本单元的改动来源：`16a38f71`（Q2）、
`59b3cfa4`（D19 tripwire 加宽）、`8c2a7a64`（D40 drain 覆盖）、`12bdd494`（注释）。

结论：**处置与实现一致，无新发现**。逐项核对：

- **D42 视图窗口**：`emitTerminalSequence` 两处 payload 回填都是"size 走读 → `ensureUnusedCapacity` →
  `appendSliceAssumeCapacity` → `setPayload`（活取 `dataPtrOf`）"，中间不持任何 `Air` 视图；`verifyBody` 的
  `airViewOf` 只在无 append 的读循环里用。
- **`outer_else` 容量**：带 canceling 时 3（`cancel_ptr`/`is_canceling`/`done_block`）＋ hook 2 ＋ join 1 ＝ **6**，
  与注释的"Six is exact"一致；不带时 1＋2＋1 ＝ 4，数组仍是 6，写入下标最大 3。无越界。
- **`verifyLoweredAir` 的锁**：主体在 `comp.mutex` 之外校验，drain 表在锁内迭代；`verifyBody` → `assertChildren`
  全程不取 `comp.mutex`（`assertChildren` 2571–2580 只读 tag/data/extra 切片），**不会自锁死**。锁内 panic
  无风险（进程即退）。
- **Q2 断言的前件（第五问）**：这是本单元的重点。断言是 `z_ctx_validated != ctx_ty.toIntern() ⇒ ice`，而 `ctx_ty`
  在 pass 侧来自**任务头的 `ctx` 字段类型**（`3227`/`4413`：`task_ty.fieldType(z_task_field_ctx, zcu)`），
  头类型是 `zcu.z_task_ty` 的单槽记忆（第一个用到 z 特性的文件定下）。所以断言成立的前提是"整个编译只有一个
  ctx"。**实测确认**（此前只有论证）：
  - 代码依据：`zGetTaskTypes` 的 `pt.doImport(file_scope, "root")` 命中 `PerThread.zig:1985` 的
    `if (mem.eql(u8, import_string, "root")) break :m zcu.root_mod;` —— "root" 是**编译根模块**，与来源
    file scope 无关，故 `ZTaskContext` 只可能取根模块那一个。
  - 探针（两模块、各声明一份结构相同的 `ZTaskContext`、各带 `on_finish` 打印自己的名字；见
    `tests-probe/multi-module-context/`）：编译 rc=0、运行输出 **`hook=A` ×2**，即跨模块的 z_fn 也用根模块的
    ctx 与钩子，无 ICE；这正是 Q2 断言想要的"单槽即全部真相"。
  - 规格依据：`docs/zpass-final.md` §1.3 的标题与 §5.1 第 1 步写的都是 **root** `ZTaskContext`，与非根模块
    声明无关，实现与规格一致。
- **`bodyRefOf` 的减法**：现行 18 行只做"切片 → 偏移"，旧体（69 行）的成员遍历职责已挪到 `ownerBodyOf`
  （U30 复核是否有遗漏职责）。

### 记录级观察（U26，不算发现）

- **模块级 `ZTaskContext` 被静默忽略**：非根模块声明同名类型不报错、也不生效（探针即此形状）。规格只承诺 root，
  故不算缺陷；但"用户写了 `on_finish` 却永不调用"这一面值得在 `z-guide.md` 里有一句（是否补，待你定）。
- **`@spawn`＋`@resume` 而无 `@yield`/`z_call` 的 z_fn 被拒**，报文 `z_fn must contain z_call or @yield`。
  这是 `docs/zpass-final.md` §1.1 分类约束的原话（compositor＝含 `z_call`、leaf＝含 `@yield`、"完全无 z 元素
  ⇒ 编译错"），原语表里的 `@spawn`/`@resume`/`@cancel`/`@task` 不构成分类，故报文准确、非部分枚举。**不记发现**。
- **`ice` 的 doc 只描述了一族**（"lowering tables 被误读或回滚时有活句柄"），而 Q1 之后另有两族也走 `ice`
  （任务头漂移、ctx 校验失败）。措辞仍能覆盖（都是"读错了自己或另一个编译器文件的声明"），故不改；
  若后续再出现第三类，应把 doc 改成按"谁能修"分族（与 `zpass-policy.md` 的三桶对齐）。

## U27 记录（960–1690）

范围：`FrameLayout` 全族（含 4 个单测）、`FrameAccess`/`emitFrameAccess`、`ParamLoad`/`emitParamLoad`、
`ResultPointer`/`emitResultPointer`、`EntryDispatch`/`emitEntryDispatch`、`walkAbstainNote`、**`zLowerFnBody`**、
`countZPseudos`/`firstResidueTag`、`switchArmOf`/`surveyBodyMembers`、`compChildCall`。改动来源：`e93ead69`
（两相）、`e7caa363`（D8）、`59c9d24c`（D43）、`16a38f71`（Q2 存在性检查）、`8c2a7a64`（drain 体）。

结论：**处置与实现一致，无新发现**；本单元另抓到一处我自己留下的重复段落（见下"更正"）。

- **混用守卫（两相流水线的核心判据）**：`z_call_count < z_spawn_count` ⇒ ice；`z_yield_count > 0 &&
  z_call_count > z_spawn_count` ⇒ ice。前者**不可达**：Sema 把 `Air.ZSpawn.call` 建成 `.@"z_call"`
  （`Sema.zig:8189-8195`），每个 `@spawn` 恰贡献一个 z_call，故恒有 `call ≥ spawn`；后者只在前端放行了一个
  它自己禁止的体（源码 `z_call` ＋ `@yield`）时触发。两者都是"两层对同一个程序意见不一致"的 ICE，与注释一致。
- **两相收敛**：`expandDrive` 每轮 `findUnskipped` 取一个未跳过者，展开成功即改写、失败即记入 `skipped`
  ⇒ 每轮必有进展，有限步终止，无需上限（注释"converge with no cap"成立）。每轮起始的
  `verifyLoweredAir` 是 O(指令数) 的 tripwire ⇒ 整体 O(sites × insts)，是有意为之且注释写明。
- **D8 的现状**：`pseudos_none` 随两相重构消失 —— 认领条件不再是计数器，而是"`emitPlan` 不 decline 的无站点体"。
  也就是说 D8 的修复现在挂在发射器对"零站点"的处理上，由两个转正用例（`zfn-pruned-yield.zig`、
  `zfn-pruned-yield-actor.zig`）与 553 钉住。计数器如今只服务三处：混用守卫（call/yield/spawn）、
  展开开关（spawn/resume/cancel）、诊断行。
- **Q2 的入口检查**：`is_z_fn and zcu.z_ctx_validated == .none ⇒ ice`，只查存在性、不读任务字段表
  （否则 inferred-error-set 的 spawn 重入体会在 `fieldType` 上拿到 `.none`，即 office 那个 6 例回归）✓
- **残留报告三路**：已失败编译 → `log.debug` + `error.AnalysisFail`；干净编译且**有残留** → 报残留标签；
  干净编译且**无残留**（回滚到从无伪指令的体）→ 报 "this z_fn" + decline 类别。`countZPseudos` 与
  `firstResidueTag` 同集（五个），`z_task`/`z_task_ty` 刻意计入**前者之外的**诊断行。
- **`surveyBodyMembers`**：`.drain_body` 直接按 Sema 记录的 range 借句柄；`.case_body`/`.switch_else` 经
  `switchArmOf`（**在借用点**取 `bodyRefOf`，D42 纪律）；`.try_body` 按 owner tag 分派 `try`（`pl_op`）与
  `try_ptr`（`ty_pl`）两形，其余 `gateFail`。

### 更正（U27 抓到，D44 修法的自伤）

- D44 的第一版修改在 `zLowerFnBody` 里**新增**一段同义注释，而没有替换旧段落，于是同一件事说了两遍
  （"A condition line, not a failure signal…" 与 "This is a condition line rather than a diagnosis…"）。
  已合并为一段（保留"为何放 debug 日志"＋"要常开就自配门"两个事实），指纹 `1d397fa0`，四条腿重测全绿。
  教训记在案：注释类修改也要整段读一遍再落笔，否则"补一句"就会变成"说两遍"。

### 记录级观察（U27，不算发现）

- `z_task_count` 的唯一读者是那条 `log.debug` 诊断行（D39 删掉的 `yield_count` 是**零**读者）。它有读者，
  故保留；若将来诊断行改格式，这个字段会立刻退化成 D39 的形状，删除时记得同步 `ZFnRecord` 注释。
- `firstResidueTag` 命名的是"指令表里第一个"，不保证是"该负责的那个"；它与 `countZPseudos` 配对、
  且注释已说明，报告文案用 `subject` 抽象这层不确定性。可接受。

## U28 记录（1690–2450）

范围：`decodeStationSite`、`ZSite`、`Walker`（`memberOperands`/`extra`/`visitStationArgs`/`visit`）、
`RefWalker`/`RefReader`、`UnenumeratedFieldReport`/`container_fields`/`mentions`/`collectUnenumerated`
＋ build-time 检查 ＋ 四枚单测（`collectUnenumerated` 两枚、载荷窗口两枚），`copyFuncDrains` 头。

**五问**

1. **目的**：把一个 `z_call` 站点解码成 survey 能用的 `ZSite`（callee、用户实参＋对应参数类型、子帧类型、子 UserRet），
   并把“操作数走查”做成覆盖 AIR 全 tag 的反射式读取。
2. **只覆盖声称的路？** 逐字段与生产者对账（本轮实测，U28 的计划风险点）：
   - `z_call` 伪指令 payload ＝ `Air.Call{args_len}` ＋ 一个尾词（inner `.call` 的指令索引）：Sema 两处构造
     （`zirZCall` 7836-7848、`zirZSpawn` 8186-8195）一致；`decodeStationSite` 读 `items[payload+1]`、
     `visitStationArgs` 读同一位置 ⇒ 一致。
   - 内层 `.call` 的实参表 ＝ 用户实参 ＋ 三个隐参：`decodeStationSite` 用 `extra_idx - z_hidden_param_count`
     切用户前缀，`ptypes` 同样切前缀（D36(a)）⇒ `args[i]`↔`ptypes[i]` 由构造成立。
   - `z_spawn` 的 `Air.ZSpawn` ＝ 5 个 Ref ＋ `init_args_len` ＋ 尾随 init 实参：`extra()` 只读 0..4（字面偏移），
     尾随实参交给扩展（D15①），门行 `{0..4}` 由 `check-walk-lockstep.py` 从 `Air.zig` 反推再与本侧比对。
   - `z_resume`/`z_cancel` ＝ Bin 对；`z_yield`/`z_task`/`z_task_ty` ＝ ty_op；`z_label`/`z_br`/`z_condbr` ＝ 纯 id
     ⇒ 与 `print.zig` 分组一致。
3. **新契约**：`slot` 用 `toIndexAllowNone` 把 `.none` 读作空槽（`.z_spawn` 的 `ctx_value`/`init_fn` 可为 `.none`）；
   `collect` 的分配失败答 `ok=false`（decline 是安全方向）；`RefReader` 的可写地址供给在 comptime 剪成 null（D13）；
   `memberOperands` 反射 ＋ `collectUnenumerated` 的 build-time 检查 ＋ `container_fields` 三件套把“漏读引用”
   变成编译错误而不是静默漏边。
4. **自检前件**：`report.items[16]` 溢出时静默不增，但 `report.len != 0` 已足以让 `@compileError` 触发（失败仍响）；
   两个单测分别钉“嵌套字段”和“`Air.Inst.Data` 全字段”。
5. **锚点覆盖失败路径**：D13（只读实例：现 8 处 `.find`、2 处 `.collect`、2 处 `.verify` 走 `RefReader`，
   与处置计数一致）、D15①（spawn 解码搬进 `extra()` ＋ 门行）、D35(b)（loop 体尾 `repeat` 检查在 `planAudit`
   6293-6295，Walker 侧只留注释指向它）、D36(a)（`ptypes` 用户前缀）——四条处置与代码一致。

**发现：D45（新开，未修）＋ D46（追根后新增，确定性拒绝）** —— 见下节。

## U29 记录（2450–3160）

范围：`FuncDrain`/`copyFuncDrains`、`ZSnapshot`（capture/restore/release）、`assertLowered` ＋
`assertChildren`/`assertEmitOrder`、`dropFrameKeys`、`InstTable`、`UsersIndex`/`UsersCursor`、`Survey`
（`run`/`addBody`/`walkBody`/`isLive`/`suspendInLoopBody`/`innermostLoop`/`mark`/`fits`）、`expandDrive`、
`DriveDecode`/`decodeDriveChain`。

**五问**

1. **目的**：`ZSnapshot` 是“改后只读”原则的制度化回滚（z_fn 体要么整体降下、要么原样退回）；断言族是成功路上
   的自证；`Survey` 是降级前对 Sema 原始 body 树的只读建模（body 归属、suspend 点表、loop 祖先）；`expandDrive`/
   `decodeDriveChain` 把 `@resume`/`@cancel` 解码成驱动的输入集合并逐个展开。
2. **只覆盖声称的路？** 逐项对账：
   - `restore` 复原 `tags`/`datas`/`extra`/`drains`，`air_extra` 的 shrink 在 memcpy 之后（与“drain 偏移被
     shrink 弄脏”的注释同序）；回滚只缩短、不增长，与 `BodyRef` 的长度检查契约一致。
   - 回滚完备性（本轮逐表核对写入方）：pass 内唯一被写的编译级表是 `z_frame_ty_of`（发布 8821／丢弃
     `dropFrameKeys`，两者对称）；`z_drain_ranges` 在 pass 内只有 `getPtr` 重指（`writeDrainBody` 等），由
     `restore` 复原；`z_fn_user_ret_types`/`z_fn_task_types`/`z_call_edges` 全在前端写；`z_actor_ret_ty`/
     `z_task_ty`/`z_ctx_validated` 是编译级幂等事实（同一次编译对所有函数同值），无需回滚。
   - `Survey.run` 的 drain 段：`copyFuncDrains` 是这份 map 的唯一读者，drain 序号在 `drain_ranges`/
     `drain_sites`/`drain_bodies` 三表里同序；spawn 展开后的重建会 `survey.deinit` 后重新 `planBegin`
     （即 `Survey{}` 重跑）。
   - `expandDrive` 每轮先 `verifyLoweredAir` 再读 AIR；终止性由 `skipped` 单调增长 ＋ 伪指令有限保证。
3. **新契约**：`Survey.drain_bodies`——drain 的 body id 落表即记，不再由序号推导（见 D47）。
4. **自检前件**：`assertLowered` 只在成功路跑；`InstTable.setFresh` 断言“一枚指令只属于一个 body”，
   这条前件正是 D47 里“drain 的嵌套 body 夹在中间”的根据；`emit-verify-duplicate` 把 D47 的错指变成响亮 decline。
5. **锚点覆盖失败路径**：D8（comptime 剪枝体仍被认领，见下观察 1）、D33（`InstTable`/`UsersIndex` 越界答“无”）、
   D43（`expandDrive` 的 `skipped` 走 `decline`）——与代码一致。

**发现：D47（新开，已修）＋ D48（新开，按裁定已修）**，另有五条记录级观察。

### 记录级观察（U29，不算发现）

1. **survey 自审只可能过度报告**：`Survey.run` 末尾对全表扫 `.z_yield`（不看 `isLive`），理论上会把 Sema 弃用的
   槽位算成“走查盲点”。但 `isLive` 在这里反而**错**：盲点恰恰是 `body_of` 没记到的指令，用 `isLive` 过滤会把
   它要抓的东西滤掉。方向因此是安全的（只能误 decline，不会静默放过），且 `zfn-pruned-yield` 形状（D8）已实测
   不产生弃用 `z_yield` 槽位。
2. **双重 snapshot 各自必要**：`zLowerFnBody` 在相一之前拍一张（回滚 drain/spawn 展开），`lowerBody` 在相一之后
   再拍一张（回滚发射）。z_fn 体因此有两份 AIR 拷贝；两份都必需，不是重复。
3. **`assertLowered` 的 `main_idx + 1 >= extra_items.len`** 对空 main body 会 decline，但 z_fn 必有 z 构造、
   main body 至少含 `ret`，该形状不可达——防御性判断，保留。
4. **`decodeDriveChain` 直读 `air_extra[pseudo_payload]`/`+1`** 无显式边界检查：越界只可能是自身不变式破坏
   （payload 由 `zirZResume`/`zirZCancel` 写），bounds panic 已是响亮失败；按 Q1 可加 `ice` 前缀换一条具名消息，
   价值不大，记录备查。
5. **`copyFuncDrains` 的“同序”依赖**：编号对齐依赖 `AutoArrayHashMap` 保插入序且 `z_drain_ranges` 只增不删。
   今天成立（全仓无删除点），但这是隐形前件；D47 用 `drain_bodies` 把 **id** 解耦了，剩下的只是三张表之间的
   相对顺序，注释已写明。

### D45 扩展守卫 `z_expand_active` 是编译全局集合，被当“同线程递归”守卫用；跨线程同时解码同一 callee 会把合法程序判成 decline · 并发/可用性 · 中低危

- **2026-10-21 新增（U28 复核）**：`decodeStationSite`（1736-1749）与 `expandSpawnOne`（4195-4208）在等待
  `ensureFuncBodyUpToDate(callee)` 前把 callee 记入 `zcu.z_expand_active`（`Zcu` 上的全局表），等待返回后删除。
  两处都在 `zLowerFnBody` 的 pass 里，而 pass **不在** `comp.mutex` 下运行（`PerThread.analyzeFnBodyInner:3038`
  只给共享表上短锁），Zig 默认按 CPU 核数并行分析 ⇒ 两个函数各自带同一 callee 的站点时可同时进解码。
- 后果：后到线程看到 `contains(callee)` 就 `return null`（站点）或 `spawnSkip`（spawn）⇒ 该体的伪指令留下 ⇒
  残留检查报“z pass could not lower …”。合法程序按调度被判失败；不会误编译，但是**非确定性拒绝**。
- 守卫的真实用途是**同线程自递归**（A 体里有对 B 的站点、B 体里有对 A 的站点；无限帧本就非法）；跨线程的等待
  已由 `ensureFuncBodyUpToDate` 自己串行化（后到者阻塞到前者完成），不需要也不该由本守卫改写结果。
- 处置候选：(a) 守卫键改为“线程 id ＋ callee”或换成 thread-local 集合（推荐：递归仍被挡，跨线程后到者正常等待）；
  (b) 表值存 `claiming_thread`，命中但线程不同 ⇒ 等待而非 decline；(c) 记录不改（不推荐：失败形态非确定性）。
- 证据（本轮）：探针 `work/tmp/race-expand-guard.zig`（两个 z_fn 各自 `z_call` 同一个 24 次 yield 的 callee，
  `main` 同时 spawn 两者）连编 **60 次 rc 全 0**、`--debug-log z_lower` 无 `decline step=`/`spawn skip` 行
  ⇒ **今天未复现**；窗口 ＝ callee 体分析时长，该规模撞不上。结论记为“结构上可达、未观测”；修复前应先补一条
  能稳定撞窗口的探针（callee 体内放入大量类型/编译期工作），否则改动无法验证。
- 顺带（同一处代码形状）：两份副本都是“`defer unlock` ＋ 中途显式 `unlock`/`lock`”。今天每条 return 前恰好持一把锁
  （已逐路径核对平衡），但新增一条中途 return 就会 double-unlock。提取 claim/release 助手可同时消掉重复与该隐患。
- **2026-10-21 更正（thread-local 不是修法）**：查 `is_analyzed` 的时机后，本条的定位需要收窄。证据链：
  ① `analyze_func` 作业跑在 `comp.thread_pool` 上（`Compilation.zig:5140`）⇒ 体分析确实并行；
  ② `analyzeFnBodyInner` 在**开头**就 `func.setAnalyzed(ip)`（`PerThread.zig:2802`），而 `analysis_in_progress`
  在 pass 前就被 `swapRemove`（同一文件 3020 附近）；
  ③ `ensureFuncBodyUpToDate` 见 `func.analysisUnordered(ip).is_analyzed` 就直接返回（其主体第 33 行附近）；
  ④ 子帧类型是在子体 pass 的**末尾**（`emitPlan` 里写 `z_frame_ty_of`）才发布。
  ⇒ 跨线程后到者即便不因守卫 decline，也会在帧表查空处 decline。**改 thread-local 不改变结果**，只会丢掉今天这层
  “跨线程环”的提前拒绝（并可能把两个线程的帧依赖变成互相等待）。本条的真正根因与下一条 D46 同源：
  帧类型是“各体 pass 的被动副作用”，而不是可按需求值的查询。
- **2026-10-21 后续（守卫已删）**：D46 的落地把帧发布提前到展开之前，`z_expand_active` 随之整套删除（帧表 ＋
  `is_analyzed` 已足够截断递归）。因此本条原来的“守卫内的竞态”不再存在：跨线程后到者现在走的是
  `spawnSkip("the child registered no frame type")` 或 `decodeStationSite` 的 `return null` —— 仍是同一种误拒，
  只是入口只剩一个。要把它变成正确行为仍需 wait-for 图（等待 ＋ 跨线程环检测），本条因此仍开放，降为“跨线程布局尚无
  等待机制”。
- **2026-10-21 第二次证伪（本条关闭：跨线程并不存在）**：上一条的“仍开放”建立在“分析并行”这个前提上，而该前提是错的。
  代码根据：`Compilation.zig` 的 `work:` 循环是 `processOneJob` 的**唯一**调用点，且写死 `@intFromEnum(Zcu.PerThread.Id.main)`
  （该段注释也自述“single-threaded main work queue”）；而 `ensureFuncBodyUpToDate` 的全部来源——`analyze_func` 作业
  句柄、Sema 内的两处、`z_lower` 的两处——都在这条队列上（worker 线程跑的是 AstGen 文件作业与 `codegen_func`/链接作业，
  它们不再触发体分析）。所以 `zLowerFnBody` 永不并发：**同一体不会在两个线程上跑，不同体也不会重叠**。
  实测：临时插桩（全局原子计数 ＋ threadlocal 嵌套深度，测“几个线程同时在 z-pass 体里”），在 5 个程序上
  （两个 stress 件、一个 8 入口件、一个 2 入口件、一个 multi-spawn 件；后三者都共享一个胖 callee）跨线程并发
  **恒为 1**；插桩已回退，指纹复原。
  ⇒ 帧 miss 只剩两种成因：① 站点环（只有站点能要到未发布的帧，spawn 站点跑在自己帧发布之后；而环会被前端在闭合
  那处拒掉），② callee 分析已失败（编译本来就在告错）。两种都已是失败编译，“跳过”就是正确语义 —— 没有可等的东西，
  因此**不引入等待机制**（先前计划的“发布状态 ＋ 条件变量 ＋ 广播 ＋ 同线程不自等”一并撤销）。
  处置：只订正措辞——`Zcu.z_frame_ty_of` 的文档与 `decodeStationSite`/`expandSpawnOne` 两处查询点的注释原来说
  “帧可能在另一个线程还没建好”，改成实测事实，并写明**若上游哪天把主队列并行化，这个 skip 必须改为 wait**（否则从
  “环的诚实回答”变成“合法程序的误拒”）。本条**关闭**。

### D46 `@spawn` 递归（自 spawn / 互 spawn 环）被扩展守卫拒绝，尽管 spawn 的子帧不嵌进父帧 · 可用性/正确性 · 中危

- **2026-10-21 新增（U28 复核，D45 追根）**：两个最小件都确定性失败，报文是
  `error: z pass could not lower z_call: spawn_shape`（注意：站点是 `@spawn`，报文却写 `z_call`）。
  - 自 spawn：`z_fn rec(n) error{OutOfMemory}!u32 { … try @spawn(gpa, rec, .{n-1}) … }`；
  - 互 spawn：`ping` spawn `pong`、`pong` spawn `ping`。
  `--debug-log z_lower` 两例都先出现 `spawn skip: if (zcu.z_expand_active.contains(interned_index))`。
- **机理**：守卫的 claim 覆盖**整个 callee 分析**（含其内部展开），所以 spawn 环在第二次进入同一 callee 时命中
  `contains`；即使删掉守卫，也会退到 `spawnSkip("the child registered no frame type")`（子帧在子体 pass 末尾才发布）。
- **为什么这不该被拒**：`z_call` 的子帧**嵌进**调用者帧（所以环 ⇒ 无限帧，前端 `z_call_edges` 环检查已拒）；而
  `@spawn` 的子帧在**子任务自己的分配**里，父帧只存指针，spawn 环不构成无限类型。守卫注释里
  “infinite frames illegal anyway”的论证只对站点边成立，`@spawn` 递归（worker 树/池的自然写法）是合法形状 ⇒
  今天是以“不支持”的口吻拒绝合法程序，且报文点错原语。
- **根修方向（数据模型层）**：把帧类型从“pass 的副作用”变成**查询**：`frameTypeOf(zcu, func)` 按需计算并记忆化，
  依赖边只取站点边（嵌入边）——站点边无环（前端已拒递归 z_fn）⇒ 可拓扑求值；spawn 站点只读子帧的**大小**，
  而大小不依赖 spawn 边 ⇒ 递归 spawn 可降。随之 `z_expand_active` 整套可删（它同时是 D45 那个跨线程竞态的来源）。
  这是两相流水线之上的一次结构性调整（阶段顺序：分析完可达体 → 按站点 DAG 求帧 → 逐体 lower），不是局部补丁。
- **证据件**：`work/tmp/selfspawn-probe.zig`、`work/tmp/mutualspawn-probe.zig`（当前留在 scratch；修好后应转成
  `tests/` 的正例，不要先钉成“应当拒绝”的用例——那会把缺陷固化成契约）。
- **顺带**：D45 的 thread-local 想法在此收束 —— 两条合成同一个设计问题，候选 (A) wait-for 图（等待 ＋ 跨线程环检测）
  或 (C) 帧类型查询化（推荐，顺带删守卫）。等裁定。
- **2026-10-21 用户裁定（D46 取 (C)，并确认语义）**：`@spawn` 递归／互 spawn **是合法形状，不该被拒**。
  理由：`z_call` 的子帧在设计上必须**值内联**进父帧（所以环 ⇒ 无限类型，前端 `z_call_edges` 环检查是唯一该拒的递归）；
  而 `@spawn` 永远 `alloc` 一块新内存，帧不嵌进父帧 ⇒ 即使真的无限递归也是**用户逻辑问题**，编译器不干涉。
  据此采纳四步修法（数据模型层，`z_lower.zig` 内，不动 `Compilation`/`Sema` 接口）：
  ① 每个体的 pass 一开始把站点描述作为**不可变副本**发布进 `Zcu`（不能读别人的 live AIR：别人的 pass 正在改写它，
  那是数据竞争）；② `frameLayoutOf(func)` 变成查询，只沿**站点边**递归（DAG，环 ⇒ `ice`）并记忆化；spawn 站点在
  lowering 时只查子帧的**大小**，不参与帧构成 ⇒ spawn 环可降；③ 唯一等待点变成“survey 已发布”（条件变量），且
  survey 必在任何帧查询之前发布 ⇒ 无死锁；`z_expand_active` 整套删除（D45 的跨线程竞态随之消失）；
  ④ 顺带修 decline 报文：subject 现在取伪指令 tag，spawn 站点被报成 `z_call`。
  交付：自 spawn／互 spawn 的正例（从 `work/tmp/*spawn-probe.zig` 转 `tests/`，带运行断言）＋ 帧查询环的 `ice` 断言。
- **2026-10-21 开工勘查：该四步对“自 spawn”可落地，对“互 spawn”前提不成立（设计待裁）**。逐点实测：
  ① pass 顺序是 `zLowerFnBody` →（phase 1）`expandDrive`/`expandSpawn` 展开全部伪指令 →（phase 2）`lowerBody`→
  `emitPlan`：survey → plan → 站点解码 → alloc 收集 → 顺序走查 → spill 分析 → **帧构建** → 发射 → 最后才
  `z_frame_ty_of.put`；
  ② 帧的槽集合里 `spill.defs` 来自对**展开后**体的顺序走查，`site_of.child_ty` 来自站点 callee 的帧，二者都在展开之后 ⇒
  帧不可能在展开前算出来；而 survey/plan 记录的是体的*连续成员窗口*，展开后的 splice 会让窗口失效 ⇒ “先布局后展开”必须
  再把 survey/plan 重跑一遍；
  ③ AIR 是每分析一份的 `Sema` 私有（`PerThread.zig:3044`），子体 pass 结束后其 AIR 不复存在 ⇒ 跨体“先占位、后回填”不可行；
  ④ 于是：调用者展开 spawn 站点时需要子帧的**大小**，而子帧只在子体 pass 末尾发布；环上的两个体互相等 ⇒ 只能拒绝。
  守卫换成 thread-local 或按边类型拆分都不改变这一点（缺的是帧本身，不是锁）。
- **但真正的结论是好消息**：帧布局**不依赖任何 spawn 站点**（spawn 序言不占帧槽，站点的值是伪指令自身），帧大小也不
  沿 spawn 边传递——只有**站点边**（值内联子帧）参与帧构成，而站点边由前端环检查保证无环。所以 spawn 环纯粹是**调度**
  问题（谁先发布布局），不是数据模型上的无限类型。据此三个可选实现，等裁定：
  (A′) **布局先于 spawn 展开**：所有体先算布局并发布，再展开 spawn，再发射；需要“布局走查”能在 `.z_spawn` 仍在体内时
  跑（教 walker 枚举该伪指令的 operands，否则局部量会被误判为“无使用”而降级到栈），且发射前要重跑 survey/plan/walk
  ⇒ 每体多一遍 plan 级开销（需先量化）。
  (B) **仅自 spawn**：站点在“callee 就是当前体”时先发射自帧占位（size/align/`*Frame` 指针类型/pc 字段），帧建好后在同一
  体内回填；布局唯一且终局。互 spawn 仍拒（AIR 私有，见③）。
  (C) **延期＋再分析**：环上的后到者先发布布局、把该站点留作伪指令并报“deferred”，父体拿到已发布布局后请求再分析子体；
  只对环上体多跑一遍 pass，稳态零开销。代价是要穿过 `ensureFuncBodyUpToDate` 增加第三种结局并接回上游调度，且必须加
  “再次布局与首次逐字段相等”的自校验（不等 = `ice`），否则两套布局会把任务分配大小写坏。
- **2026-10-21 落地（取 (A′)，含一处设计修正）**：实现时发现上面三案还缺一条前提。`@spawn` 自己合成的那条
  `z_call`（`Air.ZSpawn.call`，装子调用的实参表）在旧顺序里由 phase 1 的展开消耗掉，survey/plan 从没见过它；
  把展开挑到布局之后就露出了它：站点解码会把它当站点（自 spawn 时还直接查不到帧 ⇒ decline），`planBuild` 会给它
  一条 continuation 与 pc 槽，`OrderWalk` 会把它算成一个 segment。它其实**不是站点**：没有 continuation、不向站点点位
  交付、也不构成挂起 ⇒ 新增 `SpawnCalls` 表（从 `.z_spawn` 的 `call` 字段收集）并在三处站点枚举（站点解码、
  `planBuild`、`OrderWalk`）统一跳过，帧布局因此与展开后完全一致。落地形态：
  ① 帧在**构建完成、发射之前**发布（`z_frame_ty_of.put` 从 emitPlan 末尾前移），随后展开本站点；
  ② 站点展开只对 z_fn 体后置；普通函数体保持旧顺序（它没有自己的帧）；
  ③ plan 层抽成 `planBegin`/`planWalk`，展开后按新体重建 survey/plan/顺序走查/spill 用户索引，帧的槽决策不重算；
  重建后用 `LayoutSignature` 自校验（pc 类型、站点表、alloc/站点结果/值容器/resume/loop-switch 五张请求表、spill def 表
  逐项相等，且展开区间内不得用栈级值跨 segment），任一不等即 `ice` —— 调用者已经按发布的帧给任务分配了大小，
  两套布局就是内存破坏；
  ④ `z_expand_active` 整套删除：帧表 ＋ `is_analyzed`（分析一开始就置位）已经截断递归，守卫只剩一条“跨线程后到者”
  的假拒绝路径；两处消费点各少一段锁舞蹈。删时撞过一次 double-unlock（错误路上 `ensureFuncBodyUpToDate` 返回时锁是
  自由的，`defer unlock` 就炸；20 个 reject 用例崩成 rc=134），已按“错误路先重新加锁”修好。
- **证据**：`tests/spawn-self-recursive.zig`（worker 生成自身，4 层各计数一次，断言深度和 6）与
  `tests/spawn-mutual-recursive.zig`（ping/pong 互 spawn，两个方向各断言一次）；正例 **555/555**（553＋2）；
  reject **63/63 ＋ 17 gates** 全绿且水位不变（`demote: loop_carried=9`、`coverage: 902`、`anchors=82`、
  air lockstep `tags=222 narrow=35 overrides=35 cited=8 arms=195`、walk lockstep `extra_rows=34`）；
  unit **64/64**。
  `work/tools/check-walk-lockstep.py` 的 `ZSpawn` 行从“固定 5 槽”升级为“固定 5 槽 ＋ 尾部 init 实参表”
  （`TRAILING_TABLE["ZSpawn"]`，附 writer 出处 `Sema.zirZSpawn`；liveness 到不了 fork tag，所以没有上游对侧），
  并把 `Ref offsets` 的 Air.zig 对账从“只查非 trailing 行”扩到所有 extra 行。
- **仍开放**：跨线程“布局尚未发布”的 miss 仍是**优雅 decline**（旧守卫那条路换成了 `spawnSkip("the child registered no
  frame type")` / `decodeStationSite` 返回 null）。要把它变成等待需要 wait-for 图（跨线程环检测），未做，仍记在 D45 名下。
- **2026-10-24 订正（上面这条“仍开放”已被 D45 的第二次证伪推翻，不要按它排活）**：那句写在 D45 关闭
  **之前**。D45 段内 2026-10-21 的第二次证伪证明主队列单线程（`Compilation.zig` 的 `work:` 循环是
  `processOneJob` 的唯一调用点，恒传 `PerThread.Id.main`），跨线程并发并不存在 ⇒ “跨线程布局尚未发布”
  没有对象，“wait-for 图”随之撤销。今天帧 miss 只剩两种成因（站点环被 Sema 拒、callee 分析已失败），
  两种情况都已在失败编译里，“跳过”就是正确语义。
  **2026-10-24 复核**：`processOneJob` 的唯一调用点仍写死 `Id.main`（`Compilation.zig:5017`）；
  `z_expand_active` 全树**零命中**；`resolveChildFrameType` 的三层回退（callee 帧 → 模板键 → 等待后重查）
  仍在（`z_lower.zig:4842`）；`Zcu.z_frame_ty_of` 的 doc 已写成实测事实并留下“若上游并行化则此 skip 必须
  变 wait”的前件。结论不变，本条**无待办**。
- **自校验有牙（一次性 mutation 验证，已回退）**：把 `SpawnCalls.collect` 改成“只排除第一个 spawn 的 `z_call`”
  （即让同一体内第二个 spawn 的 `z_call` 被当成站点），一个双 spawn 同体的最小件立刻停在
  `z_lower ICE: spawn expansion changed the station/yield site list the frame sized`。回退后重建，
  二进制指纹 `5b7ae684…` 与提交态逐字节一致。没有这一步，`LayoutSignature` 只是一段永不触发的代码。
- **零散**：`tests-probe/void-switch-plain.zig` 在探针矩阵里 CRASH（rc=134）；系统 Zig 0.15.2 同形同样崩（rc=139），
  是上游 `airSwitchBr` 的 void 操作数缺口，与本轮无关（该文件头注释早已写明这一点）。
- **2026-10-21 夜间复核补充（回家机读完这批提交后记）**：`emitPlan` 发布帧时写两把键（`func_index` 与
  `owner_nav`），`dropFrameKeys` 对称地删两把。但 `owner_nav` 那把是**同 owner 的实例共享的单槽**：任一实例
  decline 时撤掉的是最后一次发布的那一项（可能是兄弟实例的）。今天不会造成误拒——站点/spawn 站点的 callee 必然
  是已分析的体，它自己的实例键已在（`owner_nav` 只是回退缓存），所以最坏退化为多走一次
  `ensureFuncBodyUpToDate`；`decodeStationSite` 侧 miss 只会发生在 callee 自身 decline 的编译里（已在失败）。
  记在这里是因为 `lowerBody` 的注释把两把键都说成“这个体注册的”，它没提共享；U36 读发布/丢弃这一对时把这句
  收紧，并考虑是否值得在 `dropFrameKeys` 的注释里点明“可能撤掉兄弟实例的那一项、但兄弟会重新发布”。

### D47 cancel drain 的 body id 由 `drain_body_base + i` 推导，靠前 drain 带嵌套 body 时指错 · 正确性/可用性 · 高（已修）

**症状**：同一 z_fn 体里两个以上带活 defer 的 `z_call` 站点，且**靠前**那个站点的 drain 里含容器
（最普通：`defer { if (c) ... }`）时，编译以 `decline step=emit-verify-duplicate tag=cmp_eq` →
`error: z pass could not lower z_call: emit_shape` 拒掉一个合法程序。

**机理**：`Survey.run` 用 `addBody` 逐个登记 drain——先 append drain 自身，再 `walkBody` 把它的嵌套 body
（`if` 的 then/else、`block`、`try`、`switch` 臂、`dbg_inline_block`）append 在后面。所以第 i 个 drain 的 id 是
`drain_body_base + Σ(k_j, j<i)`（k_j ＝ 第 j 个 drain 的嵌套 body 数），而 `drainBodyFor` 直接返回 `base + i`。
第二个站点于是拿到第一个 drain 的 then-body：那批指令已在第一个站点的 cancel 臂发射过一次，第二次发射撞上
发射器的 `emit-verify-duplicate` 自校验 ⇒ 响亮 decline（若那批指令恰好没被发射过，退化为**静默跑错 defer**）。

**修复（数据模型层，R3-22 口径）**：`Survey` 增 `drain_bodies`，在 drain 落表那一刻记录它的 body id；
`drainBodyFor` 查表，不再做算术。`drain_body_base` 保留原义（第一个 drain body 的 id），`planWalk` 从它走到
表尾（覆盖 drain 及其嵌套 body）。顺手修正 `copyFuncDrains` 与字段文档里“`drain_body_base + i` 是第 i 个条目的
id”这条错误断言。

**证据**：新测试 `tests/cancel-drain-two-sites.zig`——三站点，前两站点各带嵌套 body，cancel 落在第三站点，断言
四个活 defer 各跑一次、调用点之后声明的 defer 不跑。无修复时该文件编译失败（上面那条 decline），修复后通过
（正例 556/556）。对照件（两站点、drain 全平）本来就能过，说明触发条件正是“靠前 drain 的嵌套 body”。
同类排查：全文件 `_base +` 只有这一处按序号推导 body id，其余 `_base` 是帧字段编号常量。

### D48 残留伪指令的**报告**集合比**检查**集合窄（`z_task`/`z_task_ty` 不在 `countZPseudos`）· 诊断 · 低

- 三处集合：`countZPseudos`/`firstResidueTag` ＝ `{z_call, z_spawn, z_yield, z_resume, z_cancel}`（5 枚）；
  `assertEmitOrder` 的残留拦截 ＝ 再加 `z_task`/`z_task_ty`（7 枚＝“必须被展开”的完整集合）；`Air.hasZTag`
  再多 `z_label`/`z_br`/`z_condbr`（10 枚——那三个是 pass 自己留给 codegen 的 planted 标签，**不该**算残留）。
- 后果：一枚 `z_task`/`z_task_ty` 残留不进报告的 `pseudos=` 计数。z_fn 体仍会经 `unclaimed_empty` 报
  `this z_fn (emit_shape)`，只是不点名标签；plain 体这一层完全不报，交给 codegen 的 `zPseudoResidue`（响亮报错，
  不会静默编译错）。因此是诊断面问题，不是正确性问题。
- 副产品：`firstResidueTag(sema) orelse gateFail("residue without a residual tag")` 里的 `gateFail` 不可达
  （两个扫描用同一集合），是一条永假的保险丝。
- 建议（未做，等裁定）：把 7 枚残留标签收敛成 `Air.isZResidueTag`，由 `countZPseudos`/`firstResidueTag`/
  `assertEmitOrder` 与 `llvm.zig` 的 `zPseudoResidue` 分支共用；`hasZTag` 保持 10 枚（它答的是另一个问题）。
- **2026-10-21 处置（用户裁定“统一集合”，落地于 `7faae793`）**：`Air.isZResidueTag`（7 枚＝必须被展开的伪指令）与
  `Air.isZPlantedTag`（3 枚＝pass 留给 codegen 的 planted 标签）成为唯一出处，`hasZTag` 由两者拼成（仍是 10 枚，
  它答的是“这具 body 还有没有 z 标签”）；`countZPseudos`/`firstResidueTag`/`assertEmitOrder` 改问判定，
  `llvm.zig` 的 7 条 `zPseudoResidue` 臂收成“switch 之前一次判定 ＋ 一条只为穷尽性的 `unreachable` 臂”。
  缺口随之关闭：`z_task`/`z_task_ty` 残留现在会计数（z_fn 体经 reporter 报出并点名，plain 体则由 codegen 拦下）。
  **原 doc 的两条理由分开处置**：其一“backend 自己会降”是**事实错误**（`llvm.zig` 一直把两者当残留报错），删掉并
  在注释里写明为什么错；其二“`@task()` 常排在失败伪指令之前，点名会指错对象”是**真的**，因此 `firstResidueTag`
  保留偏好——先给可展开的那一个，只剩序言产物时才点 `z_task`/`z_task_ty`。
  **证据（有牙）**：两枚单测。`the residue reporter counts and names every pseudo…` 钉“`z_task` 计入、混合时主体
  给 `z_call`、只剩序言产物时才点 `z_task_ty`”；把它退回旧的 5 枚 switch 后该测试立刻失败（`expected 2, found 1`）。
  `the residue predicate splits the fork's tags…` 钉 7＋3 的划分，新 `z_*` 标签若不归类即失败。四条腿在同一指纹
  `5bb61a85…` 上重测：**556/556**、63/63 ＋ 18 闸、单元 **66/66**、探针 8/8；`air data lockstep arms=195` 与
  `pseudo residue check: OK` 均未变。

## U30 记录（3337–4185）

范围：`emitDriveSequence`（guard 合成、帧偏移推导、三参 re-call、终局序列接线）、`Arm`/`PseudoLoc`/`sameBody`/
`CondArm`、`PseudoKind`/`wantPseudoTag`、`findUnskipped(Rec)`（含 drain 扫描与 switch 臂递归）、
`locatePseudoBody`/`locatePseudoRec`、`condArmOf`、`OwnBodyWindow`/`singleBodyWindow`/`ownBodyOf`、
`writeOwnBody`、`drainRangeOf`/`ownerBodyOf`/`writeDrainBody`/`writeSwitchBody`/`writeBodyAt`、
`spliceAtLoc`/`clobberPseudo`、`expandResumeOne`/`expandCancelOne`。z_lower 的这一段自 `d5f17fdb` 起逐字节未变
（`git diff d5f17fdb..HEAD -- z_lower.zig` 的 4 个 hunk 全在 `zLowerFnBody` 与 `assertEmitOrder` 里），故读到
提交记 `3e63feb1`（指纹 `e7200aa4…`，该笔只改标签清单书写顺序，不碰本段）。

读法：全文逐行 ＋ 四处跨层核对 ＋ 一次实测：

1. `Air.unwrapSwitch`（`Air.zig:2259`）的读取次序对照 `writeSwitchBody` 的写入次序与预留算式；
2. `z_drain_ranges` 的写侧（`Sema.zirZDeferDrain`）对照读侧三处扫描与 `writeDrainBody`；
3. `Air.CondBr`/`Air.SwitchBr` 的 extra 字段数对照两处 `ensureUnusedCapacity` 的预留；
4. `std.ztask.Task` 的泛型参数对照 `Zcu.z_task_ty` 的自述；
5. 实测：`switch` 的 else 臂里放 `@resume`（本段唯一没有锚点的分支），见记录级观察。

已核清：

- **`writeSwitchBody` 与读取侧逐字同形**：`SwitchBr{cases_len, else_body_len}` → hint 袋（`divCeil(cases_len+1, 10)`
  字）→ 每 case 的 `Case{items_len, ranges_len, body_len}` ＋ items ＋ ranges（2 字/条）＋ body → else body；
  `unwrapSwitch` 正是按 `branch_hints_start = extra.end`、`cases_start = extra.end + 袋数` 读，写入次序与之一致。
  预留量 `rebuilt_words - old_len + replacement.len` 恰为"头部 2 ＋ 袋 ＋ Σ(case 头 3 ＋ items ＋ ranges×2 ＋ body)
  ＋ else"，随后全套 `AssumeCapacity` 消耗，不多不少 ⇒ 写不出一份"读起来错位"的载荷。
- **读侧在预留之后重建**：`view` 只服务预留前的只读丈量，`ensureUnusedCapacity` 之后重新 `airViewOf`（预留本身可能
  搬店），此后不再增长 ⇒ `hints` 与各 `case.items`/`case.body` 全程有效；目标在店尾、源在老载荷内 ⇒ 无重叠。
- **`loop_switch_br` 与 `switch_br` 同形**：`unwrapSwitch` 同等处理两者，载荷都是 `pl_op` ＋ `SwitchBr`，
  `setPayload` 的白名单也含两者；回写只换 payload 指针，`pl_op.operand` 原地不动（D41 的零宽操作数形态因此不受
  影响）。
- **drain 的搜索/定位/写入三方对称**：`findUnskipped`、`locatePseudoBody`、`drainRangeOf` 都在 `comp.mutex` 下取
  条目、按 `sema.air_extra` 读成员；写入是"先 append 再改条目"（旧成员留孤儿，与容器回写同形）；递归进成员时
  用与主搜索同一套 `singleBodyWindow`/`unwrapSwitch` ⇒ **两者的到达集合逐位相同**，只在"直接成员"这一层多一次
  写侧返回（`.drain_body` ＋ `drain_site`）。
- **drain 不会与主 body 重复**：`Sema.zirZDeferDrain` 把 defer 克隆进侧子块分析（"never inline … referenced by no
  body"），同一伪指令只属于一个 body；`clobberPseudo` 之后即使重扫也不会再命中原伪指令。
- **`sameBody` 的判据配得上用途**：`owner`/`arm`/`drain_site`/`case_idx` 四元组足以回答"是否同一 body"（`pos` 不
  参与，那正是它要问的问题）；`expandSpawnOne` 用它比较 alloc/inner/zcall/pseudo 四处，以及对每个同体用户参数
  求 `task_init_pos`——drain 按 site、switch 臂按 case 区分，不会把两个 drain 或两个 case 误判成同一体。
- **`Arm` 六值在 `ownerBodyOf`/`writeBodyAt` 闭合**：`.body` → `setMainBody`/`writeOwnBody`，cond 两臂 →
  `condArmOf`，switch 两臂 → `switchArmOf`（`orelse gateFail`），drain → `drainRangeOf`（`orelse gateFail`）⇒
  没有"落到兜底就静默写错体"的面。
- **cancel 的端点门与置位点同源**：`store_true` 只在 gate 的 else 臂（终态不置位、不驱动），`is_terminal =
  done ∨ canceled`，两个 join 都 `br` 到 gate block，gate block 之后那条 `br` 离开外层臂；`emitTerminalSequence
  (with_canceling = true)` 在 re-call 之后读同一 `canceling` 位区分 `.canceled`/`.done`。
- **失败路径不静默**：decode/inner 失败均 `log.debug("decline step=…")` 后返回 false，调用者 `skipped.put` 并收尾
  `declineMark(.drive_shape)`；伪指令不 clobber ⇒ 残留响亮拒绝。

发现：**D49–D53**（新增）。疑点：无新增。

### D49 `expandDrive` 的文档三处与现行流水线不符（"top-level"、"in plain fns"、z_yield 值仍"deny-list"）· 文档漂移 · 低危

- **症状**（`z_lower.zig:3215-3218`）："Expand **top-level** z_resume/z_cancel one by one **in plain fns** …
  Yield-value materialization on the callee side **left for later implementation**, so leaves with cross-block
  uses of z_yield are **still skipped (deny-listed)**."
- **机理**：三句都被后续弧线作废，而同一改造只改了兄弟函数：`expandSpawn` 的同段已改成"A plain body runs this
  before its plan exists; a z_fn body runs it from the emitter"（`4183`），`expandDrive` 这一份漏改。
  "top-level" 被 D17/D40 作废——`findUnskipped` 现在递归 cond 双臂、每个 case 与 else 体、单体容器，并**额外扫
  drain**；"in plain fns" 与本函数正文直接矛盾（`zLowerFnBody:1430` 对任何体都调它，而 drain 扫描只对 z_fn 体有
  意义——`z_drain_ranges` 只有 z_fn 的 defer 克隆会写）；"deny-listed" 的机制已不存在（全文件 `deny` 只剩这一行
  注释），z_yield 的值由发射器物化（`8524` 一族、锚点 `tests/leaf-aggregate-result-yield.zig`）。
- **处置候选**：三句改实述，并在正文点明"drain 是这条路唯一的非容器来源"。
- **2026-10-21 处置（`fa65779d`）**：三句改实述——首段改为"the body's z_resume/z_cancel pseudos，
  wherever the search reaches them"，逐条列出 main／block/loop／cond 双臂／每个 switch case 与 else 体／
  cancel drain，并写明"drive 是驱动侧工作，所以两种体都跑；drain 是唯一没有容器引用的体，只有 z_fn 有"；
  末句改成"落空的伪指令随后按名 decline 本 body"（与 D50 同句收口）。

### D50 残留伪指令的兜底仍被四处注释写成 `codegen todo()`，与 `zPseudoResidue` 的自述相反 · 文档漂移 · 低危

- **症状**：`z_lower.zig` 四处——`2538`（`ZSnapshot` doc："leftover pseudos -> codegen `todo()` with old
  semantics"）、`3223`（`expandDrive`："residue -> codegen `todo()`, baseline behavior"）、`4183`（`expandSpawn`
  同句）、`4969`（Part 19 前言："codegen reports the `todo()`, as on the baseline"）。
- **机理**：残留早已不是 `todo()`。`llvm.zig:4836-4840` 的 `zPseudoResidue` doc 明写 "This is not an
  unimplemented feature (hence not `todo`), and not an unreachable either"，报文是 "`{s} was not lowered by the
  z pass (usually a consequence of an earlier error)`"，另有 `work/tools/check-pseudo-residue.sh` 常驻盯这条
  兜底。四处把 D48 弧线之前的旧语义当现行事实；其中 `ZSnapshot` 那处与后端自述**直接互相矛盾**（同一份树里
  两说）。
- **处置候选**：四处改实述为"残留 → 具名拒绝：pass 侧 decline、codegen 侧 `zPseudoResidue`"。
- **2026-10-21 处置（`fa65779d`）**：四处改实述。`ZSnapshot` 改为"failed attempt 把伪指令留给调用者按名
  decline"；`expandDrive`/`expandSpawn` 两处改为"落空的伪指令按名 decline 本 body，而不是走到后端"；Part 19
  前言改为"codegen 随后按名报告（`zPseudoResidue`）"。四处与 `llvm.zig` 的自述现在一致。

### D51 `abiSizeSema` 的 OOM/AnalysisFail 在 5 处被当成"形状不符"吞掉，同一 API 另 6 处 `try` 传播 · 诊断/错误处理 · 低-中危

- **症状**：吞掉处 `3378`（`arg_ty`，drive）、`3496`（`task_ty`，drive）、`4317`/`4318`（`task_ty`/`frame_ty`，
  spawn）、`4519`（`ctx_ty`，spawn）；传播处 `8713`/`8731`/`8768`/`8814`/`8826`/`8841`（发射器内的六处 `try`）。
- **机理**：`abiSizeSema` 的错误集是 `SemaError = error{OutOfMemory, AnalysisFail}`（`Zcu.zig:2799`）。
  ① `OutOfMemory` 被降级成 decline ⇒ 用户看到 "z pass could not lower …" 而不是 OOM（Zig 的约定是 OOM 必须向上
  传播，`catch` 吞掉它属于错误处理缺陷）。② `AnalysisFail` 的契约是"错误已报到"，吞掉它会让本函数的分析照常
  走到底，并在已失败的依赖之上多报一条"不支持这个形状"的假错误（能否真的走到这条分支未证——今天更像防未来；
  但按契约它必须上抛）。drive 侧两条连名字都没有：只有调用者的 `decline step=resume-inner`/`cancel-inner`，
  而 spawn 侧至少 `spawnSkip("…")` 逐条点名（点的是源码文本）。同一 API 在同一文件里两种处置，不是有意设计。
- **处置候选**：五处改为 `catch |err| { log.debug("decline step=… reason=… err={s}", …); return err; }`（形状不符
  仍走 decline，`SemaError` 原样上抛）；drive 侧三条 `return null` 各带自己的名字。
- **2026-10-21 处置（`fa65779d`）**：五处改为 `catch |err| { log.debug("fail step=… err={s}"); return err; }`
  （`OutOfMemory`/`AnalysisFail` 原样上抛，与同文件另 6 处 `try` 统一）；drive 侧第三条（`z_actor_ret_ty ==
  .none`）保留 decline 但带上名字 `step=drive-no-actor-ret`，并在注释里写明前件（见过 task 值必然先有过
  spawn，而 spawn 解析 actor 时先改写它的返回类型）。**证据**：构建 ＋ 单元 66/66 ＋ 抽样 `resume switch spawn
  drain` 81/81、`zcall zfn cancel defer` 134/134 ＋ 拒降腿 `zfn residue drain` 16/16 且全局闸绿；错误路径不进
  正例，故不设新钉（无程序可触发）。

### D52 `emitDriveSequence` 说 `@Task()`"按 actor 签名"键控，实际每次编译只有一种 · 文档漂移 · 低危

- **症状**（`z_lower.zig:3470-3472`）："recomputing from the frame type is impossible here (the task type is keyed
  by the actor signature, so actors sharing a signature share the type but not their frames)."
- **机理**：`@Task()` 的类型是 `std.ztask.Task(Context, Result, ResumeArg)`（`lib/std/ztask.zig:52-56`），三个参数
  全部来自**编译根**的 `ZTaskContext`（`Sema.zGetTaskTypes` 从 `root` 查），因此每次编译只有一种 `@Task()` 类型——
  `Zcu.z_task_ty` 自己的 doc 就写着 "(lazily evaluated once, shared by all z_fns)"。（`z_fn_task_types` 那张按 func
  键控的表存的是同一个 interned 索引，是用来回答"这个函数有没有 task head"，不是类型同一性。）
- **后果**：结论（"读回偏移会留两份布局定义、按帧类型重算不可能"）仍然成立，但**理由写反了**：不可重算的原因不是
  "签名不同 ⇒ 类型不同"，而是"头类型全编译共享、帧属于某一个 spawn 站点/实例，头里没有回指"。按现注释推理会得出
  "不同签名的 actor 有不同的 `@Task()` 类型"（错），进而误判别名关系（同一 `*@Task()` 可以指向任一 actor 的帧）。
- **处置候选**：改实述，"the head type is one per compilation (`std.ztask.Task(Context, Result, ResumeArg)`); the
  frame belongs to a particular actor instantiation, so the head cannot name it"。
- **2026-10-21 处置（`fa65779d`）**：按候选改实述——"`@Task()` 每次编译一种（`std.ztask.Task(Context, Result,
  ResumeArg)` 读自根上下文），而帧属于某一个 actor 实例，所以头无法命名它"。

### D53 `spliceAtLoc` 在 `pos` 越界时静默不插入且仍报成功 ⇒ 驱动/派生序列可静默消失 · 自检有效性（脆弱）· 低危

- **症状**（`z_lower.zig:4042-4052`）：`while (owner_scan.next()) |member| { …; if (k == location.pos)
  appendSlice(items); }`——若 `location.pos` 落空（`>= body.len`，或该 body 在定位之后被换过），循环照走完，
  `writeBodyAt` 把**原样的 body** 写回去，函数返回成功，调用者随即 `clobberPseudo` 把伪指令改成空操作。
- **机理**：净效果是"驱动/派生序列凭空消失，编译继续"。对 `@resume`/`@cancel` 是任务永远停在挂起态（挂死或结果错），
  对 `@spawn` 是子任务从未开始 ⇒ 静默错编译，正是本仓明令禁止的失败模式。今天 `pos` 由同一轮 `locatePseudoBody`
  现算、定位与拼接之间没有体改写（`emitDriveSequence` 只 append 指令），所以是不变量；但三条写入路（main/cond/
  switch/drain）都靠它，四条路任一被后续改造就会破。
- **处置候选**：循环后加一道断言——`inserted` 标志或 `location.pos < body_len` 前置检查，失败走
  `gateFail("splice position not in its body")`；同时把 doc 里的"main/block/cond arms unified"补上 switch 两臂与
  drain。
- **2026-10-21 处置（`fa65779d`）**：取 `inserted` 标志 ＋ `gateFail("splice position not in its body")`，并在
  注释里写明前件与后果（位置由刚交出伪指令的定位器给出、其间无体改写 ⇒ 落空即契约破裂；静默写回会丢一次
  drive／spawn）。doc 同时补上 switch 两臂与 drain。按 Q1 分桶这属于"编译器自检"⇒ `gateFail`（经 `ice` 发声）。

### 记录级观察（U30，不算发现）

- **`switch` 的 else 臂回写是本段唯一没有锚点的分支**：现有锚点 `tests/resume-in-label-switch-arm.zig` 只在两个
  case 臂里驱动（else 臂只是 `break :sw`），`zcall-arm-family.zig`/`cancel-switch-station.zig` 覆盖的是站点/call 在
  臂内。已实测一个 else 臂驱动的合法程序（`work/tmp/switch-else-resume.zig`，staged 为
  `tests-probe/probe-switch-else-resume.zig`）：**PASS**，断言 else 臂确实驱动一次且子任务到达 `.done` ⇒ 缺口是覆盖
  而非缺陷；`writeSwitchBody` 的 `arm == .switch_else` 分支、`locatePseudoRec` 的 else 扫描、`ownerBodyOf` 的
  `.switch_else` 三处都靠这一例才能被钉住。是否转正为 `tests/` 待裁定（正例计数会 +1）。`.switch_else` 三处都靠这一例才能被钉住。
  **已转正（`80b59fed`）**：升为 `tests/resume-in-switch-else.zig`（头部记下它钉什么、以及 switch 回写之前会
  以哪条 decline 失败），正例计数 556 → **557**。
- **`writeSwitchBody` 的 `arm` 参数仍是宽 `Arm`**：`condArmOf` 为了"不能把 `.body` 传进来静默答 else 臂"专门收窄成
  `CondArm`（D36），而 `writeSwitchBody` 对同样的错误只在运行时 `gateFail("switch arm to rewrite was not found")`。
  不是缺陷（失败是响亮的），但同一形状两种严格度，收口时可考虑 `SwitchArm = enum { case_body, switch_else }`。
- **drain 的"加锁遍历"重复三份**（`findUnskipped`/`locatePseudoBody`/`drainRangeOf`），锁粒度还不同（前两处持锁
  做整棵递归，第三处只读一个条目）。纯读，无死锁面；但如果以后要改键或加条目来源，三处得同时改。
- **`z_drain_ranges` 的 `put` 会覆盖同键**（`Sema.zirZDeferDrain`）：AstGen 保证每个站点只发一条 drain 指令、且一个
  站点只有一条记录，所以今天不触发；若将来允许一个站点挂多条 drain，静默覆盖会让靠前那条永不运行。
- **`expandCancelOne` 在终态路径上仍会发一次 `canceling` 读**：`cancel_ptr`/`is_canceling` 在 gate 之外发，只有
  `store_true` 被放进 gate 的 else 臂。语义正确（只读），代价是一次多余 load；与"终态不动"的口径不冲突。
- **`emitDriveSequence` 的 guard `cond_br` 仍不带 branch hint**（U9 已记，未变）：坏臂该是 `.cold`，只影响布局。
- `spliceAtLoc` 的 doc 仍写"main/block/cond arms unified"，没提 switch 两臂与 drain（与 D53 的处置合并改）。

## U31 记录（4216–4726）

范围：`expandSpawn`（轮次循环 ＋ `spawnSkip`）与 **`expandSpawnOne`**（约 460 行，本文件最密的单函数）。
读到的提交：`e5e9d86b`（指纹）；本段最近三次改动是 `3f29899b`（帧先发布 → 删 `z_expand_active` 守卫与两段锁舞蹈）、
`fa65779d`（三处 `abiSizeSema` 改上抛）、`d5f17fdb`（本段未动）。

**五问**

1. **目的**：把一个 `z_spawn` 伪指令展开成"分配 ＋ 任务头初始化 ＋ 子体首驱调用 ＋ 首驱结局分支"，
   并把伪指令原地改写成 `wrap_errunion_payload(task)`（子调用那条合成的 `z_call` 改成 `dbg_empty_stmt`）。
2. **只覆盖声称的路？** 逐段与生产者对账：
   - **载荷**：`Air.ZSpawn` 五槽（allocator/zcall/alloc/ctx_value/init_fn）＋ `init_args_len` ＋ 尾随 init 实参；
     本函数读 `+1..+5`、`+6..`，**`+0`（allocator）不读**——它已由 Sema 内联进 alloc 助手的调用里。
     `Walker.extra` 的门行（固定 5 槽 ＋ `TRAILING_TABLE["ZSpawn"]`）与之一致。
   - **隐藏实参回填**：内层 `.call` 的实参表 ＝ 用户实参 ＋ 3 个隐参。回填下标 `payload + n - 2`、`-1`、`+n`
     ——因为实参占 `payload+1 .. payload+n`，末三个恰是 #(n-2)、#(n-1)、#n，三个写都在实参span 内、不越界；
     alloc 助手那侧 `args_len == 3` 已先断言，写 `+2`/`+3` 同理。
   - **解密期/合成期分离**：所有借用切片（`init_args_owned`、`user_args_owned`、`arg_tys`）在第一次 append 之前拷完；
     合成期只按索引写、按活取读（`dataOf`/`air_extra.items` 现取）。**decode 期的 `view` 没有跨进合成期**：
     `view.typeOf` 的两处（用户实参类型、alloc 成功值）都在合成期横幅之前。
   - **`ctx` 两条路**：无 `init` ⇒ 默认值 store（零尺寸跳过）；有 `init` ⇒ 先 `struct_field_ptr` 再 `appendCall`，
     并把该字段从 store 形状的覆盖率断言里排除（注释写明为什么这不算削弱）。`z_ctx_validated` 的身份断言在此
     第三次出现（Q2 三处之一）✓。
3. **新契约**：错误集 `Zcu.SemaError!bool`——`false` ＝ 形状不符（调用者记 `skipped`、残留伪指令按名 decline），
   错误一律上抛（`spawn-task-size`/`spawn-frame-size`/`spawn-ctx-size` 三处 `catch` 现各自点 `fail step=` 后原样返回）。
   帧表查询的**锁契约**：`defer unlock` ＋ 中途 `unlock`/`lock` 配对，在 `ensureFuncBodyUpToDate` 失败路上
   "先重新加锁再 return" 是唯一能让 `defer` 不 double-unlock 的写法（D46 落地时在此崩过 20 个用例）。
4. **自检前件**：
   - `task_init_pos >= param_pos ⇒ skip`：前件"同体用户实参的位置 < 内层调用位置"由 Sema 的发射顺序保证
     （操作数先于使用），该判断是防线而非主路。
   - `assertPrologueSeeded` 覆盖 5 个头部字段（entry/alloc_align/alloc_size/state/canceling）＋ 帧 pc ＋ 每个形参槽；
     `ctx` 在有 `init` 时不计（由 call 写）——**这三条自检在合成期结束、写回之前跑**，即断言的对象正是要落进 body 的那批指令。
   - `frame_start + frame_size <= u32max` 保证后面对 `alloc_align`/`alloc_size` 的 `@intCast(u32)` 安全（frame_start 是
     alloc_align 的整数倍）。
5. **锚点**：`tests/spawn-*` 一族（self/mutual-recursive、userdata、align-request、vector-arg、oom-handling、
   task-alloc-count）＋ `tests/task-head-layout.zig` 钉字段；`ctx-on-finish` 钉终态钩子。

**发现：D54（已修）**——见下节。

### D54 `expandSpawnOne` 的两点插入在位置落空时静默丢块（与 D53 同形，后果更重）· 自检有效性 · 中危

- **症状**（原 `4689-4699`）：`while (owner_scan.next())` 里两个 `if (k == task_init_pos)` / `if (k == param_pos)`
  直接 `appendSlice`，循环后**不检查是否真的插进去过**，随后照常 `writeBodyAt` 写回并 `clobberPseudo`。
- **两种落空的后果不同**：
  - 丢**任务头初始化**：`task_idx`/`frame_ptr_idx` 等仍被改写后的伪指令与内层调用的隐参引用，但它们不属于任何 body
    ⇒ 发射器的支配/可用性检查抓到"引用了没有位置的指令"（`decline step=emit-verify-place`）⇒ 响亮失败。
  - 丢**首驱结局分支**：那批指令只被彼此的块体引用，body 里没有别人指它们 ⇒ 它们安静地消失，子体首驱的
    `yielded`/`done` 结局不再被记录，而任务分配与首驱调用都已发生 ⇒ **静默错编译**。
- **为什么该修**：与 D53（`spliceAtLoc`）是同一形状、同一函数族，而 D53 已在 `fa65779d` 加了 `inserted` ＋ `gateFail`；
  本处是双点插入、其中一点恰是"安静"的那一半。今天两份位置都由同一轮 `locatePseudoBody` 现算、其间没有体改写
  （合成期只 append 指令，不改 body 成员），所以是不变量——这正是 D53 被接受的理由，此处同理。
- **处置**：加 `inserted_init`/`inserted_branch` 两个标志，循环后各一条 `gateFail`（消息分别点名"prologue"与
  "first-call branch"，因为**两条路的失败面不同**，注释里写了这个区别）。
- **证据（有牙，一次性变异验证）**：把 `if (k == param_pos)` 临时改成 `if (k == param_pos + 1000000)`
  ⇒ `tests/spawn-self-recursive.zig` 立刻崩在
  `z_lower ICE: gate-guaranteed invariant violated: spawn first-call branch position not in its body`
  （traceback 落在 `expandSpawnOne` → `expandSpawn`）。回退后重建，指纹回到 `e5e9d86b…` 与改动后逐字节一致。
- 同类排查：全文件按位置插入 body 的地方只有三处——`spliceAtLoc`（已修）、本处（本次修）、
  `writeSwitchBody`/`writeBodyAt`（整段重建，位置只用于"插在哪"）。

### 记录级观察（U31，不算发现）

- **`owner_nav` 帧回退给的是"模板帧"**：`frame_ty` 查询是"实例键 → owner 键"，而 owner 键是同一 owner 下
  **所有实例共享的单槽**（后发布者覆盖）。若它命中一个**别的实例**的帧，本处会拿它算 `frame_size`/`alloc_align`
  ⇒ 分配大小错。今天不可达：spawn 站点的 callee 必然是已分析的体（Sema 必须先解析它才能建内层调用），
  它自己的帧在展开前就已发布（D46 的先后关系），所以实例键必在；owner 回退只在"callee 自己 decline"的编译里命中。
  但它与 `dropFrameKeys` 撤掉共享键那一点是同一处脆弱面，两者应一起在 U36 读发布/丢弃时收紧注释。
- **`spawnSkip` 的理由文本仍是源码片段**（`"if (tagOf(sema, inner_idx) != .call)"` 一类），只有
  `"the child registered no frame type"` 是叙述句。Q1 的结论是"理由文本是唯一记录"，那么代码片段的可读性就是这套
  诊断的上限；改成叙述句是纯文案改动，等一次批量收口，不必单独提交。
- **`arg_tys` 与 `user_args_owned` 按下标配对**，长度由同一次解码得出（`arg_tys` 逐个 `append`，不跳过、不补）
  ⇒ 配对由构造成立，这正是站点侧 `ptypes` 前缀规则的同形做法。
- **分配大小与 `Task.free` 的闭环**：头部存 `alloc_align` 与 `alloc_size` 两个 32 位字段，`frame_start` 由
  `alignForward(task_size, alloc_align)` 现算而不落表 ⇒ 驱动侧与 `free` 各自按同一函数重算，不存在"存了一份偏移、
  改了一处忘另一处"的面（与"取址即 `use_shape`"同族的口径）。

## U32 记录（4726–6290，＋ 6543 起的操作数走查散件）

范围：`LowerWriter` 的写助手、`FlatPlan`/`TryLowered`、六张标签集与两份 comptime 审计、`SpillPlan`/`OrderWalk`
（`walk`/`record`/`childBodyId(Aux)`/`isBodyMember`）、`countReads`/`noteAllocStore`、**`lowerTries`**、
`LivenessSubject`/`parentBody`/`commonLoopBody`/`subjectRedefinedBefore`/`useIsLoopCarried`/`stationRunsAfterUse`、
`buildUsersIndex`、**`spillAnalyze`**、`AllocDemote`/**`allocStaysOnStack`**、**`pseudoReadsStayInRun`**、
`brNamesContainer(Live)` ＋ 单测、**`blockStaysOnStack`**、`allocUseIsPlainAccess`、`air_data_payload_bytes`/
`narrow_window_tags`/`code_cited_window_tags`/`payloadWindow`、`dataHoldsRef`/`reportMissedRef`/`scanUnreportedRefs`、
`auditPrintedOperands(Gated)`/`auditSkips`；顺序走查的契约件 `walkUser`/`relinkSiteArgs`/`placeReads`/
`surveyBodyRef`/`collectBodyTagged` 一并读（它们不在本区间但本单元的三条判据全靠它们）。
`planBuild`/`planAudit`（6364–6543）留给 U33。读到指纹 `93ba0a83`（D55 修后的重建；本段其余部分在
`e5e9d86b` 上读，两者之间只有 `allocStaysOnStack` 那一行）。

**五问**

1. **目的**：本单元是"计划 → 帧"之间的分析层：①六张标签集把"哪些 tag 是容器／进寄存器／不发射／不读／
   保留空记录"各写在**一处**，两份 comptime 审计保证不漏不重；②`OrderWalk` 把扁平化后的发射顺序写下来
   （容器的子体先于其后的成员），让"定义支配使用"可以用位置比较回答；③三条晋级判据（跨挂起溢出、
   局部留栈、容器留栈）＋ 伪指令结果的 run 判据，全部是数据流而非形状；④载荷窗口 ＋ 漏读引用审计，
   让"操作数走查"的答案在三个判据里可以当证据用。
2. **只覆盖声称的路？** 逐条核过：
   - `OrderWalk.walk` 必须与发射器下潜**同一批 tag**——`check-walk-lockstep.py` 就是这条的锁门
     （读数 `visit=218 live=222 abstract=4 extra_rows=34`）；`planAudit` 再拒掉读不回成员的体。
   - `record` 把 `seg_of`/`pos_of` 写进稠密表，`seg_of` 取"当前已见站点数"⇒ 同 run 的读落在同一个号上；
     D46 的设计修正（`spawn_calls`：占位置、不开段）在 `walk` 的 `.@"z_call"` 臂里逐字可见。
   - `try` 四臂都要求 `try_lowered` 有项；顺序也核了：`orderWalkFor` → `lowerTries`（填表）→ `planWalk`
     （`walk` 读表）⇒ 走查看到的是替身对，不是原 try。
   - `subjectRedefinedBefore` 只枚举**本 body 自己的成员**（`surveyBodyMembers` 不返回后代）⇒ 注释里
     "子体内的写不算屏障"由构造成立，`tests/loop-carried-local.zig` 的第二个形状就是它的见证。
   - `allocStaysOnStack` 的三处"看不到的引用"口径一致：站点的实参副本（`site_of` 逐项比）、未枚举引用
     （`unreported_ref` 标记 ＋ `dataHoldsRef` 探针）、走查弃权（`visitor`）——三者都走保守方向（留帧）。
3. **新契约**：`InstTable.get` 越界答"没有"（表在 `planWalk` 按当时的指令数定尺，之后 append 的指令一律无位置）；
   `AllocDemote` 七变体把"为什么留帧"变成可计数的普查（首个原因对外、其余只进日志，`demote: loop_carried=9`
   就是这么来的）；`payloadWindow` 由**反射**取成员宽度，`narrow_window_tags`/`code_cited_window_tags` 由
   `check-air-data-lockstep.py` 从 `Air.zig` 反推比对。
4. **自检前件**：`spillAnalyze` 在 `buildUsersIndex` 之前拍的 `view` 仍然有效——两者都不往 AIR 追加
   （D42 的检查在这里是"无事发生"，已核）；`LayoutSignature` 重建时带走 `try_lowered` 与 `slot_of`
   ⇒ 不会重复造替身、也不会重排槽号；`pseudoReadsStayInRun` 的 `run_seg = seg_of(pseudo) + 1` 与
   `record` 的"先记段号、再记站点"次序一致。
5. **锚点**：`tests/loop-carried-local.zig`（屏障半边）、`tests/container-slot-loop-carried.zig`、
   `tests/value-block-slot-ladder.zig`、`tests/yield-slot-ladder.zig`（run 判据三档）、
   `brNamesContainer` 的单测（四条臂：投递／携带／无关／comptime 操作数）。失败路径的锚点仍是
   `work/tmp` 的 census 探针 ＋ 拒降腿的 `demote:` 读数。

**发现：D55（已修）**——见下节。

### D55 `allocStaysOnStack` 在"已有降级决定"后吞掉走查的 `OutOfMemory`/`AnalysisFail`，与 D51 立的口径相反 · 错误处理 · 低危（今天不可达）

- **症状**（原 `5791-5796`）：`walkUser(...) catch |err| { if (first == null) return err; break :scan; }`。
  即：一旦某条规则已经触发过（`first != null`），后续走查返回的**错误**被当成"再扫也没用"而丢掉。
- **与 D51 的关系**：D51（2026-10-21，办公室）刚把 `abiSizeSema` 的 `OutOfMemory`/`AnalysisFail` 从"当成形状不符"
  改为**一律上抛**，理由是 OOM 必须传播、`AnalysisFail` 的契约是"错误已报到"。本处是同一文件里最后一处反向处置。
  第一轮 U16 读过此处并记为"有意为之（不能再把降级翻成编译错误）"——那条判断说的是**弃权**（`refs.ok == false`），
  而代码里的 `catch` 抓的是**错误**，注释也把两者当成一件事。
- **可达性**：今天**不可达**。`Walker.visit` 虽然声明 `Zcu.SemaError!VisitResult`，但它不返回错误——`.collect`
  的分配失败被折成 `ok = false`，其余模式都是纯读。所以这个 `catch` 是死路，吞不掉任何真实失败。
- **为什么仍然改**：这正是本项目接受 D53/D54 的理由——不变量今天成立不是不写守卫的理由；而这里更直接，
  同一个函数的另一条错误路（`try spill.ty_of.put`）已经在传播，读代码的人会以为"分析失败可以容忍"。
  改法：`try walkUser(...)`（弃权路仍在下面处理），注释改写为"弃权只在已有决定后停扫、错误一律传播"，
  顺手删掉因此不再被 `break` 使用的 `scan:` 标签。
- **证据**：构建 ＋ 四条腿全量（正 557/557、拒 63/63 ＋ 18 闸、单元 66/66、探针 8/8）。按 D51 的先例，错误路径
  不设新钉（没有程序能触发它）；变异验证也不适用——要触发得先给 `Walker.visit` 造一条错误路，那是另一件事。

### 记录级观察（U32，不算发现）

- **四处 `std.debug.assert` 落在本单元的"值位置"上**：`InstTable.set` 的边界、`setFresh` 的边界与"空槽"、
  `UsersIndex` 的同类，外加 `Survey` 的 `parent < body_id`。本仓的口径（`assertAlways` 的 doc）明说这类
  "值位置／`orelse`／`else =>`"的自检应恒开，而这四处用的是会被 ReleaseFast 编掉的 `std.debug.assert`。
  今天没有风险：stage3 恒 Debug，且 `planWalk` 按当时的指令数定尺。留作**策略项**——把它们换成恒开检查要付
  每条记录一次比较，代价可忽略，但属于"哪些自检必须恒开"的一次统一裁量，不单独改。
- **`OrderWalk.record` 用 `set`（后写覆盖）而不是 `setFresh`**：单成员归属由 `Survey` 登记时的 `setFresh` 保证，
  所以这里不需要再断言一次。但若将来有第二个走查路径登记同一成员，`pos_of` 会**静默**取后一次的位置（而 `order`
  里会出现两次），位置比较随之失真。与上一条同属"自检强度"的话题。
- **`lowerTries` 的重写是 O(tries × 指令数)**：每个 try 对全表每枚指令走一次 `walkUser(.replace)`（替身不在任何
  body 里，无法用反向索引）。语料里每个体的 try 数很小，故未进性能弧；若将来遇到"一屏 try"的形状，这里是二次项。
- **`LayoutSignature.verify` 里那条展开后走查用 `catch continue` 吞掉错误**：与 D55 同类，但它是**检查**而非判据，
  且只在 spawn 重建路上跑；今天走查不产生错误，所以这条吞并同样不可达。记在这里，免得将来给 `visit` 加错误路时
  把这条检查悄悄削弱。

## U33 记录（6290–6600：`planBuild`、`planAudit`、`PseudoTarget` 三形状）

范围：`auditRequested`/`auditPrintedOperands(Gated)`/`auditSkips`、**`planBuild`**、**`planAudit`**、
`PseudoTarget`、`storeDeliveryOk`/`directDeliveryOk`。（`walkUser`/`relinkSiteArgs`/`placeReads` 在 6543 之后，
随 U32 的判据一起读过。）读到指纹 `56c86d3d`。

**五问**

1. **目的**：把 survey 的结构变成发射器能直接消费的**名字表**——每个体一个标签、每个容器一个 join 标签、
   每个站点一个 continuation 标签与一个稠密 rank；再做一轮结构自检；最后定义"站点结果落在哪里"的三种
   单消费者形状（`ret`／取值 `br`／store）。
2. **只覆盖声称的路？**
   - `planBuild` 覆盖的体集合与 `survey.bodies` 一一对应；读不回成员的体**跳过**，而 `planAudit` 的
     "tabled body without readable members" 负责报出——两条路合起来才完整（缺一边就是静默少站点）。
   - 站点表的唯一例外是 `spawn_calls`：`@spawn` 那条合成 `z_call` 不占 continuation、不进站点表（D46）。
   - `planAudit` 十条理由各有结构前件；**唯一非局部**的是 loop 尾 `repeat`：前件分两半，前半
     AstGen 侧结构成立（`whileExpr` 无条件把 `repeat` 挂在 loop body 末尾，`AstGen.zig:6675+169`），
     后半"本 pass 的展开不动尾部"成立的原因也清楚——展开只发生在伪指令的位置上，而伪指令在 loop body 里
     也一定排在 `repeat` 之前。
   - 三种投递形状之外的每个形状（多消费者、`catch` 绑定、comptime 操作数……）都走 caller 侧槽位，
     `directDeliveryOk`/`storeDeliveryOk` 只是"能不能省掉这一层"，判错只会退槽位、不会写错类型。
3. **新契约**（本单元最要紧的一条）：**标签在 `[0, label_count)` 上稠密、没有空号**。发射器紧接着把
   `label_count`、`+1`、`+2` 当作自己的 done／yield／next 三个标签（`Emitter` 初始化处），所以任何一个
   空号都会与它们撞车。`planAudit` 的等式 `label_count == bodies + containers + sites` 是这条的守护，
   `label_count` 从 1 起算（入口体固定拿标签 0）正是为了让等式成立。
4. **自检前件**：`pcSlotType` 的边界是**精确**的——255 个站点取 u8，而 pc 存的是 `rank + 1 ∈ [1, 255]`；
   站点为 0 时也取 u8，此时 pc 从不写入。另有一条本单元必须记住的事实：**`planAudit` 的每一条理由都是
   "拒掉这个体"**（decline → `lowerBody` 回滚 → `unclaimed_empty` 报错），不是"换个路继续"。所以每条理由
   都必须由构造成立，而不是"语料里没出现过"。
5. **锚点**：`tests/control-yield-in-if.zig`、`tests/control-yield-in-switch.zig`、
   `tests/many-stations-wide-dispatch.zig`（宽派发），`tests/loop-break-zcall-value.zig`（`br` 投递）；
   loop 尾判据的失败路径只能造形状验证（把 `repeat` 换成别的即报 `loop body without a repeat tail`）。

**发现：D56（已修）**——见下节。

### D56 `FlatPlan.sites` 与 `planBuild` 的 doc 都声称"按发射顺序"，实际是"按体扫描顺序" · 文档漂移 · 低危

- **症状**：`FlatPlan.sites` 写"in emitter layout order: a container's child bodies come before the parent
  member that follows that container"，`planBuild` 写"scanning bodies in id order scans instructions in
  source order"。两句话都不成立：`planBuild` 对每个体**一次扫完它的全部成员**，然后才轮到子体，所以
  父体里"位于容器之后"的站点排在子体里的站点**前面**。
- **实测（不是推演）**：`if (flag) { _ = @yield(); } _ = @yield(); return 7;` 编出 LLVM IR：
  `switch i8 %pc, [0 → ZLabel, 1 → ZLabel1, 2 → ZLabel2]`；`ZLabel1`（case 1）是**父体后一个 yield** 的
  恢复点（`store i32 7` 后返回），`ZLabel2`（case 2）是 **if 体内 yield** 的恢复点（续到 if 之后的代码）。
  布局上 if 体内那个在前，rank 却更大。probe 在 `work/tmp/u33-site-order.zig`（scratch，不提交）。
- **为什么不是 bug**：rank 只是**名字**。站点存 `rank + 1`、派发表按 `sites` 同序生成，两者同源，
  所以无论表是什么顺序，pc 值与分发目标都一致；发射顺序另有归属（`OrderWalk.stations`/`seg_of`）。
- **改法**：两条注释改成实述——扫描是确定的（0 号体成员在前，其余按体 id），**不是**发射顺序；
  并写明为什么不依赖顺序（同源派生）＋顺序只由计数承担（稠密无空号，见上面第 3 条）。
- **证据**：构建 ＋ 四条腿全量（正 557/557、拒 63/63 ＋ 18 闸、单元 66/66、探针 8/8），行为面零变化。

### 记录级观察（U33，不算发现）

- **`planAudit` 第一条理由不可达**：`!survey.complete` 在 `planBegin` 里已经先拒过一次；这条是防御性重复，
  留着无害（它只会让"理由文案"多一种拼写），但它也提示：审计的错误文案有两处来源，`declineMark` 只记第一个。
- **`planAudit` 里 loop 尾判据的前件有一半在外单位**：它同时断言"本 pass 的所有展开都不动 loop body 的尾部"。
  今天成立的理由（伪指令在 `repeat` 之前、展开只改伪指令位置）已写进注释，属于跨单位契约，改动展开逻辑时要
  重新看这一条。
- **`auditPrintedOperandsGated` 的视图处理**：每轮重取 `airViewOf`，并在长度变化时**停止**审计（打印类型／值
  可能解析并追加 AIR）——与 D42 同一条纪律，但方向相反（那里要求重取，这里要求识别"取不到稳定视图"）。读数
  已进 `operand-audit` 闸（`audit done: 0 findings (59 impure scopes)`）。
- **`pcSlotType` 的宽度只由站点数决定**：与 frame 里 pc 槽的实际分配解耦（分配在布局段）。若将来出现
  "站点数变了但布局签名没变"的重建路，pc 宽度会跟着变——今天的 `LayoutSignature` 比的是 `sites` 切片本身，
  所以这种情形已被签名拦住。

## U34 记录（6600–7460：`collectBodyTagged`、`Emitter` 全体助手、`emitStation`、`emitBody`）

范围：`collectBodyTagged`、`Emitter` 的字段与全部助手（`childBodyId(Aux)`/`bodyRef`/`appendWithReads`/
`emitLabel`/`isValueCarrier`/`blockPtr`/`deliveryPtr`/`drainBodyFor`/`emitCancelGuard`/`emitYieldRejoin`/
`resumePcRef`/`emitStation`）、`emitBody` 的十四个臂与收尾的 fall-through。读到指纹 `d6d3404b`。

**五问**

1. **目的**：计划唯一的执行者——一次递归把每个体按计划铺下来；站点在伪指令处切开（前半 setup、后半
   call＋park/done 两路），容器臂各自展开子体，`br`/`ret`/`store` 把值交给共享结果位置，`.trap`/`.unreach`
   原样落地并终止。
2. **只覆盖声称的路？**
   - 结构性 tag 各有专臂（`block`/`dbg_inline_block`/`cond_br`/try 四兄弟/`loop`/`switch`+`loop_switch`/
     `repeat`/`br`/`ret` 三兄弟/`switch_dispatch`/store 两兄弟/`alloc`/`dbg_stmt`），而 `.else` 里对**仍是容器**
     的 tag 显式 decline 并点名 ⇒ 新增一种容器 tag 不会静默走"普通值指令"那条路（门形态铁律）。
   - 未展开的 `z_spawn`/`z_resume`/`z_cancel`/`z_task`/`inferred_alloc*` 也 decline 点名 ⇒ 展开漏一个不会错编译。
   - `switch`/`cond_br` 的操作数直接是站点伪指令时 decline（"没有寄存器可比"）——今天几乎不可达（跨段读都由
     `placeReads` 换成 load），属第二道防线。
3. **新契约**（站点的**次序**是本单元的核心）：
   - setup（pc←0 ＋ 每个形参写进子帧）**先于** continuation 标签；子帧指针在标签**之后重新派生**（BB 边之前
     定义的值不支配 continuation）；实参同样在标签之后从子帧的形参槽里**读回**，所以 resume 时拿到的是首次
     驱动写进去的值。
   - `z_call` 站点的 pc 指针**每个站点重建**（同上原因）；`yield` 的 pc store 用序言里的指针，因为它在 park 路上、
     位于标签**之前**。两者不是风格差异，是支配关系。
   - `br`/`ret`/`store` 三处都对"站点已经写进目的地"的情形跳过写入（直接投递）；`yield` 被刻意当成"什么都不写的站点"。
   - 标签分工：`done_id`/`yield_id` 两个终局；`next_label` 游标给体内 continuation（guard、try 的 `cont`、
     loop-switch 头、switch 的 miss 标签），**永不进派发表**。
4. **自检前件**：
   - 成员迭代用 `BodyRef.cursor()`（发射会追加 `air_extra`，句柄每次重算基址）——`BodyRef` 的 doc 承诺在这里被兑现。
   - `switch` 先把 case 计划抄进自有 list，再发射（借来的切片只在那一个具名的窗口里活着）；loop-switch 的操作数
     从帧槽读回，头标签在 store 之后打开。
   - `assertPrologueSeeded` 就在 setup 序列铺完之后跑（pc ＋ 每个形参槽），漏写一个槽在发射处就暴露，不会等到 resume。
   - 守卫只挂在 `z_call` 站点的 done 路上（见 D58）。
5. **锚点**：`tests/control-yield-in-if.zig`（臂内 yield）、`tests/cancel-loop-station.zig`、
   `tests/switch-continue-*` 族（loop-switch 头 ＋ `switch_dispatch`）、`tests/value-block-slot-ladder.zig`
   （`br` 投递）、`perf-wide-arms-400`（801 个体，量的是"随体数增长的工作"）。

**发现：D57、D58（已修）**——见下节。

### D57 五处注释承诺一条已经被退役的"第二条路" · 文档漂移 · 中危（读代码的人会误判 decline 的后果）

- **症状**：`Part 19` 段头（5021）说"a decline leaves the shape to the shape-driven pass with its pseudos
  intact (codegen then reports each one by name)"；`Emitter` 的 doc（6663）说"the caller's snapshot restores
  and **the existing pipeline keeps it**"；`verifyEmittedBody` 的 doc（7805）说"where the caller falls back
  to the old path"；`lowerBody` 的 doc（8031）说"restores exactly what the shape-driven pipeline handed
  over"；`emitStation` 里还有一句"exactly the one the shape-driven path passes back on its re-call"。
- **实际行为**：decline → `lowerBody` 回滚 ＋ `dropFrameKeys` → `zLowerFnBody` 里
  `unclaimed_residue or unclaimed_empty` 必然成立 → **报错**（要么点名残留伪指令，要么点名 decline 理由）。
  形驱动路径已经退役，没有第二条路。`zPseudoResidue` 只是后端的兜底，decline 的体**到不了**后端
  （拒降腿的 `pseudo residue check: OK (no backend backstop fired)` 就是这个意思）。
- **危害**：这四句话会把"某形状被拒"读成"某形状绕道成功"。而这正是 master 目标"合法程序零拒绝"最容易
  被读反的地方——判 decline 严重性的人会按注释以为它退化成慢路。
- **改法**：四处改为实述（decline 回滚后**报错**、无第二条路、`zPseudoResidue` 是兜底），并把 `emitStation`
  那句幽灵比较改成"子任务本来就会拿到的值"。证据：构建 ＋ 四条腿全量，行为零变化。

### D58 `emitCancelGuard` 的 doc 把"每个站点"当成前提，实际只挂 `z_call`；真正让"无需函数级 drain"成立的是驱动尾巴 · 文档漂移 · 中危

- **症状**（6841–6852 原文）："a suspended comp is parked at a station … so the flag always meets a guard
  before the body ends. **This guard is emitted on every station**, which is the premise the argument rests on"。
- **实际**：守卫只在 `.@"z_call"` 臂里经 `emitStation` 挂出；`yield` 走的是另一条路——写 pc、跳 `yield_id`
  park，resume 时从**不带守卫**的 continuation 进来。
- **为什么仍然安全**（这才是正确的理由）：驱动尾巴把"返回 `.done` 而 `canceling` 为真"翻译成 `.canceled`
  （`with_canceling` 只有在 resume/cancel 驱动时为真，spawn 首驱为假）。所以带着标志走到体尾的体是
  **退休为 canceled**，不会静默正常完成。剩下的差别是"要不要回卷 defer"：comp 不可能停在 yield（混用是编译
  错误），actor 可以——而 yield 处取消按 spec 是**协作式**的（actor 自己读 `canceling` 或驱动者写进去的实参），
  不查就接受"跳过 defer"的代价。
- **改法**：那段改写成上面这套因果（谁挂守卫、谁不挂、为什么不需要函数级 drain）；证据同上，行为零变化。

### 记录级观察（U34，不算发现）

- **体查找是线性扫描**：`childBodyId`/`childBodyIdAux` 每遇一个容器扫一遍 `survey.bodies`，`drainBodyFor` 每站
  扫一遍 `drain_sites` ⇒ 宽体是 O(bodies²)。这正是 `perf-wide-arms-400`（801 个体）量的东西，探针在册，
  没有单独的"case 很多"的 switch 形状被钉。
- **`switch` 落成比较链**（每个 item 一条 `cmp+condbr`，每个 range 两条 ＋ `and`），跳表交给 LLVM 自己认；
  这是设计选择而非缺陷，但**没有探针钉住"case 多"这一维**（`perf-wide-arms-400` 钉的是体数）。
- **`emitYieldRejoin` 的 `task_ty orelse return false` 今天不可达**（`emitPlan` 先按 `yield-task-ty` 拒过一次）。
  它与 `emitCancelGuard` 的 `gateFail` 不对称，但方向是对的：上游那道门若被移除，decline 比 ICE 安全。
- **`.cond_br` 与 `switch` 的"操作数直接是站点"decline 几乎不可达**（跨段读都被换成了 load），属第二道防线，
  与 D57 相反——这里多一道防线没有坏处，因为它只会在真出问题时把体拒掉而不是错编译。

## U35 记录（7460–8060：`blockTargets` 族、支配关系、`verifyEmittedBody`、三个小助手）

范围：`blockTargets`/`branchTargetBlock`/`switchBodyTargets`、`VerifyVisibility`、`dominatorIntervals`、
`intersectDominators`、`verifyEmittedBody`、`resolveIesUnion`、`zFnTaskType`、`naturalPtrType`、`lowerBody`、
`planBegin` 开头。读到指纹 `c0200f73`。

**五问**

1. **目的**：发射后的**唯一一道结构性自检**——把铺下来的体切成基本块、建一次支配树，再逐个操作数回答
   "定义是否支配使用"，外加"每条指令只落一次"和"帧派生指针不得虚报对齐"两条。它拒掉的是错编译，
   所以它自己错了就是**拒掉合法程序**。
2. **只覆盖声称的路？**
   - `blockTargets` 认 `z_br`/`z_condbr`/`switch`（含 else）/`ret` 三兄弟/`unreach`/`trap`/跑到头落下一块；
     **入口派发**那条边单独处理（case 体在 `air_extra` 里，一次 `z_br` 一条），注释写明了缺它的后果：
     "resume 路会走出图，一个 resume 能绕过的定义就会被当成支配者"。
   - 任何分支 id 不在 `label_block` 里 ⇒ `gateFail`。方向是对的：**少一条边只能让"看起来支配"变宽**，
     所以宁可响亮失败，不能静默降级。
   - 对齐检查只覆盖"从帧基址取的 `struct_field_ptr`"与结果指针（帧基址自身的 cast、用户 `bitcast`、
     arm 路径的逐臂 cast 都明写在盲区里）——盲区是**声明过**的，不是漏的。
3. **新契约**：可见性 = 同块内更早且不是 `z_label`，**或**区间包含（`tin[def] <= tin[use] && tout[use] <= tout[def]`）；
   入口不可达的块对外一律答"可见"（死代码里不判），定义在不可达块而用在可达块则答不可见（真悬空）。
4. **自检前件**：
   - `pos_of` 覆盖的是**整条 `z_main`**：`arg`、帧访问、pc 指针、结果指针都在 0 号块里 ⇒ 支配一切可达块；
     这正是"动态边之后实参要从子帧槽读回"的对偶面。
   - `unreported_ref` 按计划时刻的长度定尺，读时带 `inst_idx < len` 判断 ⇒ 发射期新增的指令不受它的标记，
     但照常被验（它们的操作数在 0 号块里）。
   - 支配树用 CHK（reverse postorder 上反复取前驱的 LCA），注释写明为什么要反复：发射出来的图可以不可归约。
5. **锚点**：语料 557 ＋ **本轮新增三条单测**（D59）；对齐检查由 `tests/vector-shuffle-splat.zig`、
   `tests/shuffle-const-bound.zig`、`tests/vector-value-cross.zig` 三钉。

**发现：D59（空白，已补）**——见下节。代码本身未发现缺陷。

### D59 支配区间（`dominatorIntervals`/`intersectDominators`）是"错了就拒合法程序"的唯一算法，却没有任何单测 · 测试空白 · 中危

- **症状**：全文件 12 个单测覆盖了帧布局、pc 宽度、残留谓词、操作数走查、`br` 命名，**没有一条**覆盖支配树。
  它的判据只靠 557 个程序端到端兜着——而一条支配算错的后果是**decline ⇒ 报错**，不是错编译，
  也就是说这个错误方向恰恰是"合法程序零拒绝"最不能接受的。
- **补法**：三条图钉，全部读**区间关系**（与 `VerifyVisibility` 用同一个判据），不读编号：
  - 菱形（0→1,2→3）：入口支配全部；两臂互不支配、都不支配 join；
  - 带回边与自环的环（0→1→2→1、2→2、2→3）：头支配体与体后，体不支配头；
  - 无前驱块：`reachable` 未置位、`tin`/`tout` 保持哨兵 ⇒ 区间判据不可能"碰巧"答真。
- **有牙证据**：把 `intersectDominators` 改成"保留较浅的那个"（`if (rpo_index[a] < rpo_index[b]) return a;`），
  菱形立刻在 `!Dom.holds(&tin, &tout, 2, 3)` 处失败（"臂支配 join"）——这正是关系判错时最先塌的那一格；
  回退后 `69/69` 通过，源码指纹复原为 `c0200f73`。
- **代价**：单元 66 → **69**；构建指纹随之变化，四条腿全量重测（见下表）。

### 记录级观察（U35，不算发现）

- **`verifyEmittedBody` 用的是 `visit` 而不是 `walkUser`** ⇒ 站点的实参**不**作为操作数被验。这不是漏：
  setup 在 continuation 标签**之前**把每个实参写进子帧（这条 store 的操作数照常被验），call 在标签之后
  从子帧槽读回 ⇒ 实参值不需要支配 call。把这条写进记录，免得日后被当成缺口补一遍。
- **失败路的诊断扫描是 O(air 长度)**：每枚不可见操作数会把整张 AIR 逐个 `visit(.find)` 一遍，只为把
  肇事者点名。只在 decline 路上跑（跑完立即返回）✅。
- **`blockTargets` 的边完整性没有闸**：`check-walk-lockstep` 管的是"走查臂 vs 发射臂"，不管 CFG 边。
  少一条边的后果与 `gateFail` 的方向相反（更宽松），所以这条只能靠语料 ＋ 那条 `gateFail` 兜。
- **`dominatorIntervals` 每次为每个体分配约十个临时数组**（frames/state/post/pred_start/preds/cursor/idom/
  rpo_index/child_start/children）。量级是 O(块数)，可接受；若将来出现"宽体"热点，这里是一处可合并的分配。

## U36 记录（8132–8372：计划层可重建 ＋ 签名自校验 ＋ 走查/溢出分析入口）

**单元边界改切**：原表把 U36 写作 7883–8958，但那一段把 1063 行的 `emitPlan` 从中间切开。本轮按函数落点重切：
U36 = 计划层的四个声明（8132–8372），U37 = `emitPlan` 前半（计划层→帧布局），U38 = `emitPlan` 后半
（帧发布→展开→签名核对→发射→派发→尾巴→`verifyEmittedBody` 回填）。读到指纹 `9acc76f6`。

**五问**

1. **目的**：D46 之后"计划层"必须能在 spawn 展开后**原样重跑一遍**，于是拆成可重入的四件：
   `planBegin`（调查＋计划＋审计，纯数据）、`orderWalkFor`（把走查句柄重新绑到当前 plan 上）、
   `LayoutSignature`（展开前把"帧从什么算出来的"抄一份，展开后逐项比对，不等即 ice）、
   `planWalk`（发射序走查＋drain 走查＋溢出分析）。
2. **只覆盖声称的路？**
   - `planBegin` 的 `carried_tries`：`planBuild` 先跑（它不碰 `try_lowered`），随后把调用方的表**搬进来**并把
     调用方那份清空 ⇒ 所有权单向移动。`planBuild` 失败时表仍在调用方手里（`defer deinit` 收），采纳后失败则由
     `plan` 的 `deinit` 收 —— **两条失败路都不漏**。
   - `planWalk` 的 drain 走查是**必须的**（drain 体从入口不可达），注释把旧伤写清了（缺它时 drain 里的
     `z_call` 结果保留伪指令操作数 ⇒ verify 拒体）。
   - `LayoutSignature.verify` 的栈档扫描只扫**展开后新增**的指令；这一半的覆盖面由"溢出集比对"补上（见 D60）。
3. **新契约**：
   - `planWalk` 必须在 `lowerTries` 之后跑（替身已经进 AIR、走查表按当时的 AIR 长度定尺），而重建时
     **不重跑** `lowerTries`（替身已在 AIR 里，表靠 `carried_tries` 搬过去）；
   - 重建时的次序是硬约束：`planBegin` → `planWalk`（`seg_of`/`pos_of` 会 `reset` 清空重录）→
     `verify`。扫描之所以能看见新增指令的段号，正是因为 `verify` 排在重建走查**之后**；
   - `spawn_calls` **不重采**（展开把 `z_spawn` 的 `z_call` 换成了首驱 call，重采会丢掉这条"不开段"的豁免）。
4. **自检前件**：`InstTable.reset` 是"定尺＋全填哨兵"（`values.resize` ＋ `@memset`），不是只扩容 ⇒ 重建不会读到
   上一轮的旧段号。`seg_of` 的段号是**全局**的（`stations.items.len`，跨体累加），所以跨体比较有意义。
5. **锚点**：`tests/spawn-self-recursive.zig`、`tests/spawn-mutual-recursive.zig`（展开后重建这条路）；
   签名里的各条 `ice` 属"不可能发生"声明，不可达 ⇒ 按先例不设钉。

**发现：D60（低危，注释只写了规则没写分工）**——见下节。代码本身未发现缺陷。

**2026-10-22 补正（读完办公室的 U38 记录后加，不改上文）**：本节第 1 问把 `LayoutSignature` 写成"展开前抄一份、展开后逐项比对"，这只对 `pc_ty`/`sites`/`spill_defs` 三条成立——另外五条（局部/站点结果/值容器/产额/`loop_switch`）的"比对"其实是**自比**（`capture` 抄的就是 `verify` 拿来比的那对标量），恒真。该问题由 U38 记为 **D63** 并以 `84c5155f` 处置（`spawnSynthesisTag` 白名单机证 ＋ 删掉五条自比）；D60 那条注释补写与处置后的事实不冲突（`spill_defs` 比对仍是真检查），故保留原文，只在此挂号。

### D60 栈档扫描只说"展开新增的读必须同段"，没说另一半由谁管 · 注释不完整 · 低危

- **症状**：`LayoutSignature.verify` 的注释把规则写成"**Every** use the expansion added must stay in the
  segment that owns the storage it reads"，读起来像这条规则的全部执行者就是下面那个扫描。于是两个问题没人回答：
  ①为什么只扫 `inst_count` 之后的指令；②展开**改写**某条既有指令的操作数（`relinkSiteArgs`/`placeReads` 也是
  改写）时，谁管。
- **实情**：另一半是同函数上方那句 `spill_defs` 比对。重建的 `planWalk` 会在**改写后的整条 AIR** 上重跑
  `spillAnalyze`，一个"现在必须跨挂起"的值就会进 `spill.defs`，比对不等即 ice，而那条 ice 的措辞正是
  "moved a value across a suspension the published frame has no slot for"。两半合起来才完整，注释只写了一半。
- **改法**：补三句写明扫描范围（`inst_count` 之后＝展开新增的那批）与另一条路的归属。**零行为变化**。
- **为什么不加钉**：这条 ice 要成立得让展开把某条既有指令的操作数改成跨段读，今天造不出这样的程序；
  按 D51/D55 先例只改注释、不设不可达的钉，改完四条腿全量重测。

### 记录级观察（U36）

- **`verify` 内部的检查顺序是有意的但没写**：各条 `ice` 比对全在栈档扫描之前。若把扫描提到前面，一个"重建后
  本应下沉为 spill"的值会先在扫描处以"读越段"的名字报出来（措辞指向错误的原因）。当前顺序下 `spill_defs`
  先拒 ⇒ 消息准确。顺序正确，但只靠代码顺序维持。
- **`emitPlan` 顶部那句"Growth starts at `lowerTries`"确实成立**：`lowerTries` 之前只有 `planBegin`/`planWalk`
  层次的只读操作，`view` 的值拷贝在此之前已被 `main_owned` 抄空（`main` 之后只当索引表用）。
- **`expandSpawn` 跳过的伪指令不即时中止**：`declineMark(.spawn_shape)` 先落（first-wins，原因不被后来的
  `emit_shape` 覆盖），残留伪指令再由发射器的点名臂拒 —— 两条路指向同一次失败，措辞取更具体的那条。
- **`alloc_stack`/`station_stack`/`block_stack`/`yield_direct` 是**展开前**的档位决定**（帧定稿时的），重建不会
  更新它们；`verify` 拿旧档位配新段号是自洽的，因为"档位真变了"的那类会先被 `spill_defs` 拦下。

## U37 记录（8372–8900：`emitPlan` 前半——计划层到帧布局）

范围：`emitPlan` 从入口到"帧定稿"之前：视图纪律、范围门（`actorRetTyOf`/`zUserRetTypeOf`/`resolveIesUnion`/
`void_result`）、参数量与三类隐藏参、`@task` 改写、站点解码（`site_of`）、投递三档（direct/stack/frame）、
容器槽与局部槽的栈档升降、产额槽与 direct 档、五条普查日志、子帧槽的尺寸与对齐、`loop_switch` 槽。

**五问**

1. **目的**：把"这份体会占多少帧、每个值存哪一档"一次性算定，交给后半段去铺。**所有跨挂起判定都在这半段做完**
   （走查、溢出、四张档位表），后半段只按表发射、不再决策。
2. **只覆盖声称的路？**
   - 投递三档：**direct** 要 `uses == 1 且 all_reads == 1`（多一个消费者就会仍去读伪指令本身，而它不会被铺出来）；
     **stack** 要 `pseudoReadsStayInRun`；**frame** 是兜底。三档判据各自点名，注释都把"为什么"写了。
   - 零宽结果：`void` 直接跳过（无位置可投递）；**非 void 零位**且无消费者也跳过、有消费者则**拒体**（消费者会去读一个
     永不定义的值）。
   - `@task` 在**任何走查之前**改写成 `bitcast`（就地改标签＋载荷）⇒ 走查看到的是值而不是伪指令。
   - 声明对齐 `var x: T align(N)`：只在对齐**严格大于**类型自然对齐时才记到槽上。
3. **新契约**：
   - `child_ty_max` 与 `child_slot_align` **分开**：最大的子帧类型不一定是对齐最狠的那个，槽尺寸取前者、对齐取后者。
   - 站点结果/容器/产额的栈档用**入口区 alloca**（每次驱动都重新执行入口区 ⇒ 地址是本驱动的新地址），这正是
     "同段读写"判据的物理依据；`loop_switch` 的操作数**不能**用这一档（要跨回边挂起），注释写明了。
4. **自检前件**：`view` 只被用**一次**（`getMainBody()` 抄成索引表 `main`），此后所有读都按索引；`main` 是拷贝，
   `lowerTries` 的追加不会 dangling。`site_of` 的键集与 `plan.sites` 同源（都跳 `spawn_calls`）。
5. **锚点**：投递三档各有语料（`l2c-yield-spill`、`yield-slot-ladder`、`value-block-slot-ladder`、
   `comp-nonvoid-cross-two-segs`）；`demote: loop_carried=9` 是本段的计量读数。

**发现：D61（低危，标记说错位）**——见下节。

### D61 两处分节标记把"第一次 AIR 增长"说错位 · 文档漂移 · 低危

- **症状**（两处，同一根因）：
  - 分节头 `// ---- Cross-suspend analysis (read-only) ----` 的**第一句**就是 `lowerTries`，而它每次下降都给两条
    替身 `appendInstIndex`；
  - `// ---- Mutation point ----` 底下写 "AIR mutation starts here"，但它前面 `@task` 已就地改过标签与载荷、
    `lowerTries` 已追加过替身。
- **为什么不是"顺序错了"**：替身必须存在，走查才能"按替身而不是按 try"排那一对（`try_lowered` 查表）；
  所以追加只能待在分析段里。**顺序对，说的是错的**。
- **危害**：这个 pass 的切片纪律全挂在"第一次追加在哪"上（函数头注释："Growth starts at `lowerTries`；此后
  `view` 只能用来做按索引的读"）。标记反过来告诉读者"8727 之前没动过 AIR"，下一个人就会在这里跨 `lowerTries`
  持有一份借用切片。
- **改法**：分析段头去掉 `(read-only)` 并写明"下降 try 是本 pass 的第一次增长、它为什么必须在走查之前"；
  `Mutation point` 改成"发射器自己的合成从这里开始，AIR 早在上面就长过——所以这半段只按索引读，写入的新指令要靠
  新取的视图才看得见"。**零行为变化**。
- **证据**：`dd20e838` 重建；四条腿全量（557/557、63/63 ＋ 18 闸、69/69、8/8）；读数与 `9acc76f6` 完全一致。

### 记录级观察（U37）

- **伪指令消费者扫描是三层嵌套**（站点 × 体 × 成员），`countReads` 在里层。`perf-wide-arms-400`（801 体）正压这条
  形状；与 U34 记的 `childBodyId`/`drainBodyFor` 同源。
- **五条普查日志只做诊断**（station delivery / value block slot / yield slot / frame bytes / frame padding /
  alloc promotion），不进任何判据；`alloc promotion: locals=… stack_resident=…` 是"按需提升"的唯一计量出口。
- **`ret_ptr_insts`/`value_free_yields` 在前半段收集、后半段才用**（`ret_ptr` 指向调用方结果位置；无值产额不占槽）。
- `frame.audit()` 在帧定稿后立刻跑：槽组的边界与槽表互相核对，此后所有帧访问都从这些边界派生。

### 待 U38 核（本段范围外，留给下一单元的开放问题）

栈档对站点结果只要求 `pseudoReadsStayInRun`（所有读在 `seg_of(pseudo)+1` 段），而"结果被写进这块 alloca"的那条
store 落在发射器的续行（同一段）里 —— 这是"栈档 = 同一个驱动内写完读"的最后一块拼图，但它写着的位置要等 U38 把
`emitStation` 的 done 路读完才能钉死：直接投递档没有这条 store（子任务直接写消费者位置），栈/帧两档有。
不先假定，读到再做结论；若发现写入点与"同段"判据不对应，那就是一条真发现而不是注释问题。

## D62（2026-10-22，办公室）：八处注释把已退役的形驱动管线当成活概念 · 文档漂移 · 中危

- **来路**：D57 修掉"decline 之后还有第二条路"的五处说法，但清扫不完整。把 `z_lower.zig` 按
  `shape-driven|second road|falls back|decline by name` 全文件再扫一遍，仍剩八处同类文字：
  - "第二条路"族四处：`ZSnapshot` 的 doc（原 2534，"leaves its pseudo-instructions for the caller to
    **decline by name**"）、`expandDrive`（原 3226）与 `expandSpawn`（原 4213）的"**declines the body by name**
    instead of reaching the backend"、`emitPlan` 尾巴（原 9465）的"declines and **falls back** instead of
    reaching the backend as a broken module"。
  - "形驱动还在读同一份视图"族四处：`FrameAccess` 的 doc（原 1231-1235，"the **shape-driven rewrites** around
    them interleave …"）、`ParamLoad` 的 doc（原 1252-1254，"the unit **both the leaf and the compositor** hand
    to their operand rewriter (the rewriter stays **per body kind**)"）、`visitStationArgs`（原 2125-2127）与
    `walkUser`（原 6544）的"would change the view **the shape-driven passes** were written against"。
- **为什么错**：形驱动路已退役，两相合并后只有一条路。实际行为是 `zLowerFnBody:1474` 的
  `unclaimed_residue`／`unclaimed_empty` ⇒ **报错**：残留伪指令点名 tag，被回滚的体点名 decline 理由；后端
  `zPseudoResidue` 是到不了的兜底。而 `emitFrameAccess`/`emitParamLoad` 各只有**一个**调用点（都在
  `emitPlan` 内），操作数改写者也只有一个（`placeReads` ＋ 序言内联的那一轮），没有"按体种类分开"这回事。
- **危害**：与 D57 同一误读面——"被拒 = 退化成慢路"。`falls back` 那句最硬：它是这四句里唯一把后果直接写反的。
  另四处会让读者以为还有另一套消费者需要维护，从而在改动 `visit`/`walkUser` 的边界时做错的取舍。
- **改法**：八处全部改为实述——后果写"报错并点名"，机制写"`visit` 只回答单条指令自己的载荷，需要看到站点实参的
  扫描显式走 `visitStationArgs`/`walkUser`"，归属写"唯一调用点"。`ParamLoad` 一句同时点明序言会把参数的每个使用
  改指向这条 load（含 `site_of` 的实参副本），这才是它真实的下游。
- **证据**：纯注释，行为面零变化；构建得指纹 `8f327130…`，按**用户裁定**（注释/排版改动不必全量）抽样：
  `run-tests.sh spawn switch resume cancel drain` **107/107**、`run-reject.sh zfn residue` **16/16 ＋ rc=0** 且全局
  闸绿（`pseudo residue check: OK`、`guards=30/25/0/5`、`air data … arms=195`、`source doc refs 0 over 171`）。
  这不是零散顺手改：八处是 D57 同族的一次补扫，扫法（grep 关键词 + 逐个读整段）写在这里以便下次复用。
- **顺带更正的行号**：覆盖表 U38 原写 8900–**9495**，实际文件 9504 行（D61 的注释增行后没回填）；深夜交接档
  §七 的行号同理偏 2–24 行，那份是冻结合同的日期档，不改写，以本表为准。

## U38 记录（8900–9504：`emitPlan` 后半——帧定稿到 `verifyEmittedBody` 回填）

范围：帧定稿（`frame.audit` ＋ 字节/填补普查）→ **发布**（D46 A′，两把键）→ **spawn 展开 ＋
`LayoutSignature` 核对**（含计划层重建）→ **序言**（帧访问、结果指针、参数/局部/返回指针的重定向、溢出材料、
`loop_switch`/值容器/站点结果/产额的 slot 指针、入口派发）→ **`emitBody`** → 双尾 → `verifyEmittedBody` →
取消排水接线契约。读到指纹 `8f327130`（D62 之后的注释树；行为面与 `dd20e838` 逐字相同）。

**五问**

1. **目的**：把前半段算出的档位变成具体指令，并在交回 Sema 之前自证结构。三件事的顺序是硬约束：
   **先定稿并发布帧**（spawn 站点要按子帧定量）→ **再展开 spawn 并重建计划层**（展开会往体里拼接材料，
   旧计划描述的是展开前的体）→ **最后铺序言与体**（所有 slot 指针都落在派发之前，所以支配每个续行）。
2. **只覆盖声称的路？**
   - 展开的触发条件是"全 AIR 还有 `.z_spawn` 标签"，不是"还有未跳过的站点"：被跳过（decline）的 spawn 留在
     原地 ⇒ 展开后长度不变 ⇒ 不重建；随后发射器的 `.z_spawn` 臂按名拒绝整体。两条路指向同一次失败。
   - 重建的所有权是单向移动：`try_lowered` 与 `spill.slot_of` 搬出→置空→重建后搬回（`defer` 防二次释放），
     `survey`/`plan`/`spill`/`order_walk` 先 deinit 再重建，`spawn_calls` **不重采**（见观察）。
   - 序言三轮重定向（用户参数；局部 ＋ `ret_ptr`；溢出 def）都铺在**任何标签之前**，替换引用的定义支配所有
     读者；每轮收尾都用 `dataHoldsRef` 复查"走查漏掉的引用"，漏一条就 `reportMissedRef` ＋ 拒绝。
   - 站点实参要三条一起才覆盖全：`walkUser` 走内层调用表、`site_of` 的 `args` 槽单独改写、`placeReads` 里
     再由 `relinkSiteArgs` 补一次。缺任一条，实参副本就会指着没被铺出的指令。
   - 栈档的"同一个驱动内写完读"落在**指针**上而不是一条 caller-side store 上（见 U37 开放问题）：调用方只造
     指针材料（栈档在入口区 alloca、帧档在续行现场派生），写是子体通过结果指针自己做的那一次。
3. **新契约**：
   - 发布写两把键（`func_index` 与 `owner_nav`）；`owner_nav` 是**同 owner 实例共享的单槽**（U30/U31 记过），
     `dropFrameKeys` 对称删两把，最坏退化是多算一次 `ensureFuncBodyUpToDate`。
   - 重建**不重跑** `lowerTries`（替身已在 AIR 里），且 `planWalk` 必须早于 `layout.verify`——段表按重建时的
     AIR 长度定尺，展开新增的指令才有段号。
   - `LayoutSignature.verify` 里真正有牙的是三条：`pc_ty`、`sites`、`spill_defs`。`sites` 相等等价于
     "站点集合与顺序不变"，而展开只往体内拼接**非站点**材料（展开合成的是 field_ptr/store/bitcast/call/
     ptr_add/load/cmp/switch_br/cond_br/br/z_label/wrap_errunion_payload），所以段号编号随之不变——前半段
     做的档位决定（`alloc_stack`/`station_stack`/`block_stack`/`yield_direct`）因此仍成立。其余五条见 D63。
   - 排水接线契约：`z_drain_ranges` 记录过的每个站点都必须出现在 `emitter.drains_used` 里，否则 **ice** 而不是
     decline（decline 会被读成"这个形状不支持"，而它其实是漏接线的 bug）。
4. **自检前件**：
   - `frame.audit()` 在发布前把槽组边界与槽表对平，此后所有帧访问都由这些边界派生。
   - `assertPrologueSeeded` 在站点 setup 铺完后立刻跑（pc ＋ 每个形参槽）：漏写一个槽在发射处就暴露，不必等
     resume。序言那份（参数槽）在参数循环里同理。
   - 产额直接档对 `task_ty_opt.?` 的解包有上游门：`yield_slot_req` 非空而 task 类型缺失时已按 `yield-task-ty`
     拒过，且 `yield_direct ⊆ yield_slot_req`。
   - 参数循环用**展开前的** `main` 找 `.arg`、用**展开后的** `inst_count` 做重定向：两者都对——参数不会被
     拼接，而拼接材料里的实参引用必须被重定向（内层首驱调用的用户实参正是指着那批 `.arg`）。
   - `placeReads` 只对没有直接投递形状的站点跑（`station_slot_req`）；直接投递的体里伪指令不被铺出，所以多一个
     消费者就会读出未定义值——由 `uses == 1 and all_reads == 1` 拦住。
5. **锚点**：`tests/spawn-self-recursive.zig`、`spawn-mutual-recursive.zig`（发布→展开→重建）、
   `tests/cancel-drain-two-sites.zig`（排水契约）、`tests/value-block-slot-ladder.zig` 与
   `tests/yield-slot-ladder.zig`（三档投递）、`tests/stress-promote-many.zig`（局部提升）、
   `perf-wide-arms-400`（体数，量的是本段的 `childBodyId`/`drainBodyFor` 线性扫描）。

**U37 留的开放问题（已解，不是发现）**：栈档站点结果的"写"不是调用方的一条 store，而是**子体通过结果指针
自己写的那一次**；调用方只造指针。三种档位的指针材料分别是：栈档＝入口区 alloca（`emitPlan` 在帧段就把它
append 进 `z_main`，每次驱动重跑入口区 ⇒ 指针是本驱动的新地址）；帧档＝在站点续行现场 `field_ptr` 派生（与
读同段）；直接投递＝消费者自己的位置。所以"栈档＝同一驱动内写完读"由三件事共同保证：入口区重跑（地址新鲜）、
`pseudoReadsStayInRun`（读都在 `seg_of+1`）、子体在本次调用的 done 路上写入。U37 记录里"那条 store 落在续行"
把"指针材料的段"写成了"写的段"，实质结论不变。**无发现。**

**发现：D63（已处置，`84c5155f`）**——见下节。

### D63 `LayoutSignature.verify` 的五条清单比对是自比（恒真），而它想防的"展开引入需要帧槽的构造"无人检查 · 自检有效性 · 低危

- **症状**：`capture` 把 `alloc_insts`/`station_slot_req`/`value_blocks`/`yield_slot_req`/`loop_switch_insts`
  dup 进签名；`verify` 把这五份与 `lists.*.items` 比——而 `emitPlan` 在 capture 与 verify 两处传的是**同一批
  `ArrayList.items`**（`alloc_insts` 等从头到尾只采集一次），所以五条 `std.mem.eql` 恒为真。
- **与 doc 的冲突**：`verify` 的 doc 写 "Every comparison names the fact that differs, because a hit here means
  the expansion and the frame disagree about a slot"，读起来这八条都在守帧；实际只有 `pc_ty`、`sites`、
  `spill_defs` 三条能命中。
- **为什么今天不出事**：帧**故意不重建**（调用方已按发布出去的帧给子任务分配过），所以展开必须不改变槽需求；
  而 `sites` 相等（真检查）＋"展开只合成非站点材料"（读代码可知）已经把站点集合钉住，`spill_defs` 把
  "现在必须跨挂起"的值钉住。五张表本身也确实不会变——但它们**没被验证**，只是被假设。
- **危害**：这是"检查读起来很强、实际恒真"的那一类，比没有检查更糟：下一个改动展开合成物的人会以为"加了
  帧槽需求会被这道门拦住"，而它不会。与 D53/D54 同族（静默面），但这里连静默都不是，是假阳性保证。
- **处置候选**（都要用户裁定，本段不改）：
  - **(a) 一条标签白名单**：在 `verify` 末尾那个"扫展开新增指令"的循环里，先断言每条新增指令的 tag 属于
    "展开会合成的那一组"（`call`/`store`/`load`/`field_ptr`/`bitcast`/`ptr_add`/`cmp`/`switch_br`/`cond_br`/
    `br`/`z_label`/`wrap_errunion_payload`/`optional_payload` 等），不含 `.alloc`/`.z_yield`/带值
    `.block`/`.loop_switch_br`/`.ret_ptr`/`z_call`。这一条就把"五张表不可能变"从假设变成**机证**，且失败是
    响亮 ICE；顺带还能把那条扫描里"走查弃权就 `continue`"的洞补上（不认识的 tag 直接失败）。
  - **(b) 重建后重新采集四条纯扫描**（局部/值容器/产额/loop_switch）并真比对。`station_slot_req` 带着决策
    （`countReads` ＋ 三档阶梯），重新采集要复制一套判据，不建议。
  - 无论选哪条，五条自比都应从 `verify` 里消失或改成"输入不变"的断言——留着伪装成守门最危险。

- **2026-10-22 处置（`84c5155f`）**：取候选 (a) 的机证形态，并把它落成三件一起。
  ① **白名单**：新增 `spawnSynthesisTag`（放在 `expandSpawnOne` 之后，作为"一次展开会 append 什么"的
  单一声明），`verify` 对 `[capture_len, air_len)` 的每条指令先过它，不在表内即
  `ice("spawn expansion synthesized {s}, which the published frame was not sized for")`。`.block` 是唯一按
  **类型**判的 tag（展开自造的容器都是 void；带值容器会占块槽——正是这条检查要挡的类）。
  ② **删掉五条自比**（连 `Lists` 载体一起），只留 `pc_ty`/`sites`/`spill_defs` 三条能命中的比较，并在
  struct 的 doc 里把"三条重算比对 ＋ 其余输入靠'没加进来'来保"写清。
  ③ **两个洞一并堵上**：`walkUser` 的错误不再 `catch continue`（`verify` 改 `Zcu.SemaError!void`，单调用点
  `try`）；走查弃权不再静默跳过，而是 ICE——白名单里的每个 tag 都是这条走查能读的，所以弃权只可能是走查回归，
  而静默跳过会让一条栈档跨段读从扫描里漏掉。
- **证据（双侧）**：不响＝全语料 557/557（含 spawn 族与自递归/互递归形状）说明白名单**完备**；必响＝一次性在
  `expandSpawnOne` 里多 append 一条 `.alloc`，`tests/spawn-self-recursive.zig` 立刻崩在
  `verify` 的新 ICE 上（traceback 落 `verify` → `emitPlan`），回退后重建指纹逐字节复原为 `de1210b8…`。
- **四条腿**（`de1210b8…`，全量实测）：正例 557/557、拒降 63/63 ＋ 18 闸 `rc=0`、单元 69/69、探针 8/8。
- **未取 (b) 的理由**：四条纯扫描重采要复制采集循环，而 `station_slot_req` 带 `countReads` ＋ 三档阶梯的决策，
  重采等于把判据写第二遍；白名单一条更强也更短——它回答的是"以后会不会有东西碰帧"，而 (b) 只回答"这一次是否一样"。

**记录级观察（U38，不算发现）**

- **"`spawn_calls` 不重采"的理由比实际强**：展开成功后那条内层 `z_call` 已被就地改成 `dbg_empty_stmt`
  （`live_tags[zcall_idx] = .dbg_empty_stmt`），所以重采只会收集到"被跳过的 spawn"，集合与展开前等价。保留
  展开前的集合仍然更省更安全，但 U36 记录里"重采就丢掉豁免"的说法描述了一个被 clobber 抹掉的状态。
- **`verify` 的段扫描有两处 `continue`**（走查报错、走查弃权）：检查因此可能漏掉一条真正跨段的读。D63(a) 的
  白名单能把"弃权"变成硬失败，比现在好；这也是 U32 记录里那条"与 D55 同类"的落点。
- **`spawn_sites` 用全 AIR 标签计数、`expandSpawn` 用体扫描定位**：一个不在任何体里的 `.z_spawn` 会让计数
  非零却什么都不展开（今天不可达——Sema 切掉的是内层调用，不是伪指令）。计数也可以顺手做成 `survey` 的副产物。
- **序言三轮重定向都是"对全 AIR 每条指令调一次 `visit(.replace)`"** ⇒ O(参数数 × 指令数)。参数少，未进性能弧；
  若将来出现"参数很多"的形状，这里是二次项。
- **`emitStation` 的 doc 里 "resets the child counter"** 指子帧的 pc 槽（写 0），"counter" 容易被读成站点
  计数器；纯文案，留待一次批量收口。
- **`main`（展开前的体拷贝）在展开后仍被用于两处**：找 `.arg`、拼 `z_main` 首部。两处都只认 `.arg`，
  拼接不会动它们，所以过期无害；但这是一个"过期切片仍然可用"的例子，值得在 doc 上写明它只用于参数。

## U39 记录（Sema 6931–7530：返回类型侧表、`@Task()` 派生、钩子校验、保留字段护栏）

范围：`zGetActorRetTy` 6933 · `zEvalGenericRetTy` 6983 · `zRecordUserRetTy` 7044 ·
`zUserRetTyOfInnerCall` 7072 · `zSpawnResultAgree` 7095 · `zUserRetTyOfCallee` 7146 · `ZTaskTypes` 7168 ·
`zGetTaskTypes` 7180 · `zGetTaskInfo` 7273（含两段钩子校验与 `z_ctx_validated` 发布）· 保留字段三件
7442–7516 · `zFailIfComptime` 7585（2026-10-22 由 `zGuardRuntime` 改名）。读到指纹 `f5fe060c`（U39–U41 同一棵树）。

**五问**

1. **目的**：把 `std.ztask` 里的用户声明翻成编译期事实——`ActorRet` 的两臂顺序（pass 按 0/1 编码）、
   UserRet 侧表（`z_fn_user_ret_types`）、`@Task()` 的头类型（实例化 `std.ztask.Task`）、两个钩子的签名、
   以及"这个上下文类型已经验过"的凭证 `z_ctx_validated`。这一段不做任何代码生成。
2. **只覆盖声称的路？**
   - `zGetActorRetTy` 是两段式：锁内只读缓存、锁外解析、锁内写回；解析时按名证明枚举**恰好两臂且顺序为
     (yielded, done)**——因为 pass 用 0/1 寻址。
   - `zRecordUserRetTy` 在锁**之前**先做 poison 早退（泛型模板的 UserRet 不可知），然后双键登记
     （`func_index` ＋ `owner_nav`），并且**在持锁状态下**调用 `zGetTaskInfo`。这一条是 U40 的伏笔：
     `zGetTaskTypes` 不能自己加锁，加锁就自死锁。
   - 登记点共三处：`funcCommon` 的非 IES 非泛型（10818 的 nav 块 ＋ 10915 的 `zRecordUserRetTy`）、
     IES 分支（10865）、泛型实例出生（8999）。三处都调 `zGetTaskInfo`，所以"每个 z_fn 体下降前
     `z_ctx_validated` 已发布"成立（pass 的 ice 前件可信）。
   - `zSpawnResultAgree` 不是恒等而是**强制**：payload 必须恒等，错误集按子集（推断集先按需解析），
     `anyerror` 只在 result 侧放宽；不匹配时回传已解析的类型供调用方打印。
   - `zGetTaskTypes` 的快路径在实例化**之前**，这是"钩子签名里写 `@Task()` 时重入能命中缓存"的原因
     （见 D66：它只覆盖这一种重入）。`ctx` 的类型检查（非 void 必须是 struct）在快路径之前，所以
     "缓存已存在"不会跳过它。
   - `zCheckReservedTaskStore` 只挂在 store 上（读合法：`@task().canceling` 是协作的基本手段）：整头赋值
     直接拒，字段链靠 `struct_field_ptr*`/`bitcast` 回溯到任务头（深度上限 8），按**字段名**判保留；
     两条出口（指针交给别的函数后由它写、`@memset` 之类绕过 store 路）写在 doc 里，没有假装兜住。
3. **新契约**：`z_ctx_validated` 的生产者是 `zGetTaskInfo`，消费者是 pass 三处（`resolveTerminalHook`
   的不等即 ice、`zLowerFnBody` 的 `.none` 即 ice、spawn 头部 ctx 字段）；`z_task_ty` 的消费者是保留字段
   护栏（读）与 `TaskHead.resolve`（按名 ＋ 按类型证明）。两槽都没有"清理"路径——一次编译一个上下文，
   这是设计。
4. **自检有效性**：pass 的三处 ice 前件由 Sema 保证，U39 核实成立（三处登记都过 `zGetTaskInfo`；无体声明
   不登记，而 z_fn 没有 extern 形式）。`zCheckReservedTaskStore` 的 `z_task_ty == .none` 早退不是漏洞：
   指针的类型只可能来自 `@Task()` 解析，那一步已在本线程发布。
   （2026-10-22 订正：登记路径已改为只取身份 `zGetTaskTypes`，本条的"三处登记都过 `zGetTaskInfo`"与
   "那一步已在本线程发布"的归属都不再准确，理由改由"任何 z_fn 体只能经站点到达"承担 —— 见 **U54 / D92**；
   早退本身经探针实测仍成立，发布点是 `zGetTaskTypes`。）
5. **锚点**：`tests/ctx-on-finish.zig`（三条终止路都跑钩子）、`tests/task-head-layout.zig`（头预算）、
   `tests-reject/rej-task-head-*.zig` 四条（整头/保留字段/状态载荷/状态续行写入）。

**发现：D64（`z_ctx_validated`/`z_task_ty` 的"锁"描述与实现不符）、D65（换行残留的重复词）——见下节。**

## U40 记录（Sema 7530–8010：z 原语、取消排水、`z_call` 公共体）

范围：`failZFnOrdinaryCall` 7534 · `zirZYield` 7540 · `zirZDeferDrain` 7560 · `zirZTask` 7598 ·
`zirZResumeArgTy` 7615 · `zirZCtxInitArgsTy` 7630 · `zirZTaskTy` 7663 · `zirZResumeCancel` 7674 ·
`zCallRecordEdge` 7720 · `zCallReaches` 7744 · `ZCallSite`/`zCallExpand` 7766 · `zirZFieldCall` 7868 ·
`zirZCall` 7938。

**五问**

1. **目的**：把四个 z 原语（`@yield`/`@task`/`@resume`/`@cancel`）落成伪指令，把 drain 落成"表项 ＋ 一段
   无主 AIR"，把 `z_call` 落成"内层真调用 ＋ 外层伪指令"。共同约束是：**伪指令只承载类型与载荷，语义全在
   pass**；Sema 只保证"能到达 pass 的东西是自洽的"。
2. **只覆盖声称的路？**
   - `@resume/@cancel`：静态类型必须**严格等于** `*@Task()`（恒等，不强制转换），实参向 `ResumeArg` 强制；
     载荷是 `Air.Bin{t, arg}`。
   - drain：子块分析（不内联、正常流不执行），成员以 `air_extra` 切片登记，键是 `(func, 上一个 z_call 站点)`。
     AstGen 每个 `z_call` 表达式**恰好**发一条 drain（`zCallExpr` 里单点调用），所以键唯一；空 drain 与
     "无关联站点"都退化成跳过。
   - `z_call` 公共体：`analyzeCall` 之后**按块列表位置**切掉 `[inner_pos, len)`，实参求值前缀保留（pass 要的
     是实参的来源）；外层伪指令载荷 = `Call{args_len + 3 hidden + bound}` ＋ 一个尾词（内层 `.call` 的 index）。
     `ensure_result_used` 用 **UserRet** 判，不用 ActorRet——这是"用户层面的丢弃检查"与 ABI 的分离点。
   - `@yield`/`@task`/`@resume`/`@cancel`/`@spawn` 先过 `zFailIfComptime`（comptime 拒）；类型节点
     （`@Task()`、ResumeArg、init 形参元组）**故意**不过——它们只合成类型，comptime 合法。
   - 环检测：`zCallRecordEdge` 只在能解析到 `.func` 时记边，`zCallReaches` 做 DFS；两条失败路（分配失败、
     间接被调）都退化成"无环"，由 pass 的重入守卫兜底——doc 明写了"backstop 不是安全网"。
3. **新契约**：`z_last_zcall`/`z_last_zcall_func` 是**跨原语的单槽锚**（drain 靠它绑定站点），在 `Sema` 结构体
   上（62–66 行），每次 `z_call` 结尾重写；drain 只在**同一函数**内绑定（跨函数即丢弃）。伪指令的 UserRet
   类型来自 `zUserRetTyOfInnerCall`（实例优先、声明兜底）。
4. **自检有效性**：`zCallExpand` 的两条 `assert`（块列表没退回、内层调用是指令）都是"上游只 append"的事实；
   切开后缀不会让 AIR 引用失效（后备存储保留），这一点 U38 的 pass 侧也依赖（按位置而非 index）。
5. **锚点**：`tests/cancel-drain-two-sites.zig`（两个站点的两段 drain）、`tests-reject/rej-mix-yield-zcall.zig`、
   `tests/inferred-zcall-cross-suspend.zig`（推断集实例）、`tests/spawn-self-recursive.zig`（环诊断形态）。

**发现：无。**（`put` 覆盖语义、单槽锚的限界见"记录级观察"。）

## U41 记录（Sema 8010–8240：`@spawn` 站点）

范围：`zirZFieldCall` 7868（字段语法收口，与 7938 同一个公共体）· `zirZSpawn` 8008–8240（实参展开、
`spawn_alloc` 占位调用、`is_non_err` 叉 ＋ join 骨架、OOM 臂、内层首调、Result 同意、ctx 两种形状、错误迹）。

**五问**

1. **目的**：把 `@spawn(alloc, f, args[, ctx_init])` 落成"一个错误联合值 ＋ 一个 `z_spawn` 伪指令"：错误路
   （OOM）由 Sema 用原生 `is_non_err` 叉 ＋ join 骨架自己搭完（pass 不手造跨类型错误返回），成功路把
   `[]u8`、内层首调、ctx 初值、`init` 的实参一起装进伪指令。
2. **只覆盖声称的路？**
   - 三个隐藏实参在 `spread` 尾部用 `undefValue` 填（task/frame/result），由 pass 按实参个数回填；
   - `spawn_alloc(alloc, 0, 1)` 的两个占位（长度 0、对齐 1）——对齐取 1 不是 0，因为 `Alignment.fromByteUnits(0)`
     会 assert，degrade 路径上必须仍是合法值；
   - ctx 两种形状在叉与 join **之前**定形（`init` 存在 ⇒ 解第四实参元组；否则 `structInitEmpty`；有第四实参
     而无 `init` ⇒ 报错），所以产出支配每个使用点；
   - `init` 声明在单发编译下不会被分析 ⇒ 显式 `ensureFuncBodyUpToDate`，否则 pass 的调用落到无体声明；
   - 错误迹：任一实参是 error 类型才插 `save_err_return_trace_index`，且插在 ok 臂**入口**（OOM 叉之后）。
3. **新契约**：`z_spawn` 载荷 = `{allocator, call(内层 z_call 伪指令), alloc(解包出的 []u8), ctx_value,
   init_fn, init_args}`；`join` 块的体只有一条 `cond_br`，两臂 br 回 join。`@spawn` 的结果类型是显式
   `error{OutOfMemory}!*@Task()`（不靠推断）。
4. **自检有效性**：`init_args_ty.isTuple` 用 `std.debug.assert`（AstGen 已按 `z_ctx_init_args_ty` 定类型）——
   Sema 没有 `ice`，这里沿用上游的 assert 约定，不是遗漏。
5. **锚点**：`tests/spawn-userdata-{default,init-runtime-args,write}.zig`、`tests/spawn-oom-handling.zig`（OOM 臂）、
   `tests/spawn-result-errset-{subset,dual-payload,dual-set,superset}.zig`、`tests/spawn-align-request.zig`。

**发现：D66（z_fn 钩子被诊断成 `dependency loop detected`）——见下节。**

**记录级观察（U39–U41，不算发现）**

- **`zGetTaskInfo` 没有快路径**：每个 `@yield`/`@task`/`@resume`/`@cancel`/`@spawn` 都会重跑两段钩子校验
  （命名空间查找 ＋ `analyzeNavRef` ＋ 签名检查）。缓存只覆盖 `Task` 实例化，所以 `zGetTaskTypes` 注释里的
  "repeat calls are cheap" 只在实例化这一层成立。
- **`zEvalGenericRetTy` 是手抄上游** `analyzeCall` 的 poison 臂（注释明说是为了保持上游可移植性），漂移只能
  靠测试兜住；这是一处已知的"两份同构逻辑"。
- **drain 表键 `(func, site)` 的唯一性**依赖 AstGen 每个站点只发一条 drain；`put` 的**覆盖**语义则是重分析所需
  （同一函数重分析会换一段范围）。两件事都没写在 doc 里，读表的人容易以为"一站点一段"是表保证的。
- **`zCallExpand` 的"按块列表位置切"**：被丢掉的后缀留下未使用的 AIR 槽位，所以块位置与 AIR index 会分家
  ——pass 侧 `emitPlan` 用位置、站点表用 index，这条不对称是既有设计（U38 已读）。
- **`zirZSpawn` 的 `spread` 尾部 undef**：三个隐藏形参的类型来自 `func_ty`（已含 `z_fn` 位），所以
  `undefValue` 的是 `*anyopaque`/`*frame`/`*Result` 这类真实类型，不是 `undefined` 类型。

### D64 `z_ctx_validated`/`z_task_ty` 的 "Guard: comp.mutex" 与 "written once" 与实现不符 · 并发/文档 · 低危

**症状**：`Zcu.zig` 对 `z_ctx_validated` 写 "Guard: comp.mutex (written once, in the task-info slow path)"；
`zGetTaskTypes` 写 "No lock here: this path already runs under the compilation mutex"；`zGetTaskInfo` 写
"Same lock story as `z_task_ty` above"。三句都不成立：

- `zGetTaskInfo` 每次调用都跑两段钩子校验，并在结尾**无条件**写 `zcu.z_ctx_validated`：不是 "written once"，
  也不是只有 slow path 写。
- 它的十个调用点里，只有 `zRecordUserRetTy`（7062）是在**持锁状态**下调用的；其余九处（`@yield`、`@task`、
  `@resume`/`@cancel`、ResumeArg 节点、ctx 形参元组节点、`@Task()` 节点、`@spawn`、`funcCommon` 两处、
  泛型实例出生）都不持锁。所以 "already runs under the compilation mutex" 只对一处成立。

**机理与为何今天不出错**：`zRecordUserRetTy` 持 `comp.mutex` 调 `zGetTaskInfo`，所以槽位的写**不能**再加锁
（自死锁），注释便把它反向写成"调用者已持锁"。真正让今天安全的是两件事，都与锁无关：

1. 两槽都是**幂等 memo**：值只由 root 的声明推出，每个写者写进的是同一个 interned index，写多少次都一样；
2. 读侧每个读者在读到它之前都在**本线程**写过一次——`*@Task()` 类型的值或指针不可能不经 `@Task()` 解析
   而存在；pass 的读又发生在分析之后。最坏读到 `.none`，而 `.none` 的读者要么自己重推（`zGetTaskTypes`
   快路径），要么在 pass 里被 `ice` 抳住。

**风险面**：如果将来有读者把 `.none` 当成"没有上下文"的真值（`zCheckReservedTaskStore` 就是这么读
`z_task_ty` 的，且 `.none` 时**放行**），而该读者不满足"本线程先写过"这个未成文前提，护栏会静默失效。
现在它能满足，但前提没写在任何地方。

**处置候选**：(a) 只改文案（三处注释 ＋ `Zcu.zig` 的 guard 行），把"锁"换成上面这条幂等 memo 的事实，并
写明"加锁会与 `zRecordUserRetTy` 自死锁"；(b) 把写真正放进 `comp.mutex`，同时把 `zRecordUserRetTy` 改成
锁外先调 `zGetTaskInfo`——改动更大，还要重审 `z_task_ty` 的竞争。建议 (a)。

- **2026-10-22 处置（`a35356f7`）**：取 (a)，四处文案改成一件事——槽位是幂等 memo，写不加锁且**不能**加锁
  （`zRecordUserRetTy` 持锁重入），读侧的保证是"每个读者在读到它之前已在**本线程**发布过"（`*@Task()` 值不
  存在没经过 `@Task()` 派生），保留字段护栏的 `.none` 早退就是靠这条。改到：`Zcu.zig` 的 `z_ctx_validated`
  guard 行、`z_task_ty` 的指向句、`zGetTaskTypes` 的 "No lock here" 段、`zGetTaskInfo` 的 "Same lock story"
  句。纯注释，按裁定抽样：`run-tests.sh spawn ctx yield resume cancel` **123/123**、`run-reject.sh task-head`
  **2/2** ＋ 全局闸 `rc=0`；指纹 `81f4b24c…`。

### D65 注释换行残留的重复词 "The / The context declaration" · 文档 · 极低

`src/Sema.zig:7622`：`zirZCtxInitArgsTy` 的 doc 第一行以 `... only Sema can name it. The` 结尾，下一行以
`The context declaration lives ...` 开头——手写换行把 "The The" 拆到了两行。全文扫描（去注释前缀后比较行尾词与
下一行首词）只有这一处；`src/Sema.zig:6` 与 `34477` 的 "the the" 是上游原文，不动。

- **2026-10-22 处置（`a35356f7`）**：把两行并成一句（`... only Sema can name it. The context declaration
  lives ...`），后面的换行重排以保持宽度；同一笔的抽样与 D64 共用。

### D66 把钩子声明成 `z_fn` 时报 `dependency loop detected` 而不是签名错 · 诊断质量 · 低危

**症状**：`ZTaskContext.on_finish`（或 `init`）写成 `z_fn` 时，用户看到的是
`error: dependency loop detected`（指问钩子声明），而不是 `zGetTaskInfo` 里准备好的两条签名错
（"must take *@This() and *@Task() as its two parameters" / "must return void"）。

**机理**：钩子校验块在 `zGetTaskInfo` 里**无条件**执行（缓存只短路 `Task` 实例化）。钩子若是 z_fn，
`analyzeNavRef` 拉起它的 `funcCommon` → `zRecordUserRetTy` → `zGetTaskInfo` → 又回到钩子校验 →
`analyzeNavRef` 撞上正在分析的声明，上游就报循环。实测无挂死（`timeout 40` 内报错返回）。

**注释不符**：`zGetTaskInfo` 里那句 "that re-entry is what a `dependency loop detected` failure would
otherwise report" 暗示"先发布缓存"能避免这类循环——它只避免**经 `@Task()` 类型节点**的那条重入；
钩子自身是 z_fn 时整段校验重入，缓存拦不住。

**处置候选**：(a) 注释补上这条限界（承认 z_fn 钩子会以循环报错收场），零风险；(b) 给钩子校验加一个
"在进度"状态（`z_ctx_validated` 三态：未验/在验/已验），内层重入跳过、外层报真正的签名错。建议先 (a)，
(b) 待裁定。

- **2026-10-22 处置（`01bb6438`）**：两条腿一起做，走的是"消因"，不是 (a) 的认账也不是 (b) 的三态。

  **① 把循环拆掉（根因）**：四个登记点真正用的只有 `task_ty`，却都调 `zGetTaskInfo`——声明分析因此顺手
  把钩子校验拉了起来。改为调 `zGetTaskTypes`（纯类型派生、从不校验）：`funcCommon` 两处、`zRecordUserRetTy`、
  泛型实例出生。`z_fn` 钩子的声明分析于是能正常完成，钩子类型可解析，校验看到的是**已解析的类型**，而不是
  "正在分析中"。`zRecordUserRetTy` 同时把 `zGetTaskTypes` 挪到**取锁之前**：派生会分析声明，而那类分析在记
  z 表时自己取 `comp.mutex`（旧写法在持锁状态下做嵌套分析）。
  **② 把错名字说出来**：两段钩子校验在**算术前**加 `is_z_fn` 检查，走新助手 `failZHookIsZFn`，报在**钩子自己
  的声明**上（`zcu.navSrcLoc`），文案 `ZTaskContext.<init|on_finish> must be an ordinary function, not a z_fn`。
  放在算术前是必要的：`z_fn` 的 `FuncType` 带三个隐藏形参，算术语会把它报成"多了一个参数"（实测文案是
  `must take *@This() and *@Task() as its two parameters`）。
  **③ 不变量换主人**：`z_ctx_validated` 的发布者从"每个 z_fn 声明"变成"**创建/驱动 task 的站点**"
  （`@spawn`/`@yield`/`@task`/`@resume`/`@cancel` 仍调 `zGetTaskInfo`）。`resolveTerminalHook` 与
  `zLowerFnBody` 的注释、`Zcu.z_ctx_validated` 的锁故事、`zGetTaskTypes` 的"持锁调用"句同步改写；论证换成
  "pass 下降的每个 actor 体都由某次 `@spawn` 造出来，而那次分析在体被分析之前就跑完了校验"。三处 `ice` 不变。

  **两侧证据**：不响＝四条腿全量（`e4b1c3f4…`）：正例 557/557、拒降 65/65（新增 2 例）＋18 闸、单元 69/69、
  探针 8/8（`perf-` 子集；全套 13 例为 12 pass ＋ 1 例旧的 `void-switch-plain` 崩）。必响＝`work/tmp/d66/` 的
  `on_finish` 与 `init` 两个探针：修复前报 `error: dependency loop detected`，修复后指在 `z_fn` 关键字上；
  `@Task()` 形参变体与"多一个形参"变体也验过。
  **钉子**：`tests-reject/rej-spawn-ctx-on-finish-zfn.zig`、`tests-reject/rej-spawn-ctx-init-zfn.zig`。

  **取舍**：(a) 只是把现状写成注释，下一次形状变化还会以循环冒出来；(b) 能让外层报签名错，但要新增共享状态、
  处理失败回滚与跨线程跳过，报出来的仍是用户没写过的 `ActorRet`。消因后 (b) 不再需要：重入本身不存在了。
  **残余**：`z_fn` 钩子的体里若没有 `@yield`/`z_call`，AstGen 会先报它自己的 `z_fn must contain z_call or
  @yield`（D8 的文案），新诊断只在"语法上是合法 z_fn"时才轮到。

## U42 记录（Sema 交叉面：隐藏参数、注册四象、`z_fn` 位传播、强制门）

范围：`z_hidden_param_count` 8413 · `CallArgsInfo.trailing_undefs`/`count()` 8465–8492 · `analyzeArg` 的
隐藏形参填充 8507 · `analyzeCall` 的 z 门 8620 · IES 返回类型回退 36559 · 泛型实例出生时的 `is_z_fn` 位
（`InternPool.getFuncInstance` 9668 / `getFuncInstanceIes` 9812）· `funcCommon` 的 `z_user_ret` 块 10813–10900 ·
`zirBuiltinCall`/`zirCall` 的双层禁普通调用 · `coerceExtra` 顶部的 z_fn 强制门 29968 · `funcCommon` 读取
`.is_z_fn` 27007 · AstGen 侧的隐藏形参追加与四条禁令（4440–4466）。

**五问**

1. **目的**：把"z_fn 是另一种函数"这件事摊到上游的每一个交叉面上：参数计数、泛型实例、推断错误集、强制转换、
   声明分析。每一面都要么显式分支，要么有理由保持不变。
2. **只覆盖声称的路？**
   - **隐藏形参**：类型是 AstGen 追加的无名 `*anyopaque`/`*anyopaque`/`?*anyopaque`（位置语义，布局无关）；
     `analyzeArg` 对 `real_arg_idx >= num_args` 的实参填 `undefValue(声明的隐藏类型)`，`count()` 把
     `trailing_undefs` 算进总数。三个站点（`zirZCall`/`zirZFieldCall`/`zirZSpawn`）都设 3，且都先把用户侧
     元数核一遍再交给 `checkCallArgumentCount`（否则报错会带出隐藏形参的数目）。
   - **四个象限都登记了 UserRet**：非泛型＋显式（`z_user_ret` 的 nav 块 ＋ `zRecordUserRetTy` 双键）、
     非泛型＋IES（`func_decl` 的 IES 块）、泛型＋显式（实例出生）、泛型＋IES（实例出生 ＋ 影子实例双键）。
     四路都调 `zGetTaskInfo`，所以 `z_ctx_validated` 在"体被下降"之前总已发布（U39 的第 4 问）。
   - **`is_z_fn` 位随实例化传播**：`getFuncInstance` 与 `getFuncInstanceIes` 都从 generic owner 复制该位，
     否则泛型 z_fn 实例会看起来像普通函数、普通调用得以进闸（静默 ABI 错）。
   - **IES 的返回类型回退**：z_fn 声明返回是 ActorRet，`ip.errorUnionSet(ActorRet)` 会读到错字段；
     `resolveInferredErrorSetOfFunc` 改从 `zUserRetTypeOf(func_index)` 取 union，其余形状不变。
   - **强制门**：`coerceExtra` 顶部按 `isZFn` 位拒绝跨类转换（告警专用——真正的拦是类型恒等：`is_z_fn`
     是 FuncType 的一部分，两边的 interned index 不同）；`z_fn`→函数指针退化在门的下方根本到不了。
   - **普通调用的三层禁**（`zirCall`/`zirBuiltinCall`/`analyzeCall`）用一个助手统一文案；`analyzeCall` 那层
     用 `operation != .@"z_call"` 作为唯一豁免口——三处 `z_call` 站点都传 `.@"z_call"`。
3. **新契约**：`z_hidden_param_count` 的唯一来源是 `AstGen`（Sema 转引），`Zir`/`InternPool`/`z_lower` 都不再
   定义第二份；隐藏形参的**位置**语义（task/frame/result）由 AstGen 的追加顺序与 pass 的回填顺序对齐。
4. **自检有效性**：`zCallExpand` 的"上游只 append"依赖由 `assert(block.instructions.items.len >= call_start)`
   点名；`coerceExtra` 的门只是诊断，真正的约束是类型恒等（即使门被绕过，`eql` 也不会相等）。
5. **锚点**：`tests/zfn-generic-*.zig`（八个泛型交叉例）、`tests/zfn-inferred-*.zig`、
   `tests-reject/rej-zfn-*.zig`（递归、跨挂起推断集、强制面）、`tests-fail/fail-call-zmodifier.zig`。

**发现：D67（drain 锚点在体分析之后读取，安全只靠 AstGen 的禁令）——见下节。**

### D67 `zirZDeferDrain` 在体分析**之后**读 `z_last_zcall` 锚，安全性仅由 AstGen 的"defer 里禁 z_call"提供 · 脆弱面 · 低危

**症状**：`zirZDeferDrain` 先 `analyzeBodyInner(&sub, drain_body)`，然后才读
`if (sema.z_last_zcall == .none or sema.z_last_zcall_func != sema.func_index) return .void_value;` 并拿
`sema.z_last_zcall` 做表键。锚的语义是"本函数在这条指令**之前**的最后一个 `z_call` 站点"，而读取点却在
一段任意分析之后。

**机理**：唯一写锚的是 `zCallExpand`（`sema.z_last_zcall = pseudo`）。今天不会出事，因为 AstGen 在
`zCallExpr` 里用 `z_defer_depth > 0` 硬禁了 `z_call`-in-defer/errdefer（`@yield` 同样禁），所以 drain 体里
不可能出现本函数的 z_call。这是一个**跳文件契约**：Sema 侧的代码形状（读在分析之后）只在那个禁令成立时
正确；将来若放开"defer 里可以 z_call"（例如把取消时的派生调用当特性），锚会静默绑到内层站点上——
`z_drain_ranges` 的 `(func, site)` 键会被错站覆盖，取消臂插错或丢掉一段 defer。

实测确认：`z_call` 写在 `defer` 体内直接报 `error: z_call inside defer or errdefer`（AstGen:10414），所以该形状
今天不可达；这条发现的价值在于"不可达"是另一份文件保证的，而读取点没有把它变成自查。

**处置候选**：(a) 进函数就取锚（`site`/`site_func` 两个局部），体分析之后用
`std.debug.assert(sema.z_last_zcall == site and sema.z_last_zcall_func == site_func)` 把那条跳文件禁令变成
自查，后续一律用局部——行为逐字不变，但"以后放开禁令"会硬崩而不是静默错绑；(b) 只补注释。建议 (a)。

- **2026-10-22 处置（`7c982d6b`）**：取 (a)。进函数先取 `site`/`site_func`，体分析后用
  `std.debug.assert(sema.z_last_zcall == site and sema.z_last_zcall_func == site_func)` 把那条跳文件禁令
  变成 Sema 侧的自查，后续一律用局部（表键也一样）。行为逐字不变，所以新增的"钉子"不是用例而是断言＋本来就有的
  四条 reject 例（`rej-defer-zcall`/`rej-errdefer-zcall`/`rej-defer-suspend`/`rej-errdefer-suspend`）。
  四条腿全量（`87deb7f6…`）：正例 **557/557**、拒降 **63/63 ＋ 18 闸**、单元 **69/69**、探针 **8/8**。

## U43 记录（`Zcu` 的 z 槽位/表 ＋ `lib/std/ztask.zig`）

范围：`Zcu.zig` 的五个表（`z_frame_ty_of` 199 · `z_fn_user_ret_types` 203 · `z_fn_task_types` 208 ·
`z_drain_ranges` 211 · `z_call_edges` 227）与三个槽（`z_actor_ret_ty` 213 · `z_task_ty` 218 ·
`z_ctx_validated` 226）、`ZDrainKey`/`ZDrainRange` 376–390、deinit 2849–2856、读取助手
`zUserRetTypeOf` 4093 与 `z_lower.zFnTaskType` 8101；`lib/std/ztask.zig` 全文（`Task` 头、`ActorRet`、
`spawn_alloc`、`free`）。

**五问**

1. **目的**：三槽两表是 Sema↔pass 之间**唯一**的共享状态（其余都走 AIR 本身）。这一段检验"每个共享面都
   有主人、都有锁说法、都有释放"。
2. **只覆盖声称的路？**
   - 五个表都有一行 guard 说明，且实现与之一致：`zUserRetTypeOf`/`zFnTaskType` 在锁内读；
     `zRecordUserRetTy`（含 `zGetTaskInfo` 整段）、`funcCommon` 两处、泛型实例出生、`dropFrameKeys`、
     发布帧、drain 的 `put` 都在锁内写；deinit 五个全释放（`z_call_edges` 的嵌套 list 逐个释放）。
   - 两个**槽**（`z_actor_ret_ty` 与 D64 处理过的另两个）走的是"幂等 memo ＋ 读者先自写"，不是锁。
   - `ZDrainRange` 按值持有 `(off,len)` 而不是切片：并发增长 `air_extra` 不会让别人的切片失效——这条
     写在 doc 里，且 pass 侧确实按 off/len 重新取。
   - `lib/std/ztask.zig` 的头字段注释逐条说出"谁写、谁读、为什么是这个宽度"（`alloc_align`/`alloc_size`
     的 u32 与 4 GiB 界、`entry` 的擦除指针、`state` 五臂、`ctx` 归用户）。
3. **新契约**：`@Task()` 头是编译器自己的 std 文件，所以"头与 pass 不一致"等于两个编译器文件失配，
   处理方式是 `ice` 而不是 decline（`TaskHead.resolve` 的 doc 明写）。
4. **自检有效性**：`TaskHead.resolve` 逐字段按**名**证明位置、逐字段证明类型（u32/u32/bool/带标签 union）、
   五个 state 臂按名对号；**`entry` 只证明"是指针"**——见 D68。
5. **锚点**：`tests/task-head-layout.zig`、`tests-reject/rej-task-head-*.zig` 四条、`tests/task-alloc-count.zig`。

**发现：D68（`entry` 的签名不参与证明，而驱动按固定三元调用它）——见下节。**

### D68 `TaskHead.resolve` 只证明 `entry` 是"指针"，它的三元签名是驱动的硬契约却无人证明 · 自检有效性 · 低危

**症状**：`z_lower.zig:275` 只检查 `entry_ty.zigTypeTag == .pointer`。而：

- spawn 侧把它写成 `bitcast(entry_ty, 被调函数值)`（4519），bitcast 在不同签名的函数指针之间是合法的；
- 驱动侧按**固定的三元**调用它：`call entry(task, frame, result)`（3568–3577）；
- `std/ztask.zig` 的 `entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet` 是**仓内**文件，
  它自己的 doc 写着"重命名或重排字段必须同步到 pass，失配会响亮失败"——但重排 entry 的**形参**不会响亮失败，
  三个实参会按错位置落地（第三个是 optional，混起来更难看出来）。

**机理**：头契约里其余每个字段都有"按名 ＋ 按类型"两条证明，`entry` 只有第一条；签名被隐式信任。这与
`TaskHead.resolve` doc 里"nothing is trusted by position"矛盾（虽然它紧接着就诚实写明是"pointer entry"）。

**处置候选**：(a) 在 `resolve` 里把 `entry_ty` 解到函数类型，证明三个形参恰为 `*anyopaque`/`*anyopaque`/
`?*anyopaque`、返回恰为 `z_actor_ret_ty`（槽未发布时跳过返回那一条并注明，驱动侧本来就有
`drive-no-actor-ret` 拒绝路）；(b) 只改注释。建议 (a)——约 12 行，失配即 `ice`（编译器自有文件失配的桶）。

- **2026-10-22 处置（`730c7a56`）**：取 (a)。`resolve` 里把 `entry_ty` 解到函数类型，证明三个形参为
  `*anyopaque`/`*anyopaque`/`?*anyopaque`、返回为 `actorRetTyOf(zcu)`（槽未发布时跳过返回腿，注释写明
  为什么可以跳：驱动侧本就有 `drive-no-actor-ret` 拒绝）。**双侧证据**：不响＝全语料 557/557；必响＝一次性把
  `lib/std/ztask.zig` 的 `entry` 末两个形参类型对调，`tests/spawn-self-recursive.zig` 立刻崩在新 ICE 上
  （traceback 落 `z_lower.zig:292` 的 `resolve` ← `decodeDriveChain`），回退后指纹逐字节复原
  `9794432f…`。四条腿全量（该指纹）：正例 **557/557**、拒降 **63/63 ＋ 18 闸**、单元 **69/69**、探针 **8/8**。

## U44 记录（AstGen z 面：关键字、隐藏形参、分类扫描、发射点）

范围：`lib/std/zig/AstGen.zig` 的 z 面逐条（词法/语法旁支在 `tokenizer.zig`/`Parse.zig`/`Ast.zig`/
`Ast/Render.zig`，ZIR 载荷与打印在 `Zir.zig`/`print_zir.zig`）：模块状态 57–95、deinit 284 · 无体 `z_fn`
的 `func_fancy` 位 1440–1447 · `nosuspendExpr` 1226–1243 · defer 深度 3207–3211 · `fnDeclInner` 四段
（4183–4187 无体、4294–4316 关键字/入栈/深度隔离、4440–4462 变参与隐藏形参、4618–4641 `is_z_fn` 与分类）·
`addFunc` 的 fancy 位 12385／12451–12471 · 内置分支 9421–9489 · 助手 10397–10520 · `addEnsureResult`
2909–2918 · `nodeMayEvalToError` 10704–10706 · `nodeImpliesComptimeOnly` 11272–11279 ·
`nodeImpliesMoreThanOnePossibleValue` 11030–11038 · test 体的 `.is_z_fn = false` 5034–5039。

**五问**

1. **目的**：AstGen 是 z 语法的**唯一生产者**——两个保留字（`z_fn`/`z_call`）、隐藏形参的三元尾巴、每个函数体
   的"叶/合成/空"分类、三个 z 原语的嵌套门（必须在 z_fn 内、禁 defer 区），以及五个 `@` 原语、`z_call`、
   取消排水站点的 ZIR 发射。Sema 只消费，pass 只消费 Sema 的结论。
2. **只覆盖声称的路？** 14 个 AstGen guard 全有钉子（`guards=30 covered=25 gaps=0 allowlisted=5`，5 条白名单
   全在 Sema 侧）；逐个入口核过：
   - **两个保留字**：`tokenizer.zig:59–60` 是唯一词法入口；`Parse.zig` 里 `z_fn` 与 `fn` 共用 `fn_proto`
     （672–675，`main_token` 保留原关键字 ⇒ `Render` 原样还原），`z_call` 是前缀表达式但只吃**一个后缀
     表达式**（2027–2038：`z_call f() + 1` ＝ `(z_call f()) + 1`），与 `nosuspend`/`comptime` 同一条渲染臂
     （`Render.zig:400`）。
   - **无体/修饰符**：无体 `z_fn` 在 `extern` 规则**之前**报 "requires a body"（4184–4186）；`inline`/`export`/
     显式 callconv 三条硬禁，`noinline` 放行（不改 ABI）（4298–4306）；变参在参数分析**之后**报
     （4440–4441，禁的是 ABI 而非语法）。
   - **隐藏形参**：三元尾巴追加在用户形参之后（4443–4490）：手搓 `ptr_type`（mutable、allowzero=false、
     size=.one、无 sentinel/align/addrspace/bit_range，末位包 `optional_type`）；名字 `.empty`（同 `_`，不进
     `params_scope`，所以返回类型与后续形参都看不见它）；走与可见形参**同一条 `addParam` 通道**（参数体＝
     类型指令＋收尾 `break_inline`，`hidden_expected == hidden_param_inst` 断言）。位置语义 task/frame/result
     由 Sema/pass 按位绑定，类型本身与布局无关。
   - **`is_z_fn` 的载体**：`func_fancy` 的 `bits.is_z_fn`（12385／12471）；扁平 `.func` 没有 bits 字段，所以
     条件里含 `args.is_z_fn`（12452–12454）——"z_fn 必然 fancy"是结构结论，不是约定。函数**类型**（无体
     `fn_proto`，1440–1447）与 test 体（5034–5039，恒 false）也各自正确。
   - **分类扫描**：读完整个体之后读 `items[z_scope_base]`（4627–4641）：`has_yield && has_call` ⇒ 混用禁；
     两者皆无 ⇒ "must contain"；读**索引**而非指针（嵌套入栈可能重分配），每层函数体各自一份（容器声明不入栈
     ⇒ 容器里的 `z_call` 仍记在所属 z_fn 头上，词法口径）。分类是**词法**的：comptime 死分支里的 z 节点照样
     计入；反过来，唯一 `z_call` 是死站点时，体降到 pass 里就是零站点的合成帧
     （`work/tmp/u44/comptime-dead-zcall-only.zig` 编译并跑通：spawn→drive→done=2）。`@spawn`/`@resume`/
     `@cancel`/`@task()` **不计入**分类：只驱动别的 task 的 z_fn 仍是叶（`work/tmp/u44/pc-spawn-nosuspend2.zig`
     的 `mid` ＝ 叶 ＋ 死 `z_call` ＋ 内层 spawn 环）。
   - **嵌套门**：`zNoteYield`/`zNoteCall` 先看栈顶 `is_z_fn`（空栈或普通函数 ⇒ "outside z_fn"），再看
     `z_defer_depth`（⇒ "inside defer or errdefer"）；`@task()` 只要在 z_fn 内、**不进** defer 禁令（它不挂起）。
     深度是**执行区**性质：`fnDeclInner` 存旧值置 0（4314–4316），所以 defer 里声明的嵌套 z_fn 的
     `@yield`/`z_call` 合法（`work/tmp/u44/pe-nested-in-defer.zig`、`pf-call-in-defer.zig` 均编译通过）。
   - **发射点**：`@yield`→`.z_yield`（un_node）、`@task`→`.z_task`、`@Task()`→`.z_task_ty`、
     `@resume`/`@cancel`→先取 task 操作数、再用 `.z_resume_arg_ty` 做**实参结果位置**、然后 `.z_resume`/
     `.z_cancel`（pl_node Bin）、`@spawn`→先自己核 3/4 元数（`BuiltinFn` 里 `param_count = null`，通用检查
     不能先响），再 allocator/callee/args，第 4 参经 `.z_ctx_init_args_ty` 结果位置成形（9421–9489）。
     `@resume`/`@cancel` 共用这招，所以结构体字面量直接按 ResumeArg 落地（与 `@as` 同理）。
   - **`z_call` 的两个形态**：直呼 ⇒ `.@"z_call"` ＋ `Call` 载荷；方法语法 ⇒ `.field_call` ＋ `flags.is_z_call`
     （`Call` 载荷没有接收者槽）；两者之后都**恰好一条** `.z_defer_drain`（10482–10518），所以每个站点在 ZIR
     流里是 `call; drain` 相邻两条，Sema 用 `z_last_zcall` 锚定（D67）。
   - **排水体**：空体（无活 plain defer）⇒ 不发射指令（三层契约第一层）；非空 ⇒ 成员从共享缓冲的子块里 splice
     进 extra、补收尾 `break_inline`，等子块回卷后再**用调用者的 gz** 发 `.z_defer_drain{index,len}`（注释点名
     缓冲共享的别名风险与 splice 必须在 unstack 之前）；`assert(extra.len - index == body_len)` 把
     `countBodyLen` 与 `appendBody` 的账钉在一起。`fn_block orelse return` 只在 comptime 容器区可达，而 Sema
     先一步以 comptime 禁 `z_call` 拒绝（`work/tmp/u44/p7-zcall-container-only.zig` 实测报
     "z_call cannot be used in comptime blocks"，排水不发射也无害）。
3. **新契约**：`z_hidden_param_count = 3` 的定义只此一处（`pub`、无类型 comptime_int），Sema 8461、z_lower 98、
   `Type.zig` 2445（`zUserParamCount`）全部转引；隐藏形参**永远在末尾**（含泛型/anytype/comptime 形参的情形），
   所以"N 个用户形参 ＋ 3"对实例同样成立（U42）。`ZFnScope` 只有三个 bool，分类是声明期一次性词法结论，
   不随实例化重跑。
4. **自检有效性**：`hidden_expected == hidden_param_inst` 把"索引预言"变成断言；排水体长度断言把两条账钉在
   一起；分类按索引取值的注释点明重分配风险。**脆弱面（记而不改）**：`zEmitSiteDrain` 的 `fn_block orelse
   return` 是保守跳过——要变成静默丢排水，需要"非 comptime 却 `fn_block == null`"的路径，今天不存在
   （容器区全是 comptime，Sema 先拒）；不为此加半吊子断言。
5. **锚点**：`tests-reject/rej-{mix-yield-zcall,zcall-method-syntax,zcall-arg-void,zcall-arg-extra,defer-zcall,
   errdefer-zcall,defer-suspend,errdefer-suspend,zfn-recursive}.zig`、`tests-fail/fail-yield-in-plain-fn.zig`、
   `tests-probe/bnd-zcall-in-cond.zig`，以及 AstGen 那 14 条 guard 的钉子（`check-guard-coverage.sh -v`）。

**发现：D69（`nosuspend` 对仅有的两种挂起形式静默无效）——见下节。**

## D69 `nosuspend` 对 `@yield`/`z_call` 静默无效：作用域内的挂起点照样挂起 · 契约缺口 · 中危

**症状**：`work/tmp/u44/p9-nosuspend-yield.zig`——`nosuspend { _ = @yield(); }` 正常编译，运行期照样挂起
（驱动方观察到 1 轮 resume）。`work/tmp/u44/pg-zcall-cut.zig`——`f` 在 `nosuspend z_call g()` 之后的那行
打印**只在驱动方 resume 之后**才出现，并且外层 spawn 在子任务首次挂起时就返回了 yielded：证明 `f` 的帧
确实在该站点被切走，而不是"调用返回后继续"。

**承诺**：langref 仍在（`work/zig-src/doc/langref.html.in:7559–7565`）写明 `nosuspend` 是"作用域内不到达任何
挂起点"的标记，并逐条列出"用 `suspend` 是编译错误"。本方言里**仅有的两种挂起形式**正是 `@yield` 与
`z_call`；`@spawn`/`@resume`/`@cancel`/`@task()` 都不挂起调用者（`pc-spawn-nosuspend2.zig`：`mid` 用
`nosuspend` 包住 `@spawn`，并在自己体内把子任务驱动到完成，主驱动方 `rounds=0`、`mid_entries=1`；
`pg-zcall-cut.zig` 的 `@resume` 环同理不切 `f`）。

**机理**：`nosuspendExpr`（AstGen 1226–1243）只设 `GenZir.nosuspend_node`（`gz` 字段，`makeSubBlock` 会继承），
**不发射任何 ZIR**——它是 async 模型退役后的遗留物，今天只有"嵌套 nosuspend"诊断与 `@call` 的
`is_nosuspend` 位读它，Sema 无从得知（`zirZYield`/`zirZCall` 也就无从拒绝）。于是两条 AstGen 门
（`zNoteYield`/`zNoteCall`：z_fn 归属 ＋ defer 禁令）之外没有第三条，而 pass 侧拿到的是已展开的挂起。

**处置候选**：(a) AstGen 加 `z_nosuspend_depth` 计数，与 `z_defer_depth` 同构（`nosuspendExpr` 进出加减、
`fnDeclInner` 存旧值置 0 ⇒ **执行区**语义：defer 里或 nosuspend 里声明的嵌套 z_fn 都不受外层禁令影响，
`ph-nested-zfn-in-nosuspend.zig` 今天合法、修复后必须继续合法），`zNoteYield`/`zNoteCall` 各加一条
`@yield inside nosuspend` / `z_call inside nosuspend`；钉子＝两枚 reject ＋ 一枚正例（nosuspend 里跑
`@spawn`/`@resume` 环、并在 nosuspend 里声明嵌套 z_fn）。(b) 承认方言里 `nosuspend` 无意义：改 langref、
在 z-guide 记一笔，把关键字降级为无操作。建议 (a)——约 10 行、与既有 defer 门同构，且让 langref 那句承诺
重新成真；`@spawn`/`@resume`/`@cancel`/`@task()` 保持放行（它们不挂起调用者，已有探针为证）。

- **2026-10-22 裁定 (b)（仅文档：本节与 `z-guide.md` §4）**：方言里 `nosuspend` **无意义**，降级为纯标记。用户裁定：这套是
  Zig 0.10.1 时期的语料，与 z 原语完全无关联；**`work/zig-src/doc/langref.html.in` 属于上游语料，不改**
  （只在台账里记明它与本方言无关，不追改上游文档）。
  **处置**：`docs/z-guide.md` §4 表下加一条提示——`nosuspend`（连同裸 `suspend`/`resume`）是 async/await
  时代的遗留关键字，是纯标记：既不报错也不限制挂起，`nosuspend { _ = @yield(); }` 与 `nosuspend z_call f()`
  照常挂起；判断"这段挂不挂起"只看 `@yield`/`z_call` 本身。
  **不动代码**：`GenZir.nosuspend_node` 仍是标记，只供"嵌套 nosuspend"诊断与 `@call` 的 `is_nosuspend`
  位读取；`zNoteYield`/`zNoteCall` 不加第三条门。**指纹不变**（本次只改 `docs/`），四条腿读数沿用
  `e4b1c3f4…`；两条探针（`work/tmp/u44/p9-nosuspend-yield.zig`、`pg-zcall-cut.zig`）记录的就是
  "静默无效"的现行行为，行为不变。

## U45 记录（AIR 的 z 面：标签、查询、打印、Liveness、Legalize、类型完成性）

范围：`src/Air.zig` 的 z 标签声明 916–963、载荷 1315–1368、`typeOf` 1695–1701／1735–1747／1759–1762／
1802–1812、残渣/植入分类与 `hasZTag` 1906–1937、`mustLower` 1942–2022／2150–2170 · `src/Air/print.zig`
295–320、`writeZSpawn` 777–797、`writeZLabelId`/`writeZCondBr` 798–820、`writeZCallPseudo` 822–828 ·
`src/Air/types_resolved.zig` 141–201、390–406 · `src/Air/Legalize.zig` 291–298 · `src/Air/Liveness.zig`
688–691／989–992 · `src/Air/Liveness/Verify.zig` 585–588 · 门禁侧 `src/codegen.zig:88–102`、
`src/Compilation/Config.zig:357–370`、`src/Zcu/PerThread.zig:4479–4519`、`src/dev.zig:334–337`、
`build.zig:237–249`。

**五问**

1. **目的**：AIR 是 Sema 与后端之间唯一的契约面。z 面在这里分三件事：**十个标签的分类**（七个待展开的
   残渣：`z_yield`/`z_call`/`z_spawn`/`z_resume`/`z_cancel`/`z_task`/`z_task_ty`，三个 pass 自己产给后端
   的植入标签：`z_label`/`z_br`/`z_condbr`）、**查询答案的唯一出处**（`typeOf`、`mustLower`、`isNoReturn`
   经由 `.noreturn` 分组、`typeOfIndex`），以及**Codes/校验层的"看不到"声明**（Liveness 全标
   `unreachable`、Legalize 原样放行、类型完成性逐字段查）。
2. **只覆盖声称的路？** 十个标签在六个穷举 switch 里各有一处落点，且**两套分类拼起来正好是全集**：
   `isZResidueTag`(7) ＋ `isZPlantedTag`(3) ＝ `hasZTag`(10)，由 `z_lower` 的锁步测试枚举全部
   `z_` 前缀标签并钉住 7/3 两个计数（新增标签会立刻变红）——这条锁步是 U45 面上最结实的东西。
   逐个核对：
   - **`typeOf`**：`z_resume`/`z_cancel`/`z_spawn` 在 ty_pl 组（显式存 R 型）、`z_yield`/`z_task` 在 ty_op
     组、`z_label` 恒 `.void`、`z_br`/`z_condbr` 恒 `.noreturn`（与上游 `br`/`cond_br` 同组）、`z_call` 取
     ty 里显式存的 UserRet（`ActorRet` 是被调者 ABI 返回）。**唯一 `unreachable`** 是 `z_task_ty`，而它
     **从不产生**（`Sema.zirZTaskTy:7711–7719` 直接返回 interned 类型值；另两个类型值节点
     `z_resume_arg_ty`/`z_ctx_init_args_ty` 连 AIR 标签都没有）。该结论台账已有记录（R3 批次
     "`z_task_ty` 从不产生 ⇒ 各处全是防御项"，`docs/archive/2026-10-18-review-report.md:837`），本次复核确认仍成立。
   - **`mustLower`**：残渣里只有**副作用**成员必降（`z_call`/`z_spawn`/`z_resume`/`z_cancel`，外加
     `z_yield`——挂起是副作用，不能因结果未用被剪掉）；`z_task`/`z_task_ty` 归纯值组；植入的三枚
     **必降**（BB 边界与终结子副作用）。这正是 R2-25 的处置，复核无漂移。
   - **`print.zig`**：`z_call` 只打 `ty + args_len`（孤儿 inner `.call` 的索引不打印）、`z_spawn` 打全五个
     引用 ＋ init 实参数组、`z_label`/`z_br` 共用一个 `id=` 打印（载荷同构）、`z_condbr` 打 cond ＋ t/f。
     `z_yield`/`z_task`/`z_task_ty` 走 `writeTyOp`、`z_resume`/`z_cancel` 走 `writeTyPlBin`。
   - **`types_resolved`**：`z_call` 那一臂不只查自己（R 型），还**钻进孤儿 inner `.call`** 查 callee ＋ 全部
     实参（Sema 把 inner call 切出块流，没有 body 走得到它，pass 却要吃它的 callee/args）；`z_spawn` 查
     allocator/call/alloc ＋ 两个可 `.none` 的 ctx 引用 ＋ 尾部 init 实参；`z_condbr` 查 cond；
     `z_label`/`z_br` 无可查（id 是立即数）；`z_task_ty` 是空臂。
   - **Liveness/Verify**：十个标签全在 `unreachable` 组（两处 `matchOperand*`/`analyzeOperands` ＋ Verify 的
     `verifyBody`）。支撑不是"pass 会展开它们"，而是 `codegen.wantsLiveness` 对
     `.stage2_llvm` 返 `!air.hasZTag()`：带任一 z 标签的 body 走 deliveness（全量发射），无 z 标签的 body
     走上游 liveness。**肢体验证**：`-fno-llvm` 在本仓被 `Config.zig` 的 slimming 分支静默改判为 LLVM
     （`if (target_util.hasLlvmSupport(...)) break :b true;`），实测同源程序 `-fno-llvm` 与 `-fllvm` 的
     `.text` 段 **md5 完全相同** ⇒ 非 LLVM 后端的 z 臂在本构建里不可达；`dev.check` 对它们本是
     `@panic("development environment llvm_only does not support feature ...")`（`build.zig:237–249` 把
     `llvm_only` 定为"永久立场"，`-Ddev=full` 才是上游对照构建）。
   - **Legalize**：十个标签原样放行（残渣"泄漏即报"由后端兜，植入标签无需合法化），`legalizeFeatures`
     对 x86_64 等后端本就不在链上。
3. **新契约**：`hasZTag` 是"这个 body 能不能跑 `Air.Liveness`"的**唯一**判据（不是 `is_z_fn`：普通的、
   已展开的、部分失败残留的 body 都按同一把尺子量）；`isZResidueTag ∪ isZPlantedTag = z 标签全集` 是
   `z_lower` 锁步测试钉住的分类完备性；`z_call` 的孤儿 inner call 由 `types_resolved` 负责查，**不**由
   任何 body 走查负责。
4. **自检有效性**：锁步测试（7/3 计数 ＋ 互斥断言）、`z_lower` 的"计数与点名用同一谓词"tripwire、
   `types_resolved` 对孤儿 call 的 tag 断言（`!= .call` ⇒ false）都在正确的层面上。**脆弱面（记而不改）**：
   Liveness 的三处注释把"到不了"归因于"pass 会展开每一条"，而植入标签恰恰是 pass **造**出来留给后端的、
   残渣在"分析已失败"的路径上也**会**残留到后端（`zpass-final.md:698` 与 `codegen.zig` 的注释都写对了，
   代码注释没跟上）——见 D70。
5. **锚点**：`src/z_lower.zig` 的两条分类测试（`the residue reporter counts and names every pseudo...`、
   `the residue predicate splits the fork's tags into exactly the expanded and the planted`）、
   `tests/basic-3yields.zig`（植入标签的实跑）、`tests-reject/` 的残渣拒绝样本，以及
   `work/tools/check-air-data-lockstep.py`（载荷窗口与 Air.zig 文档锁步）。

**发现：D70（注释把 liveness 豁免归因到错的机制）——见下节。既有处置复核：R2-25（`mustLower`
副作用分组）、R2-29（`hasZTag` 判据）、R3-15（残渣点名先后）、R3 批次"`z_task_ty` 从不产生"全部仍然成立，
不重复立项。**

## D70 liveness 豁免的注释归因错机制：三种 z 标签各靠不同的门，注释只说了一种 · 文档准确性 · 低危

**症状**：`src/Air/Liveness.zig:688–691` 与 `:989–992`、`src/Air/Liveness/Verify.zig:585–588` 三处同一句
注释——"z_* never reaches liveness（LLVM path skips analysis; the pass expands every one pre-codegen）"。
括号里第二条对**十个标签中的三个不成立**：`z_label`/`z_br`/`z_condbr` 不是被展开的，是 pass 亲手**造**给
后端当扁平 CFG 用的；而七个残渣里，`z_call`/`z_spawn` 的内层 call 之外，其余成员在"分析已失败"的路径上
**会**被留在 body 里交给后端兜底（这正是 `llvm.zig` 残留拦截臂存在的原因）。真正让它们到不了 liveness 的
是 `codegen.wantsLiveness` 的 `!air.hasZTag()`（`src/codegen.zig:96–101`），而那条路的成立还需要
"本构建只有 LLVM 后端"（`Config.zig` 的 slimming ＋ `build.zig` 的 `llvm_only` 永久立场）。

**为什么值得改**：这段注释是"往 Liveness 里加一条 z 臂是否安全"的唯一现场说明；它现在把**条件性**
（LLVM 唯一）说成**结构性**（pass 必然展开），并且把植入标签这一类整个漏掉。`docs/zpass-final.md:698` 与
`src/codegen.zig` 的注释都已写对（扁平 label CFG 不建模 structured CFG；残渣体跳过），代码现场反而落后于
规范。特指性后果：若有人以 `-Ddev=full` 构建并让 x86_64 跑 z body，读这段注释会以为"反正 pass 展开了"，
而实际会在 `unreachable` 处 panic（该构建下 `genBody` 对同样十个标签也是 `unreachable`，所以只是换了
一个 panic 点，但归因更难）。

**处置候选**：(a) 三处注释统一改用规范里的说法（"带任一 z 标签的 body 由 `codegen.wantsLiveness` 的
`!air.hasZTag()` 排除在 liveness 之外：残渣即便在失败路径上漏下来也被同一判据挡住，植入标签是扁平 CFG 的
替代品、本模块不建模；此处 fail loud"），并顺手把 `print.zig:299–305` 那句"z_task_ty never reaches the AIR
dump, so this arm is unreachable"改准（该臂对 `z_yield`/`z_task` 是**防御性**的，因为 AIR dump 只发生在
pass 之后）。(b) 只在规范里保留、代码注释不动。建议 (a)——纯注释、零行为，四个文件五处，且以规范文本为
准；改后按注释类改动抽样跑腿。

- **2026-10-22 处置 (a)（`ecd14c33`）**：三处 Liveness/Verify 注释与 `print.zig` 的臂注释改写为真实机制——
  带任一 z 标签的 body 由 `codegen.wantsLiveness` 的 `!Air.hasZTag()` 排除（植入的
  `z_label`/`z_br`/`z_condbr` 是 pass 造的扁平 label CFG、本模块不建模；残渣只在"分析已失败"时漏到
  codegen），`print.zig` 那臂则点明它对 `z_yield`/`z_task` 是**防御性**的（dump 只在 pass 之后跑）、真正
  不可能的只有 `z_task_ty`（Sema 把 `@Task()` 求成 interned 类型值，不造指令）。纯注释、零行为。
  验证：重建（`8d4ae2c0…`），`run-tests.sh basic zcall zfn` 107/107、`run-reject.sh` 65/65、
  `run-unit.sh` 69/69、guard coverage 25/25 gaps=0。

## U46 记录（后端面：LLVM 的 z 处理 ＋ 被裁掉的五个后端与 C 后端的回退臂）

范围：`src/codegen/llvm.zig`——FuncGen 的 z 状态 4730–4741／4828、原型收窄 1526–1545／2631–2649、
参数迭代器 12925–12941、`airArg` 9781–9811、`airCall` 的跳过 5377–5460、终结子契约 5162–5256／
6143–6161、标签与跳转 6130–6212、残渣回退 4840–4852／4918–4927、按引用返回的兜底 8303–8315／
8346–8360、debug 参数跳过 · `src/codegen/c.zig:3426–3431`、`src/arch/{x86_64:2308–2311,
wasm:1789–1792, riscv64:1391–1394, sparc64:481–484}/CodeGen.zig`、`src/codegen/aarch64/Select.zig:253–262` ·
门禁 `src/Compilation/Config.zig:357–370`、`src/dev.zig:334–337`、`src/link.zig:535`。

**五问**

1. **目的**：把 pass 的输出（扁平 label CFG ＋ 三个隐藏形参的 actor ABI）落成 LLVM IR，并在任何
   "pass 该展开却没展开" 的泄漏上**响亮失败**而不是猜。被裁掉的五个后端与 C 后端只保留"停住误编译"的
   回退臂。
2. **只覆盖声称的路？** 逐条核过：
   - **原型收窄只有一处**：`iterateParamTypes` 让 `zig_index` 从 `Type.actorAbiHiddenStart` 起跳，
     原型、实参填充、调用点**共用**同一个迭代器（12925–12941 的注释就是这个论证），所以"只发末尾三个"
     在三处不会漂移。Debug 信息（2631–2649）也同样从该起点只追加隐藏三参的 DWARF 类型。
   - **AIR 实参的边界靠序数**：`z_arg_ordinal < actorAbiHiddenStart(is_z_fn, z_total_args)`；`z_total_args`
     在函数入口对整张指令表数 `.arg`（1536–1545）。两个量都等于"运行时用户参数个数 ＋ 3"，与
     `param_types.len` 口径一致（泛型/comptime 形参两侧都已被擦除）。用户 `.arg` 没有 LLVM 形参可对，
     返回按引用形状的 `undef`（理由写在 9790–9803：pass 已把它们的用处改成帧加载，编造值反而会在
     Builder 断言处炸在伪指令报错之前）。`.arg` 的 `mustLower=true` 保证这条通道不会被 liveness 剪掉。
   - **调用点**：`airCall` 经同一迭代器从 `z_skip` 起读实参 ⇒ 用户实参不出现在 LLVM 调用里（它们在帧里，
     由站点自己写入），只传 (task, frame, result)。`airWrapErrUnionPayload`/`...Err` 的按引用兜底
     （8303–8315、8346–8360）处理的是"降级失败的 z_fn 体把用户错误联合挂在 ActorRet ABI 下"这一态：
     没有 sret 槽就退回本地 alloca，让值作为普通操作数到达 `ret`。
   - **终结子契约**：`zTerminatorFollowedByLabel`（6143–6161）只对 `is_z_fn` 生效，紧跟的必须是
     `.z_label`，否则 `std.debug.panic`（内部不变量，Q1 口径＝ICE）；所有 noreturn 类臂（`br`/`cond_br`/
     `switch_br`/`loop_switch_br`/`loop`/`z_br`/`z_condbr`/`ret*`/`trap`/`unreach`/noreturn 的 `block`）
     都查它，`z_label` 自身"已终结就只挪游标"（6172–6187）。`is_z_fn` 这个判据的**经验根据**：对
     `tests/cancel-basic.zig`、`tests/spawn-oom-handling.zig`、`tests/inline-helper-spawn-resume.zig`、
     `tests/zcall-catch-if-fallback.zig` 取 `--verbose-air`，植入标签**只**出现在 z_fn 名下（普通函数里
     的 `@spawn` 展开是直线代码、无标签），与 6153–6156 的注释一致。
   - **标签与跳转**：`zGetLabelBlock` 懒建 BB（前向跳转合法）；`airZLabel` 在已终结块只挪游标、否则补一条
     fall-through `br`；`airZBr`/`airZCondBr` 各自给目标加 `incoming`；进入同一 id 多次就是多次 `incoming`
     （无幂等特判，注释明说）。
   - **残渣回退**：`genBody` 在 switch 之前先过 `Air.isZResidueTag`，命中即 `zPseudoResidue`
     （"…was not lowered by the z pass (usually a consequence of an earlier error)"），走 CodegenFail 而
     不是 `todo`/`unreachable`；switch 里那七个臂只为了让 switch 穷举。
   - **被裁掉的后端**：五个自托管后端与 C 后端、aarch64 指令选择各有一处同名 `unreachable` 组，覆盖全部
     十个标签；本构建 `llvm_only`（`build.zig:237–249`）下它们到不了（`dev.check` 先 `@panic`，实测
     `-ofmt=c` 在 `link.zig:535` 报 "development environment llvm_only does not support feature c_linker"），
     `-fno-llvm` 也被 `Config.zig` 静默改判为 LLVM（`.text` 段与 `-fllvm` 逐字节相同，U45 实测）。
3. **新契约**："原型/实参/调用只发隐藏三参" 由**一个迭代器起点**定义；"z_fn 体里终结子后只允许 `z_label`"
   由 `zTerminatorFollowedByLabel` 定义并 panic 兜底；"残渣绝不进代码生成" 由 `genBody` 的前置判据定义，
   与 `Air.isZResidueTag`（U45）同源。
4. **自检有效性**：残渣判据在 switch 之前、且用结构化报错（不是 `unreachable`）；终结子契约用 panic 而不
   是静默截断（截断的后果是空 BB → LLVM verifier 报错，会更难归因）；debug 参数与调用点共用迭代器起点，
   不存在第二处减法。**脆弱面（记而不改）**：`switch_dispatch` 是唯一**不查** `zTerminatorFollowedByLabel`
   的 noreturn 臂（5155 直接 `return`）——今天无害：pass 把 loop-switch 的 `switch_dispatch` 整体改写成
   `z_condbr` 链 ＋ `z_br`（`z_lower.zig:7481–7500`："what follows this case is dead"），普通函数体又是
   `is_z_fn=false`；但"每个终结子都守约"这句话少一臂，属观察项（D72）。
5. **锚点**：`tests/` 全量（z 体实跑）、`tests/spawn-oom-handling.zig`（普通函数里的 OOM 分支不带标签）、
   `tests/inline-helper-*.zig`（内联助手把站点带进 z_fn）、`--verbose-air` 的每函数切分，以及 U45 的
   `Air.isZResidueTag` 锁步测试。

**发现：D71（六个被裁后端的回退臂注释重复了 D70 的错误归因）＋ D72（`switch_dispatch` 少一臂）——见下节。**

## D71 被裁后端的回退臂注释重复了 D70 的错误归因 · 文档准确性 · 低危

**症状**：`src/arch/x86_64/CodeGen.zig:2309–2311`、`wasm:1790–1792`、`riscv64:1392–1394`、
`sparc64:482–484`、`src/codegen/c.zig:3427–3429`、`src/codegen/aarch64/Select.zig:253–262` 六处同一句
"pseudo-instructions expand in the pass and must not reach the backend"，而列表里含
`z_label`/`z_br`/`z_condbr`——这三枚正是 pass **造**给后端的（LLVM 有对应实现：`airZLabel`/`airZBr`/
`airZCondBr`）。真实情况是：这六个后端在本构建**不可达人**，若放开 `-Ddev=full` 让它们跑降级后的 z 体，
它们会在此 panic——与 D70 已修的三处注释是同一类错误，只是落在死代码里。

**处置候选**：(a) 把六处注释改成与 D70 一致的说法（"残渣到不了这里；植入标签是 pass 留给后端的扁平
CFG，这些后端不支持——本构建把它们裁掉，放开后此处就是停住点"）。(b) 不动死代码里的注释。
建议 (a) 的折中：六处共用一句最短说明，避免以后有人照着这行去"实现" `z_label` 而不知道契约。

## D72 `zTerminatorFollowedByLabel` 的覆盖少一臂：`switch_dispatch` 直接 `return` · 契约完整性 · 低危

**症状**：`src/codegen/llvm.zig:5155` 的 `.switch_dispatch => return self.airSwitchDispatch(inst),` 是唯一
不查询终结子契约的 noreturn 臂；其余十一条臂都先查再决定 `continue`/`return`。

**为什么今天无害**：pass 在 walk 阶段就把 loop-switch 的 `switch_dispatch` 改写成"写入 slot ＋ `z_br` 回
head 标签"（`z_lower.zig:7481–7500`，注释写明"what follows this case is dead"），所以 z_fn 体里不会出现
`switch_dispatch`；普通函数体 `is_z_fn=false`，契约函数直接返 false，走上游语义。

**处置候选**：(a) 补上同一条查询（一行，行为不变，让"每个终结子都守约"成立）；(b) 只把观察写进注释。
按 D69 的裁定精神（不为不可达路径加半吊子守卫），建议 (b)，除非将来 pass 不再改写 loop-switch 分派。

- **2026-10-22 处置 D71 (a)（`920947c3`）**：六处回退臂注释换成共用一句（"unreachable here；残渣已报/已展开，
  植入的三枚是 pass 的扁平 CFG、只有 LLVM 实现，本构建把其余后端全裁掉"），x86_64/wasm/riscv64/sparc64/
  c.zig/aarch64 `Select.zig` 逐字一致。纯注释、零行为。
- **2026-10-22 处置 D72 (b)（`920947c3`）**：`llvm.zig` 的 `.switch_dispatch` 臂加注释说明它是唯一不查
  `zTerminatorFollowedByLabel` 的 noreturn 臂及原因（pass 把 loop-switch 的 `switch_dispatch` 改写成
  `z_condbr` 链 ＋ `z_br`；仍带它的 body 要么是普通函数、要么是被降级拒绝且已失败的体），**不加守卫**。
  验证：重建（`a3fea351…`），`run-tests.sh basic zcall zfn cancel spawn` 160/160、`run-unit.sh` 69/69。

## U47 记录（类型身份面：`InternPool` 的 z 位与键、`Type` 的 z 助手、Sema 的返回类型改写）

范围：`src/InternPool.zig`——`Key.FuncType.is_z_fn` 2217–2256（字段/eql/hash）、`TypeFunction.Flags`
6086–6097、`extraFuncType` 7557–7570、`GetFuncTypeKey.is_z_fn` 9196／`getFuncType` 9235–9240、
`GetFuncDeclIesKey.is_z_fn` ＋ `func_return_override` 9405–9422、`getFuncDeclIes` 9500–9512、
`getFuncInstance` 9655–9670、`getFuncInstanceIes` 9805–9815 · `src/Type.zig`——`isZFn` 2423–2432、
`actorAbiHiddenStart` 2434–2447、`fmt` 的 `.func_type` 臂 347–382 · `src/Sema.zig`——声明期返回类型改写
10860–10960 · `src/Value.zig`——零命中（值从不携带 z 语义）。

**五问**

1. **目的**：`z_fn` 与 `fn` 必须是**两种类型**，且这个位要活过泛型实例化（含推断错误集路径），否则
   "普通 fn 赋给 z_fn 变量" 会在 coercion 处被放行、而 actor ABI 早已按 z_fn 收窄——静默误编译。
2. **只覆盖声称的路？** 逐条核过：
   - **键级身份**：`is_z_fn` 同时进 `eql` 与 `hash`（2241／2256 两行成对），`TypeFunction.Flags` 的
     packed u32 里占一位（6086–6097），`extraFuncType` 原样取回（7566）；`GetFuncTypeKey`/`GetFuncDeclIesKey`
     默认 `false`，普通函数类型构造点无需改动。两个 `Get*Key` 结构体都显式带该字段 ⇒ 漏传会编译错而不是
     静默取默认值。
   - **实例化传递**：`getFuncInstance` 与 `getFuncInstanceIes` 都从 `generic_owner_ty.is_z_fn` 复制
     （9666–9668／9811–9813），注释点明"每个单态化都保持 actor 语义"；`unwrapCoercedFunc` 取的是泛型
     owner 的类型，所以 `@TypeOf` 经 coercion 包装后仍拿得到位。实证：`tests/zfn-generic-{param,two-types,
     multi-instance,nested-outer,array-N,error-union-explicit,opt-return,return-T}-cross.zig` 全绿（U42 读）。
   - **声明期返回类型改写**（本单元新核实）：z_fn 的**函数类型返回 ActorRet**（机器返回），用户返回类型进
     `zcu.z_fn_user_ret_types` 侧表（nav 键 ＋ 实例键双写），任务头类型进 `z_fn_task_types`；IES 路径用
     `func_return_override` 把池里的 `return_type` 直接换成 ActorRet，同时把 `func_decl.error_union` 写进
     侧表（10880–10960）。所以"类型里的返回"与"用户写的返回"是两份数据，别混。
   - **助手**：`Type.isZFn` 对非函数类型返回 false（注释仍写"Asserts the type is a function"——文字落后，
     见 D74）；`actorAbiHiddenStart` 是全仓唯一的"减三个"点（U46 已验证 LLVM 三处消费者共用它），
     `count < 3` 时 `assert`（前端不变量，不是可恢复错误）。
   - **零命中面**：`Value.zig` 无 z 语义；`InternPool` 里除 `FuncType` 外无第二个 z 键（`z_task_ty` 等是
     `Zcu` 侧记忆，U43 已读）。
3. **新契约**：`Key.FuncType.is_z_fn` 是位在类型层的唯一出处（下游 `Type.isZFn`／LLVM 迭代器跳过／
   coercion gate 全部经它）；"类型返回 = ActorRet、用户返回在侧表" 是声明期契约，读用户返回必须走
   `Zcu.zFnUserRetType`（nav→实例→泛型 owner 三级回退，4096–4101）。
4. **自检有效性**：`eql`/`hash` 两处成对（只写一处会静默把两种类型 intern 成一个）；两个 `Get*Key` 显式
   字段；泛型传递有 8 个跨挂起用例钉住。**脆弱面**：类型的**渲染**不带这个位——`Type.fmt` 的 `.func_type`
   臂无条件写 `"fn ("`（350），于是 coercion 诊断只能手写 "to z_fn"（Sema:30027–30029），而 `@typeName`
   给出的字符串与普通 fn **逐字不可区分**（D73）。
5. **锚点**：`tests-reject/rej-coerce-plain-fn-to-zfn.zig`（"cannot convert 'fn (u32) u32' to z_fn"）、
   `rej-zfn-as-fnptr.zig`（"cannot convert z_fn to 'fn () void'"）、`tests/zfn-generic-*` 八例、
   `rej-zfn-inferred-errset-*`（IES 路径），以及本单元的两枚反射探针
   （`work/tmp/u47/{typename,ident}.zig`）。

**发现：D73（类型的渲染丢失 z 位）＋ D74（`z_user_ret` 命名与 `isZFn` 注释落后）——见下节。**

## D73 `Type.fmt` 把 z_fn 类型渲染成 `fn (...)`：类型身份在诊断与 `@typeName` 里不可见 · 诊断质量 · 中危

**症状**：`@typeName(@TypeOf(helper))` 输出
`fn (u32, *anyopaque, *anyopaque, ?*anyopaque) ztask.ActorRet`——**只有 `fn`**，与普通函数同一写法；而
`@TypeOf(helper) == @TypeOf(plain)` 是 **false**（探针 `work/tmp/u47/ident.zig`），`@typeInfo(...).fn.params`
有 **4** 个形参（1 用户 ＋ 3 隐藏）。同一台编译器里，用户在诊断与反射里看到的类型与类型系统认定的类型不同。

**机理**：`Type.fmt` 的 `.func_type` 臂（`src/Type.zig:347–357`）只有 `noinline ` 与 `fn (` 两个前缀，
从不读 `fn_info.is_z_fn`；所以需要区分两者的唯一一处（coercion 诊断，Sema:30027–30029）只能手写
"cannot convert … to z_fn"／"cannot convert z_fn to …"，等于绕开了渲染器。对比：`noinline` 是**会**被渲染
的——同一个臂已经在处理"修饰位影响类型身份"的情形，z 位只是漏了。

**影响**：任何把 z_fn 类型与普通 fn 类型并排打印的诊断都不可区分（"expected 'fn (u32) u32', found
'fn (u32) u32'" 这类）；`@typeName` 被当作稳定名字使用时会误导（用户以为可以按该签名直接调用）。反射
看到 3 个隐藏形参与 `ActorRet` 返回是**机器签名**，与 spec 272 行的口径一致（隐藏形参 ＋ ActorRet 是
既成契约），所以问题只在**关键字缺失**，不在于反射暴露机器签名。

**处置候选**：(a) `Type.fmt` 的 `.func_type` 臂按 `fn_info.is_z_fn` 写 `"z_fn ("`（1 行，紧随 `noinline `
之后），并在 `z-guide.md` §7 不承诺一节加一句"`@typeName`/`@typeInfo` 看到的是**机器签名**（含三个隐藏形参
与 `ActorRet` 返回），用户返回类型不在类型里"。(b) 保持现状，只在 guide 记一句。建议 (a)：这一改让两类
非互转类型在任何诊断里都可区分，成本 1 行；两枚 reject 注解（`rej-coerce-plain-fn-to-zfn`、
`rej-zfn-as-fnptr`）都是对**普通 fn** 类型的打印，不受影响（已核对），其它 1 处 `@typeName` 用例
（`tests/errset-error-path.zig`）不涉及 z_fn。

## D74 两处小失真：`z_user_ret` 装的是机器返回；`isZFn` 注释说 assert 而实现是总函数 · 命名/文档 · 低危

**症状 1**：`Sema.zig:10876–10890` 的局部 `z_user_ret: ?Type` 两个分支都 `break :blk actor_ret`／
`zGetActorRetTy(...)`——它**永远**是 ActorRet（机器返回），名字却叫 `user_ret`，并在 10948／10906 两处被
当作"类型里的返回"使用；真正的用户返回在 `z_fn_user_ret_types` 侧表里（同一段注释说得对，名字说反了）。
**症状 2**：`Type.isZFn`（2423–2426）的文档写 "Asserts the type is a function"，实现却是
`if (ty.zigTypeTag(zcu) != .@"fn") return false;`——实现是总函数且注释里另有一句解释了"非函数恒 false"，
两句话在同一段里互相矛盾。

**处置候选**：(a) 用 `work/tools/rename-identifiers.py` 把 `z_user_ret` 改名为 `actor_ret`（两处引用，
纯改名），并把 `isZFn` 的文档改成实述（"非函数类型返回 false"），删掉与之矛盾的第一句。(b) 只改注释、
不改名。建议 (a)——名字是这段逻辑最容易误读的地方（"类型返回是 user ret" 这一误读会直接推出错误的 ABI
结论）。

- **2026-10-22 处置 D73 (a)（`12fafaf4`）**：`Type.fmt` 的 `.func_type` 臂按 `fn_info.is_z_fn` 写
  `"z_fn ("`（紧随 `noinline `），机器形参列表与 `ActorRet` 返回保持不变。实测
  `@typeName(@TypeOf(helper))` → `z_fn (u32, *anyopaque, *anyopaque, ?*anyopaque) ztask.ActorRet`，
  与普通 `fn (u32) u32` 一眼可分；`@TypeOf(helper) == @TypeOf(plain)` 仍为 `false`。`docs/z-guide.md`
  §7 加一句"`@typeName`/`@typeInfo` 看到的是机器签名（含三个隐藏形参与 `ActorRet` 返回）"。
  两枚 reject 注解打印的都是普通 fn 类型，未受影响（全量 reject 通过）。
- **2026-10-22 处置 D74 (a)（`12fafaf4`）**：`rename-identifiers.py` 把 `z_user_ret` → `machine_ret_ty`
  （3 处，工具校验往返）；`Type.isZFn` 的文档改成实述（非函数类型返回 false、需先解一层指针），删掉与实现
  矛盾的 "Asserts the type is a function"。改后该行超宽，按 `zig fmt` 的块状写法折行。
  验证（源码改动 ⇒ 四条腿全量）：`run-tests.sh` 557/557、`run-reject.sh` 65/65（注解 66 匹配、
  mismatch 0）、`run-unit.sh` 69/69、`check-guard-coverage.sh` 25/25 gaps=0；指纹 `fbd83716…`。

## U48 记录（状态面：`Zcu` 的 z 边表生命周期、锁与单线程事实、pass 调用点）

范围：`src/Zcu.zig`——z 字段与锁说明 186–231、deinit 2847–2856、`zUserRetTypeOf` 4088–4105 ·
`src/Sema.zig`——`zGetActorRetTy` 6931–6976、`zRecordUserRetTy` 7040–7070、`zGetTaskTypes` 7180–7290
（`z_task_ty` 发布）、`z_ctx_validated` 发布 7440–7462、drain 记录 7630–7645、`z_call_edges`
7768–7812 · `src/z_lower.zig`——terminal hook 断言 610–640、body 前置断言 1365–1375、station 帧查找
1855–1885、回滚写回 2600–2615、`drainRangeOf` 3905–3920、spawn 头断言 4575–4590、帧发布 9010–9022 ·
`src/Zcu/PerThread.zig`——UserRet 缺失 panic 2838–2850、pass hook 3038–3046 · `src/Compilation.zig`——
唯一 job 执行点 5010–5018。

**五问**

1. **目的**：z 语义有六份**跨阶段**状态没法放进 InternPool——帧类型（spawn 与站点要用，且要在自身
   站点展开前发布）、UserRet（类型里的返回是 ActorRet）、任务头类型、drain 区间、`z_call` 边、两个
   单例（ActorRet 类型、`@Task()` 头类型、已验证的 ctx 类型）。它们要活过"分析 → pass → 代码生成"，
   还要在失败/回滚时**不留下悬空状态**。
2. **只覆盖声称的路？** 逐项核过：
   - **deinit 完整**：五张表全部 deinit，`z_call_edges` 的**内层 list 逐个 deinit**（2849–2856）——没有
     只放 map 外壳的漏法。
   - **锁的纪律**：所有写入/读取都取 `comp.mutex`（Sema 8 处取锁点与 6 处写入一一对应；`z_lower` 在
     1873／2605／3911／9490 等处读也取锁；帧表写入 9017–9021 取锁）。没有"某处忘了锁"。
   - **`z_task_ty` 的免锁发布是必要条件**，不是偏好：`zGetTaskTypes` 内要先做声明分析（ctx 类型、
     `std.ztask.Task` 实例化），而那条分析自己会取 `comp.mutex`；所有 7 个调用点都遵守"先取任务类型、
     后取锁"（7055–7056 的注释把规则写在 `zRecordUserRetTy` 里），因此发布槽只能在锁外写。
   - **`z_ctx_validated` 是三项一体的断言**：分析期在"建/驱动任务的站点"发布（7440–7462），pass 在
     三处对比身份（terminal hook 633、body 前置 1373、spawn 头 4581），不一致即 `ice`——把"Sema 已经
     校验过 hook 签名"从注释变成被检查的事实。
   - **回滚不留悬空**：`ZSnapshot.restore` 先把 `air_extra` 缩回并在同一临界区把 drain 区间写回
     （2600–2615），否则 rollback 会让偏移指向已丢弃的字节；`dropFrameKeys` 负责把已发布但最终拒收的
     帧键删掉（9011 注释）。
   - **单线程事实**：`Compilation.zig:5010–5018` 是 `processOneJob` 的**唯一**调用点，恒传
     `PerThread.Id.main`；`Zcu.z_frame_ty_of` 的长注把"缺表 = 环或已失败、不是竞态"论证建立在这条事实上，
     并要求"若将来并行，跳过必须改成等待"——与 station 查找处 `ensureFuncBodyUpToDate` 的重入语义
     （1855–1866：重入即环，Sema 在闭合环的那次调用上拒绝）一致。
3. **新契约**：三份"单例"各有归属——`z_actor_ret_ty`（锁内懒发布）、`z_task_ty`（锁外幂等发布，调用点
   规则保证不在锁内调 `zGetTaskTypes`）、`z_ctx_validated`（分析期发布、pass 断言，免锁的理由是读写同在
   分析线程）；`zUserRetTypeOf` 是 UserRet 的唯一查询口（func → owner_nav → 泛型 owner_nav 三级回退），
   全 miss 由各调用点决定"用户错误 / decline / `ice`"（PerThread 的选法是 `panic`：缺失意味着 body 会对
   着 ActorRet 做 return/try 检查，比崩更糟）。
4. **自检有效性**：锁纪律一致（见上）；回滚写回与 `dropFrameKeys` 把"发布-撤回"闭合；`z_ctx_validated`
   的三处身份断言把跨阶段依赖变成 ICE。**脆弱面（记而不改）**：文档把锁的理由写成"multithreaded
   analysis"，而本仓分析是单线程；`zGetTaskTypes` 的注释仍说"调用它时 `comp.mutex` 已持有"，实际 7 个
   调用点都改成了"先取锁前推导"——两条都属理由漂移（D75／D76），结论（免锁、幂等发布）仍然正确。
5. **锚点**：`tests/` 里所有 spawn/站点/drain 用例（帧表与 drain 区间的活路）、`tests-reject/` 的
   `rej-zfn-recursive{,-indirect}.zig`（环的拒绝在 Sema，pass 只是 backstop）、`tests/ctx-on-finish.zig`
   （`z_ctx_validated` 的正例），以及本单元新增的锁点清单（Sema 8 处、`z_lower` 4 处、帧发布 1 处）。

**发现：D75（`z_ctx_validated` 的读者/时机说明错）＋ D76（锁理由整族漂移）——见下节。**

## D75 `z_ctx_validated` 的免锁理由点错了读者与时机 · 文档准确性 · 低危

**症状**：`src/Zcu.zig:218–225` 写"Written on every `zGetTaskInfo` call and **read after analysis**, so
it takes no lock: … **the only reader is codegen**, which runs after this compilation's last analysis"。
实际读者是 `z_lower.zig` 的 633（terminal hook）、1373（body 前置断言）、4581（spawn 头断言）——
三处都在**分析期**、与被写的 Sema 同一线程；代码生成从不读这个槽（`grep z_ctx_validated` 只有 Zcu
字段、Sema 写、z_lower 三读）。

**为什么改**：这句话把"同线程读写"（强保证）说成"跨线程但时序靠后"（弱保证，且本仓的代码生成线程
与后续分析**并行**，所以原话若为真反而是不安全的）。它的结论（免锁）对，依据错；后续任何人按这句话去
推理跨线程可见性都会走偏。

**处置候选**：改写为实述——"分析期发布（建/驱动任务的站点），读者是 pass 在同一线程上的三处断言；
分析在本仓是单线程（`Compilation.zig:5017` 恒 `Id.main`），所以免锁；若将来并行，这三处读必须重新论证"。

## D76 锁的理由整族漂移：写着"multithreaded analysis"，本仓只有单线程 · 文档准确性 · 低危

**症状（三处同族）**：
1. `Zcu.zig` 的 `z_fn_user_ret_types`／`z_fn_task_types`／`z_call_edges`／`z_drain_ranges` 四张表都注
   "Guard: comp.mutex (multithreaded analysis)"；
2. `z_lower.zig:3908–3909`（`drainRangeOf`）注"the map's other writer is a **concurrent analysis of a
   different function**"；
3. `Sema.zig:7260–7266`（`z_task_ty` 发布）注"no lock is available anyway -- `zRecordUserRetTy` reaches
   this function with `comp.mutex` already held"——该前件已不成立：`zRecordUserRetTy` 先把任务类型算完
   再取锁（7055–7056 的注释就是这条规则），7 个调用点全部如此。

**事实**：`Compilation.zig:5010–5018` 是 `processOneJob` 的唯一调用点，恒传 `PerThread.Id.main` ⇒ 分析
（含 pass）严格单线程；四张表的读者也全在分析线程（pass 或 Sema），代码生成不读它们。锁本身**一致地
取**（Sema 8 处、`z_lower` 4 处），所以没有竞态、没有正确性问题，只是"为什么加锁"的文字与本仓不符。

**处置候选**：(a) 三处统一改成"锁保留给将来可能并行的分析队列；今天 `processOneJob` 只在 `Id.main` 上
跑（`Compilation.zig:5017`），读者与写者同线程，锁无竞争"；`z_task_ty` 那段改成实述（免锁是因为发布
幂等、且调用点规则要求不在锁内推导任务类型；不要写已不成立的"已持有锁"）。(b) 只改 `z_task_ty` 那段。
建议 (a)：四张表的锁注释是同一族的同一个理由，分散着改只会留下半句真话。

- **2026-10-22 处置 D75＋D76 (a)（`08fd195b`）**：`Zcu.zig` 四张表的锁说明统一改成"`comp.mutex`，今天无竞争
  （分析每个 job 都在 `PerThread.Id.main` 上跑），锁留给将来并行的队列"；`z_drain_ranges` 保留"emitter 在体
  分析之后读"的事实；`z_ctx_validated` 改成实述（写者＝建/驱动任务的站点、读者＝pass 同线程三处断言，
  单线程由 `Compilation.zig` 保证，并行化时必须重新论证而不是加把锁）；`Sema.zGetTaskTypes` 的发布说明删掉
  已不成立的"调用时锁已持有"，改写成两条真理由（发布幂等 ＋ 下方声明分析自取锁，故调用点必须先推导后取锁）；
  `z_lower.drainRangeOf` 的"concurrent analysis of a different function"改成"同一线程上的其它函数分析，
  今天无竞争"。
  口径：**纯注释改动不重建、不跑腿**（用户 2026-10-22 裁定）；本次改动到达时重建已跑过（`f8e880d2…`），
  故指纹与源码一致，测试按裁定跳过。

## U49 记录（门禁面之一：`run-reject.sh` 的校验电池、注解检查、guard 覆盖、两道锁步门）

范围：`work/run-reject.sh:1–100`（电池编排）· `work/tools/check-reject-annotations.sh:1–120` ·
`work/tools/check-guard-coverage.sh` ＋ `guard-coverage-allowlist.txt` · `work/tools/check-pseudo-residue.sh` ·
`work/tools/check-zir-data-lockstep.py`、`check-air-data-lockstep.py`（后两者只核其"谓词失效是否响亮"）。

**五问**

1. **目的**：矩阵只报每例的**第一条**错，所以"拒绝面"需要三层独立校验：注解**保真**（每条注解都真被
   某条错误行满足）、guard **完备**（每个 z 面 guard 都有钉子）、以及"兜底不得触发"（residue 回退出现在
   任何日志里都是 pass 的 bug）。外加两道**位置锁步**（ZIR 载荷 union ↔ FieldEnum、AIR 载荷窗口 ↔
   文档 ↔ walker），防的是"改一处、另一处静默错位"。
2. **只覆盖声称的路？** 逐项核过：
   - **编排**：电池里 12 道门的注释各自说明"为什么矩阵/注解检查看不见这类腐化"（例如 ladder 门：
     丢掉一档仍是合法程序、只有 IR 看得见；dispatch 门：改回计算地址仍能跑）。**过滤运行仍跑静态门**
     （注解/pseudo-residue 按 transcript 子集，其余全局）——这条设计让抽样运行不留洞。
   - **注解检查**：一条日志行只能满足一条注解（重复匹配守卫），三种失败判决（MISMATCH/NOANN/NOFILE）
     各有语义；"未覆盖的错误行不失败"被明确限定为级联容忍，并把"residue 级联"单独交给 pseudo-residue
     门（历史：21 例曾把兜底错误洗成 uncovered）。
   - **guard 覆盖**：inventory 来自 AstGen/Sema 失败助手的字面量（含空格才算消息），按 z 词汇过滤，
     覆盖判据是注解 **包含** 模板前缀（`{` 前，短于 12 列则用全串）；**唯一允许压掉缺口的地方**是
     allowlist（5 条，理由分别为两条 AST 形状兜底与 `zCalleeUserRetTy` 的三步不可达链，U44 已核）。
   - **pseudo-residue**：锚 "was not lowered by the z pass" 的稳定片段；命中即失败并列出日志。它把
     "residue 回退臂从不触发"从注释变成门（与 U46 的 `zPseudoResidue` 结构化报错互补）。
   - **锁步两道**：ZIR 门逐字段比较 `Data` union 与 `Data.FieldEnum` 的位置（错位会让缓存标签解码成
     别的成员、诊断丢在格式化 panic 里）；AIR 门把 Air.zig 文档、`z_lower` 两张窗口表、walker 臂三方
     互相对照，解析失败即 FAIL（`tag_shape` 检查专门钉"解析必须响亮"）。
3. **新契约**：z 面的"拒绝规范"由三处共同定义且互相闭合——注解（保真）、guard 覆盖（完备）、
   pseudo-residue（兜底静默）；锁步门定义"载荷表与文档/枚举必须同时移动"。
4. **自检有效性**：注解检查的"一条日志行只满足一条注解"是该门最结实的地方（防重复/防宽串）；
   guard 覆盖的 allowlist 是唯一静默点且每条都写了理由；两道锁步门在解析失败时都响亮。**脆弱面**：
   guard 覆盖的**词汇表**与 pseudo-residue 的**消息锚**都把"谓词是否还存在"当作默认成立——见 D77／D78。
5. **锚点**：`tests-reject/` 全量（65 例、66 条注解）、`guard-coverage-allowlist.txt` 的 5 条、
   `check-*lockstep*` 两份解析器、以及本单元的两枚探针（`@Task` 词汇缺口与 `@resume` 操作数 guard）。

**发现：D77（guard 覆盖词汇表漏 `@Task`，藏着一个无钉的 z 面 guard）＋ D78（pseudo-residue 门与消息
字面量耦合，改文案即静默失效）——见下节。**

## D77 guard 覆盖的词汇表漏 `@Task`：五个 z 面 guard 在门外，其中一个根本没有钉子 · 门禁盲点 · 中危

**症状**：`check-guard-coverage.sh:66–68` 的 z 词汇过滤是
`z_fn|z_call|z_spawn|z_cancel|z_resume|z_yield|@yield|@spawn|@resume|@cancel|@task`——**没有 `@Task`**
（大小写敏感）。于是 Sema 里五条提到 `@Task` 的失败消息不在 inventory 里（`guards=30` 不含它们）：
`ZTaskContext.on_finish must take *@Task() as its second parameter, found '{f}'`、
`cannot assign to @Task().{s}: the head field is reserved …`、`cannot assign to the whole @Task(): …`、
`expected '*@Task()', found '{f}'`、`failed to synthesize @Task() type`。
**其中第四条完全没有钉子**：`@resume/@cancel` 的操作数类型检查（`zirZResumeCancel`）没有任何
`tests-reject/` 用例——探针 `work/tmp/u47/probe-resume-bad-operand.zig`（`@resume(@as(u32, 42), .{})`）
实测报 `error: expected '*@Task()', found 'u32'`，而 `grep -rn "expected '\*@Task()'" tests-reject/` 为空。
这正是该门存在的理由（"defer-depth 门曾只覆盖 @yield 而漏了 z_call"）在另一个词汇上的重演：门看不见它，
所以缺口一直绿。

**处置候选**：(a) 词汇表加 `@Task`（1 行），并按结果把缺口补成钉子：新增
`tests-reject/rej-resume-task-operand.zig`（`@resume` 传非 `*@Task()`）与可选 `@cancel` 孪生例；
`failed to synthesize @Task() type` 进 allowlist（理由：`std.ztask.Task` 实例化失败才可达，用户可达的
错误都在更早的位置报）。(b) 只加词汇表、把新暴露的缺口留作 GAP 待下次处理（门会红，不可接受）。
建议 (a)；另需注意：加词汇后 `on_finish … second parameter, found '{f}'` 会**假缺口**——注解写到
`parameter` 为止，而模板前缀一直延伸到 `, found '`，现有"注解包含模板前缀"判据两边都不成立。修法二选一：
① 判据再加一条"模板前缀**以注解开头**且注解长度 ≥20"（该注解是模板前缀的前缀，语义上确属覆盖）；
② 把该诊断的 `, found '{f}'` 挪进 note（改文案，牵动别的注解）。建议 ①：判据层面的小扩展，不动诊断。

## D78 pseudo-residue 门与 llvm.zig 的消息字面量耦合：改一句文案，门就永远绿 · 门禁盲点 · 低危

**症状**：`check-pseudo-residue.sh` 用固定片段 `was not lowered by the z pass` 在 reject 日志里 grep
（注释自称"锚定稳定片段"）。该片段只存在于 `llvm.zig` 的 `zPseudoResidue` 消息里；一旦那句话被改写
（像 D62 那批 stale 注释一样是常态），门**不会失败**，它只会再也匹配不到任何东西——从"兜底不得触发"
退化成"什么都不检查"，而输出仍是 `OK (no backend backstop fired)`。

**处置候选**：(a) 门在 grep 日志之前先 grep 源文件：`zPseudoResidue` 的消息里必须仍含该片段，否则
FAIL（"gate predicate no longer exists at the reported site"）。约 5 行，与 `check-air-data-lockstep.py`
的 `tag_shape`（"解析失败必须响亮"）同一种自检思路。(b) 让门改为匹配结构化标记（例如 stderr 里加固定
前缀），改动面更大。建议 (a)。

### D77／D78 处置（2026-10-22，`bfb4363d`）

- **D77 (a)**：词汇表加 `@Task`（`check-guard-coverage.sh:68`），inventory 30→35；新增钉
  `tests-reject/rej-resume-task-operand.zig`／`rej-cancel-task-operand.zig`（同一句柄的两个入口，
  分开钉住，防"只保一个入口"）；`failed to synthesize @Task() type` 进 allowlist（理由：只有
  `std.ztask.Task` 不再产出类型值才可达，用户可达的失败都在更早处报）；判据补上反向（"模板前缀以注解
  开头且注解 ≥20 列"），`on_finish … second parameter, found '{f}'` 由此正常计入。反向判据**只**能
  命中"注解是报文模板的字面子串"的情形（模板头无占位符），因此它认下的覆盖一定是注解检查也会认的，
  不会替一条对不上的注解作保。**负控**：修前跑门得到两条 `GAP`（`expected '*@Task()'`、
  `failed to synthesize`），补钉＋白名单后 `guards=35 covered=29 gaps=0 allowlisted=6`。
- **D78 (a)**：`check-pseudo-residue.sh` 在 grep 日志之前先 grep 源文件（`llvm.zig` 里必须仍有
  该片段），否则 FAIL 并指出"门会静默通过"；同一思路给覆盖门加了"inventory 为空即扫描失败"（改名
  失败助手会让它扫出 0 条却报 OK）。两条**负控**都用伪造根目录跑过：分别以 `exit=1`（报文迁移）与
  `exit=2`（inventory 空）失败并打印预期理由。
  验证：反向拒降全量 **67/67**，`annotation check: OK cases=67 annotations=68 matched=68
  mismatch=0`，`pseudo residue check: OK`，`guards=35 covered=29 gaps=0 allowlisted=6`，电池其余闸全绿。

## D79 `tests-reject/README.md` 的处置表已陈旧：计数、两个不存在的案例名、34 个未列案例 · 文档 · 低危

**症状**：表头写 `## Current disposition table (27 items)` 与 `### By-design guards (24 files)`，
盘上是 **67** 个案例；表里点名的 35 个名字中 `rej-panic-parity.zig`（早已转正为
`tests/panic-zfn-noreturn.zig`）与 `rej-zcall-method-syntax.zig`（改名/并入 operand 形状对）**已不存在**；
另有 **34** 个案例完全未列（全部 `rej-spawn-ctx-*` 族、`rej-task-*` 族、三个 `*-in-comptime` 禁令、
`rej-spawn-result-errset-*` 三条、`rej-zcall-arg-void`、`rej-spawn-arity` 等）。

**为何低危而非忽略**：该表是 suite 的"为什么这案子该被拒"的索引，读者按它找案例；名字指空会让
`grep` 失败，计数错会让"还剩多少条 by-design 守卫"这类判断失去依据。但它不是门禁（无工具读它），
且每条案例文件自带"为什么"注释，信息并未丢失。

**处置候选**：(a) **最小诚实化**：表头计数改成实际值，删掉两个死名字所在行的过时条目（或标注"已转正"
指向新址），并加一句"本表覆盖最初一批守卫；此后按族命名的新案例把理由写在文件头，按前缀即可检索"
——3–4 行改动，不重复文件头已有的论证。(b) 重建全表（补 34 行）——与"约束只陈述一次"相冲突，
且随案例增长持续腐化。建议 (a)。

### D79 处置（2026-10-22，`f1f7fd7f`）

- 表头 `(27 items)`／`(24 files)` 换成实述：本表是**最初一批守卫的索引**，目录清单看 `ls`；并点名此后
  按族新增的家族（spawn 上下钩子、任务头/状态 store、comptime 禁令、推断错误集、参数形状）把理由写在
  文件头，不再一行一文件。这样表不再承诺"列全"，也就不需要随案例增长重建。
- 那一行 `.field_access` 的"两个形状拒绝"已不成立：`c303d94b` 之后 field 语法**被接受**，正例是
  `tests/zcall-method-syntax.zig`（该文件头也写明它"replaces tests-reject/rej-zcall-method-syntax.zig"）。
  行文改成只描述"操作数必须是一个调用"，并指出正例与新式的通用绕法（把 callee 绑到局部）。
- `tests-reject/rej-zcall-operand-not-call.zig` 头部对已删除案例的"pairs with"指针同步改写。
- **修正我自己的一条**：`rej-panic-parity.zig` 的提及在"已转正"段落里是**过去时叙事**
  （"became the product bug … later green as tests/panic-zfn-noreturn.zig"），不是活索引，保持原样。
- 纯注释／文档改动，未跑矩阵（注解与用例体未动）。
- **2026-10-27 后续**：该表在 `docs/` 清理中整体删除；现在 `tests-reject/README.md` 只保留注解约定、
  upstream async 说明与提交纪律，守卫清单由 `check-guard-coverage.sh` ＋ 每个文件头维护。

## D80 十三个活测试仍声称"z_fn 的推断错误集被拒"——该限制 2026-09-28 已毕业 · 文档 · 低危

**症状**：`tests/` 里 13 个文件带同一句 `// NOTE: inferred error set explicitized (z_fn with inferred
error set is rejected).`（`container-readonly-cross`、`nested-spawn-two-level`、`alloc-free-cross`、
`unmanaged-arraylist-cross`、`hashmap-param-cross`、`nested-generic-cross`、`methodchain-arena-cross`、
`string-slice-cross`、`errdefer-cross-suspend`、`zfn-loop-spawn-pool`、`unmanaged-hashmap-cross`、
`p14-string-hashmap-cross`、`list-ptr-container-cross`），而限制早已毕业：`tests/zfn-inferred-errset-fs-write.zig`
自己就是"推断集在 z_fn 里能用"的正例（`!void` ＋ spawn Result 按 `anyerror` 强制），`zfn-inferred-ret`、
`zfn-inferred-errset-{anytype,comptime-type}-cross` 同族。`tests/zfn-fs-write.zig` 更直接：它写着
"pinned by tests-reject/rej-zfn-fs-write.zig"，而那个钉子经 `d48ee84a` 改名、
三个改名后的文件**随后全部删除**（毕业），指针指向一个不存在的文件。

**危害**：这些 NOTE 就贴在 `z_fn` 声明上方（例如 `tests/zfn-loop-spawn-pool.zig:26` 的
`error{OutOfMemory}!u32`），读者会以为"显式写错误集是必须的"，于是新用例继续照抄一条已不存在的限制；
而真相是"只是一个风格选择（让 spawn 签名共用一个根结果类型）"。

**处置候选**：(a) 把 13 处 NOTE 改成实述："错误集在此显式写出，好让 spawn 签名共用同一个根结果类型
（z_fn 的推断集本身是支持的，见 `tests/zfn-inferred-errset-fs-write.zig`）"，并修掉
`tests/zfn-fs-write.zig` 的死指针（指向正例孪生）。纯注释，不动用例体与断言。(b) 顺手把这些用例改成
`!T` 推断集——会改变被测形状，超出文档修整的范围，不建议。建议 (a)。

### D80 处置（2026-10-22，`99eb0861`）

- 13 处 NOTE 改成实述："错误集在此显式写出，好让 spawn 签名共用同一个根结果类型；z_fn 的推断集也支持
  （`tests/zfn-inferred-errset-fs-write.zig`）"。复核对应用例的 `ZTaskContext.Result` 确实与写出的集合
  逐一对应（`error{OutOfMemory}!u32` 等），所以新措辞对 13 例都成立。
- `tests/zfn-fs-write.zig` 的死指针改成指向正例孪生（`tests/zfn-inferred-errset-fs-write.zig`），不再
  引用已改名并随后删除的 `rej-zfn-fs-write.zig`。
- 全仓复查：`grep 'inferred error set is rejected'` 归零。纯注释，抽样跑受影响用例＋推断集家族 **7/7 PASS**。

## U50 记录（门禁面之二：环形携带／投递阶梯／调度形状／操作数审计／借用审计）

范围：`work/tools/check-carrier-reach.py`、`check-delivery-ladder.py`、`check-dispatch-shape.py`、
`check-operand-audit.py`、`audit-borrows.py`（`check-walk-lockstep.py` 属已关闭弧，只核其"锚点/
门限"面）。

**五问**

1. **目的**：这四道运行时门都在钉"**优化档位／规则是否还活着**"——它们守护的东西**丢掉也不报错**：
   循环携带判据失效 → 帧变大仍全绿；投递阶梯中档消失 → 槽回到 stack 仍全绿；调度形状退回间接跳转
   → 程序照跑、字节不变，只有 IR 与内联能力受损；操作数审计被关掉 → 计数器全零。
2. **只覆盖声称的路？** 逐项核：
   - `check-carrier-reach.py`：三枚钉子跑一遍、解析 `carried: kind=pseudo|container|spill` 与
     `alloc demote: reason=loop_carried`，任一 kind 或该 reason 为 0 即失败；**缺 census 行也会被抓**
     （计数为 0 ⇒ gaps），所以改文案是响亮的，不是静默的。盲点自述三条（可达≠正确、census 计数被信任、
     求和掩盖单例）。
   - `check-delivery-ladder.py`：三例分别覆盖站结果三层、容器槽两层、yield 槽两层；`census_totals`
     在**该例没有 census 行**时直接 `sys.exit("no census …")` ⇒ 同样响亮。盲点自述三条。
   - `check-dispatch-shape.py`：读 `--verbose-llvm-ir` 的 pass 前 IR，要求 ≥2 个 actor 定义、≥3 个
     "带 switch 的 actor"，然后逐体内 `indirectbr`/`blockaddress` 必须为 0；IR 文件缺失、函数不闭合、
     数目不足都是失败。用"是否含 switch"区分 actor 与普通函数，并用计数把"actor 丢了 switch"变成失败
     ——正是它自述的盲点 2 的补偿。
   - `check-operand-audit.py`：六枚钉子开 `ZIG_CO_AUDIT_AIR_OPERANDS`，逐例要求"审计确实跑过"
     （`audits==0` 即失败）、总覆盖不得为 0、任一计数器非零即失败，并把**逐行计数与审计自己打印的
     汇总互相核对**（两者不一致也失败）——这条交叉校验是"三条正则同时腐化"的兜底。盲点自述四条。
   - `audit-borrows.py`：七条规则（`bound_get`／`impure_borrow`／`cursorless_loop`／`raw_bodyof`／
     `use_after_growth`／`slice_return`／`carrier_slice`），纯度用"直接增长模式 ∪ 调用图不动点"求出
     （`Walker.visit/extra` 自动为 pure），`use_after_growth` 故意分支不敏感（文本序即风险）。
   - `check-walk-lockstep.py`：`MIN_TAGS`/`MIN_VISIT_TAGS`/`MIN_LIVE_TAGS`/`MIN_EXTRA_ROWS` 门限 ＋
     解析失败即 FAIL，属"锚点存在性"已自检的一类。
3. **新契约**：这四道门把"优化档位必须可达"写成可执行断言，并统一采用"缺行＝失败"（carrier-reach、
   delivery-ladder、operand-audit）或"缺闸＝失败"（dispatch-shape 的计数、walk-lockstep 的门限）。
4. **自检有效性**：前四道门都不会因文案/用例改名而静默通过；`audit-borrows.py` 是唯一例外——它是
   **纯文本锚定**且无门限，见 D81。
5. **锚点**：`tests/{pseudo-slot-loop-carried,while-let-loop-suspend,control-loop-continue-label,
   zcall-result-three-tier,value-block-slot-ladder,yield-slot-ladder,zcall-chain-result,
   zcall-multi-sites,switch-yield-cross,spawn-ctx-init-runtime-args}.zig` 全部存在；
   判据锚点为 `carried: kind=`／`alloc demote: reason=`／三组 `… slot:`／`switch `/`indirectbr`／
   `no disagreement over N instruction`。

**发现：D81（借用审计的两条规则自 `08045ff8` 起已是死规则，且无锚点门限）——见下节。**

## D81 借用审计的 `bodyOf` 锚点已随重命名消失：两条规则恒不触发，工具仍报 0 findings · 工具 · 中危

**症状**：`audit-borrows.py` 逐文本匹配 `z_lower.zig`。它的两个规则以 `bodyOf(` 为锚：

- `impure_borrow`：`bindpat = r"const (\w+)\s*(?::[^=]+)?=\s*bodyOf\("`（:245）
- `raw_bodyof`：`if "bodyOf(" not in line … continue`（:308）

而 `bodyOf` 在 `08045ff8`（"replace borrowed body slices with offset handles and cursors"）已被
`borrowBody(`／`bodyRefOf(` 取代——**今天 `grep -c 'bodyOf(' src/z_lower.zig` 为 0**。于是两条规则
的判据永远不成立，工具照旧打印 `audit done: 0 findings (59 impure scopes)` 并 `exit 0`，`run-reject.sh`
也照旧绿。实测：把 `bindpat` 换成 `(?:borrowBody|bodyRefOf)\(` 后仍是 0 findings（14 处具名绑定都在
pure 作用域内），说明**没有漏掉现存违规**，但规则的"活着"完全是巧合而非机制。

同族腐化（同一根因：锚点无存在性校验）：

- 文档串仍把 `bodyOf` 当作现行原语（:13、:19、:28"the two reviewed primitives (bodyOf, BodyRef.get)"）。
- `PURE_BODY_NAMES` 六项里三项已不存在：`collectBodyTaggedIn`、`collectBodyAllocsIn`、`bodyOf`
  （现存的只有 `verifyBody`／`findUnskippedRec`／`locatePseudoRec`）。
- `BODY_NAMES` 27 个名字里 **15 个**在源码中已不出现（`container_body`、`cond_members`、`wrap_body`、
  `pre_body`、`orig_cond_body`、`orig_then`、`orig_else`、`orig_loop_body`、`then_now`、`block_now`、
  `member_slice`、`owner_body`、`arm_body`、`old_body`、`keep_other`）。
- `RET_SLICE_OK = {"bodyOf", "get"}` 同样含已删原名。

**为何中危而非低危**：这是 `run-reject.sh` 电池里唯一**没有锚点自检**的门（其余四道缺 census/缺闸
即失败，`walk-lockstep` 有 `MIN_*` 门限），而它的职责正是"守住会被无声遗忘的借用纪律"。下一次重命名
（本仓常态：D74 刚做过一次）会让更多规则悄悄熄火，且**不会有任何信号**。

**处置候选**：(a) 建议——① 删除 `impure_borrow` 与 `raw_bodyof` 两条规则及其文档段：前者的主体
（把裸 body **切片**绑到名字）已随"句柄化"消失且**绑句柄不是危险**（句柄是 `(end,len)`，append 安全），
后者要求"`bodyOf(` 只能出现在构造器里"在 `bodyOf` 不复存在后是无对象约束；真正仍存在的危险由
`bound_get`（绑 `.get()` 切片）＋`use_after_growth`（表切片跨增长）＋`cursorless_loop` 覆盖，删规则不丢
防护。② 清掉 `PURE_BODY_NAMES`／`RET_SLICE_OK`／`BODY_NAMES` 里的死名字，文档串改成实述（`borrowBody`/
`bodyRefOf`/`BodyRef.get`）。③ 加**锚点门限**：`borrowBody(`、`bodyRefOf(`、`BodyCursor`、`.get()`、
`air_extra.items`、增长模式（`addExtra`/`ensureUnusedCapacity`/`writer.`）任一在源码中计数为 0，或
`impure scopes` 数为 0，即 FAIL 并打印"锚点消失，请更新审计"（与 D78 同一修法，`walk-lockstep` 的
`MIN_*` 是同类先例）。(b) 只做 ①②，不加门限——下次重命名照旧静默。建议 (a)。

### D81 处置（2026-10-22，`d7dea0bc`）

- **删规则**：`impure_borrow`（以 `const … = bodyOf(` 为判据）与 `raw_bodyof`（以 `bodyOf(` 为判据）
  连同文档段一并删除。理由写进文档串：裸 body 切片原语已不存在，`BodyRef` 是 `(end,len)` 且 append
  安全，而存活下来的切片危险由 `bound_get`／`use_after_growth`／`cursorless_loop` 覆盖。
  **先测后删**：把 `bindpat` 换成 `(?:borrowBody|bodyRefOf)\(` 实跑仍是 0 findings（14 处具名句柄绑定
  全在 pure 作用域），确认删除不丢防护。
- **清死名字**：`PURE_BODY_NAMES` 整表删除（唯一使用者是被删规则，且 6 项里 3 项已不存在）、
  `RET_SLICE_OK` → `{"get"}`、`BODY_NAMES` 27→12（去掉 15 个源码中已不出现的名字）、
  `BODY_SLICE_TXT`/`AIR_SRC`/`BORROW_SRC` 去掉 `bodyOf\(` 分支；文档串改成实述
  （`borrowBody`/`bodyRefOf`/`BodyRef.get`）。
- **锚点门限**（D78 同修法）：扫描前先计数 `borrowBody(`／`bodyRefOf(`／`BodyCursor`／`.get()`／
  `air_extra.items`／`addExtra(`／`ensureUnusedCapacity`／`fn restore`，任一为 0 即
  `ANCHOR CHECK! … the audit keys on it` 失败；`impure scopes == 0` 同样失败（纯度模型已死）。
- **负控**：① 源码副本把 `borrowBody(` 改名 → `exit=1`，报文点名该锚点；② 把 `addExtra(` 改名 →
  `exit=1`（`impure scopes` 54 仍在，说明门限抓的是锚点而非副作用）；③ 传一个只有 pure 函数的小文件 →
  锚点 + "no impure scope" 共 9 条 findings。正控：真源码 `audit done: 0 findings (59 impure scopes)`。
- 验证：反向拒降全量 **67/67**、annotation 68 matched / 0 mismatch、pseudo residue OK、
  `guards=35/29/0/6`、`audit done: 0 findings (59 impure scopes)`。

## U51 记录（纪律工具之一：源码索引／表达式事实／CLI 模式、重命名工具）

范围：`work/tools/zig_source_ast.zig`、`zig_source_ast_index.zig`、`zig_source_ast_facts.zig`、
`zig_source_ast_cli.zig`、`run-zig-source-ast.sh`、`rename-identifiers.py`
（`zig_source_ast_client.py`/`air_source_facts.py`/`source_expr_facts.py` 只核其消费面）。

**五问**

1. **目的**：`zig_source_ast*` 是两道锁步门（air／walk）与文档锚点检查共同依赖的**事实底座**：把 AST 压成
   函数／switch／case／container／field 与五类表达式事实（`member`／`index`／`call`／`struct_literal`／
   `array_literal`），事实只带 **span**，源文本留在磁盘上由消费方解析。`rename-identifiers.py` 是重命名
   纪律的执行者（AGENTS §6.4 要求用它而不是手写替换）。
2. **只覆盖声称的路？**
   - **索引**：`build` 对 `fullFnProto`/`fullSwitch`/`fullSwitchCase` 失败一律 `error.UnsupportedAst`
     （响亮，不静默跳过）；container 由 var_decl/container_field 的初始化节点反推，`declarationName`
     跳过 `pub`/类型注解；`documentationText` 反向收集整段 doc comment（多条 `///` 不被折成首行）；
     父子关系用"span 包含 + 最短者胜"。
   - **事实**：走 **token 流**而非字符扫描，所以注释与字符串永远贡献不了 `.name`／括号／`+`（有测试钉住）；
     `runStart` 反向跨 `identifier`/`period` 与被闭合的 `]`/`)` 组，因此 `datas[idx].ty_pl.payload`
     的 base 精确到 `datas[idx]`；`splitTopLevel` 按深度切顶层操作数（`+`／`,`）；`is_slice` 认
     顶层 `..`；`structDesignators` 只收深度 0 的 `.name = token`，值不是单 token 时记空 span（消费方
     可区分"没有字面值"）；`typedListUnderscore` 靠 `[_]` 前缀把"类型化列表"与"struct 体／块"分开
     （有测试钉住 struct 体不得被读成列表）。
   - **CLI**：`SchemaVersion=2` 与基线夹具绑定（改形状＝改版本＋刷夹具，"夹具 diff 就是变更评审"）；
     `run-zig-source-ast.sh` 要求系统 Zig **恰为 0.15.2**（事实带字节 span，换版本后比对无意义）并把
     `zig test` 与 `zig run` 一并纳入该守卫。
   - **重命名工具**：七条前置条件（必须已声明／旧名必须出现／新名不得已存在／新名非关键字／两侧都是
     标识符／新旧集合不相交／每个替换两侧必须是非标识符字符），外加**字节级往返证明**（新名映射回旧名
     必须逐字节还原输入；旧名映射到新名必须逐字节等于重写结果）与 `mkstemp`+`os.replace` 原子写。
3. **新契约**：事实层只承诺"带 span 的这五类形状"；需要别的形状的消费方必须自己声明（walk 门就用
   `sys.exit("no tag list matches the declaration …")` 履行了这条）。重命名工具只承诺**单文件**内正确。
4. **自检有效性**：索引／事实各有多枚测试（含否定面：注释与字符串、struct 体 vs 列表、切片 vs 元素读）；
   CLI 有 schema 版本与基线夹具；重命名工具有往返证明。**唯一缺口在覆盖面而非正确性**：工具一次处理一个
   文件，"是否把仓库里每一处都改到了"不在它的任何一条不变量里——见 D82。
5. **锚点**：三枚探针（`work/tmp/u50/probe-list-shapes.zig`）实测 `typedListUnderscore` 的形状边界：
   `[_]u8{1,2}` 产出 `array_literal`（base=`u8`），而 `[_][]const u8{…}` 与 `[_]*const u8{…}` **不产出**
   （回退在 `l_bracket`／`const` 关键字处停住）。今天没有任何消费方依赖这两种形状（walk 门的标签表是
   `[_]Air.Inst.Tag{…}`，缺形状时它显式失败），故记为**观测**而非缺陷。

**发现：D82（重命名工具无法表达"全仓扫净"这条纪律，正是 D79／D81 的根因）——见下节。**

## D82 `rename-identifiers.py` 只管一个文件，"扫净全仓"没有任何检查 · 工具 · 中危

**症状**：AGENTS §6.4 的纪律是"重命名要把**仓库里每一处引用**都扫掉，历史文档也在内"。工具的实际接口是
`--file <one file>`，每次调用只校验该文件内的七条不变量，**从不检查旧名是否还在别处**。于是"扫净"完全
靠人记得再跑一遍 `grep`，而本仓近两轮已经撞了两次：`rej-*` 死指针（D79）、`audit-borrows.py` 以
`bodyOf(` 为锚却随 `08045ff8` 失效（D81）。两次都是"重命名做对了单文件、漏了引用文件"，而且都没有任何
信号。

**为何中危**：它不是代码缺陷，却是**缺陷生成器**——被漏掉的那一侧通常是工具／门禁里的锚点或测试头部的
交叉引用，失效后仍然全绿（D81 就是这样静默了整轮）。而这类腐化只能靠"事后读者多看一眼"发现。

**处置候选**：(a) 建议——给工具加一个**校验模式** `--verify-sweep <old[,old…]> [--except <path-prefix>]`
（不需要 `--file`）：用 `git ls-files -z` 枚举受版本控制的文本文件，按同一 `bounded()` 规则统计旧名残留，
**有任何残留即 `exit 1` 并逐文件列出命中行**，`--except` 供确实要保留的历史（例如 `docs/sessions/**`、
`ref/**`）显式豁免。这样纪律的执行序列变成"逐文件 `--file … --map …`，最后 `--verify-sweep`"，把
"是否扫净"从记忆变成断言；约 40 行，复用现有 `bounded()`/`IDENT`，不引入新依赖。
(b) 另立 `check-retired-names.py` ＋"退役名清单"文件并接进 `run-reject.sh` 电池：覆盖更广（能抓历史
遗留），但需要一份逐名维护的清单且要回溯补齐，成本高于 (a)。建议 (a)。

### D82 处置（2026-10-22，`d4dda88e`）

- 新增 `--verify-sweep <old[,old…]> [--except <prefix>]`：读 `git ls-files`（受控文件即纪律的边界，
  二进制/不可解码文件跳过），按同一 `bounded()` 规则统计旧名残留，**有残留即 `exit 1` 并逐条打印
  `file:line: name`**（默认最多 40 行，超出折叠为 `... and N more`），末尾一行给出总数与涉及文件数。
  与改名模式互斥（混用报错"run it after the per-file renames"），非 git 工作树直接拒绝（而不是"扫 0 条
  通过"）。21k 文件约 3.3s。
- **双向验证**：已退役的 `z_user_ret` 今天只存活在**叙述该改名**的记录里——`--except docs/` 下
  `sweep: OK`，不加豁免则 `exit 1` 并列出 9 处 3 个文件；**活名字** `machine_ret_ty` `exit 1` 列出 4 处
  2 个文件；混用参数与非仓库目录各报专用错误。
- 文档侧把两步序列写进 `work/tools/README.md`、`docs/conventions.md`（工具表）、
  `docs/zpass-port-checklist.md`（命名节），使"改完必扫"成为流程的一部分。
- 备注：`AGENTS.md` §6.4 是该纪律的权威表述，本次未改（属用户文件）；其原文"要把每一处引用扫掉"现在
  有了可执行断言。

## U52 记录（矩阵引擎 `run.sh` 与四个包装器）

范围：`work/run.sh:1–466`（引擎全文）、`run-tests.sh`／`run-reject.sh`／`run-probe.sh`／`run-bug.sh`／
`run-unit.sh` 的包装关系。

**五问**

1. **目的**：一个引擎跑四个矩阵（`tests`／`tests-reject`／`tests-probe`／`tests-bug`），套件身份只经两个
   ENV 变量传递（`ZIG_CO_SUITE_DIR`／`ZIG_CO_SUITE_MODE`），判词表固定为
   `PASS|REJECT|COMPILED|RUNFAIL|TIMEOUT|CRASH`，绿集由 MODE 决定（forward: PASS，reverse: REJECT）。
   摘要行形状统一，并在末尾用一条**记账不变量**（`counted==total` 且 `other==0`）保证"没有判词会静默消失"。
2. **只覆盖声称的路？**
   - **崩溃判定两条腿**：`rc>=128`（SIGABRT/SIGSEGV/被 OOM killer 杀的 SIGKILL 都要算）＋日志里的
     `panicked|internal compiler error|llvm error|segmentation fault|reached unreachable`；后者先滤掉
     `--verbose-air` 的 AIR 转储行（`Begin/End Function AIR` 与 `%数字` 开头），否则 dump 里的
     `OperationAborted`/`unreach` 会假阳。
   - **判词唯一性**：每个 case 的 OUT 文件必须恰好一条判词形状的行，否则记 RUNFAIL 并列出 stray 行
     （调度/输出污染的兜底）。
   - **陈旧判定**：`source-stamp` 指纹与 `build.sh` 记录比对，源码变了就拒绝跑（`ZIG_CO_ALLOW_STALE=1`
     显式放行）；时间戳不能代替指纹（git pull／切分支会改 mtime）。
   - **缓存隔离**：项目私有 `.zig-cache`／`.zig-global-cache`（本 fork 与 stock zig 都报 0.15.2，全局缓存
     会串味）；二进制 sha256 作为 `Z_STAMP`，编译器内容一变就整目录清空；两档容量预算按"整目录丢弃"
     而不是删单条（`o/` 名与 `z/` 条目无静态映射）。
   - **运行纪律**：同套件 pid 锁（并发会踩"最新 N 个保留"的删除与符号链接改写）、按数量保留日志、
     `RUN_ROOT` 剩余空间 <4G 直接退出 3、`TMPDIR` 收敛到项目内并 2h TTL、每例编译/运行预算
     （注释明确记录"60s 与 900s 判词一致"，超时即真挂）。
   - **诊断面**：红例直接打印编译错误行／崩溃栈尾／运行输出尾，完整日志留在 RUN_DIR。
3. **新契约**：判词词表与摘要形状被 `classify()`、四个包装器与全部门禁脚本共同消费；每例证据文件名固定
   为 `t_<case>.c.log`（门禁脚本按此读取）；套件目录下**只有顶层 `*.zig` 是案例**（`tests/lib/` 不是）。
4. **自检有效性**：记账不变量、stray 判词守卫、崩溃假阳过滤、陈旧指纹门都是"防静默"的机制，且都有
   注释说明为什么必须存在。两处**缺口**见 D83／D84。
5. **锚点**：`work/log/run-<short>.pid`、`work/log/run-<short>` 符号链接、`work/log/.test-cache-stamp`、
   `t_<case>.{c,r}.log`；探针：`work/tmp/u50/{nomatch,privroot}.log`。

**发现：D83（私有 `RUN_ROOT` 会把“最新一次运行”的符号链接指成悬空）＋ D84（过滤关键字零命中时退出 0，
打错字读作全绿）——见下节。**

## D83 私有 `RUN_ROOT` 的运行把 `work/log/run-tests` 指成悬空链接 · 引擎 · 低危

**症状**：`run.sh:98` 用 `ln -sfn "$(basename "$RUN_DIR")" "$LOG_DIR/run-${SHORT}"`——链接目标是
**basename**，隐含假设 `RUN_DIR` 就在 `$LOG_DIR` 下。四道门禁（`check-carrier-reach.py`、
`check-delivery-ladder.py`、`check-dispatch-shape.py`、`check-operand-audit.py`）都以
`ZIG_CO_RUN_ROOT=work/log/gate-*` 跑 `run-tests.sh`，于是：

  `ZIG_CO_RUN_ROOT=work/log/gate-test ./work/run-tests.sh zcall-method-syntax`
  ⇒ `work/log/run-tests -> run-tests-1022-175343`，而该目录其实在 `work/log/gate-test/` 下 ⇒ **悬空**。

引擎头部把这条链接描述为"引擎保持指向最新一次运行的符号链接"，而 `run-reject.sh` 每次都会跑这几道门，
所以 `work/log/run-tests` 在正常流程里**长期是坏的**。今天没有工具按它找日志（`docs/zpass-open-issues.md`
用 `ls -td work/log/run-tests-*`，门禁脚本读自己私有根的 `dirs[-1]`），因此危害限于"人按链接找不到最新
日志"以及"最新运行的指向在一段时间内是错的"。

**处置候选**：(a) 建议——链接目标改为**相对 `LOG_DIR` 的真实相对路径**：
`ln -sfn "$(realpath --relative-to="$LOG_DIR" "$RUN_DIR")" ...`（GNU coreutils，已实测
`realpath --relative-to=work/log work/log/gate-test/x` ⇒ `gate-test/x`）；`RUN_ROOT` 在仓库外时得到
`../..` 形式的路径，仍然正确。(b) `RUN_ROOT != LOG_DIR` 时不改全局链接——会把"最新"留在旧运行上，语义
更差。建议 (a)，一行改动。

## D84 过滤关键字零命中时 `run.sh` 退出 0：打错一个字母就是"绿" · 引擎 · 低危

**症状**：`total=0` 时引擎打印 `no cases matched in <dir>/` 并 **`exit 0`**。而过滤是 OR-子串匹配
（`match_name`），所以零命中只可能是**打错字**或案例已被改名：两种都该是错误，现在却与"全部通过"同码。
实测 `./work/run-tests.sh zzz-no-such-case` ⇒ `exit=0`。门禁脚本本身有兜底（`t_<case>.c.log` 缺失即
`sys.exit`），但人手动抽样、或新写的脚本只看退出码，就会被读成绿。

**处置候选**：(a) 建议——`total=0` 时打印 `no cases matched …` 并以 **`exit 2`**（与引擎已有的用法错误码
一致）退出，报文提示"检查过滤关键字（子串匹配，OR）"。`run-reject.sh` 包装器会把这个状态带到自身退出码，
行为一致。(b) 保持不变，靠门脚本各自的 missing-log 兜底——对人不友好。建议 (a)。

### D83／D84 处置（2026-10-22，`305fd298`）

- **D83 (a)**：`run.sh:98` 的链接目标由 `basename` 改为
  `realpath --relative-to="$LOG_DIR" "$RUN_DIR"`，注释写明"私有 `RUN_ROOT` 的运行在子目录里，basename
  会让链接悬空"。实测：私有根运行后 `work/log/run-tests -> gate-test/run-tests-1022-175823` 且**可解析**；
  默认根运行仍指向 `run-tests-…` 并有效；`RUN_ROOT` 在仓库外时得到 `../…` 形式路径（仍正确）。
- **D84 (a)**：`total=0` 改为打印
  `ERROR: no cases matched in <dir>/ (filter: <keywords>)` ＋ 一行"过滤是 OR 子串，先查拼写"，
  以 **`exit 2`** 退出；引擎既有用法错误同码。实测：直接跑与经 `run-reject.sh` 包装器均得 `exit=2`
  （包装器随后仍跑静态检查，整体判红由该状态承担）；正常过滤运行不受影响。
- 验证：`bash -n` 通过；单例正跑/拒降跑均绿（`annotation check: OK cases=1 …`、`guards=35/29/0/6`、
  `audit done: 0 findings`）。

## U53 记录（构建地基：`build.sh` 与 `source-stamp.sh`）

范围：`work/build.sh:1–330`（全文）、`work/tools/source-stamp.sh:1–36`（全文）。

**五问**

1. **目的**：构建唯一的入口，两种深度共用一条产品线——`full`（cmake 配置＋`zig2.c` 重生成＋C++ 桥＋
   stage3）与 `incremental`（`build/zig2 build stage3`，跳过 wasm2c 与 C++ 链，因为 zig2 的缓存按文件内容
   键控）。指纹（`source-stamp.sh`）是构建与测试之间**共享的同一个定义**：`build.sh` 成功后写戳，`run.sh`
   跑矩阵前比对，两处用同一函数所以不可能对"编译自哪些源码"有分歧。
2. **只覆盖声称的路？** 逐条核：
   - **指纹用内容不用 mtime**（git pull／切分支会改 mtime 而不改内容），路径进摘要且相对根目录（移动
     checkout 不变），`LC_ALL=C` 绝对排序（UTF-8 排序会把同一棵树的顺序打乱）。
   - **只在成功时写戳**：`on_exit` 要求 `rc==0` **且**日志里有 `BUILD_DONE`（注释解释为什么不用
     grep "error:" 判成败——插桩行 `error: z-tmp …` 会误伤）；失败时旧戳保留，正好继续描述磁盘上的
     旧二进制。
   - **空指纹拒绝构建**：`0.15.2+ztask.` 这种尾点版本会被 `std.SemanticVersion.parse` 拒（`Builtin.zig`
     的 `catch unreachable`），所以空指纹必须先在这里失败。
   - **身份与校验同源**：`SOURCE_FP` 同时作为 `-Dversion-metadata` 与戳内容，binary 自称的版本与
     `run.sh` 比对的戳不可能不一致；`incremental` 从 `build/stage3.args` 读参数（一份定义），只把
     version-metadata 重新给值（该文件冻结的是上次配置时的树）。
   - **模式解析**：auto 需要 `build/zig2`＋`config.h`＋`CMakeCache.txt`；强制 incremental 另外要求
     `build/stage3.args`，缺任何一项都在开头报错（而不是在 zig2 深处抛出隐晦错误）。
   - **full 必清两缓存**（ZIR 布局/语法变化后缓存产物会误解析）；**ast 预检**只查脏文件（省一次 7-17m）；
     cmake 半程 `-j6`，zig 半程不给 `-j`（zig 自己按核心数开池）。
   - **运行纪律**：pid 锁、日志保留 1 份、`TMPDIR` 收敛＋2h TTL、两档缓存预算按整目录丢弃。
3. **新契约**：指纹＝"编译器编译自的那些源码"；`run.sh` 在任何矩阵前用它判定结果是否可信。
4. **自检有效性**：空指纹拒绝、成功才写戳、模式与理由入日志、`BUILD_DONE` 标记都是防静默的机制。
   **唯一缺口在指纹的"范围"本身**——见 D85。
5. **锚点**：实测指纹覆盖 **712** 个 `.zig` 文件（`src`＋`lib/std`＋`build.zig`）；而编译器还编译
   `src/zig_llvm.cpp`／`src/zig_clang.cpp`（`build.zig:1204–1205` 的 `addCSourceFiles`，另有 2 个 `.h`）、
   `lib/compiler/aro*.zig`（`build.zig:776`／`:780` 的 root source），并由 `CMakeLists.txt` 与
   `build.zig.zon` 配置——合计 **936** 个文件。**负控**（`work/tmp/u53/tree`，直接 source 该函数）：

   | 改动 | 指纹 |
   |---|---|
   | 基线 | `888ba167…` |
   | `src/b.cpp` | `888ba167…`（**不变**） |
   | `CMakeLists.txt` | `888ba167…`（**不变**） |
   | `lib/compiler/aro.zig` | `888ba167…`（**不变**） |
   | `src/a.zig` | `d9275af2…`（变化，符合预期） |

**发现：D85（指纹的范围漏掉编译器的一半构建输入，`run.sh` 的"结果可信"判定会假通过）——见下节。**

## D85 指纹只覆盖 `*.zig`，漏掉 C++ 源、`lib/compiler`、`CMakeLists.txt`：陈旧编译器被判为可信 · 构建 · 中危

**症状**：`source-stamp.sh` 的扫描是
`find src lib/std build.zig -name '*.zig' -print0`。于是下列**编译器构建输入**不在摘要里：

- `src/*.cpp`（`zig_llvm.cpp`、`zig_clang.cpp` 等 6 个）与 `src/*.h`（2 个）——`build.zig:1204–1205`
  把它们编进 stage3；
- `lib/compiler/**`（84 个受控文件，含 `aro`／`aro_translate_c`）——`build.zig:776,780` 作为 root source
  模块编进编译器（`src/translate_c.zig:8` 的 `@import("aro")`）；
- `CMakeLists.txt`（定义 stage3 的构建参数与版本注入）与 `build.zig.zon`。

后果是一条**假通过**路径：`build.sh` 头部自己写着"改 `CMakeLists.txt`／`src/*.cpp` 等引导链必须 `--full`"，
但如果只跑了 `--incremental`（或干脆没重建），指纹**不变**，`run.sh` 的陈旧检查照旧放行，矩阵结果被当作
"用当前源码构建的编译器"产出。`CMakeLists.txt` 这一支尤其尖锐：`incremental` 路径**根本不读它**（参数来自
上次配置冻结的 `build/stage3.args`），所以它对增量构建既无效果、对指纹也无痕迹——两头都看不见。

**处置候选**：(a) 建议——把扫描范围改成编译器的真实输入集，并纳入非 `.zig` 文件：
`find src lib/std lib/compiler build.zig build.zig.zon CMakeLists.txt -type f -print0`（712→936 文件；
实测 41ms→44ms，代价可忽略）。副作用是**正确方向**的：改 `.cpp`／`CMakeLists`／`aro` 会同时改变
version-metadata 与戳，从而让 stage3 的缓存键与 `run.sh` 的可信判定一起变。文档串的 "Scope:" 段同步改写。
(b) 只在 `build.sh` 里对这几类文件做"是否比戳新"的时间检查——回到 mtime 判据，且解决不了 `--incremental`
忽略 `CMakeLists.txt` 的问题。建议 (a)。

### D85 处置（2026-10-22，`e9e36480`）

- 指纹范围改为编译器的真实输入集，且**不按文件类型过滤**：
  `find src lib/std lib/compiler build.zig build.zig.zon CMakeLists.txt -type f`（712→936 文件，
  实测 41ms→44ms）。文档串的 "Scope:" 段重写并写明"文件类型过滤正是上一次丢掉一半输入的方式"。
- **先负控后落盘**：在 `work/tmp/u53/tree` 上对四类文件各改一次，新范围下四个值**全不相同**（修前四个
  全等于基线）。
- 按新定义重建 stage3（`--incremental`，3m50s）：`zig version` 输出
  `0.15.2+ztask.226f7441…`，`build/stage3/.source-stamp` 同步为 `226f7441…`，`run.sh` 的陈旧门不再拒绝。
- 抽样验证（二进制功能未变，仅身份串变）：`run-tests.sh basic zcall zfn cancel spawn` **160/160**；
  `run-unit.sh` **69/69**。
- 同步文档：`docs/build-guide.md`（要点速览的陈旧检测条目）、`docs/conventions.md`（§4 日志与取证纪律）。

## D86 同一个 hook 错误被报两次：`on_finish` 是 `z_fn` 时 `@spawn` 路径产出两条一字不差的诊断 · 诊断质量 · 低危

- **症状**：`tests-reject/rej-spawn-ctx-on-finish-zfn.zig` 的日志里同一位置、同一措辞的错误出现**两次**——
  第一次带引用链（`referenced by: callMain …`），第二次裸报。这正是水线里那条 `uncovered=1` 的来源
  （`annotation check: cases=67 annotations=68 matched=68 uncovered=1`）；此前只被当成读数记下，没有解释。
- **最小复现**（`work/tmp/u54/`，未提交）：
  - `a.zig`＝上下文里写 `z_fn on_finish(self, task: *@Task())` ＋ `main` 里一次 `@spawn` ⇒ **2 条**；
  - `e.zig`＝同 `a.zig` 但钩子**去掉 `@Task()` 形参**（只留 `self`）⇒ **仍是 2 条**；
  - `c.zig`＝同 `a.zig` 但把 `@spawn` 换成 `@task()` ⇒ **1 条**；
  - `f.zig`＝钩子改成普通 `fn`（无错）⇒ 0 条。
  - 对照：`tests-reject/rej-spawn-ctx-init-zfn.zig`（`init` 是 `z_fn`）与 `on_finish` 的另外三个变体
    （`returns-value` / `second-param` / `suspend`）在日志里都只有 **1 条**。
- **结构性不对称**（读代码可知，不是猜测）：`on_finish` 的校验块在 `is_z_fn` 判断**之前**调
  `sema.analyzeNavRef(block, src, hook_nav)`（为了解析类型并让钩子体进代码生成队列）；`init` 的校验块
  **完全不调** `analyzeNavRef`（只读 `namespaceLookup` 已经给出的声明类型）。
- **机理（候选，尚未证死）**：`analyzeNavRef` 对**未分析过**的 `z_fn` 声明会走 `zRecordUserRetTy`
  ⇒ `zGetTaskInfo`（台账 §D 群已有的链）⇒ 再次进入 `on_finish` 校验块 ⇒ 第二条报告。`e.zig` 去掉
  `@Task()` 仍然重复，说明重入**不是**经钩子签名里的 `@Task()`（那条路只到 `zGetTaskTypes` 的缓存）。
  `init` 只报一次与"`init` 块不调 `analyzeNavRef`"一致。
  **决定性实验（当时未做；2026-10-22 已完成，见本节末「实测与处置」——候选机理被推翻）**：在 `zGetTaskInfo`
  入口加临时计数，跑 `a.zig` 与 `c.zig` 各一次。
- **危害**：纯诊断噪音（不误编译、不影响退出码），但它是"同一个错误只报一次"这条 Sema 惯例的破口，
  且把水线读数里的 `uncovered=1` 挂在那里没人认领。`uncovered=1` 本身**不应**用第二条重复注解去消掉——
  那等于把重复钉成期望行为。
- **处置候选（已被下面的实测否决）**：①`on_finish` 块把 `analyzeNavRef` 挪到 `is_z_fn` 判断之后；
  ②`zGetTaskInfo` 对同一 `ctx_ty` 的失败做一次性记录（第一条带上下文，后续直接返回 `error.AnalysisFail`）。

### 2026-10-22 实测与处置（本机，`4ff3d236`）

**决定性实验**（临时仪器：`zGetTaskInfo` 入口的 `threadlocal` 深度/计数 ＋ 环境开关打印，外加
`on_finish` 块 `analyzeNavRef` 前后各一个标记；两次重建后仪器已删净，最终指纹见水线）：

| 变体 | 入口次数 | 深度 | 调用者（符号栈顶） |
| --- | --- | --- | --- |
| `a.zig`（`on_finish` 是 `z_fn`，含 `@Task()` 形参） | 2 | 都是 **1**（顺序、非嵌套） | 第 1 次 `zirZSpawn`、第 2 次 `zirZYield` |
| `e.zig`（同上但钩子删掉 `@Task()` 形参） | 2 | 都是 1 | 同 `a.zig` |
| `init` 是 `z_fn` 的变体（`work/tmp/u58`） | **1** | 1 | 只有 `zirZSpawn` |
| `@task()` 单点（`c.zig`） | 0（先被 `@task outside z_fn` 拦住） | — | — |

**结论（候选机理被推翻）**：重复**不是** `analyzeNavRef` 的重入——`on_finish` 块里 `analyzeNavRef` 的
"after" 标记在同一层打出来了，紧接着才出现第二次入口。真实机理是：`zGetTaskInfo` 被**多个独立体**
调用（`@spawn` 站点、`@yield`、`@task()`），按设计每次都重跑钩子校验（它自己的注释就写着"runs on
`every call, not once`"），而每次重跑都把同一个声明错误**重新报一遍**。`init` 变体只报一次也不是
形状差异：那是分析顺序——spawn 站点的失败先发生，`leaf` 的体没被分析到；`on_finish` 变体里
`leaf` 的 `@yield` 抢先跑了一遍，于是第二次。**旧记录里"`init` 不调 `analyzeNavRef` 所以只报一次"的
结构性解释因此作废**（`e.zig` 删掉 `@Task()` 仍重复，这一条早就说明重入不经钩子签名）。

**处置**（`4ff3d236`）：`zGetTaskInfo` 拆成"薄外壳 ＋ `zGetTaskInfoInner`"。外壳先查
`zcu.z_ctx_validation_failed`，命中就直接答 `error.AnalysisFail`；否则跑 Inner 并在这个错误上置位。
`OutOfMemory` 不置位、照旧上抛（D51 口径）。这正是上游对"依赖已失败"的协议：**第二个体只带轨迹、
不复述错误**。实测：两个重复变体各剩 1 条；`rej-spawn-ctx-on-finish-zfn` 从 2 条降到 1 条。

**钉子**：新增 `work/tools/check-duplicate-diagnostics.sh`（读拒降转录，同一 `file:line:col: error:`
出现两次即 FAIL；空目录/零错误行是地板失败），已挂进 `run-reject.sh`。它对本轮语料读
`logs=70 error_lines=71 duplicates=0`；合成转录（同一行写两遍）实测 FAIL ⇒ 有牙。注解门原先
容忍"未被注解覆盖的错误行"（级联时合法），这层容忍正是 D86 长期以 `uncovered=1` 挂在读数里的原因。

## 上游文件 z 残差逐 hunk 审计（2026-10-22，第二轮收尾半轮）

**基线**：`work/zig-src/.git-official` 的 HEAD（`e4cbd752 Release 0.15.2`）与工作树相减
（`git --git-dir=.git-official --work-tree=. diff HEAD -- src lib/std`）：**34 个文件，+3343/−82**。
（`src/z_lower.zig` 不在其中——它是新文件，归第一/二轮逐行精读。）

**本轮只回答一个问题**：每处上游文件里的 z 改动，是否都被门禁或探针钉住。
"钉住"分三档：**门**（静态检查工具）、**语料**（正例/拒降/探针跑到它）、**结构**（不可达或每次编译必经）。

### 逐文件结论

| 文件 | z 改动 | 钉子 |
| --- | --- | --- |
| `src/Air.zig` | 10 个 tag、4 个载荷（`ZSpawn`/`ZLabel`/`ZBr`/`ZCondBr`）、`isZResidueTag`/`isZPlantedTag`/`hasZTag`、`typeOfIndex`/`mustLower` 分派 | **门** `air-data-lockstep`（`tags=222 narrow=35 overrides=35 cited=8 arms=195`）＋ `pseudo residue` 闸 ＋ 正例 557 |
| `src/Air/Legalize.zig` | 10 个 tag 直通 | **语料**：LLVM 的 `legalizeFeatures` 非 null，每个 z 体都过 Legalize，正例即证 |
| `src/Air/Liveness.zig`、`Air/Liveness/Verify.zig` | 3 处 `unreachable`（"无 z 体的 liveness"不变式） | **结构**：`wantsLiveness` 的 `!air.hasZTag()` 豁免；stage3 是 Debug，豁免一失效 557 正例立刻 `unreachable`。判据在 spec §5.6（2026-09-30 裁定） |
| `src/Air/print.zig` | 10 个打印臂 ＋ scalar `select` 一支 | **门** `check-operand-audit`（5 pins、10 completions、857 条指令的"第二意见"）——独立性有缺口，见 D89 |
| `src/Air/types_resolved.zig` | 10 个 tag 的类型/引用检查 | **结构**：`Compilation.processOneJob` 每个 codegen 作业都跑 `typesFullyResolved`，每次编译即证 |
| `src/Type.zig` | `z_fn (` 渲染、tuple 声明对齐三处（`abiAlignmentInner`/`fieldAlignmentInner`/`structFieldOffset`）、`isZFn`、`actorAbiHiddenStart` | **语料**：诊断文案（`rej-*` 打印 z_fn 类型）、对齐族（`tests/frame-align-32-cross.zig`、`frame-align-child-mixed.zig`、`frame-align-zero-sized-cross.zig`、`spawn-align-request.zig`）、全体 z_fn（隐藏参起点） |
| `src/InternPool.zig` | `TupleType.aligns`（flag 门控、按字节打包尾随）、`func_type.is_z_fn`（占原 `_: u9` 的 1 位）、`GetFuncDeclIesKey.func_return_override`、error-union 哈希/相等的条件化 | **语料**：对齐族同上；IES 族（`zfn-erru-*`、`inferred-zcall-*`、`spawn-result-errset-*`）。`aligns` 用 `any_aligned_fields` 门控 ⇒ 普通 tuple 的键与 extra 字节不变（缓存兼容） |
| `src/Zcu.zig` | 6 张 z 侧表（帧/用户返回/任务头/drain 范围/call 边）、2 个惰性槽（`z_actor_ret_ty`/`z_task_ty`）、`z_ctx_validated`、`zUserRetTypeOf` 三级链、`assertSafetyTagLayout`、测试锚 | **结构**：`assertSafetyTagLayout` 由每次 ZIR 缓存重载触发；表由全体 z_fn 语料；锚由 `run-unit` 计数（删锚即掉 15 例） |
| `src/Zcu/PerThread.zig` | `z_body_ret_ty`（miss 即 `std.debug.panic`）、`zLowerFnBody` 钩子位置、`wantsLiveness(…, air)` 传参 | **语料**：钩子＝整个语料。`fn_ret_ty` 是 body 期 `return`/`try` 检查的基准，错则**静默错编译**，而 panik 守卫今天造不出触发器（记录级观察 ①） |
| `src/Sema.zig` | 1654 行：ZIR 十个节点的分析、钩子校验、`@spawn` 站点、保留字段护栏、`zFailIfComptime` | 见 **D88**：45 条新诊断里 20 条有注解钉、5 条在 guard allowlist、6 条只能由改 `lib/std` 触发、**4 条用户可达但未钉** |
| `src/codegen/llvm.zig` | 342 行：10 个 tag 的发射、`zGetLabelBlock`、dispatch `switch`、`spawn_alloc` 的 size 回填 | **语料**：正例 557 ＋ `tests-probe/llvm-nyi-*`（10 例）＋ **门** `dispatch-shape`（`switch=1 indirectbr=0 blockaddress=0`） |
| `src/codegen.zig` | `wantsLiveness(pt, nav, air)` 的 `.stage2_llvm => !air.hasZTag()` | **结构＋语料**：同 `Air/Liveness` 行；注释里另加了一句 aarch64 缺 liveness 的说明（与 z 无关，见观察 ③） |
| `src/codegen/c.zig`、`arch/{x86_64,riscv64,sparc64,wasm}/CodeGen.zig`、`codegen/aarch64/Select.zig` | 10 个 tag 的 `unreachable`（"本构建只编 LLVM"） | **结构**：`dev.env == .llvm_only` ⇒ 这些后端编不进来。无钉（有意），矩阵写错的表现是运行时 panic，不是静默 |
| `src/Compilation/Config.zig` | 强制 LLVM（`hasLlvmSupport`）、强制 LLD（`use_llvm`） | "强制生效"由每个构建即证；注释里"无 LLVM 支持的目标仍回落到优雅错误"那句**无钉**（语料里没有这类目标） |
| `src/main.zig` | `-fno-llvm`、`-fno-lld` 静默忽略 | 有意无钉（用户裁定 2026-10-22：本 fork 只有一条后端/链结器路，旗标是兼容入口，报错会打断上游脚本；理由与证据见 D96 尾部） |
| `src/dev.zig` | `Env.llvm_only` ＋ 25 项 `supports` 矩阵 | **无钉**；矩阵错一项的表现是后端 `unreachable` panic |
| `src/zig_llvm.cpp` | `assertions_on` 恒 `true`（替掉 `#ifndef NDEBUG`） | **无钉**（读代码才看得见）。它是"删掉 liveness 这道门之后换上的门"——LLVM verifier 常开 |
| `src/print_zir.zig` | 5 个 ZIR tag 的打印 ＋ `writeZSpawn`/`writeDeferDrain` | 间接：`--debug-log` 转储路径；**门** `zir-data-lockstep` 管表不管打印 |
| `lib/std/zig/Zir.zig` | `Tag` u8→u16（上游 u8 已用 251/256）、10 个 ZIR tag、`z_defer_drain` 载荷、`Data.FieldEnum` 与 union 字段对齐的 comptime 审计 | **门** `zir-data-lockstep`；comptime 审计是新增的结构自检（上游没有） |
| `lib/std/zig/AstGen.zig` | 隐藏参追加（`z_hidden_param_count = 3`）、分类（yield/call 互斥、空 z_fn 拒）、defer 深度禁挂起、`z_call` 解析与站点 drain 拼接、3 个 `nodeImplies*` 分支 | **语料**：拒降 67 例覆盖每条错误文案（`z_fn cannot be inline/exported/variadic`、`@yield outside z_fn`、`z_fn cannot mix …`、`z_fn must contain …`、`… inside defer or errdefer`、`z_call operand must be a function call`）；drain 三层的"空⇒无指令⇒无表项⇒无拼接"约定由 drain 族测试钉住 |
| `lib/std/zig/tokenizer.zig`、`Ast.zig`、`Ast/Render.zig`、`Parse.zig` | 两个关键字、`z_call` AST 节点、`z_call` 操作数只吃后缀表达式 | **语料**：`tests/zcall-in-return.zig`（`return z_call leaf(5) + 1`）钉优先级；`ast-check` 走 `firstToken`/`lastToken` |
| `lib/std/zig/AstRlAnnotate.zig` | `z_call` 与 5 个 z 内建的结果位置标注 | **未钉**：它不在编译路径（`lib/std/zig.zig` 只有 `_ = AstRlAnnotate;`），AST 门的 fixture 无 z 形状且用系统 Zig 跑（观察 ④） |
| `lib/std/zig/ZonGen.zig` | `.@"z_call" => unreachable` | 注释称"parser 先拒"——**实测为假**，见 **D90** |
| `lib/std/std.zig` | `pub const ztask` | **语料**：全体 `@Task()` 例子 |
| `lib/std/zig/BuiltinFn.zig` | 6 个 z 内建的名字与元数 | **语料**：元数错则 `@spawn` 的"3 或 4 个实参"分支走不到 |

### 发现

**D87 上游文件里四处注释仍在讲已退役的阶段划分 · 文档漂移 · 低危 · 已修（`355bb2d6`）**

- `src/Sema.zig:1308`：`z-pass syntax-stage stub: 6 primitive ZIR nodes rejected gracefully` —— Sema 早已
  自己发射 AIR 伪指令，节点也不是 6 个（十个：三个类型助手 ＋ 六个原语 ＋ drain）；
- `lib/std/zig/AstGen.zig:9421`：`the Sema stub rejects first; instruction emission … belong to the z_lower stage`
  —— 发射在 Sema，展开才在 pass；
- `src/Zcu.zig` 测试锚：`10 tests silently drop` —— 实测 `grep -c '^test ' src/z_lower.zig` ＝ **15**；
- `src/Air.zig` 的 `z_task_ty` doc：`Evaluates to a *@Task() type value`，读起来像有生产者；实际
  `@Task()` 求值成 interned 类型值、不发指令（`Air/print.zig` 与 `Air/types_resolved.zig` 两处早写明）。
- 处置：四处改实述；计数改成"那些测试"、节点数改成点名集合，避免下次再漂。纯注释 ⇒ 按 2026-10-22 裁定
  不重建、不跑腿。**这一类（把退役机制写成现行）已是第三次出现**（D62、D57，本轮 D87）——共同点是
  注释里写了"谁在哪一阶段干活"，而阶段划分变过两次。

**D88 四条用户可达的 z 诊断没有钉子 · 测试空白 · 低危**

把 `src/Sema.zig` 新增的 45 条诊断（按文案去重）与 `tests-reject/` 的 68 条注解逐条对表：

| 分类 | 条数 | 处置 |
| --- | --- | --- |
| 有注解钉 | 20 | 无需动 |
| 在 `work/tools/guard-coverage-allowlist.txt`（结构兜底，写了理由） | 5 | 无需动 |
| 只能由改 `lib/std/ztask.zig` 触发（`std.ztask[.Task/.ActorRet/.spawn_alloc] not found`、`ActorRet` 形状/顺序两条） | 6 | 记录级，不建议钉 |
| 驱动形态（`z feature requires compilation root` / `… the standard library`） | 2 | 记录级 |
| **用户可达但无钉** | **4** | 见下 |
| 其余（`expected 4 argument(s)` 一族） | 8 | 部分与 coercion 文案同族，见下 |

**可达到但未钉的四条**（`work/tmp/u56/{a,b,c}.zig`，未提交）：

1. `ZTaskContext.init must be a function` —— `init` 写成常量即可（`pub const init = 5;`）；
2. `ZTaskContext.init must be neither generic nor variadic` —— `init` 写变参即可（泛型那半不可达：
   泛型必带 comptime 参数，会先被"must not take comptime parameters"拦下）；
3. `ZTaskContext.on_finish must be neither generic nor variadic` —— 同上，变参可达；
4. `@spawn` 第四参元组元数错 —— 走的是上游 coercion 文案（实测 `expected at most 0 tuple fields; found 2`），
   不是 z 文案，但同样没有例子钉住"第四参形状"这一层。
   （`expected {d} argument(s)` 两条 z 文案对应"元组字段过少"一侧，同族、同样无钉。）
- 处置（2026-10-22，`b076f977`）：三条用户可达的都补了钉子——`rej-spawn-ctx-init-not-function.zig`、
  `rej-spawn-ctx-init-varargs.zig`、`rej-spawn-ctx-on-finish-varargs.zig`（变参两条要 `callconv(.c)` 才过得了
  语言自身的规则，所以看着有点特别）。第四条**故意不钉**：它的文案是上游 coercion 的句子，钉住等于把别人的措辞
  当自己的契约。
  顺带修掉根因：`check-guard-coverage.sh` 的词汇表只认 z 原语（`z_fn`/`z_call`/`@yield`…），而钩子校验器的
  文案说的是声明（`ZTaskContext.init must …`），整族都在门外 ⇒ 词汇表加 `ZTaskContext`，清单 35 → **45**
  条，新用例把洞填上：`guards=45 covered=39 gaps=0 allowlisted=6`。

**D89 `check-operand-audit.py` 的独立性声明对 z tag 不成立 · 文档 · 低危**

- docstring 写：`the audit trusts the printer's table. It is upstream code (this fork changed only the
  scalar select arm), so it is a second opinion rather than an authority`。
- 实际：本 fork 还给 `src/Air/print.zig` 加了 **10 个 z 打印臂**（`writeZSpawn`/`writeZLabelId`/
  `writeZCondBr`/`writeZCallPseudo` ＋ residue 一族）。于是对恰好最需要第二意见的 z tag，
  两侧（走查与打印表）是同一批人写的：它能抓"走查 vs 打印表"漂移，但**不是**独立意见。
- 处置（2026-10-22，`fed451c3`）：docstring 改实述——承认 z tag 的打印臂也来自本 fork，于是对它们两侧同源；
  同时写清它仍有的价值：抓"两张表漂移"（真正的常见失败），不证明任何一侧正确。

**D90 `.zon` 里出现 `z_call` ⇒ 编译器 panic（新关键字把优雅解析错误变成 ICE）· 低危 · 已修**

- 复现：`printf '.{ .x = z_call f(), .y = 1 }\n' > bad.zon && ./zig fmt --ast-check bad.zon`
  ⇒ `thread … panic: reached unreachable code`，`ZonGen.zig:134`（`.@"z_call" => unreachable`），exit 134。
- 机理：`parseZon` 不执行子集检查（上游自己的 TODO 写着"还没 set flag 去 enforce"），
  `keyword_z_call` 照常进 AST；`ZonGen.expr` 用 `unreachable` 收它，而注释写"the parser rejects it first"。
- 上游对照：同类节点（`switch_case`/`assign`/`for_range`…）上游同样是 `unreachable` ⇒ "崩溃"这类不是本 fork 造的；
  **本 fork 造的是触发面**——0.15.2 之前 `z_call` 只是标识符，`.x = z_call f()` 是普通解析错误。
- 处置（2026-10-22）：先改注释（`27802b4d`），再按"比上游好"改行为（`c148bb3f`）——`ZonGen.expr` 的
  `.@"z_call"` 臂改成 `addErrorNode(node, "keyword 'z_call' is not allowed in ZON", .{})`，与邻座的
  `keyword 'comptime' is not allowed in ZON` / `types are not available in ZON` 同一口径；`z_fn` 不需要
  单独一臂（`fn_proto` 家族已被当作"类型"拒掉，实测两种写法都报优雅错误）。
  **钉子**：新增 `work/tools/check-zon-z-keywords.sh`（三份 fixture：普通 .zon 必须过，作为阳性对照；
  `z_call`/`z_fn` 必须"报错且不 panic"），已挂进 `run-reject.sh`。对着修前的编译器跑它确实 FAIL（panic），
  修后读 `fixtures=3 refusals=2 panics=0`。

### 记录级观察（不是缺陷，别顺手改）

1. **`src/Zcu/PerThread.zig` 的 `std.debug.panic` 守卫**：`zUserRetTypeOf` 返回 null 时报
   "user return type of z_fn not registered"。它守的是"body 期 return/try 按错的类型检查"这条静默错编译路，
   而今天造不出触发器（`funcCommon` 必注册、poison 声明不进 body 分析）⇒ 无钉、也不该为它造钉子。
2. **`assertions_on` 恒 `true`**（`src/zig_llvm.cpp`）：这张门只在 LLVM 侧，ReleaseFast 也开着。
   它在替 liveness 那道门（spec §5.4 的退役记录）承重，却没有任何读数能看出它是否还在——只有读代码。
3. `src/codegen.zig` 的 `wantsLiveness` 里给 `.stage2_aarch64` 加的那句
   `One major missing MIR feature is liveness data. This feature only impacts performance.`
   与 z 无关（讲 aarch64 自托管后端缺 liveness），像是后来追加的上游口味注释；放这里读起来像 z 的理由。
4. **`AstRlAnnotate.zig` 的 z 分支不在编译路径**：`lib/std/zig.zig` 只有 `_ = AstRlAnnotate;`（编译存活、
   无人调用），AST 门的 fixture 也没有 z 形状 ⇒ 这 6 个分支今天只有"能编译"这一个性质。
5. `Air/print.zig` 的 z 打印臂没有直接钉子；它的覆盖完全依赖 `check-operand-audit` 的 5 个 pin。
   任何"打印器静默漏打"的回归只有在那 5 例里才可见。
6. `-fno-llvm`/`-fno-lld` 的静默忽略、`dev.Env.llvm_only` 矩阵、`Config.resolve` 的强制分支，三者是一组
   决策而不是缺陷；但它们都没有读数，改坏的唯一征兆是"用户以为换了后端/链接器"。

### 方法边界

- `src/codegen/llvm.zig`（342 行）与 `src/Sema.zig`（1654 行）不再逐行重读：办公室的 U39–U53 已逐段记录过，
  本轮只做**钉子核对**——对 Sema 按"诊断文案 ↔ 拒降注解/allowlist"机检（D88），对 LLVM 按门读数核对
  （`dispatch-shape`、`llvm-nyi-*` 10 例、正例 557）。
- `Air/Liveness` 的两处 `unreachable` 与 spec §5.6 一致；"liveness 只服务 `fgIsUnused`/`canElideLoad`"
  这句在本树里实测成立（`src/codegen/llvm.zig:10009-10022` 是唯一消费点）。
- 未做：`codegen/c.zig` 与四个 arch 后端的 z 臂**没有**编译验证（本构建编不进来），只有"结构上不可达"这一层结论。
- **范围补记（2026-10-23）**：本节只覆盖 `-- src lib/std`（34 文件）；`build.zig` 与 `CMakeLists.txt`
  当时在范围外且未被别的单元选中，已在下一节「构建系统残差逐 hunk 审计」补齐（D101）。

## 构建系统残差逐 hunk 审计（2026-10-23，第二轮收尾二）

**为什么单独立一节**：上一节「上游文件 z 残差逐 hunk 审计」的范围是 `-- src lib/std`（34 文件），
所以 `work/zig-src` 相对基线（`4f9203a4` ＝ 纯上游 0.15.2）的 delta 里，**只有 `build.zig` 与
`CMakeLists.txt` 两份从未以代码身份被读过**：**+103/−32**（`build.zig` +28/−5、`CMakeLists.txt` +75/−27）。
它们不是 z 运行时逻辑，但 fork 的立场恰恰在这里落地：stage3 只编 LLVM、stage3 的缓存键跟源码指纹走、
错配的构建选项在配图前就被拒。

### 逐 hunk 结论

| hunk | z 改动 | 钉子 |
| --- | --- | --- |
| `build.zig`：`enable_llvm` 默认值 `static_llvm` → `!only_c` | LLVM 是唯一存活后端，默认开；`-Donly-c` 引导路径仍关 | **语料**：没 LLVM 后端就编不出任何 z_fn（558 正例首例即红）；`-Denable-llvm=false` 仍可显式造对比构建 |
| `build.zig`：`dev_env` 默认 `.full` → `.llvm_only` | 开发与发布两种构建都只编 LLVM 后端 | **有意无钉**：两条构建路径都显式传 `-Ddev`（CMake 的 `ZIG_STAGE3_DEV_ENV`、`stage3.args` 第 8 行），默认值只影响直接 `zig build` 手搓的人；错拿 `.full` 的表现是后端集变大，不报错 |
| `build.zig`：拒绝 `dev_env == .llvm_only and !enable_llvm` | 错配会造出“translate-c 运行时才失败”的编译器 | **门**（本次新增）：`check-build-config.sh` 实跑 `zig build --help` 带这对旗标，断言 exit≠0 且报文点名两个旗标。这条是承重的：默认值就是 `llvm_only`，任何 `zig build -Denable-llvm=false` 都会踩到 |
| `build.zig`：新增 `-Dversion-metadata` | 用源码指纹替掉 git describe 的 build metadata（stage3 缓存键跟内容走） | **语料/结构**：`work/build.sh` 每笔都传指纹，版本串是水线机制的一部分（跨机逐字节一致；`run.sh` 的陈旧门也读它）⇒ 形状错会立刻在读数里现形 |
| `CMakeLists.txt`：`ZIG_STAGE3_DEV_ENV "llvm_only"` ＋ 追加进 `ZIG_BUILD_ARGS` | stage3 的 slim 化真正落地处 | **门**（源形状，同上一行）＋ **结构**：`stage3.args` 写盘后被增量路径逐行读回；`build.sh` 把它列为 configure 产出物，缺了就报错 |
| `CMakeLists.txt`：`stage3` 从 `add_custom_command(OUTPUT …)` 改为无条件 `add_custom_target(COMMAND …)` | 上游的 `OUTPUT` 形状让“改了源码也不重建”成为默认行为 | **结构**：stage3 没重建 ⇒ 二进制里的版本元数据仍是旧的 ⇒ `work/run.sh` 的陈旧门拒绝（exit 2），不会静默拿旧编译器跑 |
| `CMakeLists.txt`：bootstrap 侧去掉 `-Dversion-string` 与 `-Denable-llvm`；仅在显式 pin 时转发版本 | 注释记录了实测：configure 期冻结的值在增量路径会过期（465 commits 前的 configure 一直用旧 hash 重链接） | **结构/语料**：同上版本串一行；LLVM 侧由 `build.zig` 默认值接管（第一行） |
| 注释转英文、`ZIG_VERSION` help 文案、`cache-rebuild marker` 删除 | 无行为 | — |

### 发现

**D101 构建系统 delta 从未以代码身份被审（103 行新增）· 覆盖缺口 · 低危 · 已处置（本节 ＋ 新门）**

上一半轮的声明是“每处上游文件里的 z 改动是否都被门禁或探针钉住”，范围写的是 `-- src lib/std`；`build.zig`
与 `CMakeLists.txt` 在范围外，此后也没被别的单元选中。危害不是“有未知 bug”，而是**覆盖声明看起来是全域的**：
读者会以为整个 delta 都按 hunk 过了。处置：本表 ＋ 把可检的三条做成门（闸 21 → 22），其余写明为何不钉。

**D102 `-Dversion-metadata=` 空串会产出带尾点的版本串 · 形状 · 低危**

`if (opt_version_metadata) |metadata| break :v b.fmt("{s}.{s}", …)` 对空串也会拼一个点 ⇒
`0.15.2+ztask.`，而 semver 的 build metadata 标识符不允许为空。今天不可达：`work/build.sh` 恒传指纹，
CMake 只在非空时追加（`if(NOT "${ZIG_STAGE3_VERSION_METADATA}" STREQUAL "")`）。候选：把空串当未传（
`if (metadata.len != 0)`，一行）。代价是一笔编译器源码改动 ⇒ 重建 ＋ 四条腿；先记账。

## D103 `Survey.isLive` 是死代码：六个调用点在 `2db36e6d` 一起消失，方法留到今天 · 死码 · 低危

**症状**：`z_lower.zig` 的 `Survey.isLive`（4 行）在 `src` ＋ `lib/std` 全树除定义外**零引用**；它的六个
调用点（`survey.isLive(user)` 扫描，`625b1096` 引入）在 `2db36e6d`“退役旧 lowering 路”里一并删除，方法与
两处 doc 指针（`orig_inst_count` 的 doc 写 “see isLive”，以及它自己那句）留在原地。`orig_inst_count` 本身
仍有合法用途（`body_of.reset` 的容量），不随之失效。

**为什么一直没被发现**：`dead-decl-scan.py` 只扫顶层声明（其 doc 自述“容器内声明不可见”，当年
`FrameLayout.appendCarriers` 同样漏过）；Zig 不对未使用的私有方法报错；而台账 U29/U32 的记录说
“`isLive` 的判据 ✓”——写下时是真的，失效发生在之后的退役提交里。

**实测**（2026-10-23 尺寸普查，`docs/sessions/2026-10-23-zlower-size-census.md`）：243 个函数里全仓引用数
为 1 的只有它（`zLowerFnBody` 是 `Zcu/PerThread.zig` 的外部调用，不是死码）；同次普查给出的大函数与增长
归因也记在那份档里。

**候选**：删掉方法并改写两处 doc（4 行方法 ＋ 2 行注释）；代价是一笔源码改动 ⇒ 重建 ＋ 四条腿。未做，
与 `emitPlan` 切分（同需重建）一起排。

**2026-10-23 处置（`13727253`）**：方法删除；随之失效的是 `orig_inst_count` 字段——它唯一的读者就是
`isLive`（用于区分 Sema 时代下标与本次 pass 自己追加的指令），而剩下的唯一用途是 `body_of.reset` 的
容量提示，就地取 `sema.air_instructions.len` 即可，所以字段与那两句 “see isLive” 的 doc 一起删掉，
不留下指向空处的指针。四条腿：tests **558/558**、reject **70/70 ＋ 23 闸**、unit **69/69**、probe
`perf-` **8/8**（指纹 `076a2d4c…`）。

## D104 用系统 `zig fmt` 格式化 fork 源码会把树弄坏（`z_call` 是关键字的后果）· 工具 · 中危

**症状**：用 `zig`（PATH 上的 stock 0.15.2）对 36 个 fork 源码跑 `zig fmt`，随后构建在
`Zir.zig:1086` 报 `expected type expression, found 'z_call'`（`ZonGen.zig:132` 报同类解析错误）。

**机理**：fork 在 `lib/std/zig/tokenizer.zig:59` 把 `z_call` 声明为**关键字**，所以源码里每一处
都是 `.@"z_call"`（`docs/conventions.md` 年代已久的“语法坑”条目）。stock 0.15.2 的 tokenizer 没有这个
关键字，格式化器便判定引号冗余，把 **13 处**全部去掉；fork 的 parser 读到的就是关键字而它要求的
是标识符。`zig fmt` 只在同一编译器内幂等：fork 与 stock 的输出不同，且 stock 的输出不能编译。

**真正该修的东西被这次事故一起显现**：`Walker(...)` 返回结构体的成员体有 **450 行缩进少了 4 格**
（`return struct {` 的成员应为 8 格），自 `2096951c`（“expand long-tail terse identifiers” 批量扫）
起就在。`zig ast-check` 不看缩进、编译器也不看，所以逐行审过这一节也没发现。两个格式化器在这点
上一致，这也是最后采用的那笔提交的主体（占 diff 的 80%）。

**实测**：fork `./zig fmt` 下 36 个动过的文件里只有 **8 个**脏，合计 **+816/−550**（1,366 行，其中
`z_lower.zig` 1,312）；`lib/std/ztask.zig` 与未改的上游文件本就干净。`./zig ast-check` 全部 36 个通过；
重建后四条腿：tests **558/558**、reject **70/70 ＋ 23 闸**、unit **69/69**、probe `perf-` **8/8**；
指纹 `fa27d5de…`。

**处置（`7c8a0259`）**：改字符串不再依赖运气——`docs/conventions.md` §7 写入“格式化一律 `./zig fmt`”
与理由；`check-build-config.sh` 改用 `$ROOT_DIR/zig`（原来用 PATH 上的 stock zig 去评价 fork 的
`build.zig`，虽然当时能过，但是靠两个编译器的巧合）；`run-zig-source-ast.sh` **保持** stock 0.15.2：
它的基线夹具写死“由 0.15.2 产出”，换 fork 二进制会直接报 `BaselineDescribesAnotherZig`（实测），
所以那处是刻意而非遗漏，已在脚本头注明。

**副作用**：`z_lower.zig` 的 1,312 行格式化（含 450 行重缩进）使本档与台账里记录的行号整体偏移，
`z_lower.zig` 相关行号最多 +280（改名 +24、格式化 +256）。引用行号一律以现树 `grep -n` 为准；
记录里的行号是写下时的树。

## D105 借出审计把“参数是 body slice”当成“返回 body slice” · 工具（门自误报） · 低危

**症状**：拆分 `emitPlan` 时新建 `rewriteFunctionStorage(…, main: []const Air.Inst.Index, …)`，拒降腿
报 `slice_return CHECK! line@9168 rewriteFunctionStorage: body borrow returned as a slice`，但该函数
返回 `bool`。

**机理**：`audit-borrows.py` 的 `slice_return` 用 `\)\s*[^;{]*\??\[\]const Air\.Inst\.Index` 搜**整个签名**，
而签名里只要有一个泛型实参列表以 `)` 结束（`std.ArrayListUnmanaged(Air.Inst.Index)`），其后的
`main: []const Air.Inst.Index` 就整段匹配上。规则本意是“不得把借来的 body 交还出去”——参数是调用方
仍持有的借用，真正危险的是返回值。同理 `carrier_slice` 也只该看返回类型。

**处置（`df1e5f07`）**：两处改为只读**返回类型**（从参数列表的闭合括号之后算起，括号深度计数）。
三份变异副本验证有牙：`a-slice-return` ⇒ `slice_return CHECK! … leakSlice`；`b-carrier-return` ⇒
`carrier_slice CHECK! … leakCarrier`；`c-slice-param` ⇒ 0 findings（即本次误报的形状已被正确地忽略）。
实树 `audit done: 0 findings (61 impure scopes)`。

## U54 记录（本机：z 栈三条承重结论的对账 ＋ 保留字段护栏的声称逐条实测）

范围：`zGetTaskTypes` 7184（`@Task()` 身份的发布点）· `zGetTaskInfo` 的 `z_ctx_validated` 发布 7479 ·
`zRecordUserRetTy` 7044 · `zSpawnResultAgree` 7100 · `zEvalGenericRetTy` 6984 · 保留字段三件 7500–7585 ·
`zFailIfComptime` 7585；pass 侧三个读者 `z_lower.zig:622/633`、`1373`、`4581`；探针九份在 `work/tmp/u59/`。
读到代码树 `b003f45e`。

覆盖表把 U37+ 挂成 ⏳，但办公室的 U39–U43 已把三处目标读完（`Sema` z 面、`Zcu` 槽位、`lib/std/ztask.zig`），
所以本机不重读，只做两件事：把 U39 结论里**承重**的三条逐条实测，并补两个从未被任何单元点名的残留
（`zTaskReservedFieldName`、`zFailIfComptime` 的原名 `zGuardRuntime`）。

**五问**

1. **目的**：`z_task_ty` 与 `z_ctx_validated` 是 Sema→pass 的两个承重槽：前者让 store 边拒保留字段，
   后者让 pass 敢按"签名已验"去调钩子。本单元检验"每个前件在它被用的那一刻都已成立"。
2. **只覆盖声称的路？**（逐条实测）
   - **保留字段护栏的早退**：`zCheckReservedTaskStore` 的 `z_task_ty == .none` 早退声称"这个编译里没有任务头
     就不必管"。发布点是 `zGetTaskTypes`（7270）而**不是** `zGetTaskInfo`，且 `@Task()` 的任何命名（含形参类型）
     都要过那里 ⇒ 早退成立。探针 `before.zig`（helper 的 store 先于 spawn 被分析）与 `after.zig`（后于）
     **都**被拒，说明与分析顺序无关。
   - **五形状**（都在 z_fn 体内，护栏已激活）：`const p: *@Task() = @task(); p.canceling = true` 拒 ·
     `@task().state.done = 7` 拒（报 `state`）· `@task().state = .{ .done = 7 }` 拒 ·
     `@ptrCast` 成 `[*]u8` 后写字节 **过** · 同指针 `@memset` **过**。后两条正是 doc 声明的逃逸。
   - **按值嵌进别的 struct**：`Wrap{ head: @Task(), pad: u64 }` 的 `w.head.canceling` 与 `w.head.state.done`
     都拒。原因是走查看的是**每个字段指针的基址类型**（`*Task`），与指针来源无关 ⇒ 只有类型擦除才逃逸。
   - **`zSpawnResultAgree` 的子集规则与 pass 的用法一致**：payload 必须恒等（pass 的 result 槽只有一种类型，
     不同 payload 就得插强制转换），错误集按 `actor ⊆ Result` 且 `anyerror` 只在 Result 侧放宽（错误值按
     全局名字表编码，子集值落进更宽的集合是同一表示）。方向不可反：`actor` 侧 `anyerror`、Result 侧窄 ⇒ 拒。
   - **`zEvalGenericRetTy`**：泛型的返回类型在实例化时求值（`generic_block` 换成模板的 `Zir`/`InstMap`），
     推断错误集时用 `declared_ret_ty` 已解析的集合拼回 —— 与 U39 的描述一致。
3. **新契约**：`z_task_ty` 的语义是"本编译存在任务头类型"，由**第一次 `@Task()` 命名**确立；
   `z_ctx_validated` 的语义是"根的钩子签名验过"，由**第一个创建或驱动任务的动作**确立。两者都是
   "首个读者即写者"的幂等 memo，都不加锁（`Zcu.zig:219-236` 的 doc 已写清）。
4. **自检有效性**：pass 侧只有"存在性"一条 `ice`（`z_ctx_validated == .none`），身份比对在
   `resolveTerminalHook` 与 spawn 头的 ctx 字段两处 —— 与 `z_lower.zig:1369-1373` 的 doc 一致。
   但登记路径已换：`zRecordUserRetTy` 现在只取身份（`zGetTaskTypes`），钩子校验全留给站点，
   于是 U39 item 2/4 的"三处登记都过 `zGetTaskInfo`"不再是事实（见 D92）。
5. **锚点**：`tests-reject/rej-task-head-field-store.zig`（本单元确认它钉的正是"z_fn 体内"这一种）、
   `rej-task-head-whole-store.zig`、`tests/spawn-userdata-write.zig`（ctx 可写的正例）、
   `tests/spawn-result-errset-*.zig` 三例（子集规则）。

**发现：D91（护栏 doc 把"交给别的函数"当逃逸，实测不成立）、D92（台账 U39 的登记路径已过期）——见下两节。**

### 记录级观察（本单元）

- 原名 `zGuardRuntime`（7585）名不副实：它拒的是“这些原语不能出现在 comptime 里”，读起来像
  `@setRuntimeSafety` 那一类守卫。doc 写清了，名字没有。**已改名 `zFailIfComptime`**（2026-10-22，
  `f22f0a02`）：选它而不是 `zRequireRuntime`，是因为同文件里 `requireRuntimeBlock` 有四十多个调用点，
  名字一撞读者会问“它是不是调了那个”；也不是 `zGuardNotComptime`，否定式短语本身不达意。
  `zFailIfComptime` 说的是“在 comptime 里就报错”，与 `failZFnOrdinaryCall` 同一族（负责发诊断的助手用
  `fail*`），五个调用点都用 `work/tools/rename-identifiers.py` 改，doc 同时改成说“为什么”
  （comptime 里没有可折叠的语义）。验证按“标识符改名轻量”口径：正例 189 子集、拒降全量 70/70 ＋ 20 闸、
  单元 69/69、探针 8/8。
- 保留字段名表 `z_task_reserved_fields` 里 `ctx` 缺席，就是"唯一可写"的表达；Sema 按名判、pass 也按名证明，
  两侧都不按位置，所以两者之间不需要交叉检查 —— 这条 U39 说了，本单元补一句"为什么不需要"。

## D91 保留字段护栏的 doc 把"把地址交给别的函数"列为逃逸，实测那照样被拒 · 文档准确性 · 低危

**症状**：`zCheckReservedTaskStore` 的 doc 说两处逃逸"by construction"：一是"an address that leaves the
tracked chain by being handed to another function (the callee stores through its pointer parameter)"，
二是"a write that never reaches `storePtr2` at all (say a `@memset` over the head bytes)"。

**实测**（`work/tmp/u59/before.zig`、`after.zig`、`emb.zig`、`emb2.zig`）：

| 形状 | 结果 |
| --- | --- |
| `fn helper(t: *@Task()) void { t.canceling = true; }`，在 spawn 前被分析 | **拒** |
| 同上，在 spawn 后被分析 | **拒** |
| `Wrap{ head: @Task(), pad: u64 }` 的 `w.head.canceling` | **拒** |
| 同上 `w.head.state.done = 7`（穿 bitcast 与 union 载荷） | **拒** |
| `@ptrCast` 成 `[*]u8` 后写字节 | 过（类型擦除，真逃逸） |
| 同指针 `@memset` | 过（绕过 `storePtr2`，真逃逸） |

**机理**：走查判定的是**每个字段指针的基址类型**是否就是任务头，与指针从哪来无关。`t.canceling` 的基址
是 `t`，类型就是 `*@Task()`；`w.head.canceling` 的基址是 `field_ptr(w, 0)`，类型也是 `*@Task()`。所以
"交给别的函数"本身**不是**逃逸条件——逃逸只发生在类型被抹掉（`[*]u8`/`*anyopaque`/`@ptrCast`）或写入
绕开 `storePtr2`（`@memset`/`@memcpy`/看不见体的被调者）时。

**危害**：反向的文档偏差。这句把护栏说得比实际弱，读者会以为"传参就破防"，评审时可能"确认"一个假洞，
也可能为了堵它把判定从"字段名"改成"字段地址不可取"——那会误拒 `@task().canceling` 的读，而读是协作的
基本手段（doc 自己说的）。低估和高估一样会把人带偏。

**处置候选**：改 doc 那半句，把逃逸写成"类型擦除"与"没经过 `storePtr2` 的写法"两件，并点名探针形状。
纯注释，按既有裁定不重建、不跑腿。

## D92 台账 U39 的"三处登记都过 `zGetTaskInfo`"已过期：现在登记只取身份 · 记录准确性 · 低危

**症状**：U39 item 2 写"三处都调 `zGetTaskInfo`，所以『每个 z_fn 体下降前 `z_ctx_validated` 已发布』成立"，
item 4 又用它当自检有效性的依据。现码 `zRecordUserRetTy`（`Sema.zig:7044`）调的是 `zGetTaskTypes`，
其 doc 明写 "hook validation belongs to the sites that create or drive a task"。

**来历**：拆掉"`z_fn` 声明分析 → 钩子校验 → 回到该声明"的自指环时改的就是这一处（`tests-probe` 之外的
登记路径），代码与 pass 侧 doc（`z_lower.zig:1373`）都已经按新事实写；只有台账的旧结论停在改之前。

**结论是否仍成立**：成立，但理由换了——不再靠"登记时验过"，而靠"**任何 z_fn 体都只能经站点到达**"：
`@spawn`/`@yield`/`@task`/`@resume`/`@cancel` 与 `z_call` 五种入口在分析时都会校验上下文，而 z_fn 不能被
取地址、当 fnptr、export 或普通调用（`tests-reject/rej-zfn-address|as-fnptr|export|direct-call-zfn` 四条钉住）。
于是可达性归纳：最外层站点必校验，体内的 `z_call` 又把它推给下一层。

**危害**：台账是唯一记录处。理由过期后，下一个人若按 U39 去"恢复 `zGetTaskInfo`"，就会把 D66 那个自指环
原样复活（那次的症状是声明分析里再进声明分析）。而"结论对、理由错"的记录比"结论错"更难发现——
它每次被引用都看起来已验证。

**处置候选**：U39 处追加日期行指向本单元（不改旧记录），并在 `zRecordUserRetTy` 的 doc 里补一句
"登记只取身份，发布靠站点"（若那句已足够清楚则不动）。不涉及行为。

## D93 D36 的处置段自相矛盾：尾行说"选项 (a) 仍待裁"，而 (a) 早已落地且代码为证 · 记录准确性 · 低危

**症状**：D36 同节里两条 2026-10-19 的日期行互相否定——先写"处置（数据模型批次）：选 (a)"，后写
"部分处置（Batch A）……选项 (a)（只存用户前缀）**仍待裁**"。按"读最后一条处置行"的口径（盘点脚本
正是这么判的），这条发现看起来还开着。

**实测**（现状代码，不是回忆）：`z_lower.zig:1885-1890` 的 `appendSlice` 只取
`[0 .. param_types.len - z_hidden_param_count]`；`ZSite` 的 doc 写"both lists carry the user prefix …
argument i pairs with `ptypes[i]` by construction"。⇒ (a) 已落地，"仍待裁"是假的。

**机理**：两条同日写，(a) 的落地行先追加、(b) 的 doc 半后追加，后者顺手把"(a) 仍待裁"当现状复述了
一遍；之后没人回头改前一条。与 D92 同根：**记录里的状态词不会自己过期，代码会往前走**。

**危害**：盘点和交接都读"最后一条处置行"。把已关闭的条目当开放，下一步就是去"实现"一个已经存在的
选项——或者（更糟）为了让它"自洽"而改掉一个正确的实现。

**处置**（2026-10-22）：D36 尾部加订正行（指向代码位置与本条），本条只做记录订正，无代码改动。

## D94 处置表的覆盖不全：20 条第一轮发现只有批次名，8 条第二轮发现连行都没有 · 记录结构 · 低危

**症状**（2026-10-22 全量盘点，机检）：`D1`–`D92` 共 92 条，**全部有处置叙述**；但"处置 ↔ 落地提交"
表里只出现 64 个 D 号，**28 条没有行**：

- 20 条第一轮：D1、D2、D3、D5、D6、D7、D10、D11、D12、D16、D20、D21、D22、D23、D27、D30、D31、D32、
  D34、D39。它们的处置行只写批次（`Batch A`/`Batch B`/`数据模型批次`/`审计/诊断批次`/`U20 单元记录`），
  而"批次 → 提交"的映射全仓没有任何地方记录：`git log --grep=Batch` 只命中两笔 2026-08 的旧提交，
  `Batch A` 根本不是提交信息的一部分。
- 8 条第二轮：D44（两半）、D45、D46、D49–D53。正文有日期处置，只是没补行；提交号都已取到，本笔补表。

**为什么重要**：表是"发现 → 提交"的唯一索引。缺行时，验证"这条真修了"只能重新考古，而批次名在 git
里**不可检索**——等于"证据存在但找不到"。（对照：D60 的行曾漏，`0b57e199` 补过；同一类缺口又长回来了。）

**处置**（2026-10-22）：8 条第二轮的已补（`e06f068c`/`96ea217e`/`02afcb6e`/`3f29899b`/`fa65779d`）。
20 条第一轮留作待办，两条候选：
(a) 逐条 `git log -S` 考古后补行（准确，约 20 次搜索）；
(b) 补一张“批次 → 提交”小表（省事，但要先确认每个批次确实落在一笔提交里——`Batch B` 混了重命名与
语句移动，恐怕不是一笔）。

**2026-10-23 处置（选 (a)，连 (b) 一并做了）**：二十条逐条考古，结果比预期干净——**每条批次恰好落在一笔提交**
（`Batch A`=`12bdd494`、`Batch B`=`66008c48`、`数据模型批次`=`5dc240d2`、`审计/诊断批次`=`59b3cfa4`），
所以候选 (b) 担心的"混了重命名与语句移动"实际都在同一笔里。因此两项都做了：批次→提交表（批次名从此可查）
与逐条证据表（每条一个 `-S` 串或 hunk 描述）都写在后面“2026-10-23 补表”里。
二十条全部一次命中，说明当初的修复各自归一笔，缺的只是映射——**病理不在“20 次修复散落”，而在“映射从未落盘”**。

## D95 operand audit 跳过**全部** z tag，而它的 docstring 说 z 打印臂的漂移正是它能抓的东西 · 门禁盲点 · 中危

**症状**：`z_lower.zig` 的 `auditSkips` 是 `tagIn(&zpass_tags, tag) or tagIn(&audit_skip_tags, tag) or
containerTag(tag)`，而 `zpass_tags` 就是十个 z tag 全体。于是审计**从不对 z tag 调用打印器**。

**实测**（不是推论）：跑过审计门后统计它自己的渲染日志——

```
grep -rhoE 'rendering [0-9]+/[0-9]+ tag=z_[a-zA-Z_]+' work/log/gate-operand-audit | wc -l   # => 0
```

同批日志里上游 tag 有 857 条（`dbg_stmt` 94、`struct_field_ptr` 87……），z tag **一条也没有**。

**与记录矛盾的地方**：`check-operand-audit.py` 的 blind spots 写着"what they can still catch is the walk and
the printer drifting apart"，并把"the z-tag arms are the ones this fork wrote"当成最宽缺口——但那是在说
"两表同源所以不独立"；实际是**零覆盖**，连漂移也抓不到。`auditSkips` 自己的注释只解释了容器族与
`br`/`repeat`（"渲染体目标为裸 `%N`"），**未提 z tag**——跳过理由是事后看不出来的。

**为什么可能本就该跳**：`z_label`/`z_br` 打印的是 `id=N`（不是 `%N`），`z_condbr` 才是值引用；如果审计的
`RefReader` 不认 z 载荷，硬开会把"打印器读了、走查没报"刷成一片失败。但这恰好给出两条出路：要么把
`z_call`/`z_yield`/`z_spawn`/`z_resume`/`z_cancel`/`z_task` 六个**值操作数** tag 开回来（三个标签类继续跳），
要么把"z tag 不在本审计范围"像 `br`/`repeat` 那样写进 blind spots——别让 docstring 承诺它做不到的事。

**危害**：这是全仓唯一一处"打印器 vs 走查"的差分检查。十个 z 打印臂全由本 fork 写，其中 `z_spawn`
要打 5 个 Ref 槽加变长 `init_args`——错位不崩，只会让 dump 误导排查，而今天没有任何自动手段能发现。

**处置候选**：(a) 把跳过集窄到 `{z_label, z_br}`（`z_condbr` 是值引用，可审），跑一次门看是否真有分歧；
有分歧就是实打实的 walk/printer 漂移。(b) 只改文档（blind spots 加一条"z tag 全跳"）。
(a) 才是能出读数的那个，代价是重建两次（仪器纪律）。

## D96 `--help` 仍在说"`-fno-llvm` 阻止用 LLVM"，实际该旗标被静默丢掉 · 文档与 CLI · 低危

**症状**：`src/main.zig:462` 的帮助文本是 ` -fno-llvm  Prevent using LLVM as the codegen backend`，
而 1476 行的处理已经改成"忽略"（注释写 "z-pass backend slimming: `-fno-llvm` is silently ignored"）。
`-fno-lld` 同形。

**为什么算问题**：这不是"未钉"而是"文案与行为相反"。用户读 `--help` 得到的行为承诺，编译器不履行也不
提示；与 D84（过滤零命中退 0）同一族：**静默的不一致会把"绿"变成假象**。

**两种低成本纠法**：把帮助文本改成 "ignored: this build always uses LLVM" 并在解析处打一行 stderr 提示；
或者直接报错（更响亮，但会打断带该旗标的脚本）。两者都能钉：一条 golden 断言 stderr 出现该提示
（引擎本来就存编译日志，读一行就够）。

**处置候选**：(a) 改文案 ＋ stderr 提示 ＋ 一条 golden；(b) 只改文案。这是"有意不钉"清单里唯一一条
**可以顺手钉住**的。

**2026-10-22 改判（用户裁定"设计如此"）：本条的判词收回。** 三条事实：

1. 本仓没有任何脚本传这两个旗标（`grep -rn -- "-fno-llvm" work/*.sh tests*` ⇒ **0**）。它们是给上游
   工具链/第三方构建用的兼容入口，作用就是"被接受而不报错"。
2. 本 fork 没有非 LLVM 路径可回落（`Config.resolve` 强制 LLVM/LLD），旗标**没有可兑现的语义**：
   要么无声接受，要么报错。报错会打断带该旗标的构建脚本，正是 port-friendly 要避免的。
3. `--help` 的措辞是上游原文；本仓的价值取向是与上游逐行对读，改它只制造 diff 噪音。

因此：**行为（静默忽略）正确，不动**。真正缺的不是修复，而是把这条决策写进"有意不钉"清单并写下
理由，免得下一次有人把它当漏钉而加一条报错。残留风险只指向外部：若某个 CI 矩阵以 `-fno-llvm` 期望
跑"非 LLVM 后端"，它会静默拿到 LLVM——那不是本仓能修正的误读。

### D95 处置（2026-10-23，`615580de`）

**做了实验，而不是只改文档**：跳过集改为 `{br, repeat, z_label, z_br}` ＋ 容器族，`zpass_tags` 整个
删掉（它只服务于这条跳过决定，留着就是"z 一律不看"的证据）。重建后跑审计门，读数：

| 指标 | 修前 | 修后 |
| --- | --- | --- |
| 审计里 `tag=z_*` 的渲染条数 | **0** | **38**（`z_condbr=21`、`z_yield=12`、`z_call=5`） |
| 分歧（printer 说读 `%N`、走查答没有） | —（无 z 渲染，不可能有） | **0**（上游 857 条照旧 0） |
| 覆盖面 | 902 指令 | 902 指令（同六个 pin） |

**实验揭出的第二层事实（比原先的候选更重要）**：审计跑在 `emitBody` 末尾，此时**会展开的伪指令已经
不在 AIR 里**（`z_call`/`z_spawn`/`z_resume`/`z_cancel` 已被替换），所以"把六个值操作数 tag 开回来"这个
候选本身是空的——真正能审的只有**残留类**：`z_condbr`（21 条，它的条件是真值引用，走查必须报）、
`z_yield`（只打 `@void_value`）、标签类（只打 `id=N`）。因此这次修法的真实收益是 `z_condbr` 这条
fork 自写打印臂的 21 次差分，而不是 D95 原先设想的"覆盖全部十个 z 打印臂"。

**不再承诺做不到的事**：`auditSkips` 上方的注释改成实述（哪些 tag 为什么跳、审计点在哪、
`z_spawn` 那类载荷由 walk 锁步门钉）；`check-operand-audit.py` 的 blind spots 同步改写，并把原有的
"最宽缺口"散文换成读者的位置。

**新门限（有牙）**：门现在统计 `tag=z_*` 渲染数，`z_condbr` 一条都没有就 FAIL（消息点名该 tag）。
合成转录验证：把旧形状（只渲染 `z_label`）喂给门的解析函数 ⇒ 报
`the audit rendered none of z_condbr`；喂 `{z_label: 5, z_condbr: 21}` ⇒ 无问题。
这条限值得存在，因为"跳过集回到全部 z tag"在计数器上与"干净审计"完全同形。

**四条腿**（重建后全量）：正例 557/557、拒降 70/70 ＋ 20 闸 `rc=0`、单元 69/69、探针 8/8；
指纹 `da8d287d…`。

## 对"有意不钉 / allowlist / 独立性边界"清单的评估（2026-10-22，本机）

**为什么单列一节**：这十项不是缺陷，是**决策**。决策要么有读数、要么没有；没有读数的决策会被下一次
"顺手改"推翻而无人察觉。本节把每项的判词与成本写下来，供压缩上下文后复盘。

**评估口径**：① 会被什么改坏？② 坏了怎么发现？③ 钉住的成本是多少？

| # | 项 | 决策理由 | 真实风险 | 判词 |
|---|---|---|---|---|
| 1 | `main.zig` 的 `-fno-llvm`/`-fno-lld` 静默忽略 | "CLI 语义无 golden" | `--help` 仍在承诺"阻止使用 LLVM"（`main.zig:462`） | 设计如此（2026-10-22 改判，见 D96 尾部） |
| 2 | `dev.zig` 的 `llvm_only` 矩阵 | "错一项就 panic" | 收尾是 `else => Env.full.supports(feature)`（`dev.zig:95`），**失败方向是 open**：上游新增的 backend feature 默认"开" | 合理但可加固 → **D97** |
| 3 | `Config.zig` 强制 LLVM/LLD | 每次构建即证 | 注释里"无 LLVM 支持的目标仍优雅报错"造不出触发器（所有目标都有 LLVM 支持） | 注释过度承诺 |
| 4 | `zig_llvm.cpp` 的 `assertions_on = true` | 替代退役的 liveness 门 | **零读数**：它是 ReleaseFast 下唯一的 IR 验证（`zig_llvm.cpp:79`，用在 317/358 的输入/输出 `VerifierPass`），被 `#ifndef NDEBUG` 包回去无人知晓 | 合理但必须补读数 |
| 5 | `PerThread.zig` 的 `std.debug.panic`（`PerThread.zig:2850`） | 守静默错编译，今天造不出触发器 | 响亮、不会错编译；但 Q1 裁定的分桶是"编译器自身不变量 → `ice`" | 合理（2026-10-22 收回 D98：`ice` 私有且前缀指名 z_lower） |
| 6 | `AstRlAnnotate.zig` 的 6 个 z 分支 | 不在编译路径（`lib/std/zig.zig:921` 只有 `_ = AstRlAnnotate;`） | switch 穷尽性会在上游启用时给编译错误 | 合理，零行动 |
| 7 | 四个被裁后端 ＋ `codegen/c.zig` 的 `unreachable` | `dev.env == .llvm_only` ⇒ 编不进来 | 风险全部由 #2 的矩阵承担 | 合理（依赖 #2） |

**为什么 #3 只当观察**：这句话今天不可证伪也不可证真——本构建的 LLVM 支持所有目标，那个分支的
入参不存在。硬要钉就得造一个"无 LLVM 支持的目标"，那是向 LLVM 构建要事实而不是向本仓要。处置：
把注释从"仍有优雅回落"降为"未实测"（一行），或者干脆删掉这半句。

**为什么 #4 值得一条门**：`assertions_on` 不只是 LLVM 的调试开关，它是**替代 liveness 门的那道门**
（spec §5.4 的退役记录）。它的失败形状是"ReleaseFast 下验证器静默消失"，而本仓所有测试都在 Debug
下跑 ⇒ 没有任何读数能看出它还在。可钉的形态：读 `zig_llvm.cpp`，断言 `static const bool assertions_on = true;`
存在且不在 `#if`/`#ifndef` 之下（10 行，与 `check-zon-z-keywords.sh` 同类的源码形状门）。

**为什么 #2 的 open 失败方向值得改**：`llvm_only` 的形状是"`full` 减去后端/链接器族"，所以 `else`
必须放过非后端特性——但这意味着**上游新增 `.amdgpu_backend` 之类会默认通过**。两条出路：按族
deny-by-default（需特性分类），或加 comptime 断言把 `Feature` 枚举里所有 `*_backend`/`*_linker` 族成员
逐个列出（枚举可反射，约 20 行）。另建议一条单测钉**意图**（7 个后端 false、LLVM true、4 个链接器 false）
而不是钉整张表。

### allowlist 六条的评估（→ D99）

策略是对的：文件头写明"只有证明无源形状可达、或另有钉子覆盖同一用户可见情形，才准进表；只是
'还没写'的缺口不许进表"——这比多数项目的 allowlist 严。

弱点：六条里五条的理由是**散文断言**（"AstGen rejects a z_call operand that is not a call first"、
"`z_call callee must be a z_fn` fires first"），没有点出**是哪条拒降例**在保证这件事。若那条前置拒降
被删或被放宽，allowlist 读数仍是 `allowlisted=6`——洞会悄悄开。

### D88 第四参（判词：**正确，维持**）

容易误读的一点：**规则本身有钉**——`rej-spawn-ctx-init-required.zig` 钉的是"`ZTaskContext` 没有
`init` 就不收第四参"，文案是 z 自己的。未钉的只是 **arity 变体**（`init` 零参、`@spawn` 给两元组），
它落到上游 coercion 的句子 `expected at most 0 tuple fields; found 2`。
钉它的代价：上游一改措辞我们的语料就红，而且红的是**别人的句子**。要钉行为而不钉文案，就得给标注门
加"任意错误"能力，那会撕开"每条注解必须是具体文案"这条纪律。代价大于收益。

### 系统性结论

三种钉子（门 / 语料 / 结构）的分布合理，但**"结构"这一档目前全是散文断言**："这些后端编不进来"、
"这个文件没人调用"、"这个常量恒为真"、"这个旗标被忽略"。它们都是**十个字符就能读出来的源码形状**，
而读它们的成本远低于一次考古。所以：**结构断言应当写成结构检查，否则它只是"某人某天读过一遍"。**
可落地的四条：#4 的 `assertions_on`、#6 的 `_ = AstRlAnnotate`、#2 的矩阵意图、#1 的旗标处理。

### 处置优先级（按"能否出读数"排）

1. **D95 实验**：把跳过集窄到 `{z_label, z_br}`，重建后跑审计门——要么发现 z 打印器与走查真分歧
   （真 bug），要么把六个值操作数 tag 的覆盖钉住。成本：两次重建。
2. **D96**：文案 ＋ stderr 提示 ＋ 一条 golden。成本：10 行 ＋ 1 案例。
3. **#4 源码门**：`assertions_on` 恒真且不被条件包裹。成本：10 行。
4. **D98**：`panic → ice`——注意 `Zcu/PerThread.zig` 里**没有** `ice` 助手（`z_lower.zig` 才有），
   所以不是一行：要么在 `Zcu` 加一个同口径的，要么把 `ice` 提成共用。
5. **D97 意图单测**：7 后端 false / LLVM true / 4 链接器 false。成本：20 行。
6. **D99**：allowlist 每条引一个 `rej-*`，门顺手断言文件存在。成本：6 行 ＋ 10 行门。

**2026-10-22 订正（用户裁定）**：上表第 2 项（D96）与第 4 项（D98）**撤回**，理由见两节尾部的改判段。
剩下待做：① D95 实验；② `assertions_on` 源码门；③ D97 意图单测；④ D99 引拒降例。

**2026-10-23 进展：① D95 已做完并落地（`615580de`）、③ D97 已落地（`bffc33c9`）、② `assertions_on`
源码门已落地（`22ae2f4c`）。** 三条的读数写进各自的处置节：D95 跳过集窄到标签类后 z 渲染 0→38、分歧 0
（并揭出审计点在展开之后）；D97 改用 comptime 断言而不是单测，把“上游新增后端默认开”从 open 变 closed；
`assertions_on` 现在有门（恒真 ＋ 不在任何 `#if` 内 ＋ 两个 `VerifierPass()` 各自被它门住）。
剩下 ④ D99 引拒降例，以及 D94 的 20 条第一轮表行。

**2026-10-23 收官：④ D99 已落地（`adb87eaf`），D100 随之出生并处置（`5e035077`），D94 的 20 条已补表（见台账
“2026-10-23 补表”）。** D1–D100 至此每一条都有落地行或裁定行，本轮台账不再有待办。

## D97 `llvm_only` 矩阵的 `else` 分支让上游新增的后端特性默认开启 · 车门形状 · 低危

**症状**：`src/dev.zig:95` 的 `else => Env.full.supports(feature)`。矩阵显式列了 15 项
（`.llvm_backend` true；10 个后端 false；`.lld`/`.macho` true；8 个链结器 false），其余落到 `full`。

**机理**：`llvm_only` 的语义是"`full` 减去后端/链结器族"，所以 `else` 必须放过非后端特性。但它
同时也是**上游新增后端特性的默认值**：假设上游加 `.amdgpu_backend` 并把 `full` 里它的值设为 true，
本仓的 `llvm_only` 就自动"支持"了一个已被剪掉的后端，`dev.check` 不再 panic。

**影响面**：失败方向是 open，但"支持"一个不存在的后端多数会以链结错误或 `unreachable` 收场——不是
静默错编译。真正的问题是**语义承诺与实际行为反向**：注释说"Only the LLVM backend survives"，代码
却对未知后端默认放行。

**处置候选**：(a) comptime 断言：反射 `Feature` 枚举，凡名字以 `_backend`/`_linker` 结尾的成员，都
必须在显式名单里（约 20 行）；(b) 单测钉意图（弱一些，但能抓住“把某个后端改回 true”）。

### D97 处置（2026-10-23，`bffc33c9`）

选了 (a)，而且做得比候选更强：不是“在名单里”，而是**答错就编不过**。`dev.zig` 里加一个 comptime 块，
用 `std.meta.fields(Feature)` 逐个反射：名字以 `_backend` 结尾的成员，`Env.supports(.llvm_only, f)`
必须**恰好**在 `f == .llvm_backend` 时为 true；`_linker` 同理（只放 `.lld_linker`/`.macho_linker`）。
其余特性不受影响——它们本来就应当落到 `full`（命令族一律保留），fallthrough 的**本意**没变，
变的是两个被剪族族的默认方向：从 open 改成 closed。

**为什么不用单测（候选 (b)）**：单测只能钉住“当前这 11 个后端/10 个链结器的答案”，而上游明天加一个
`.amdgpu_backend` 时单测仍然全绿——它只能钉回归，不能钉**新成员**。comptime 断言在每一次构建都跑，
所以带来新特性的人在拉代码的那一刻就被要求分类；这也正是把“结构断言写成结构检查”那条结论的重心。

**负控（对 `dev.zig` 的副本，用真实文本编译）**：

| 变异 | 结果 |
| --- | --- |
| 原样副本 | 编译通过（断言成立） |
| 新增未分类的 `amdgpu_backend` | `error: z-pass backend slimming: classify this *_backend feature in Env.supports` |
| 把 `.x86_backend` 从 false 表改成 `=> true` | 同上（backend） |
| 把 `.elf_linker` 改成 `=> true` | `… classify this *_linker feature …` |

副本取自真实文件（只把 `build_options` 导入换成 `pub const env: Env = .full;`，因为那是模块依赖），
所以测到的是同一段代码文本，不是重写的影子实现。四条腿在重建后全量重测（正例 557、拒降 70 ＋ 21 闸、
单元 69、探针 8），指纹 `9bf8ad53…`。

## D98 `Zcu/PerThread.zig` 的内部不变量用 `std.debug.panic`，与 Q1 的 `ice` 分桶不一致 · 错误身份 · 低危

**症状**：`src/Zcu/PerThread.zig:2850`：`std.debug.panic("z-pass: user return type of z_fn not registered
(func {})", .{func_index})`。它守的是"body 期 return/try 按错类型检查"这条静默错编译路。

**与裁定的冲突**：Q1（`docs/zpass-policy.md` 的 "In-process failures: which identity a failure gets"）
的分桶是：**编译器自身不变量 → `ice`**（用户无从触达，优雅拒降会把排查方向引到用户程序）；用户可修
→ decline；gate 保证的不可能 → `gateFail`。`z_body_ret_ty` miss 属于第一桶。

**为什么今天不是一行**：`ice` 定义在 `z_lower.zig`，`Zcu/PerThread.zig` 里没有同口径助手（grep 无
`fn ice`），所以要么在 `Zcu` 加一个（消息前缀、是否带源码位置需要对齐），要么把 `ice` 提成共用。
这大概是当初直接用 `std.debug.panic` 的原因，但没有写下来。

**危害**：两份"不可能"的报告形状不同——一个带 `z-pass ICE` 前缀与上下文，一个是裸 panic 串。
排查时按前缀 grep 会漏掉这一处；规范上的分桶也因此不是全量成立。

**处置候选**：(a) `Zcu` 加 `ice`（与 `z_lower` 同格式），本处改用；(b) 保持 `panic` 但在注释里写明
"Q1 第一桶，因无助手而先用 panic"——两者都可，但必须选一个，不能什么都不写。

**2026-10-22 收回（用户裁定）——这条不是发现，是误用。** 三条事实：

1. `ice` 在 `z_lower.zig:532` 是 **private** 函数，消息前缀就是 `"z_lower ICE: "`。从
   `Zcu/PerThread.zig` 调用既编不过，就算提成 pub 也会让前缀**指名错模块**。
2. 上游**没有** ICE 助手：全树 `internal compiler error` 零命中，`ice` 仅 z_lower 一处；上游对
   "不可能"的既有写法就是 `@panic`/`std.debug.panic` 加一句模块自己的话（`std.builtin is corrupt`、
   `zig installation bug: …`）。
3. Q1 的分桶定的是**身份**（按"谁能修" → 响亮 panic，而非优雅拒降）；`PerThread` 这条正是这个身份，
   机制上用它所在模块的惯用法不是偏离。

唯一保留的观察：`z-pass:` 前缀在全仓只出现这一次。若将来出现第二处 z hunk 崩溃，再决定要不要一个
跨模块的共用前缀；为一个站点加 helper 不值得。

## D99 guard allowlist 的六条理由都是散文，没有一条引到具体的拒降例 · 记录结构 · 低危

**症状**：`work/tools/guard-coverage-allowlist.txt` 六条，理由是 "Sema AIR-shape backstop: AstGen rejects a
`z_call` operand that is not a call first"、"same backstop, on the `@spawn` side"、"`zCalleeUserRetTy`
fallback chain; … `z_call callee must be a z_fn` / `@spawn target must be a z_fn` fire first" 之类。
**没有一条写出"由哪个 `tests-reject/` 用例保证它不可达"**。

**机理**：allowlist 的门槛是"证明无源形状可达"，但"证明"以散文形式存在、不可检。那条前置拒降若被
删或放宽，被 allowlisted 的守卫就会变成唯一报错点，而读数仍是 `guards=45 covered=39 gaps=0
allowlisted=6`——看不出任何变化。

**处置候选**：每条理由里写 `rej-*` 文件名（例：`rej-zcall-operand-not-call.zig`、`rej-call-auto-zfn.zig`），
并让 `check-guard-coverage.sh` 顺手断言这些文件存在且仍带对应 `// error:`。成本：6 行文档 ＋ 约 10 行门。
这样"不可达"从一句话变成一条可检的引用。

### D99 处置（2026-10-23，`adb87eaf`）

按候选做了，并多给一个出口：`failed to synthesize @Task() type` 那一条**没有任何用例能钉**（它只在
`std.ztask.Task` 不再折成类型时触发），所以 pin 有两种形式：

- `pin: tests-reject/<file>.zig` —— 门断言文件存在**且仍带 `// error:` 注解**；
- `pin: source:<path> has("<literal>")` —— 门断言那个字面仍在文件里（本条用在 `pub fn Task(` 上）。

无 pin 的条目直接 FAIL。实读数：**六条条目共 10 个 pin**（五条引用两个 z_fn callee 用例
`rej-zcall-plain-callee.zig` / `rej-spawn-not-zfn.zig`，它们在两个调用原语上各自确保"callee 已是 z_fn"，
所以 `zUserRetTyOfCallee` 的三个分支与"inner call 是指令"两个守卫都不可达）。
摘要行因此多一列：`guards=45 covered=39 gaps=0 allowlisted=6 pins=10`。

**有牙证明**（`--allowlist` 参数就是为这件事加的，否则这道门的失败面看不见）：剥光 pin、pin 指向不存在的
用例、source 字面被改、source 文件被移——四种变异各报一条点名条目与引用的 FAIL；原文件 `pins=10` 绿。

**一个未能覆盖的分支**："用例存在但没有 `// error:` 注解"今天无法触发（70 个用例全带注解）；代码保留，
因为它抓的正是"某个用例悄悄丢掉注解"这个腐化形状。

## D100 guard 词汇表漏了 `std.ztask` 一族：四条守卫在门外，其中一条就在 `@Task()` 链上 · 门禁覆盖 · 低危

**发现经过**：做 D99 的 pin 时统计 `zUserRetTyOfCallee` 与 `zGetTaskTy` 的守卫，发现
`std.ztask not found`、`std.ztask.ActorRet not found`、`std.ztask.ActorRet must be an enum declaring
(yielded, done)`、`std.ztask.ActorRet variants must be (yielded, done) in that order: …` 四条全在
`check-guard-coverage.sh` 的清单之外——词汇表只认 `z_fn`/`z_call`/`@…`/`ZTaskContext`，而这四条的名字是
`std.ztask`。它们与 D77 的 `@Task` 同一族：**词汇表按"消息里出现哪个 z 表面"筛选，而新写的一族守卫用了
另一个名词**。

**为什么这四条今天不可钉**：它们只在用户把 `--zig-lib-dir` 指向另一个 `std`（或本仓 `ztask.zig` 被改）时
触发，而拒降矩阵恒用随仓发的 `lib/std`。所以真正的钉子是**源事实**（D99 刚给 pin 加了这种形式），
而不是用例。

**候选**：(a) 词汇表加 `std\.ztask`，四条进清单并用 `pin: source:…` 形式allowlist（`guards` 45→49、
`allowlisted` 6→10）；(b) 只把这一条记在这里，等换 `std` 的负控（`--zig-lib-dir` 指向缺 `ztask` 的 lib）
真能造出来再一起做。判词：**(a) 成本 2 行词汇 ＋ 4 行 allowlist，但会改变保护面**，先记账等裁定。

### D100 处置（2026-10-23，`5e035077`，用户裁定 (a)）

做了 (a)，而实测出的数量比候选多：加 `std[.]ztask` 进词汇后清单从 **45 升到 51**，不是 45→49——除
候选里那四条，同一链上还有 `std.ztask.Task not found`（`@Task()` 的头部类型 decl）与
`std.ztask.spawn_alloc not found`（spawn 前导调用的分配器助手）。两条都在 `lib/std/ztask.zig` 里
declared，所以同模式处理。

**这六条都不可从用例面钉**：它们只在随仓发的 `lib/std/ztask.zig` 不再声明它所声明的时候触发，而拒降矩阵
恒用本树 `std`。于是分两类钉：

- 五条（模块/头部/枚举/助手查找）用 `pin: source:…has(…)`：`pub fn Task(`、`pub const ActorRet = enum {`、
  `pub fn spawn_alloc(`；
- 顺序那一条（`variants must be (yielded, done) in that order`）**改用真正可观测处钉**：新增正例
  `tests/actor-ret-encoding.zig`，断言 `@intFromEnum(ActorRet.yielded) == 0` 与 `done == 1`。它是这个
  ABI 事实的正面陈述，也是那条守卫成为"backstop"而不是"唯一报错点"的理由：重排枚举先在这个用例里红，
  带着原因。

因此 pin 新增第三种形式 `pin: tests/<file>.zig`（门验存在且仍带断言），带牙证明：把这条 pin 改指向不存在的
用例 ⇒ `allowlist pin: FAIL -- tests/actor-ret-gone.zig does not exist`。

**读数**：`guards=51 covered=39 gaps=0 allowlisted=12 pins=16`（原 45/39/0/6/10）；正例 +1 例（新用例单跑
PASS），拒降 70/70 ＋ 21 闸。无源码改动，指纹不变（`9bf8ad53…`）。

**一个未覆盖分支**："用例存在但没有断言"（`@panic|expect` 检测）今天是自明的：新用例一删体就会红，所以不再
造额外变异证明。

## D106 新抽出区域的坏味道审查：长参数表、命名歧义、住在别处的索引 · 结构 · 中危

**背景**：`emitPlan` 拆分（`9fdbe239`…`47fb6e77`）之后对新代码做了一轮审查，逐条列出坏味道并分三批
处置。审查范围是**本轮新写的**区域（`PlanTables`/`planTables`、`Layout.init`、`rewriteFunctionStorage`、
`CrossSuspend`、`Params`/`splitParams`/`rewriteTaskPseudo`、`reportFrameBytes`），不是全档重审。

**B 批（`6839758e`）——同一个上下文被拆成两半**：

- `rewriteFunctionStorage` 是 **11 个位置参数**的自由函数，`CrossSuspend` 是 **13 个字段**的结构体，两者
  描述的是同一段"发射体序言期材料"；`emitPlan` 先填 11 个参数、再填 13 个字段名。合并为 `BodyPrologue`
  （不叫 `Prologue`：`PrologueSlots`/`assertPrologueSeeded` 已占用驱动侧任务序言），重写变方法，11 参
  列表消失。
- 三段重定向循环（参数/局部/`ret_ptr`）各写一遍同样的 20 行 ⇒ `redirectUses`；`emitSpills` 与
  `placeReads` 各写一遍同样的"造 load → 登记 → walk → relink" ⇒ `loadRedirect`。
- `placeReads` 的 `users` 参数在 3/3 调用点都是 `&spill.users`（噪声）；`decline_step` 字符串唯一用途是
  一行日志（把日志文案当 API）⇒ 参数去掉，各形状在自己的方法里写自己的 step。
- `no_direct` 读不出语义 ⇒ `payloadStatePointer` 方法。
- 命名：`Params`(4 义)/`splitParams`/`user` ⇒ `BodyParams`/`splitBodyParams`/`user_args`；
  `rewriteTaskPseudo` ⇒ `lowerTaskPseudo`（`lower` 改 tag，`rewrite` 换操作数）；`use_loads`/`def_store`
  ⇒ `loads_by_user`/`store_by_def` + `LoadsByUser`/`StoreByDef` 别名（同类型原先 3 处拼法不一）。
- 注释里的 "eight-argument call" 与事实（10 参）不符 ⇒ 改为陈述规则，不写会腐烂的数字。

**C1（`d576f75e`）——`Emitter` 手抄 `PlanTables`**：34 个字段里 13 个是 `PlanTables`/`Layout` 的只读转发，
`emitPlan` 为此维持 9 个"声明一次、用一次"的指针别名。改为 `tables: *const PlanTables` +
`layout: *const Layout`，34 → 23 字段，别名与 13 行字面量消失。

**C2（`2c7ba4f4`）——索引住错地方**：`SpillPlan.users` 不是溢出数据：`planWalk` 的 slot 需求扫描为
**不溢出**的值读它，三种交付读改写也读它；只有最初的写入者（溢出分析）是溢出的。移到
`OrderWalk.users`（它正是按发射序建立的），`spillAnalyze` 随之取 `*OrderWalk`（它是填索引的人，
`*const` 只能撒谎）。

**读数**：`emitPlan` **1,134 → 362 行**；`BodyPrologue` 方法 12–41 行，最长 `rewriteStorage` 41；
全档最长的位置参数表从 11 降到 `planBegin` 的 10（下一批的目标）。四条腿：tests **558/558**、
reject **70/70 ＋ 23 闸**（`audit done: 0 findings (67 impure scopes)`）、unit **69/69**、
probe `perf-` **8/8**；指纹 `d37a6049…`。

**记录未修**：`reportFrameBytes` 在 debug 日志关闭时仍算 size/offset（原代码内联时同样如此，非本轮
引入；加日志级别早退即可）；`emitSpills` 返回 `!bool` 而 `emitDispatchSlots` 返回 `!void`（前者可
decline，后者只有 OOM——不对称是对的，但 doc 未写明理由）。

## D107 `expandSpawnOne` 的唯一不变量只写在注释里 · 结构 · 中危

**症状**：`emitPlan` 切完之后全档最长函数是 `expandSpawnOne`（480 行）。它把「decode（只读，不许
append）」和「synthesis（append，读必须按索引重取）」拼在一起，两半之间只有一行注释。这条边界正是
`use_after_growth` 一族 bug（v6 案例：splice 读已释放内存、写出垃圾体）的唯一防线，而它没有任何
结构承载：新增一次 append 就能悄悄打破它，编译器、门、四条腿都不会响。

**机理**：解码半的产物是 20 多个局部 `const`，其中 3 个是持有堆分配的 `ArrayListUnmanaged`；合成半
跨行引用它们，于是「这是解码产物」和「这是合成局部」在文本上无法区分。三个 `defer deinit` 分散在
函数前 40 行内，任何一个提前 `return`（25 处拒绝）都可能漏释放 —— 只是当时每一处都在分配之前。

**处置（`906ece8b`）**：解码半成为 `SpawnSite.decode`，返回 `?SpawnSite`。
1. **拒绝路径零分配**：所有读取与校验先做完（25 处 `spawnSkipSite`），最后才做三次拷贝，
   `errdefer` 只覆盖那三次 OOM。于是「拒绝」不需要清理，也不可能漏清理。
2. **拷贝即字段**：三个列表成为结构体字段，`SpawnSite.deinit` 是唯一所有权声明，
   `expandSpawnOne` 只有一句 `defer site.deinit(gpa)`。
3. **合成半只读 `site.*`**：41 处裸标识符改为字段访问（脚本按「代码段内出现次数」断言后执行，
   注释里的同名文字单独改写为不带旧名的话）；合成半仍按索引重取，因为每次 `addExtra` 都可能导致
   `air_extra` 重新分配。

**处置（`96e6e5fa`）**：解码里唯一嵌套控制流是子帧类型查找 —— `blk` 里 `defer` 放锁、
`ensureFuncBodyUpToDate` 前后显式 unlock/lock，因为那次等待会重入编译并**带着已释放的锁返回**。正确性
写在 13 行注释里、注释粘在匿名 block 上，等于说「这块想要一个名字」。抽出
`resolveChildFrameType(pt, callee: InternPool.Index) !?Type`（表查找 + 互斥协议 + 等待），`decode`
138 行无嵌套。三种拒绝形状共用一行 `spawnSkipLog`：`spawnSkip`(bool) / `spawnSkipSite`(site) /
`spawnSkipType`(frame type)。`spawnSkipNull` 改名 `spawnSkipSite`（它回答站点，不回答「null」）。

**工具**：`rename-identifiers.py` 原先只认 `fn`/`const`/`var`（可带 `pub`），不认 `inline fn`，而这次
要改的函数正好是 `inline fn`。补上 `inline`/`noinline`/`extern`/`export` 前缀；四份夹具
`work/tmp/u66/{a-inline,b-nodecl,c-callsite,d-ok}.zig` 钉住「`inline` 声明被接受」「只有调用点的文件
仍被拒绝」两条。

**读数**：`expandSpawnOne` 480 → **306**，`SpawnSite.decode` 138，`resolveChildFrameType` 43；全档最长
函数变为 `emitBody` 463（未读、未动）。四条腿：tests **558/558**、reject **70/70 ＋ 23 闸**
（`audit done: 0 findings (67 impure scopes)`）、unit **69/69**、probe `perf-` **8/8**；
指纹 `6466f347…` → `7219b2a8…`。

**记录未修**：合成半里「任务头 + 帧参数 + 覆盖断言」仍是一段约 150 行的直线代码（从 `task_init_insts`
建起到 `assertPrologueSeeded` 结束）；它有单一职责，切它只是为了行长，属于「要不要」而不是「该不该」。

## D107 续：`emitBody` 的 switch 臂（`3fed209f`）

`emitBody` 的 `.switch_br, .loop_switch_br` 臂长 124 行，是整趟走查里唯一同时持有五份分配的地方
（case 体、每 case 的项数、项、每 case 的区间数、区间）。它还带着一条自己的协议：**先收集再发射**
—— 发射会 append `air_extra`，从而搬走 case 迭代器正在读的借用切片；这条规矩当时只写在臂首的
两行注释里，而臂是匿名的。

抽出 `emitSwitch(inst, join)` 后：`emitBody` **463 → 343**、`emitSwitch` 124。tag 的语义仍然只在一处
可见（臂变成一次调用 + 一个 terminator `return true`），所以没有把「一个 tag 的含义」拆散 —— 这
正是 `Walker.visit` 不做同样处理的原因（那边的臂是穷尽性的一部分，这里的臂只是子体递归）。

读数：四条腿全绿（tests 558/558、reject 70/70 ＋ 23 闸、unit 69/69、probe 8/8），指纹 `05cc22e1…`；
审计的 impure scope 67 → **68**（新方法 append body，与内联时同责 —— 计数变化本身是该变的读数）。

## D108 drive 合成的“线性流”契约只靠每条 `append` 的写法维持 · 结构 · 中危

**症状**：`emitDriveSequence`（拆分前 263 行）造约 35 条指令，其中一部分必须进 `synthesized`（owner body 的
线性流），另一部分**必须不进**（只活在 block／cond 臂体里：`guard_join_br`、`guard_unreach_idx`、
`guard_panic_call`，以及 `emitTerminalSequence` 造的一切）。判据只有一条隐含约定：造完之后有没有跟一句
`synthesized.append`。`emitTerminalSequence` 的 doc 把“臂体不进列表”的理由写清了，但那条规则在
`emitDriveSequence` 里没有结构痕迹。

**机理**：`synthesized` 的消费者有两个，失败模式不同——

- **resume 路**：`spliceAtLoc(loc, synthesized.items)` 插到 pseudo 之后。少一条 ⇒ 它不在 owner body；
  若它又被臂体引用，dominance／可达性会错，`verifyEmittedBody` 会报（响，但是一次误判排查）。
- **cancel 路**：`synthesized.items` 直接成为 gate 的 else 臂体（`gate_arm.appendSlice`）。**少一条就少
  一条执行**，而 AIR 仍然自洽 —— 这正是静默错编译的形状（新加一条合成指令、忘 append、编译器与
  四条腿全绿）。

**本批已做**（`3e079545`，读代码时顺手消的三处重复，均零行为变化）：

1. drive 不再自建 `z_actor_ret_ty` 的互斥读，改调 `actorRetTyOf`（同一把锁与同一道门只有
   一个家；decline 日志同时移出临界区；后续又收进 `driveActorRetTy`）；
2. 守卫与后续序列不再各造一条 `struct_field_ptr(state)`（一个驱动展开少一条指令、少一个同义名）；
3. 五处 `abiSizeSema` 的失败塑形收进 `abiSizeOrFail`（“尺寸失败不是形状不匹配，禁止降级为 decline”
   只有一个家）。

**剩余三项候选**（按收益／风险排序；(a) 已做见下段）：

- **(a) 把契约变成结构**：把合成按组抽成函数（守卫／帧指针推导／召回），每组自持“我的输出是线性流”
  或“我只造臂体”，于是“这条 append 该不该写”从逐条判断变成函数属性。
- **(b) `want_safety` 重写了 `Sema.wantSafety` 的模式判据**（同一张四模式表）。pass 拿不到 `Block`，
  重复在今天是必然的，但规则应只有一处：让 Sema 暴露按 `optimizeMode` 的判据（`block.want_safety`
  仍由 Sema 自己拼），pass 调它。风险低、改动小。
- **(c) 10 个前置 ref 要不要收进 `DriveRefs`**：`BaseRefs` 是扁平发射器的同款结构，驱动器“自取自己
  那份”是有意为之（注释写明成员集不同）。收进去省 8 行但多一个类型，**倾向不做**。

**状态（2026-10-23 续）**：三项重复消除（`3e079545`）之后，(a) 已落地（`f81a51f5`）：

- 合成拆成五个同族步骤 `driveActorRetTy`（门，只读且在任何 append 之前）／`emitDriveGuard`（返回
  state 指针，doc 写明哪些成员进列表、哪些只活在 block 体里）／`emitDriveResumeStore`／
  `emitDriveCalleeOperands`（返回 `RecallOperands`，两个指针不可能弄反）／`emitDriveRecall`；
- `emitDriveSequence` 从 263 行降到 **36 行编排**（门 + 四步 + 终止移交），最大的新单元 87 行，
  已不在 `fn-census --top 8` 里；
- **前置 ref 全部下沉**：每个 ref 实测只被单一组使用，所以各组自取，`DriveRefs` 这个候选**自然消失**；
- 陈述级验证：60 条发射语句顺序与实参逐一对应，只有 5 处是同值内联（`state_ptr_ref`／`resuming_tag`／
  `result_ptr_ref`／提升的 `optionalType`），即 AIR 零变化；
- 另把入口改名为 `emitDriveSequence`（`b02bc076`，原名 `driveActorInner` 无对应 outer，且新家族四个
  兄弟都以 `emitDrive` 开头），全仓活引用一次扫完。

遗留：**(b) 已落地（`4d8de9b1`）**：`Sema.wantSafetyByMode` 成为模式级判据的唯一家，`Block.wantSafety`
（加 scope 覆盖 ＋ comptime 短路）、`Block.wantSafeTypes`（只加 scope 覆盖）、pass 的守卫三处都改调它；
差异只剩在调用点：pass 没有 `Block`，所以 `@setRuntimeSafety(false)` 里的驱动仍会被守卫 —— 这句已写在调用处
而不是括号里。新单测钉四个模式的方向（unit **69 → 70**）。后端与 `c.zig` 仍各自持一份表（它们自己决定
codegen，不在本条范围）。(c) 作废。**同类候选**：`expandSpawnOne` 的合成前导仍是同一形状（
`state_ptr_ref`／`result_ptr_ref`／`opt_anyopaque_null_ref` 一整排前置 ref，然后一大段线性 append），
本轮的拆法可直接搬；但它是 303 行、且一半是首驱动（first-drive）分支，需要单独一轮读。

验证口径（2026-10-23，本机全量，两次）：(a) 后重建 `b7283187…`（`.zig-cache` 超限整体重编 6m30s）；
(b) 后重建 `45369f65…`（3m13s）。四条腿（(b) 后重跑）：tests **558/558**、reject **70/70 ＋ 闸 exit 0**、
unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）。两个读数变化都该变：

- 审计 impure scope 68 → **72**：新增四个 append 方法（`emitDriveGuard`／`emitDriveResumeStore`／
  `emitDriveCalleeOperands`／`emitDriveRecall`），与内联时同责；`driveActorRetTy` 不 append，故不计；(b)
  不再改变这个数。
- `z renderings` 与基线逐字相同（`z_call=5 z_condbr=21 z_yield=12`）：D95 地板仍拿得到真读数，
  说明两次改动都没把驱动打印臂漏出审计。

据此 D108 的 (a)(b) 收尾：契约已是结构（每步自持），规则已只有一个家。

## D109 计划层的共享状态没有名字：35 个位置参数，重建路把其中三份整段重抄 · 结构 · 中危

**症状**：`emitPlan` 的计划层是五个并列局部（`survey`／`plan`／`spawn_calls`／`order_walk`／`spill`），
六个步骤各按位置参数接走：`planBegin` 8 参、`planWalk` 7、`planTables` 7、`orderWalkFor` 5、
`lowerTries` 5、`planAudit` 3，合计 **35**。spawn 展开后的重建路在 `emitPlan` 体内把前三个的实参表
**逐字又抄一遍**（`planBegin` 8 参、`planWalk` 7 参、`orderWalkFor` 5 参），唯一差别是 `carried_tries`
从 `null` 变成 `&carried_tries`。

**机理**：三件事叠加。

1. **位置参数是隐式接口**。计划层加第六张表要动六个签名 ＋ 三个重建调用点；而实参几乎全是指针，读调用
   点只能靠数位置。
2. **`SpillPlan.slot_of` 的交接协议只靠“行序”维持**（9 行）：搬出 → `slot_of = .empty` → `spill.deinit`
   → …… → 搬回。安全性完全落在 `slot_of = .empty` 位于 `spill.deinit` **之前**这一条上：该行若被删或
   顺序被调换，`deinit` 会 free 掉刚搬出的 map，随后的搬回等于装进悬空指针，而 prologue 的 `emitSpills`
   在重建之后才读它（`spill.slot_of.get(def).?`）。只有“既有 spill、又有 spawn 展开”的 body 会走到这
   条路 —— 与 D108 同族：四腿未必覆盖，失败形状是静默错编译而不是测试变红。
3. **“哪些状态重建、哪些跨过去”没有名字**：survey／plan／order_walk／`spill.{defs,ty_of}` 重建，
   `spawn_calls`／`slot_of` 跨过去，`try_lowered` 由 caller 交出再收回 —— 五条事实散在 20 行里。

**处置（`61f2563a`）**：`PlanRun` 成为计划层的名字。

| 项 | 处置 |
|---|---|
| 字段 | `pt`／`sema`／`func_index`／`decline` ＋ `survey`／`plan`／`spawn_calls`／`order_walk`／`spill` |
| 构造 | `init` **原地**建：walk 借出同结构体字段，按值返回必然悬垂；`run.* = .{…}` 整体赋值 ⇒ 将来加字段是编译错误，不会被 `deinit` 读到 |
| 重建 | `reset()`：只重建 survey／plan／order_walk／`spill.{defs,ty_of}`；**`slot_of` 原地不动**（槽号属 frame，重新派生只决定“哪些定义需要槽”，签名检查证明集合不变），`spawn_calls` 不动 |
| walk | `orderWalk()` 取代 `orderWalkFor`（同一件事现在是“run 造自己的 walk”，指向自己的字段，故 `reset` 能重新指向） |
| 六步 | 统一 `fn xxx(run: *PlanRun, …)`：`planBegin(carried_tries)`／`planTables(result_ty)`／`lowerTries()`／`planWalk()`／`planAudit()` ⇒ **35 → 7**（其中 5 个是 `run`） |
| 交接协议 | 9 行搬出／搬回从 `emitPlan` 消失，改为 `run.reset()`；理由写在 `reset` 的 doc（“`SpillPlan.deinit` 会 free 它，所以丢掉整份计划的 reset 必须先把字段清空再搬回” —— 现在不必搬） |

**Δ0 的依据**：步骤体**逐字未动**，只多一段把 `run` 字段接成同名局部的 prelude（与每个函数本就有的
`const gpa = pt.zcu.gpa;` 同形）；仅三处取值改成 `run.func_index`／`run.allocator()`。所以这是签名级
改动，不是行为改动。`emitPlan` 362 → **326** 行。

**验证口径（2026-10-23，本机全量）**：重建指纹 `cb391d92…`；tests **558/558**、reject **70/70 ＋ 闸
exit 0**、unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）。两个不变量读数未动：
审计 impure scope **72**、`z renderings` 与基线逐字相同（`z_call=5 z_condbr=21 z_yield=12`）—— 一个
不发射任何新指令的重构必须如此。`expandSpawnOne` 仍是 303 行、`emitBody` 343 行，两者都在下一步候选里。

## D110 `expandSpawnOne` 把三个阶段与两个按索引后填堆在一个函数里 · 结构 · 中危

**症状**：303 行里其实已经有五个阶段（前导 ref 计算、任务头＋ctx＋帧＋结果槽的直线合成、前导覆盖
断言、两处按索引后填、首驱动分支与拼装），但没有任何一个有自己的名字。前导那三十多个 ref（
`usize_ty`…`actor_yielded_ref`）里，扣除定义之后**每条只被一个阶段使用**（实测 `uses=2` 即“定义＋唯一
一次使用”；只有 `usize_ty`／`u32_ty`／`anyopaque_ptr_*`／`bytes_ptr_ref`／`child_pc_ty` 几个到 3–4），
所以它们本身就是“一个函数干五件事”的症状。

**机理**：三类风险叠加。

1. **主导关系只靠阅读顺序**：帧指针必须在任务指针之后、结果槽必须在 state 指针之后，它们今天是
   同一条直线流里的先后行，删一行或换一段不会编译错，只会让 AIR 引用一个定义不支配它的值。
2. **前导与使用相距几十行**：`opt_anyopaque_null_ref` 在 40 行外只用于 void 结果的分支，
   `child_pc_zero` 只用于帧的 pc 存储——读到中段时无法判断哪些 ref 仍活。
3. **两处按索引后填与它们所填的调用相距不远，但偏移含义只在注释里**（`alloc_call_payload + 2/+3`、
   `arg_ref_count - 2/-1/0`）。本次读代码确认这两处的结构保证在 decode：`alloc` 那个 extra 块的
   `arg_count == 3` 被断言，`inner` 的尾三槽由 `z_hidden_param_count = 3`（`std.zig.AstGen.zig:95`，
   最后一个是 `?*anyopaque`）定义，所以**不是缺陷**，但读代码时必须自己走这一趟才能确认。

**处置（`931a1ccf`）**：按“谁造这些指令”拆成四个步骤，每个步骤自持它算的 ref 与 append：

| 步骤 | 产出 | 自持的 ref |
|---|---|---|
| `emitSpawnHead` | `SpawnHead{task, state_ptr}` | `*Task`／`*bool`／`*state`／entry 类型／两个 32 位 shape |
| `emitSpawnCtx` | `ctx_size: u64` | 自然指钁＋`z_ctx_validated` 身份断言 |
| `emitSpawnFrame` | `SpawnFrame{typed, erased}` | `[*]u8`／`*anyopaque`／`frame_start`／pc 类型与零值 |
| `emitSpawnResultOperand` | `Air.Inst.Ref` | `*R`／`*anyopaque`／`?*anyopaque` 与具型 null |

留在我编排里的是顺序敏感的四段（覆盖断言 → 后填 → 首驱动分支 → 拼装＋pseudo 改写），那里“阅读顺序
就是发射顺序”是它们唯一的契约。303 → **141** 行；四个新步骤最大者 88 行，都不进 `fn-census --top 8`。

**Δ0 的依据**：按三个 sink（`task_init_insts`／`state_branch_insts`／`new_body`）把新旧源码里的 append
语句抽出来逐条比对：**19／2／3 条，顺序与实参逐条相同**，两处 `addExtra` 的载荷也未变。唯一的语义
位置变动是 `z_actor_ret_ty == .none` 的 decline 从“第一次 append 之前”移到读它的分支里；这在观察上
等价，因为 `lowerBody` 持有的 `ZSnapshot` 会把整个 body 的合成退回（不 surviving 任何本次合成的指令）。

**验证口径（2026-10-23，本机全量）**：重建指纹 `2f961b26…`；tests **558/558**、reject **70/70 ＋ 闸
exit 0**、unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）。读数：审计 impure scope
**72 → 76**（四个新增的 append 步骤，各负其旧责）；`z renderings` 逐字不变。

## D111 容器子体的发射协议散在三个臂里 · 结构 · 低危

**症状**：`emitBody` 的 `.block`／`.dbg_inline_block`／`.loop` 三个臂逐行写着同四步：从容器上取子 body、
取这个容器的 after 标签（兄弟成员恢复处）、递归发射子体、补上 after 标签。三处升 8–12 行，共 32 行。

**机理**：这不是巧合而是**协议**：那个标签是子体子树里任何 `br` 的落点，漏掉它只有合成体校验器会报
（分支目标无标签）——而这是“跑完四腿就绿”的错法，因为三个臂都在主干路径上，漏写不可能被一个用例
同时盖住而不被覆盖。同时也解释了为什么容器臂读起来像拷贝：不一致的只有一样东西，它却拱在四
份拷贝里。

**处置（`5ed80bf1`）**：`emitChild(inst, slot, step) !bool`。子体跑完自己的末尾后去哪里，这个唯一差异
由 slot 自己命名（`loop_body` → 回环头，其余 → after 标签），不额外拿一个布尔标志；为什么不加标志写在
helper 的 doc 里（循环体尾巴总是 `repeat`，且 plan audit 拒绝其他尾巴，所以不会有东西从循环体里掉出来）。
三个臂各剩一行。decline 日志文本逐字不变：`step` 是参数，拼进原来的 `body-walk-X-body`／`-join` 六条串。

**为何不把另外三个相似臂一并收进去**（这是本条的边界，写下来免得下一个人重试）：`.cond_br` 必须在
追加终结符**之前**拿到两个子标签且自己没有 join；`try` 的 join 同样先于分支（分支目标要用它）；
`switch_br`／`switch_dispatch` 发的是 case 链而不是单独一个子体。

**Δ0 的依据**：三个臂发出的是同样的调用、同样的顺序；唯一变化是 decline 日志由常量串变为格式化串，
文本相同。`emitBody` 343 → **312** 行。

**验证口径（2026-10-24，本机全量）**：重建指纹 `f2fbbda7…`；tests **558/558**、reject **70/70 ＋ 闸
exit 0**、unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）。审计 impure scope 仍
**76**（helper 经 `emitBody`／`emitLabel` 发射，不算新的 append 步骤）；`z renderings` 逐字不变。

## D112 `zLowerFnBody` 同时是流水线又是措辞表 · 结构 · 中危

**症状**：`zLowerFnBody` 226 行，其中 94 行是出口报告（两形状分类 → 已失败分支 ― 新鲜诊断分支），
而函数的 docstring 只描述后者（“A residual pseudo-instruction at exit is reported here… The backend
pseudo-instruction arms stay as the anti-miscompile backstop only”）。**文档只写了报告那一半**，就是
“一个函数干两件事”的现成证据。报告内部还并存两种相反的失败协议：已失败时给一个无诊断的裸
`error.AnalysisFail`（诊断归 Sema），否则自己造诊断——两者相隔三十行。

**处置（`bfb74f97`）**：措辞那一半抽出为 `reportDeclineAtSource(sema, fn_src, decline, kind)`，4 个
参数（不是 D109 那种 35 个参数共享五张表），返回错误而不是“边报边返”。switch 体逐字节未动，所以
reject 钉住的又本（`rej-spawn-skip-ctx-none`）仍逐字出现——这就是搬移无漂移的直接证据。裸失败那一支
留原地：它没有话可说，其全部要点就是“诊断归 Sema”。

**为何 `kind` 留在调用处**：它需要 `unclaimed_residue` 与一次 AIR 扫描（`firstResidueTag`），而且它是
“**为什么**判为未认领”的一部分；把“为什么”与“说什么”放在不同地方，helper 才能不拿着 AIR 干活。

**读下来的五条“是设计、不是洞”**（本条的副产，不另立项）：① `ZSnapshot.restore` 不只回拷三张表，
还把 drain range 逐个指回去（`air_extra` 一缩，旧偏移就悬空）；② 全库只有一处写 `z_frame_ty_of`
（:10057 写 `func_index` 与 `owner_nav` 两个键），`dropFrameKeys` 恰好删这两个；③ `failed_analysis`
无锁读与上游同形（`Sema.zig:2673`／`38950`、`Type.zig:3841`）；④ `verifyBody` 不查“有无残留伪指令”，
所以 pristine body 在回滚路径上不会误报；⑤ `else => @tagName(decline)` 不是黑话泄漏：
`tests-reject/rej-spawn-skip-ctx-none.zig:1` 逐字钉着 `z pass could not lower z_call: spawn_shape`。

**验证口径（2026-10-24，本机全量）**：重建指纹 `9c86f294…`；tests **558/558**、reject **70/70 ＋ 闸
exit 0**、unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）；impure scope 仍 **76**，
`z renderings` 逐字不变；reject 日志里 `rej-spawn-skip-ctx-none` 输出的文案逐字未变。`zLowerFnBody`
226 → **185** 行。

## D113 `verifyLoweredAir` 在回滚路径上为何仍要跑，未写 · 文档 · 低危

**症状**：`verifyLoweredAir(sema)` 无条件调用，包括紧跟在一个已经把身体退回原样的回滚块之后。读代码
的人很自然会问“都退回了还验什么”，而下一行只是报告段的注释，没给理由。

**机理**：`ZSnapshot.restore` 会截短 `air_instructions`、`shrink` `air_extra`，并把每个 drain range
指回被恢复的区间。退回后的 AIR 是否自洽（成员索引不越界、drain range 不指到 restored extra 之外）
只有这里能在同一帧里当场逮住；下面的报告只**数伪指令 tag**，看不见悬空索引。

**处置（`bfb74f97`）**：四行注释附在调用处，把“restore 干了什么 → 这里察什么 → 报告段为何察不到”
一并写上。纯注释，与 D112 同一次重建兼跑四腿。

## D114 未被报告的引用标记的“覆盖范围”写在守卫里而没写进语义 · 文档 · 中低危

**症状**：`plan.unreported_ref` 是规划审计时一次性填的（`:8806`），长度＝**当时**的 AIR；而 spawn 合成
与整段发射都在它之后追加指令。四个消费点（`assertEmitOrder`、`verifyEmittedBody`、`buildUsersIndex`、
`alloc` 探针）都写 `inst_idx < unreported_ref.len and unreported_ref[inst_idx]`，但只有 `buildUsersIndex`
写了“标记本身的作用”，**没人写半个条件里的“越界那半是豁免”**。读者极易把它读成防御性边界检查，从而
高估这道 tripwire 的覆盖。

**机理与为何它按构造成立**：越界那批指令全由 `LowerWriter` 造（每个 `appendX` 都按 tag 的规范载荷布
局），所以那里出现“漏报的引用”只能是 writer 自身的 bug——而那正是这道 tripwire 无法覆盖的一类。

**处置（`db14b2fe`）**：写在 `FlatPlan.unreported_ref` 的字段 doc 上（消费者读的就是字段）：标记只
覆盖规划时的 AIR、越界即豁免、以及“按构造成立”的理由。

## D115 `verifyEmittedBody` 把四道检查之一写在函数中间 · 结构 · 低危

**症状**：该函数查四件事（一次落地 / 槽指针对齐 / 块与边 / 支配可见性），但第二件的规格注释长 20 行，
把函数读成了“注释三明治”：读者得绕过一整条规则才能看到下一道检查。而那条规则本身是一个遍历全体、
只拿四个输入（`frame_base`／`result_ptr`／`body`／`sema`）的循环。

**处置（`095061ed`）**：`verifySlotAlign(sema, body, frame_base, result_ptr)`，规格做成 doc；调用点
只留一句摘要。`verifyEmittedBody` **176 → 143**，新函数 39。纯搬移：循环体就是原来那段，只把一个
局部布尔改名为 `from_frame`（它回答的正是这件事）。终态与已测树 `8858e78b` **逐字节相同**（`git diff`
为空），所以读数不需要重建就成立。

**验证口径（2026-10-24，本机全量）**：重建指纹 `8858e78b…`；tests **558/558**、reject **70/70 ＋ 闸
exit 0**、unit **70/70**、probe **12 PASS ＋ 1 文档化崩溃**（`perf-` **8/8**）；impure scope 仍 **76**，
`z renderings` 逐字不变。

## D116 三段 census 是门锚点、不是噪音 · 记录不计修 · 低危

**症状（初读印象）**：`Layout.init` 220 行里有 42 行（**19%**）是三段“census”（station 交付阶梯／
值容器槽／yield 槽），只为了打一行日志，看上去属于可清理的测量噪声。

**机理与裁定**：它们是**门的锚点**。`work/tools/check-delivery-ladder.py` 解析 `station delivery:`／
`value block slot:`／`yield slot:` 三行，**某一层报 0 个槽就 FAIL**（该门自述其盲区：只证“可达”不
证“总是选它”）；`frame-bytes-census.py` 解析第四段 `frame bytes:`。所以这 19% 是承重结构：不能删、不能
改名、也不能挪到离它所度量的阶梯太远的地方——否则日志还在、读它的人却找不到对应决策。

**副产事实（与已记未修的 `reportFrameBytes` 同族）**：census 里的 `try abiSizeSema` 在日志关闭时照算
（Zig 在调用点求值 log 实参）。不是缺陷（尺寸算不出来帧也就建不出来），只是代价；
`reportFrameBytes` 那条已单独立账，此处仅记录同源。

## D117 “加日志级别早退”这条处置建议是错的（撤回） · 订正 · 中危（若照做）

`emitPlan` 切分那一段的 `记录未修` 里写着：`reportFrameBytes` 在 debug 日志关闭时仍算 size/offset，
“加日志级别早退即可”。本轮核实后发现**这条建议不成立**，并因此不动代码。

**证据（三处，均在树内可查）**：

1. `zig-src/src/main.zig:44-54`：`std_options.log_level` 按**构建模式**取 `.debug`／`.info`／`.err`。
2. `zig-src/src/main.zig:139-163` 的 `log()`：debug 行是否落地是**运行期**决定——先看
   `level > log_level or level > .info`，命中后再看 `build_options.enable_logging` 与 `--debug-log <scope>`
   的 `log_scopes` 列表。也就是说 `--debug-log z_lower` 能在**任何**开了 `enable_logging` 的构建里
   打开这些行。
3. `zig-src/build.zig:258`：`enable_logging` 默认 `is_debug`，可用 `-Dlog` 在 release 构建里显式打开。

**推论（为什么两种写法都不对）**：想用的谓词只能是 comptime 的
`std.log.logEnabled(.debug, .z_lower)`。它在 Debug 构建里恒为 `true`——而那正是门跑的那份二进制
（`work/run.sh:104` 用 `stage3/bin/zig`）——**一分钱也省不下**；它在 ReleaseSafe／Fast／Small
里恒为 `false`，于是把 census 从“用 `-Dlog` 明确要求了日志的 release 构建”里一起编掉了，门读到的
就是零行。

**结论**：这份编译器里**不存在**“这行 debug 会不会打印”的 comptime 谓词，所以那条建议无法实现。
代价（每体几十次 `abiSizeSema`，而且都是已解析的 tuple）是“census 可由 `--debug-log` 运行期选择”
的价钱，不修。另有第二个理由不宜整体早退：`reportFrameBytes` 里 `try frame_ty.abiSizeSema(pt)` 兼着
**首次解析帧 tuple 布局**的职责（`structFieldOffset` 会断言已解析），整函数早退会推移解析时点。

## D118 六个 prologue 步骤里只有一个返回 `!void` · 文档 · 低危

**症状**：`BodyPrologue` 的构造序列是 `rewriteStorage()`／`emitSpills()`／`emitDispatchSlots()`／
`placeContainerReads()`／`placeStationReads()`／`placeYieldReads()`，六个里五个返回 `!bool`，只有
`emitDispatchSlots` 返回 `!void`。没有 doc 的情况下读起来像遗留不对称。

**机理**：不对称是对的，理由是“这条步骤里有没有 walk”。前者们都要问
`RefWalker`／`RefReader`“这个指令的操作数是什么”，而 walk 可以**弃权**（`ok = false`）——那个形状
无法枚举，只能 decline；`emitDispatchSlots` 只读 `tables.loop_switch_slot` 并追加一个 field pointer，
它与 AIR 之间没有任何 walk，所以只剩 OOM。

**处置（`9d6ea333`）**：两处各补 doc，并把规则写成一句可检查的话：**会 walk 的 prologue 步骤答 `!bool`**。
纯注释；按注释改动的既有裁定只抽样：重建指纹 `f175deb9…`、`run-tests.sh spill` **17/17**、
`run-tests.sh switch` **39/39**。

## D119 台账自身的完整性从未被当成过的对象检验 · 记录结构 · 低危

**症状（核查前的状态）**：`docs/review-zlower.md` 是全部发现的唯一去处，但它的三条自述纪律（编号连续、
每发现必在对照表有行、U 表连续）一直靠人工维护，**没有任何一次机械核查过**——这是一个“记录本身没有门”的
缺口，而它比代码缺口的隐蔽性更高：一条无行的发现，下一个读台账的人看不到它存在。

**核查方法（可重跑，只读）**：

1. **编号**：匹配 `^(#{2,3}\s+|\*\*)(D\d+)\b`（两种书写风格都用），比 1..max 集合。
2. **对照表**：对每行的 8–40 位十六进制首列跑 `git cat-file -e <sha>^{commit}`；不可解析的逐个看上下文。
3. **U 表**：匹配 `^\|\s*(U\d+\+?)\s*\|`，比 1..max 集合。
4. **覆盖**：对每个 D 号查它是否出现在**任意一行表格**里（不局限某一列），避免因两个表列序相反而误报。

**量到的结果与处置**：

| 项 | 结果 |
|---|---|
| D 编号 | 1–118 无缺；131 条条目 = 118 编号 ＋ 13 个“处置／续”小节（合法重号） |
| U 表 | U1–U61 连续；`U37+` 是显式补充行 |
| 对照表 sha | 尾 170 个不同 token 中 22 个不可解析：**19 个是已正确标注的构建指纹**（“指纹 `xxx`”），**3 个是缺陷**——指纹被写进了“提交”列 |
| 行覆盖 | 3 条发现（D15、D50、D52）有日期处置却无行 |

**处置（本笔）**：三行“指纹冒充提交”就地订正（`e7200aa4`→`3e63feb1`、`8f327130`→`e904d5ca`、
`e06f068c`→`048bcdd3`，原指纹留在括号里）；三行缺失按 `git log -S` 取证补齐（D15 `80334419`＋`ecc1bc43`；
D50／D52 `fa65779d`）；两张表的末列头改为实述“读到（提交或指纹）”。纯文档，不重建不跑腿；
水线沿用 `f175deb9…`。

## D120 九张 z 表的“谁写谁读”只写在散文里，从未与代码对过 · 协议文档 · 低危

**来路**：`Zcu` 的九个 `z_*` 状态（五张表 ＋ 四个标量）每个都带一段 doc 自述：谁写、谁读、哪把锁盖。
doc 是散文，于是它可以在代码长出第三个写者时原地不动，而读者只能靠通读全仓才知道真相。这次把
“写者／删除者／读者／是否持锁”机械抽出来与散文对照。台账前面只在 D112（`z_frame_ty_of` 写—删对称）与
D113（回滚路径）里点过单张表，九张从未摆在同一张矩阵上。

**仪器**：`work/tools/zcu-table-census.py`（新增，一次性普查工具，不接在任何闸里，索引在
`work/tools/README.md` 的 one-off 表）。字段集合从 `Zcu.zig` 的 `z_*` 声明读，不手维护列表——新表一声明就
进普查，而那一刻它的散文必然还没写。两条判据刻意放宽，否则矩阵会当场说谎：`getPtr` 只有后续几行真的
通过指针赋值才算写（同一个 API 既用于拷出也用于重指）；锁覆盖用“从所在函数首行到这个访问点的净深度”，
且 `defer … unlock()` 在访问点算**仍持有**——pass 为可重入等待手动放锁再取锁，固定行窗会把
`resolveChildFrameType` 那四次读全误判成无锁。

**矩阵（`6960be0b…` 的树；本笔只动 docstring，访问点数量与锁状态不变，行号相应平移）**：

| 字段 | 写 | 删 | 读 | 未持锁的访问点 |
|---|---|---|---|---|
| `z_frame_ty_of` | 2 | 2 | 6 | — |
| `z_fn_user_ret_types` | 7 | 0 | 3 | — |
| `z_fn_task_types` | 7 | 0 | 3 | — |
| `z_drain_ranges` | 3 | 0 | 6 | — |
| `z_actor_ret_ty` | 1 | 0 | 5 | — |
| `z_task_ty` | 1 | 0 | 4 | 全部（声明处 doc 已论证） |
| `z_ctx_validated` | 1 | 0 | 3 | 全部（同上） |
| `z_ctx_validation_failed` | 1 | 0 | 1 | 全部（引用上一条） |
| `z_call_edges` | 1 | 0 | 2 | `zCallReaches` 的 `get`（靠调用点持锁） |

**判词（一条改、四条不改）**：

1. **真缺口一条**：`zCallReaches` 唯一的读者调用点在 `zCallRecordEdge` 的锁块里，函数自身不取锁；
   表 doc 写 “Guard: comp.mutex”，而该函数 doc 只讲算法与“分配失败报无环”，**全仓没有一处写这个前件**。
   于是“能不能直接调它”只能靠读调用点推断——单线程下不炸，但一个以后真上并行分析队列的地方会静默无锁。
2. **两处散文是对的，只是不在声明处**——普查的价值一半在于证明“没写在一处”≠“没写”：
   `z_drain_ranges` 的三个写者各有自己的 doc（`FuncDrain` 写“Sema 每站点记一条、扩展路会重指一次”、
   `ZSnapshot.drains` 写“回滚要把 entry 指回去”、`writeDrainBody` 写“锁只盖 entry 写、没人删条目”）；
   `z_actor_ret_ty` 的锁故事在 `zGetActorRetTy` 的 doc 与该函数体内的两段锁里。表 doc 因此只提读者，不算漏。
3. **九个状态、三种锁策略，都是有意**：`z_actor_ret_ty` 持锁（值靠解析声明得来，而解析会重入编译并自己取锁，
   所以两段锁中间必须放锁）；`z_task_ty` 不持锁（值是根声明的类型，编译开始前就存在，`Sema.zig:7480` 写了理由）；
   `z_ctx_validated`／`z_ctx_validation_failed` 不持锁（单线程 ＋ 那几个读者是语义断言，声明处 doc 已论证
   “并行队列要重新推导，而不只是加把锁”）。三种并存必须记一笔，否则下一个人会以为锁是可选项。
4. **只增表与可删表的分界是阶段**：`z_frame_ty_of` 有对称的 `dropFrameKeys`（发射期能失败并回滚）；
   另外三张表只增不删（都是分析期产物，分析失败即整个分析单元失败）。`z_drain_ranges` 虽被 pass 回写，
   仍只增——`writeDrainBody` 把旧成员原地遗弃，该函数 doc 已写明。
5. **双键写点的键策略是“能写几键写几键”**：`z_fn_user_ret_types`／`z_fn_task_types` 各七组写点——
   声明 tip 阶段只有 `nav`（还没有 `func_index`）、`funcCommon` 之后写 `func` ＋ `nav`、实例化路径写
   `func_instance` ＋ `shadow_owner`（推断错误集时）。推断与非推断两条路互斥（推断那条在分支末尾
   `return finishFunc`），所以同一个 `nav` 键的覆盖顺序确定、值同源（都是那次 `funcCommon` 的用户返回类型），
   不存在“谁后写谁赢”的不确定性。

**处置**：只改 `zCallReaches` 的 docstring——写出前件（调用者持 `comp.mutex`）与理由（它读的边正是同一临界区
正在追加的，图与新边必须是同一个状态；且 `comp.mutex` 不是递归锁，调用点已持有时这里再取会死锁）。
其余八项按上面的判词**不改**。

**验证**：纯注释（`Sema.zig` 的 docstring ＋ 新工具 ＋ 本段）。重建指纹 `6960be0b…`，按既有裁定只抽样两条：
`run-tests.sh spawn` **26/26**、`run-tests.sh zcall` **54/54**。

## D121 六条 Sema→pass 的发布/消费边，没人把“谁保证先发布”写下来 · 协议文档 · 低危

**来路**：D120 量的是“谁写谁读”的**静态集合**，回答不了另一个问题：这两个访问点属于不同文件、不同阶段（Sema 分析期
vs pass 发射期），**谁保证发布先于消费**？一条边若只有“调用序凑巧成立”而无 miss 语义，静默读到一个陈值就是错编译。

**矩阵（六条 Sema→pass，一条反向，两条表内）**：

| 表 | 发布 | 消费（pass 侧） | miss 的语义 | 保证 |
|---|---|---|---|---|
| `z_actor_ret_ty` | `zGetActorRetTy`（funcCommon 期惰性） | `actorRetTyOf`、`expandSpawnOne` | decline（`step=no-actor` / `spawnSkip`） | 分析序 ＋ decline |
| `z_ctx_validated` | `zGetTaskInfoInner`（创建/驱动任务的站点） | `zLowerFnBody`（只看 presence）、`resolveTerminalHook`、`emitSpawnCtx`（比身份） | **ice** | 体存在 ⇒ 必有过 drove/spawn（1397 行注释的论证） |
| `z_fn_user_ret_types` | 三组写点（tip ／ funcCommon ／ 实例化） | `zUserRetTypeOf`（pass 内一处） | decline（`step=no-ret-ty`） | 分析序 ＋ decline |
| `z_fn_task_types` | 同上一对七点同步 | `zFnTaskType` | decline | 同上 |
| `z_drain_ranges` | `zirZDeferDrain`（分析 body 时） | 五处（iterator ／ getPtr ／ get） | **gateFail ／ ice** | Sema 先记、pass 后跑；pass 自己回写 |
| `z_task_ty` | `zGetTaskTypes` | **pass 不读**（只 Sema 读） | — | — |
| `z_frame_ty_of` | **pass 自己**（`emitPlan`） | pass 两处（station 解码 ／ spawn 等待） | decline | D112／D113 |

**唯一的反向边**：pass → Sema 的重入只有 `pt.ensureFuncBodyUpToDate`（`decodeStationSite` 与
`resolveChildFrameType` 两处）。规矩两条，两处都遵守：等待在**放锁**状态下跑（它会重入编译），返回后**重新加锁**
读表；等待返回错误时**直接 decline**，不去读表——这条是 D122 里“删掉的帧键安全”的前提。

**判词：无缺口，但四种“缺”的语义分层是真实的**：

1. 六条边全部有 miss 语义，没有一条把 miss 当合法值——这是“合法程序零拒绝”底下的那一层。
2. **四种缺失处置分居**，各自说明“这是谁的错”：`decline` 带名（`step=…`，用户形状不支持）、`decline` 不带名
   （只剩 OOM 的步骤）、`ice`（编译器自相矛盾）、`gateFail`（自检契约破裂）。
3. **`z_drain_ranges` 是唯一硬断言**（其余五条都是 decline），这不是不一致而是有意：Sema 记录的 drain 集合与
   pass 枚举的 drain 体必须锁步，不同步就是编译器 bug，用噪音大的门把它叫出来比 decline 成“形状不支持”更诚实。
4. `z_task_ty` 是唯一“发布了但 pass 不读”的表——它的读者全在 Sema（拒绝用户写 pass 拥有的头字段），
   所以它在跨文件面上不构成边。

## D122 回滚对称性：pass 到底碰几类全局状态，有没有第五处 · 失败路径 · 中低危

**来路**：`ZSnapshot` 的 doc 只说它覆盖什么，没人回答两个问题：pass 一共会写多少处**比一个尝试活得久**的状态？
每一处是不是都有对称的恢复？漏一处就是“失败的体把脏状态留给下一个体”的静默错编译。

**仪器**：扫 `z_lower.zig` 里所有对**外部接收者**（`zcu`／`pt`／`comp`／`sema`）的字段赋值与容器调用（不去重地向
实例：`put`／`append`／`shrink`／`ensure`／`swapRemove`／`len =`…）。命中 **39 个写点、13 个函数**，收敛到**四类**：

| 全局状态 | 写点 | 恢复 |
|---|---|---|
| `sema.air_instructions`（tags ／ datas ／ 长度） | 11 个函数（发射、三处 body 改写、spawn 合成…） | `ZSnapshot.tags`／`datas` 拷回 ＋ `len` 重置 |
| `sema.air_extra` | 同上（append 与 ensure 族） | `ZSnapshot.extra` 拷回 ＋ `shrinkRetainingCapacity` |
| `zcu.z_drain_ranges` | Sema 记一条 ＋ pass 两处回写（回滚恢复、体改写重指） | `ZSnapshot.drains` 逐条回指（键消失则 `gateFail`） |
| `zcu.z_frame_ty_of` | `emitPlan` 两键 | `dropFrameKeys` 对称两删 |

**没有第五处**：`sema.air_values` 在整个 z_lower 里一次都没被写（仪器零命中）；`intern_pool` 的新增不回滚，
因为 intern 是幂等的共享哈希（同一类型重 intern 得同一索引）。

**三条结构事实（都是“冗余换防御”，不改）**：

1. **两层 snapshot**：`zLowerFnBody` 在 phase one 之前捕获一次（`expandDrive` 也在它之后跑），`lowerBody` 在
   phase one 之后再捕获一次。内层还原回“phase one 之后”，外层还原回“phase one 之前”；`lowerBody` 失败时两层
   都跑，靠 `restore` 幂等。外层那次不可替代的场景是 `lowerBody` 成功但 `assertLowered` 失败。
2. **`dropFrameKeys` 也被调两次**（`lowerBody` 内 ＋ `zLowerFnBody` 的 else 支），靠 `swapRemove` 幂等。
3. **plain 体有意不回滚**：snapshot 只在 `is_z_fn` 时捕获。这不对称之所以安全：plain 体的扩展**就地**改写，
   失败以残留报告（`zPseudoResidue`），而 `z_drain_ranges` 与 `air_extra` 是**同步前进**的（要么都回滚，
   要么都指向新位置），不会出现“表指向已截短的 extra”。

**顺带订正的三处注释（本笔唯一的改动）**：`z_frame_ty_of` 的模板键是**同模板所有实例共写的一个槽**，原 doc 写
“layouts belong to rejected bodies, **never reused downstream**”——多实例下不成立（`dropFrameKeys` 会删掉另一活实例
写的键，并且该键**确实有下游读者**，只是两者都被更强的保证挡在前面）。真正让删除安全的是：callee 失败时
`ensureFuncBodyUpToDate` 先返回错误，两个读者都在**查表之前** decline。三处各补一段：`emitPlan` 发布处（两个键的
分工与“深度而非第二答案”）、`dropFrameKeys`（共享槽 ＋ 安全性来源）、`decodeStationSite` 的回退点（可达到的两
种情形，以及“准入程序绝不能依赖它”）。

**验证**：纯注释（三处注释，零代码行改动：`git diff` 的增行全是 `//`）。重建指纹 `482e32e0…`，抽样两条：
`run-tests.sh generic` **21/21**（含 `generic-spawn-two-instances`、`zfn-generic-multi-instance-cross`）、
`run-tests.sh spawn` **26/26**。

## D123 发射顺序自检是三层分工，而两处容器枚举相距五千行、只靠人眼同步 · 自检结构 · 低危

**来路**：`assertEmitOrder` 的 doc 只说 “True emission-order DFS … always holds for legal AIR”。它没说自己
**不看什么**，也没说与另外两层怎么分工；而它的容器枚举（`assertChildren` 加两处 switch 特判）与发射侧的
容器枚举（`emitBody` 的臂）是**同一个集合的两个副本**，相距 ~5000 行，没有任何门钉住。

**量到的三层（本次普查）**：

| 层 | 输入 | 查什么 | 不查什么 |
|---|---|---|---|
| `assertLowered` ＋ `assertEmitOrder` | **输入 AIR 的 body 树**（main ＋ 容器体，switch 臂单独展开） | 残留伪指令、`.br`/`.repeat` 目标在全集内、`unreported_ref` 未漏报、use-before-def | **不看 drain body**（成员在 `air_extra` 的独立切片里，不是体）；不做支配／SSA |
| `verifyEmittedBody` | **输出扁平序列**（块由 `z_label` 划分） | 重复定义、槽对齐、每条引用在其块内可见（支配区间） | 不看输入 AIR |
| 后端 | LLVM IR | dominance／SSA 终判 | — |

**为何“输入侧不看 drain”不是缺口**：drain 成员由 pass 合成、按发射顺序 append 进扁平序列，它们在
**输出侧**被 `verifyEmittedBody` 的可见性检查完整覆盖；输入侧不看它们，恰恰因为输入 AIR 里 drain 不是
“体”而是“范围”。两层互补，不是两层各漏一半。

**真缺口（本次唯一改动）**：两处容器枚举没有门。失败不对称——`emitBody` 加臂而 `assertChildren` 忘加
⇒ 顺序检查**静默变弱**（新容器的体不被走）；反向则**响亮**（漏发射的体会让输出侧 `pos_of` miss）。

**处置**：新门 `work/tools/check-body-container-lockstep.py`（闸行 20 → 21），三条判据：

1. `assertChildren` 的臂集合 ∪ `{switch_br, loop_switch_br}` == `emitBody` 里“臂体调用
   `emitChild`／`emitBody`／`emitSwitch`”的 tag 集合——这三个调用正是“这是一个容器”的定义（`.repeat`
   的臂点名一个环体但不递归，所以不算）；
2. `assertLowered` 与 `assertEmitOrder` **两处**都必须有 switch 特判（少一处即 FAIL——否则 switch 臂
   静默不进任何顺序检查）；
3. 集合非空（解析失败不当成通过）。

**有牙验证（三份变异，均 FAIL）**：删 `assertChildren` 的 `.dbg_inline_block` 臂 ⇒
`assertChildren checks bodies emitBody never expands: dbg_inline_block`；给 `emitBody` 的 `.repeat` 臂插一句
`emitChild` ⇒ `emitBody expands bodies assertChildren never walks into: repeat`；`assertEmitOrder` 只剩一个
switch tag ⇒ `assertEmitOrder does not expand loop_switch_br`。实树：
`body containers agree: block cond_br dbg_inline_block loop loop_switch_br switch_br try try_cold try_ptr try_ptr_cold`
（十个 tag、六种 payload）。

**仪器的坑（记一笔）**：第一版变异全部打在**错误的位置**——文件里第一个 `.repeat => {` 在另一个 walk 里
（:7080），第一个 `tag == .switch_br` 在 :974——于是“变异未红”看起来像“门无牙”。变异也必须用函数 span
定位，否则验的是别的代码。

**附带清一个计数口径**：台账某些行记“闸 22 → 23”（`a247dac7` 那笔），而 `run-reject.sh` 当时的门行数
实测就是 **20**。两者不一致的原因是**层级混用**（把 `check-section-map.sh` 内部的子检查也算成了门）；
以脚本行为准：`grep -cE '\|\| status=1$' work/run-reject.sh`。本节就是按这个口径记的（20 → 21）。

**验证**：本笔无编译器源码改动（`z_lower.zig` 未动），不重建；水线仍 `482e32e0…`。拒降腿全量：
**70/70**、闸 **exit 0**（新门实测输出见上）。

## D124 `verifyEmittedBody` 只保证“至多一次”，“至少一次”靠三条判据接力 · 自检结构 · 中低危

（本节订正 D123 的一个说法：容器枚举不是“两处”而是“三处”，而上一笔的门只钉了两处。）

**来路**：D123 把三层分工写了下来，但只到“谁查什么”。顺着第二层的边界追问：`verifyEmittedBody` 的 doc
写 “every instruction lands exactly once”，而实现里 `pos_of` 只查**重复**（至多一次），全函数没有任何
“输入里的每条是否都在输出里”的检查。那“至少一次”谁兜？

**答案：三条判据接力，而第三条恰是上一笔漏掉的那份副本。**

| 环节 | 判据 | 失败时 |
|---|---|---|
| 每条输入指令都进主 switch | `emitBody` 的显式臂 ＋ `else` 臂 | — |
| `else` 臂不静默透传一个容器 | `containerTag(tag)` ⇒ decline | 响亮（`body-walk-container`） |
| 其余的未知 tag | **原样透传**给后端 | 后端自己的 switch（`unreachable`／`todo`） |
| body 根本没被走（容器臂缺失） | D123 的门（静态）＋ 上一行的运行时 decline | 门 FAIL ／ decline |

所以“至少一次”是**结构性**的：AIR 里每条指令要么有臂、要么有具名拒绝、要么原样交给后端；不是靠某一次
集合比对。`verifyEmittedBody` 只负责“至多一次”（重复定义会让后端拿到两份定义，使用者跟随先到那一份），
分工因此没有空白。

**上一笔的门不完整（本笔补上）**：容器枚举有**三份**手写副本——① `container_tags` 常量表（`emitBody` 的
`else` 臂读它做兜底）；② `assertChildren` 的 switch 臂；③ `emitBody` 的容器臂。D123 只钉了 ② 与 ③，
而缺失后果**最静默的恰恰是 ①**：`container_tags` 漏一个容器时，`else` 臂不再认它是容器，于是把带 body 的
指令**原样透传**给后端，body 里的指令全部丢失，而 pass 侧一声不响。

**处置**：门加第三条全等判据（`container_tags` == `assertChildren` ∪ switch 特判 == `emitBody` 容器臂，双向），
输出改为 “agree in all three places”；新增两份变异：删 `container_tags` 的 `.dbg_inline_block` ⇒
`container_tags is missing containers the walk knows: dbg_inline_block`；给 `container_tags` 塞 `.repeat` ⇒
`container_tags names tags that carry no body: repeat`。连同 D123 的三份，**五份变异全红**。

**闸数口径落进脚本顶部**（D123 的收尾）：`run-reject.sh` 开头的注释写明“闸数就是本文中 `|| status=1` 结尾的
行数”，并给出 `grep -cE '\|\| status=1$' work/run-reject.sh`，同时记下台账曾把 `check-section-map.sh` 内部的
三个子检查算成门，于是出现 22／23 与实际 20 的矛盾。

**判词**：无正确性缺口（三条判据接力，且第三处现在有门），但 D123 的“锁步”只锁了两份，**漏的是兜底那份**
——这是“门自己也要被审”的实例，故本节单独立条而不并进 D123。

**验证**：门与脚本注释，无编译器源码改动 ⇒ 不重建，水线 `482e32e0…`；拒降腿全量 **70/70**、闸 **exit 0**。

## D125 六张 tag 集合表的交叉只断了五条，两条语义关系无牙 · 自检结构 · 低危

**来路**：D124 把 `container_tags` 的兜底作用说清后，剩的问题是这些表彼此的关系。文件里有**六张**
tag 集合（`container_tags` 10、`non_register_tags` 24、`emitted_nothing_tags` 3、`no_read_tags` 2、
`kept_void_tags` 2、`audit_skip_tags` 4），comptime 断언只有五条关系加一条枚举计数。把 6×6 的交叉全列出来，
逐对问“这两个问题能不能对同一个 tag 同时成立”：

**已断言（六条）**：① `container ⟂ non_register`；② `no_read ⊆ emitted_nothing`；③ `emitted_nothing ⊆ non_register`；
④ `kept_void ⊆ non_register`；⑤ `audit_skip ⟂ container`；⑥ `Air.Inst.Tag` 枚举大小 == 222（上游增删 ⇒ 构建停）。

**矩阵里没断言的 15 对，其中 9 对由 ⊆ 传递白得**（例如 `no_read ⟂ container` 由 ②＋③＋① 得出）。
剩下两对既不传递、也无断言：

| 关系 | 语义 | 无牙的后果 |
|---|---|---|
| `kept_void ⟂ emitted_nothing` | 一边是“记录被放下”，一边是“什么都不发射” | 同一 tag 同时成立自相矛盾：`emitBody` 会放下它，而 `emitsNothing` 说它没进 body |
| `dbg_arg_inline ∉ no_read_tags` | doc 明写 “stays out on purpose”（它的值仍被读，算进交付规则） | 有人“顺手”把它加进 `no_read` ⇒ ② 仍成立（仍 ⊆）⇒ **静默关掉一次读**，交付规则少算一个 use |

**处置**：
- `auditTagSetsDisjoint(&kept_void_tags, &emitted_nothing_tags)`（复用既有函数）；
- comptime `if (tagIn(&no_read_tags, .dbg_arg_inline)) @compileError(...)` —— 把 doc 里的 “on purpose”
  变成拒绝条件。
- 两份变异各自实测红：给 `no_read_tags` 加 `.dbg_arg_inline` ⇒ `no_read_tags must not hold dbg_arg_inline:
the walk reads the value it names`（`z_lower.zig:5751`，构建 exit 1）；给 `kept_void_tags` 加 `.dbg_var_val`
   ⇒ `tag sets overlap on dbg_var_val`（`:5732`，构建 exit 1）。还原后重建指纹回到 `726c5010…`，逐字节相同。

**① 同步改了那条兜底臂的 doc**：`emitBody` 的 `else` 臂原来只说“容器不放下会留一个无主的子 body”，
没说这一臂是“每条输入指令都被回答”的**兜底**、也没说“未知 tag 原样给后端”是一个**决定**而非遗漏。
新注释写明三层：容器按名拒绝 → 伪指令族拒绝（它们需要自己的框架）→ 其余原样带走，问题交给后端自己的
switch。这是 D124 那张表的第一行（“每条输入指令都进主 switch”）在代码里的唯一落点，原来只有反推可得。

**附带发现：水线表早已不跟树**。`docs/zpass-open-issues.md` 的“现行水线（唯一基准）”停在 `05cc22e1…`，
读数还是单元 69/69、探针 8/8、闸 23——而台账里早就记过单元 70/70 与探针 12＋1（D 组各笔），闸数也一直是
口径误解（D123）。一个自称“唯一基准”的表不跟树，比没有它更坑：下一个人会拿旧读数比新代码。本笔一并刷到
`726c5010…` 并按实测重写四行读数（含新门那一行），同时写明“此前未跟树”的原因与本次订正。

**判词**：无正确性缺口；两条新断言把“应该是”变成“不这样就不编译”，而水线表的修修是纪律问题不是代码问题。

**读数**（`726c5010…`，四腿**全量**）：正例 **558/558**、拒降 **70/70 ＋ 21 闸 exit 0**、单元 **70/70**、
探针 **12 PASS ＋ 1 文档化崩溃**（`void-switch-plain`，既有基线，上游同形同样崩）。

## D126 `registerValue` 的第三类是 188 个 tag 的补集，doc 却把它说成“留在寄存器里” · 注释订正 · 低危

**来路**：`registerValue(tag) = !containerTag(tag) && !tagIn(&non_register_tags, tag)` —— 第三类是**补集**
（222 − 10 − 24 = **188**），不是一张表。问它“边界在哪”，得到的是“默认值”。把 188 个成员全列出来扫一遍：
里面既有产值指令，也有约二十个不产值但有副作用的（`store`／`store_safe`、`memset`／`memcpy`／`memmove`、
`atomic_store_*`、`vector_store_elem`、`c_va_end`、`set_union_tag`、`prefetch`、`breakpoint`、`z_label`／`z_br` 等）。
而原 doc 写的是 “True for the instructions the flat emitter lays down in place, i.e. keeps in a register”——
对 `store` 这句话是**假的**：它不留在寄存器里，它是副作用。

**为什么没把它们移进 `non_register_tags`**：移与不移**行为等价**——spill 分析对它们问的是“有没有跨段用户”，
而没人把副作用的结果当操作数 ⇒ 无用户 ⇒ 不占槽。所以移表只是措辞工程；而移错一个**产值**指令就会真的
漏掉一个跨段槽。风险不对称 ⇒ 不改表，改 doc。

**doc 新写三件事**：① 判据是补集；② `tag_count` 断言是上游新增 tag 的兜底（新 tag 不会静默落进来）；
③ 副作用类落在这里的代价仅是“用户索引答 no use”，若哪天真有用户，`verifyEmittedBody` 的可见性检查会
**拒绝**这个 body，而不是让一次读跨过 station 却没定义。

**判词**：无正确性缺口，一处 doc 过强。名字 `registerValue` 对这个类里的副作用 tag 也不准，但它的唯一读者
（`spillAnalyze`）问的正是“这个定义要不要跨段存活”，改名要连读者一起议 ⇒ 记在案、暂不动。

**① `audit_skip_tags` 的关系：考虑过，决定不钉。** 它与 `emitted_nothing`／`kept_void` 都无交集，但不设新断言，
理由两条：① 收益低——三族 tag 名字完全不同域（分支目标 vs debug 记录），误编辑风险近零；② 代价真实——
钉 `audit_skip ⟂ emitted_nothing` 会**阻止**一个完全合法的将来设计：一个“渲染里没有值引用、也确实不发射”的
新 debug tag 同时属于两者毫不矛盾。门要挡的是错误，不是可能性。它真正的准入条件（“渲染不是操作数列表”）
已有人守：`check-operand-audit.py` 的 coverage floor 一旦 `z_condbr` 等渲染消失就红，而 `br`／`repeat` 的
渲染由上游拥有。所以这一项**记录而不动手**。

**验证**：纯注释 ⇒ 重建 `d2a7770c…`；抽样 spawn **26/26**、generic **21/21**、zcall **54/54**。全量四腿读数沿用
`726c5010…`（注释不改行为，且 D125 刚全量过），水线表已按此标注。

## D127 `non_register_tags` 二十四个成员的落点普查：零缺口，但“落点必须有名字”从未被钉 · 自检结构 · 低危

**来路**：D126 说清 `registerValue` 的第三类后，回头看第二张表本身——`non_register_tags` 的 24 个成员是否
都真的“不留在寄存器里”，以及它们在 `emitBody` 里各自落到哪。

**矩阵（机械核对）**：

| 落点 | 数量 | 成员 |
|---|---|---|
| `emitBody` 主 switch 的具名臂 | 17 | `arg alloc br dbg_arg_inline dbg_empty_stmt dbg_stmt dbg_var_ptr dbg_var_val repeat ret ret_load ret_ptr ret_safe trap unreach z_call z_yield` |
| `else` 臂内层 switch 的具名拒绝 | 7 | `inferred_alloc inferred_alloc_comptime z_spawn z_resume z_cancel z_task z_task_ty` |
| **落到原样透传** | **0** | — |

矩阵说的是：这张表声明“这些 tag 不由 pass 留在寄存器里”，而它们**全部被 pass 亲自署理**——要么自己的臂，
要么拒绝名单，**没有一个是靠 `else` 臂的原样透传**。

**为何这不是巧合而该被钉**：若某天有人把一个 pass 应当展开的 tag 加进 `non_register_tags` 却忘了写臂
（或从臂里删掉一个仍留在表里的 tag），它会静默走透传——**pass 已经声明“我不留它”，然后把它交给后端**。
这正是 D124 第三种静默的形状（容器漏进 `container_tags`），只是这次漏的是拒绝名单。

**处置**：新门 `work/tools/check-tag-placement.py`（闸 21 → **22**）：`non_register_tags` 的每个成员必须在
`emitBody` 的 span 里以一个**臂标签**（剥注释后行首为 `.`）出现。两条宽容度是故意的：① 一条只为说
“这里什么都不做”的臂（`.arg => {}`）也算——它是一句**陈述**而不是漏口；② 只查一个方向（表 → 臂），
反向不查（臂里的 `store`／`switch_dispatch` 不在表里，它们属于第三类）。

**两份变异各自红**：从 `emitBody` 的 `.ret, .ret_safe, .ret_load` 臂里删 `.ret_load` ⇒
`non_register_tags members with no arm in emitBody: ret_load`；把 `.prefetch` 加进 `non_register_tags`
（它在 `emitBody` 无臂）⇒ 报 `prefetch`。

**仪器的坑（第二次，同类）**：第一版变异的 `replace('.ret_load,', '')` **打空**——那一行是
`.ret, .ret_safe, .ret_load =>`，`ret_load` 后面没有逗号，于是“变异未红”看起来像“门无牙”。变异的
must-match 也要断言（改成 `assert patched` 后立刻红）。与 D123 那次（变异打错位置）是同一族错误：
**验证仪器本身也要被验证**。

**附带订正一处名字暗示**：`kept_void_tags` 的旧 doc 让“发码但不定义值”读起来像完备分类，而 `z_yield`、
`ret*`、`repeat` 同样发码无值却不在其中。补一句边界：这张表是“`emitBody` 那条臂断言成员的那一组”，
不是“所有无值 tag 的集合”。

**判词**：无正确性缺口；一条不变量从“靠人眼”变成“靠门”。

**读数**：`c0fd05f4…`（纯注释重建）。拒降 **70/70 ＋ 22 闸 exit 0**（新门实测输出见上）；正例抽样
spawn **26/26**、generic **21/21**。

## D128 `emitBody` 的三十七个具名臂各有理由，而门只查了一个方向 · 自检结构 · 低危

**来路**：D127 的门只问“`non_register_tags` 的每个成员有没有臂”，**没问反面**：`emitBody` 的臂里有没有
tag 既不属容器、也不属不产寄存器、也没人记过为什么给它一条臂。机械判定：臂 **37** 个 = container **10**
＋ non_register **24** ＋ **3 条例外**。

**三条例外（这就是“哪些臂需要理由”的答案，每条都有机制）**：

| tag | 臂做什么 | 为什么不跟 `else` 的默认走 |
|---|---|---|
| `store`／`store_safe` | `if (!dropped_store.contains(inst)) append` | 决定是**按指令**的（station 已把值交付到目的地的 store 不再发码），不是按 tag 一刀切 |
| `switch_dispatch` | append 槽写入 ＋ 跳回 head | pass 自造的 loop-switch 再派发，两张表都不认识它 |

**没有第四条**：37 − 10 − 24 − 3 = **0**。这条“零余额”才是①想要的东西：每个具名臂都对应一个说得出
名字的理由，没有“顺手加个臂”。

**②的处置：给门加反向判据，并把例外写成带理由的清单**（四条）：① `non_register_tags ⊆ arms`（原判据）；
② `arms − container − non_register ⊆ EXCEPTIONS`（每条都有登记）；③ `EXCEPTIONS ⊆ arms`（清单不得腐烂：
臂没了就必须删清单）；④ `EXCEPTIONS ∩ (container ∪ non_register) = ∅`（例外不得同时是表成员）。
每条例外都带一句理由（`per-instruction dropped_store check`、`loop-switch re-dispatch the pass lays down
itself`），所以它不能在不说话的情况下长大。

**为何不扩到 `assertChildren`／`emitSwitch`**：`assertChildren` 的臂集合已由容器门（D123／D124）与
`container_tags`、`emitBody` 容器臂三方差住；`emitSwitch` 是辅助函数，没有自己的 tag 表（它对每个 case
递归 `emitBody`）⇒ 没有可查的落点。反向（臂 → 理由）才是缺的那一半，已补。

**门自己的一处假阳性（本次修掉）**：第一版 `arm_tags` 把整行所有 `.name` 都抽，于是
`.dbg_var_val, .dbg_var_ptr, .dbg_arg_inline => std.debug.assert(emitsNothing(inst_tag)),`
这一行多抽了 `debug` 与 `assert` 两个“tag”，臂数被算成 39 而不是 37。修法是单行臂只读 `=>` **之前**的
标签区。这个 bug 当时不影响主判据（子集查询），但会让反向判据误报——**只有加第二条判据时才会暴露**，
所以“门自身也要被审”不是口号。

**五份变异全红**：删 `.ret_load` 臂、声明 `.prefetch` 无臂、给 `.prefetch` 加臂但不登记、把例外
`switch_dispatch` 的臂删掉、把 `store` 同时写进 `non_register_tags`——四种消息各不相同。

**读数**：源码未改 ⇒ 不重建，水线仍 `c0fd05f4…`。拒降 **70/70 ＋ 22 闸 exit 0**，新门输出
`emitBody arms accounted for: 37 = 10 container + 24 non-register + 3 declared exception(s)`。

## D129 `assertEmitOrder` 的结构引用清单漏了 `switch_dispatch` · 行为加严 · 低危

**来路**：D128 把 `emitBody` 的臂算清后，回头查第三处 tag 知识——`assertEmitOrder`。它对 tag 的判断只有
三处：① `Air.isZResidueTag(tag)` ⇒ 残留伪指令即拒；② **结构引用**（目标以索引而非操作数携带）⇒ `full`
membership；③ switch 容器 ⇒ 展开臂。

**发现**：② 的注释写着 `br`/`repeat`，代码也只有这两个分支——但 **`switch_dispatch` 是同一形状的结构
引用**：它的 `br.block_inst` 指向所属 switch，发射时由 `loop_switch_head` 翻成 label。注释的清单漏了它，
代码也就没查。

**后果评估（不是漏洞，但是不对称）**：目标真不在 `full` 里时，`emitBody` 会在 `loop_switch_head.get` miss
处 `decline step=body-walk-dispatch-head` ⇒ **不会静默**。所以这是“晚一步、弱一点”。但 `br`/`repeat` 在
自检层就拒、`switch_dispatch` 要到发射期才拒——同一类错误两处判据不一致，读代码的人会以为结构引用只有
两种。

**处置**：`switch_dispatch` 加进同一检查（与 `br` 共用 `datas[inst_idx].br.block_inst`），注释的清单同步
改成 `br/repeat/switch_dispatch`。

**零拒绝验证**：这是**加严**，必须证明合法程序一个不掉 ⇒ 四腿**全量**（不是抽样）：正例 **558/558**、
拒降 **70/70 ＋ 22 闸**、单元 **70/70**、探针 **12 ＋ 1 文档化崩溃**。全绿。

**为何不给“终结符”建枚举**：`assertEmitOrder` 对 `ret`/`trap`/`unreach`/`repeat` **不做任何特殊处理**
——`seen` 单调不清空（注释已写 “terminators/labels don't clear: emitting needs only computed values to not
crash; true dominance violations go to the verifier”）。所以“哪些 tag 终止走查”在这里**没有对象**：没有
终结符分支，也就没有未登记的默认。真支配检查在 `verifyEmittedBody`（输出侧、按块）与后端（SSA 终判）
——三层分工见 D123。

**读数**：`ba4ee2b2…`（四腿**全量**）：正例 **558/558**、拒降 **70/70 ＋ 22 闸 exit 0**、单元 **70/70**、
探针 **12 PASS ＋ 1 文档化崩溃**。

## D130 `non_register_tags` 的二十四个成员按机制分组（②） · 注释结构 · 低危

旧 doc 是一段散文（“framed storage, no-code decorations, pseudos and terminators”），四类混在一处，
没人说得清 `arg` 属于哪一类。改成**表内分组 ＋ 每组一行机制**：

| 组 | 成员 | 机制 |
|---|---|---|
| framed storage | `alloc` `ret_ptr` `inferred_alloc` `inferred_alloc_comptime` | 值总在槽里（pass 已把每个 use 改写成槽指针） |
| parameter definition | `arg` | prologue 把实参存到 uses 读的地方 |
| no-code decorations | `dbg_stmt` `dbg_empty_stmt` `dbg_var_val` `dbg_var_ptr` `dbg_arg_inline` | 不发码（两个保留记录给调试器） |
| pseudos | `z_yield` `z_call` `z_spawn` `z_resume` `z_cancel` `z_task` `z_task_ty` | 被展开或按名拒绝；`z_yield` 是唯一活进 body 的 |
| terminators | `br` `ret` `ret_safe` `ret_load` `repeat` `unreach` `trap` | 无消费者 |

表头改成“每组都有自己的机制；不属于任何一组的 tag 就是一个没人做过的决定”——与 D128 的“零余额”
同一条纪律，这次用在**表内**。代价：24 行变三十行（一行一 tag），但每个成员的理由就在它旁边；
`zig fmt --check` 通过。

## D131 “结构引用清单”收进谓词，`blockTargets` 的隐式前提写进 doc · 结构性重写 · 低危

**①**：D129 给 `assertEmitOrder` 补了 `switch_dispatch`，但那只治了这一次——注释里的清单与代码里的分支
仍是**两个副本**，下次照样能漂。这次把清单收进一个谓词：

```zig
fn structuralRefTag(tag: Air.Inst.Tag) bool {
    return tag == .br or tag == .repeat or tag == .switch_dispatch;
}

fn structuralRefTarget(data: Air.Inst.Data, tag: Air.Inst.Tag) Air.Inst.Index {
    return if (tag == .repeat) data.repeat.loop_inst else data.br.block_inst;
}
```

三个分支合成一个 `if (structuralRefTag(tag))`，`assertEmitOrder` 的注释改成引用谓词名。**清单只剩一处**，
加第四个结构引用不可能只改一半。这比再加一道门更根本：门能发现漂移，谓词让漂移无法发生。

**② `verifyEmittedBody` 的 tag 知识清单普查**：它对 tag 的判断散在四处——① `z_label` 划块（“A label opens
a block”）是**唯一**分块依据；② `blockTargets` 的块间边：`z_br`／`z_condbr`／`switch_br`·`loop_switch_br`
（entry dispatch）／`ret`·`ret_safe`·`ret_load`·`unreach`·`trap` 无后继／其余 fallthrough；③ 可见性检查本身
（`walker.visit`，无 tag 知识）；④ `verifySlotAlign`（按指令形态，无 tag 表）。

**真发现**：`blockTargets` 依赖一个从未写下的前提——**输出体里没有源控制流**。`br`／`repeat` 在发射时
变成 `z_br`（`.br` 臂 `appendZBr`，`.repeat` 臂也是），`switch_dispatch` 变成 store ＋ `z_br`。若哪天
这些臂直接 append 源指令，`blockTargets` 会把它们当普通指令继续扫，于是**多了一条 fallthrough 边**
⇒ 支配关系放宽 ⇒ 可见性检查变松，而**没有任何门或断言会响**。

**处置**：把这个前提写进 `blockTargets` 的 doc（三段），说明“扫描见不到源分支是因为发射重写了它们，
所以那条 fallthrough 是扫描唯一不提问的回答——这个重写是**前提**而不是优化”。不做硬断言：gateFail 会让
用户程序崩，而正确性已经由“前提＋发射侧”保证，前提就该写在它被依赖的地方。

**Δ0 证据**：①是纯抽取（三分支 → 谓词＋目标选择，逐条等价），②是纯注释。重建 `f9b8ac68…`，四腿
**全量**读数与 `ba4ee2b2…` **逐项相同**：正例 **558/558**、拒降 **70/70 ＋ 22 闸**、单元 **70/70**、
探针 **12 ＋ 1 文档化崩溃**。

## D132 D45／D46 复核：两条都已关闭，“仍开放”是写早了的记账 · 记录准确性 · 低危

**来路**：用户要求重新调研 D45／D46（“似乎之前调研过”）。逐条对代码复核，不是对着台账复核。

| 条 | 台账判词 | 代码现状（2026-10-24） |
|---|---|---|
| D45 跨线程误拒 | **已关闭**（2026-10-21 第二次证伪：主队列单线程） | ✓ `Compilation.zig:5017` 仍是 `processOneJob` 的唯一调用点、恒传 `PerThread.Id.main`；`Zcu.z_frame_ty_of` 的 doc 已写实测事实 ＋ “若并行化则此 skip 必须变 wait” |
| D46 spawn 递归被拒 | **已落地**（取 A′：帧先发布再展开 spawn） | ✓ `tests/spawn-self-recursive.zig`、`tests/spawn-mutual-recursive.zig` 在 558 例里绿灯；`resolveChildFrameType` 三层回退仍在；`z_expand_active` 全树**零命中** |

**真发现（一处记录矛盾）**：D46 段尾那句“**仍开放**… 要把它变成等待需要 wait-for 图，未做，仍记在 D45
名下”写在 D45 关闭**之前**，之后没更新。按“读最后一条处置行”的口径它已经作废，但它长得和真欠账一样——
正是 D93 那类假待办。订正就写在原行下方（追加不覆写），并附本次复核的四处代码依据。

**顺带清掉 D76 同族的四处漏网**（`concurrent` 措辞在单线程仓里仍是假理由）：

| 位置 | 旧理由 | 新表述 |
|---|---|---|
| `dropFrameKeys` 锁 | “a **concurrent lower** can be registering a frame of its own” | 锁是**所有 z 表的统一协议**，今天分析全在 `Id.main` 上跑 ⇒ 无竞争；put 会 rehash，所以删也必须在这套纪律内 |
| `copyFuncDrains` 的拷贝理由 | “a **concurrent analysis** can grow the map” | 拷贝的理由是 **callee 的分析跑在本线程栈更深处**（`ensureFuncBodyUpToDate`）会增长表，以及解锁后引用失效 |
| `locatePseudo*` 的扫描理由 | 同上 | 同上 |
| `Zcu.ZDrainRange` 的“按值持有” | “a **concurrent analysis** growing the map” | “同一线程栈更深处的分析增长表也失效不了别的函数的 `air_extra` 切片” |

复核：`grep -rn concurrent` 在 `z_lower.zig`／`Zcu.zig`／`Sema.zig` **零命中**；`ast-check`＋`fmt --check` 通过。

## D133 三条记录级观察的处置：一条改实施、一条量化记账、一条结案 · 记录 · 低危

台账“状态”段把三条写成“需要时再归拢”的延期措辞。逐条判：

1. **`emitStation` doc 的 “resets the child counter”**（D63 记录级）——**假**：代码写的是子帧的 **pc 槽置 0**
   （`z_frame_field_pc` 的 `appendStore(…, 0)`），“counter” 会被读成站点计数器。**已改**为 “first entry zeroes
   the child's pc slot and writes the parameters”。
2. **`uses`／`countReads` 的 O(站点数 × 指令数)**——**量化了，未优化**。实测语料最大形：
   `tests/many-stations-wide-dispatch.zig` 一个体 **1100 站点 × AIR 4418** ⇒ 投递分级段的理论扫描量约
   **486 万次 `walkUser`**。但收敛扫描域（全 AIR → survey 体成员）会**改变投递分级结果**（全 AIR 扫会把
   不在任何体里的读者也算进去，因而偏保守），必须配帧字节 census 与四腿全量才敢动 ⇒ 归**性能弧**，不顺手做。
   读数留在本条，不另开账。
3. **诊断 census 无条件跑会顺带解析布局**——**结案**：D117 已裁定 comptime 早退不可行（日志级别是运行期
   `--debug-log` scope 过滤：Debug 下恒真省不下、release 下恒假会把 census 编掉）。三处 census 的循环是
   **线性**（站点／容器／产额表），不是二次项；影响的是布局解析时机而非正确性。维持现状。

**读数**：纯注释改动，按 D76 先例重建但不跑四腿：`ed60f541…`；抽样正例 **35/35**（spawn／station／
switch-yield／perf-wide／many-stations 五个关键字），拒降 **70/70 ＋ 22 闸 exit 0**。

## D134 坏味道六维普查：一条诊断缺口、五条记账 · 测量 · 低危

**来路**：用户要求测大函数、长参数列表、晦涩逻辑、注释不规范、hack、DRY，外加命名与逻辑一致性。

**仪器**（新，已入 `work/tools/README.md`）：`work/tools/zlower-smell-census.py` —— 一节一个味道，
每节带口径；复用 `fn-census.py` 的掩码与行号（不另存一份），own 行按**合并后的内嵌区间**扣减（第一版把
“内嵌声明个数”当行数扣，把 comptime 工厂 `Walker` 误报成 617 行大函数——仪器自身的 bug，已修）。
**档案**：`docs/sessions/2026-10-24-zlower-smell-census.md`（冻结历史，含读数、判词、复现命令）。

**读数**（`ed60f541…`，10,386 行／288 个 `fn`）：

| 维度 | 读数 | 判词 |
|---|---|---|
| 大函数 | ≥80 own 行 **20 个**；最大 `visit` 362、`emitPlan` 328、`emitBody` 316、`Layout.init` 208 | 三次拆分（D109–D111）都已生效：`emitPlan` 1,118→328、`emitBody` 458→316、`expandSpawnOne` 478→144 |
| 长参数 | ≥8 的 **8 个**（`Layout.init` **12**）；中位数 3 | 维持（F3）：拆分的产物，参数全是调用点既有局部，改 struct 不减少信息量 |
| 嵌套 | 深度 ≥7 的 **5 个**（`verifyEmittedBody` 8、`emitBody` 8） | 记账（F6）：8 层都来自“遍历 × 分派 × 三态返回”，拆它要先定边界 |
| 行宽 | >110 列 **107 行**（code 76／含字符串 31），最宽 259 | 记账（F4）：**不是纪律违反**——`conventions.md` 无行宽条款，`zig fmt` 不折注释/字符串，同仓 `Sema.zig` 有 975 行同形 |
| 注释 | **102/288** 无 `///`；`TODO/FIXME/HACK` **0**；非 ASCII **0** | 只有 **6 个实质函数**值得补（F5），下轮做 |
| hack | `ice` 41／`gateFail` 22／`unreachable` 15／`assert` 10／`@panic` 0 | 四族分工与 `docs/zpass-policy.md` 一致，无“拿 panic 当错误处理” |
| DRY | 4-gram Jaccard ≥0.40 的 **9 对**，去掉构造性重叠后 **5 对真候选** | F2：drain 体枚举样板 **4 份**（六行逐字相同），记账不修 |
| 一致性 | `site`/`station` 112/3、`child`/`callee` 39/11、`idx`/`index` 57/37；锁 lock 17／unlock 16 | 前三项都是**有意分工**（术语表、帧语义 vs 函数语义、上游 `Air.Inst.Index` 惯例）；唯一不配对的锁是 `resolveChildFrameType`，故意的且 doc 已写明 |

**真发现（F1，待裁定）**：`emitBody` 有 **18 处**具名 decline step（`body-walk-br-join`、
`body-walk-repeat`、`body-walk-station-site`…），但全部只 `log.debug`；`DeclineReason` 只有 `lowerBody`
（L8775）兜底 mark `.emit_shape`，于是用户报文永远是 `z pass could not lower z_call: emit_shape`。
**这已是半程工程**：`spawn_shape`／`drive_shape` 早就上浮（探针 README 记着“`emit_shape` now also carry the
expansion loop's own reason”），唯独发射器的 18 个 step 留在 debug 日志里。失败时最有信息量的一句只有开发者
能看到。修法：`emit_shape` 带 step 名 ＋ `Emitter` 加 `decline` 指针 ＋ 18 处 mark ＋ 报文加一分支。
代价是**行为改变（用户可见文案）＋ 全量四腿**；测试面预期不动（8 个文件只是把 `emit_shape` 记作历史，
没有一处钉它为当前行为）。**未做，等裁定**。

**D103 的复测**：262 个函数名在 `src` ＋ `lib/std` 全树里出现次数 ≤1 的为 **0**（死码面仍干净）。

## D135 D134 的三条处置：报文带上 step、drain 枚举收成一处、两个 doc 补齐 · 诊断＋一致性 · 中低危

用户裁定修 F1（诊断可见性）、F2（drain 枚举一致性）、F5（补 doc）。三件事的落地：

### F1：`emitBody` 的具名步骤进入用户报文

`DeclineReason.emit_shape` 从**无载荷变体**改成 `emit_shape: []const u8`（step 名），并给 `Emitter` 加
`decline: *DeclineReason` 字段。

关键是**双真相消除**：新增 `Emitter.declineStep(comptime step)` / `declineStepTag(comptime step, tag)`，
把“打日志”与“记原因”合成一个动作：

```zig
    fn declineStep(self: *Emitter, comptime step: []const u8) void {
        log.debug("decline step=" ++ step, .{});
        declineMark(self.decline, .{ .emit_shape = step });
    }
```

于是 **26 处**（`emitBody` 18 ＋ `emitSwitch` 4 ＋ `emitStation` 4）从“只 log”变成“log ＋ mark”，而且
日志与报文用的是**同一个变量**——以后不可能一处改名另一处忘。`emitChild` 的 `step` 参数改成
`comptime`，两处动态名（`body-walk-{s}-body`/`-join`）改成编译期拼接。

报文形态与 `.survey` 的非特例分支保持一致（同一个句型）：

```
z pass could not lower z_call (body-walk-br-join)
```

兜底两个名字：`lowerBody` 自己 mark `"emit"`（无 step 的发射期反射），`zLowerFnBody` 的自检失败 path
mark `"assert-lowered"`（它是“lowering 成功但自检拒了”，不是发射步骤）。`unclaimed_residue` 的日志
`detail=` 字段也带上 step。

**有牙证词（一次性 mutation，已回滚）**：在 `emitBody` 入口插 `if (body_id == 0) { self.declineStep("mutation-probe");
return false; }`，重建后编 `tests/basic-yield.zig` 得到
`error: z pass could not lower z_yield (mutation-probe)`——而改动前同一形状报的是
`z pass could not lower z_yield: emit_shape`。回滚后重建，指纹回到 `7c8255a4…`，与 mutation 前的树
**逐字节一致**。

### F2：drain 体枚举收成一处（`DrainBodies`）

四处手写样板（`verifyLoweredAir`／`copyFuncDrains`／`findUnskipped`／`locatePseudoBody`）收成一个
迭代器，锁、`func_index` 过滤、空 range 跳过、`@ptrCast` 切片全部只剩**一份**：

```zig
    var bodies = DrainBodies.init(sema);
    defer bodies.deinit();
    while (bodies.next()) |body| { ... }
```

副产品：`copyFuncDrains` 与 `ZSnapshot.capture` 的 `func_index` 参数变得无用（它们都从 `sema` 取），
于是签名收窄（`capture(sema)`）。`z_drain_ranges.iterator()` 的出现次数：**5 → 1**。

注意一处仪器式的细节：`z_drain_ranges` 是 `AutoArrayHashMapUnmanaged` 而非 `AutoHashMapUnmanaged`，
第一版迭代器类型写错，`build` 直接报错——**这正是“先型别后行为”的好处**：错在编译期，不是运行期。

### F5：六个候选里只有两个真需要 doc

普查档按“导出级函数无 `///`”列了 6 个。逐个读过后：**只有 `verifyBody` 与 `maxUnionTy` 真缺**。
另外四个（`emitFrameAccess`／`emitParamLoad`／`emitResultPointer`／`emitEntryDispatch`）的契约**已经写在
它们返回的 struct 上**（`FrameAccess`／`ParamLoad`／`ResultPointer`／`EntryDispatch` 都有完整 doc），
函数名也已自解释——再给函数加一段就是 `AGENTS.md` 第 2 节明的“复述代码”噪音。所以只补两处，
并把 `maxUnionTy` **体内**那段契约注释提升为 `///`（体内不再重复）。

**读数**：`7c8255a4…`，四腿**全量**（F1 改了用户可见报文，不能只抽样）：正例 **558/558**、
拒降 **70/70 ＋ 22 闸**、单元 **70/70**、探针 **12 ＋ 1 文档化崩溃**——与基线逐项相同，说明改动只影响
报文文本，没有形状被新拒或新放。

## D149 复核两处“论证而非演示”的修复 · 记录（一条判为无缺口，一条补上未写的前提） · 低危

前一轮把 `ea50a417`（tuple 零位字段的 debug-info 偏移）与 `PlanRun.reset`/`LayoutSignature.verify`
标为“值得独立复核”，理由是两者的正确性都靠**别的调用点**论证，没有能被普通源码触发的用例。这里是
复核结论。

### A. `ea50a417`：零位字段的偏移规则，四读其三 · 无缺口

先说清**权威在哪**：tuple 的偏移与**大小**都由同一个循环定义 —— `Type.abiSizeInner` 的 tuple 分支
就是 `ty.structFieldOffset(field_count, zcu)`（把“一个越界索引”当“末端”用）。所以 `structFieldOffset`
不是“三个读者之一”，它是规则本身；另外两处是 `lowerType` 的 tuple 分支（LLVM 结构体的成员与 padding）
与 `lowerDebugType` 的 tuple 分支（给调试器的成员描述）。`ea50a417` 修的是第三处，改成与它自己
注释里已经声明的两处一致：零位字段**要 forward 自己的对齐**（`field_align.forward`），再跳过（不占
成员、不加 size）。这一条经读码确认成立，且三处取对齐的方式现在完全同源（都走 `fieldAlignment`，
即 `abiAlignment.max(declared)`）。

更值得记的是**可达性**，它比修复本身更容易出错。commit 说“写不出普通源码来触发”，复核给出了
**原因**：零位字段的**类型只有一个可能值**（`[0]u128` 的空数组），而 `Sema` 用
`typeHasOnePossibleValue` 把这样的操作数记成 **comptime 字段**（`values[i] != .none`），于是
tuple 布局循环的第一条 `if (field_val != .none) continue` 就把它整个跳过了 —— 连对齐都不看。
源码侧的三个探针互相印证：

```
@sizeOf(@TypeOf(.{x: u8, z: [0]u128, y: u8}))  = 2      （不是 32）
@alignOf                                        = 1      （不是 16）
&a[2] - &a[0]                                   = 1
emit 出来的 LLVM 类型                            = { i8, i8 }
```

三者一致，且 `@typeInfo` 对那个零位字段报 `is_comptime=true` —— 也就是说“源码 tuple 走 comptime 分支”
是**唯一的理由**，不是“碰巧对齐没变化”。能被 forward 改变偏移的，只有 `values == .none` 的 tuple，
即 `Type.tuple(...)` 合成的那些（本 pass 的帧类型，以及 `**`/`++` 的合成结果；后两者的 `.none`
只出现在源码里本来就运行期的字段上，零位字段进不去）。

**第四个读者（记录，不改）**：`lowerValue` 的 tuple 分支先按 `hasRuntimeBitsIgnoreComptime` 跳过零位
字段、**之后**才读对齐，因此对“合成的 zero-bit + declared align”tuple，它与上面三处不一致。它今天
不可达（没有“合成 tuple 的常量”这种值：帧类型只经指针使用），属于**上游形态**（0.15.2 同形，本 fork
只把那里的 `abiAlignment` 换成了 `fieldAlignment`）。按“风险不对称时才动”的口径不动它，但记在这里：
若将来出现帧类型的常量，这条会以 `assert(llvm_index == llvm_len)`（ReleaseFast 下失效）或未初始化的
`fields[llvm_index]` 的形式暴露，而不是静默错值。

### B. `PlanRun.reset` 与 `LayoutSignature.verify`：被搬运的 slot 映射凭什么还能用 · 无缺口

重建路径的结构是：`LayoutSignature.capture`（pc 类型 / site 列表 / spill 定义列表 / AIR 长度）
→ `expandSpawn` → 长度变了才 `run.reset()` → `planBegin` + `planWalk` → `signature.verify`。被搬运的
状态只有 `spill.slot_of`（定义 → 槽号）；`reset` 明确**不碰**它，只重新推导 `survey`/`plan`/
`order_walk`/`spill.defs`/`spill.ty_of`。

为什么搬运安全，逐环：

1. **槽号是 `defs` 序的纯函数**：`Layout.init` 里对 `spill.defs.items` 顺序调用
   `frame.appendSpill` 并登记 `slot_of`，是顺序分配，而帧本身不重建。`verify` 用 `std.mem.eql` 比较 `spill.defs`（**有序**），所以“集合相同”
   与“编号相同”是同一件事 —— 顺序不同也会被点名。
2. **`defs` 是全量的**：`planWalk` 的重建对**整个重写后的体**重新推导，不只是新增指令；一个因为
   展开而变成跨挂起的值会出现在新列表里，从而被比较抓住（这也正是 `LayoutSignature` doc 里
   “the rebuild re-derives the spill set over the whole rewritten body” 的意思）。
3. **搬运不泄漏**：旧的隐患（`spill.slot_of = .empty` 必须排在 `spill.deinit` 之前）已由结构消除 ——
   `reset` 根本不 deinit `slot_of`。`try_lowered` 的移交同样是“搬走即清空”（`carried.* = .empty`），
   所以调用点的 `defer carried_tries.deinit` 释放的是空 map。
4. **新增指令不能喂帧**：`spawnSynthesisTag` 白名单 + 操作数走查 + “栈档值不得跨段读”三件套，
   覆盖了 `defs` 比较管不到的另一半（值留在栈上只活一次 drive）。

**补上一条未写的前提**：比较不读 `spill.ty_of`，而槽的**大小**来自定义的类型。这一点成立的理由是
“展开不改写既有指令的类型”（`z_spawn` 改写成 `wrap_errunion_payload` 时保留 `Eu`，`z_call` 变成
不携带值的 tag），但原文没写。已补进 `LayoutSignature` 的 doc —— 判据要写在读它的地方旁边（D139 的
同一口径）。

**读数**：本条只加注释，不改行为，按 2026-10-22 的裁定不重建、不跑四条腿；`ast-check` 与
`fmt --check` 为 0，`audit-borrows` 仍 `0 findings (83 impure scopes)`。

| `50f12896` ＋ 本笔 | D149 | 复核两处“论证而非演示”的修复。**A**：`ea50a417` 的 tuple 零位字段偏移修正确认成立，并给出了 commit 未给的可达性原因 —— tuple 的偏移与**大小**同由 `structFieldOffset` 定义（`abiSizeInner` 的 tuple 分支就是 `structFieldOffset(field_count)`），另两处是 `lowerType` 与 `lowerDebugType`；而**零位字段的类型只有一个可能值**，`Sema` 因此把它记成 comptime 字段，源码 tuple 一律走 `field_val != .none` 分支（探针：`@sizeOf=2`／`@alignOf=1`／`d02=1`／LLVM `{i8,i8}`／`is_comptime=true` 五处一致）。**第四个读者** `lowerValue` 的 tuple 分支先跳零位字段再读对齐 ⇒ 对“合成 tuple + declared align”不一致，但今天不可达（没有合成 tuple 的常量）且是上游形态，记录不改。**B**：`PlanRun.reset` 搬 `spill.slot_of` 的安全性逐环成立 —— 槽号是 `defs` 序的纯函数、`verify` 比较**有序**的 `spill.defs`、`reset` 不 deinit 该映射、`try_lowered` 移走即清空、新增指令由 `spawnSynthesisTag` ＋ 栈档同段判据兜住。**补上一处未写的前提**：比较不读 `spill.ty_of`，成立的理由是“展开不改写既有指令的类型”，已写进 `LayoutSignature` 的 doc |

| `073c12f6` ＋ 本笔 | D150 | 架构账（纯文档，无代码改动）：10,575 行按角色分九区首次给出预算（ABI/AIR 纪律 905 · 帧与入口 918 · 站点与手术 1,581 · walker 与自检工具 1,136 · 展开 875 · Plan 1,667 · 发射 1,220 · 发射后验证 615 · 编排 1,658），并逐区给"必要性与代价"。结论：无整块可删区（`dead-decl-scan` 0、容器方法无引用者仅导出函数、`TODO/FIXME/HACK` 0）；最大结构成本是五个容器（1,786 行 / 17%）承载同一份材料的四种形状，最大不可见面是 1,283 行短注释；**建议不动**三处：手术层（AIR 共享 `air_extra` 的固有代价）、tag 投影合（15 个投影已被 comptime 关系 ＋ `tag_count` ＋ 3 道门钉住，合并等于以已验证性质换美观）、`emitPlan` 再切（八步顺序就是语义） |

## D151 短注释弧开轮：1–4 行注释从未被人读过，第一区三处说错 · 注释 · 低危

**来路**：远程交接 §4③ 记着"1–4 行短注释约 1,283 行从未人工读过"；D148 只覆盖了 ≥5 行的块
（183 块、5 处发现）。新仪器 `work/tools/short-comment-census.py` 把这个集合变成可枚举的边界，
并复现了两个数字：≥5 行 183 块 / 1,498 行、≤4 行 **557 块 / 1,283 行**（逐字节对上远程口径，
说明取块规则一致：同前缀连续行，遇空行或前缀变化即断）。

**第一区 = prelude ＋ AIR 读取/写回（1–905 行，短注释 96 行）**。逐块对代码核过，三处说错：

1. **`PrologueSlots` 的 doc 被两行"本节说明"顶掉了**（341–343）。那两行写的是整节的话
   （"AIR layout/emission helpers: upstream trailing-layout knowledge lives only here… Port touches
   this section."），紧贴在 banner 之下、却落在 `const PrologueSlots` 的 `///` 里，于是这个结构体
   的文档读起来像在讲移植。已拆：两行改 `//` 节内说明（空行隔开），结构体 doc 只留它自己那一句。
2. **`actorFieldRef` 的 doc 说"ActorRet tag value"**（619）。实测 13 个调用点里 9 个传的是
   **state 联合的 tag 类型**（`z_state_*`），4 个才是 ActorRet（`z_actor_*`）；"tag order = the state
   enum constants above" 这个括号对两边各说了一半。已改为实述（两个族都点明，顺序由
   `TaskHead.resolve`/`zGetActorRetTy` 按名证明，不在这里）。**函数名本身**（`actorFieldRef` 却在
   多数站点喂 state tag）属代码改动，已记不改：改名要走 `rename-identifiers.py` ＋ 四条腿。
3. **"never by index" 是假的**（251–252）。原文说 ctx 字段"每个读者都经具名查找、从不按索引"，
   实测有六处直接用 `z_task_field_ctx`（`appendTerminalHookSlot` 的头字段指针、两条路由的
   `fieldType(ctx)`、spawn 的 `head_fields` 登记、`emitSpawnCtx`）。真正成立的说法是：
   **常量在这里被证明等于声明顺序，之后读者直接用常量**；而且这是唯一证明它的地方。已按此改写。

**未发现**：该区其余短注释（`BodyRef`/`BodyCursor` 的急校验与回滚绊线、`setPayload` 的
`ty_pl`/`pl_op` 映射、`fieldPtrBase` 的两种 payload 形状、`ice` 的常开语义、`mark()` 先例、
`TerminalSeq` 的两条终端路由、"Six is exact" 与 `outer_else[6]`）逐条与代码对过，均成立。
其中 "Six is exact" 是**数组上界的推导**（cancel 臂 3 + hook 1–2 + join 1），不是会腐烂的计数。

| `073c12f6` ＋ 本笔 | D151 | 短注释弧开轮（新仪器 `short-comment-census.py`，复现 183 块/1,498 行 与 557 块/1,283 行 两个口径）。第一区（1–905，短注释 96 行）三处说错、全部注释级修正：`PrologueSlots` 的 doc 被两行节内说明顶掉（拆开）；`actorFieldRef` 的 doc 只说 ActorRet 而 9/13 站点喂 state tag（改实述；**改名记不改**）；ctx 字段"never by index"实测六处直接按索引（改为"常量在此被证明、读者直接用常量"）。其余逐条对过无错 |

## D152 短注释弧：两道机械筛子先跑，再逐条核可核的断言 · 注释 · 低危

D151 修完第一区后，剩下的 1,187 行逐行读代价高、收益不确定。先上两道**机械筛子**（对全部短块，
不只已读区），因为"注释指向一个已改名的符号或已删的文件"是这类腐烂里最常见、也最容易判定的：

| 筛子 | 范围 | 结果 |
|---|---|---|
| 反引号里点名的标识符是否存在 | 288 个 token（`src/` 全树) | **0 个找不到**（`z_lower.zig` 内解析 288/288） |
| 注释里点名的文件路径是否存在 | 8 条（`tests*`/`lib/std`/`work/tools`/`src`） | **8/8 存在** |

两道都干净，说明没有"指向空气"的注释；腐烂若存在只能是**语义级**（规则改了而话没改）。
于是把可疑块（含数字、或含 never/always/only/every/exactly/must/cannot 这类绝对量词）排成队列：
**248 块 / 655 行**（第一区之外）。这批就是后续逐条核对的工单，而不是线性重读 1,283 行。

**本轮逐条核过并成立的**（抽样自工单，都是"会腐烂的具体断言"这一类）：

* `frame_off` 已退役、"alignment now stored fits trivially"（4873–4875）：`lib/std/ztask.zig` 中
  `frame_off` 出现 **0** 次 ✓。
* "three hidden ones"（10180–10181）：`AstGen.z_hidden_param_count = 3` ✓（且是读来的，不是抄的）。
* `tests/setrt-cross.zig`（3909–3911）：文件存在，且该单测确实只钉 `wantSafetyByMode` 的方向、
  把 scope override 交给那个测试 ✓。
* "Six is exact"（826）：是 `outer_else[6]` 的上界推导（cancel 臂 3 + hook 1–2 + join 1），
  不是会腐烂的计数 ✓（D151 已记）。
* "body 0 is the main body"、"three argument lists"、"payload is the slot"（yield direct 档）
  三处与代码结构一致 ✓。

**本轮抓到并修掉一处**：`lowerBody` 的 doc 说"registration only happens on the success road"——
**不成立**。帧的发布发生在 `emitPlan` 中段（`z_frame_ty_of` 写入），其后还有两道可拒绝的步骤
（spawn 展开、`planBegin`/`planWalk` 重建），所以一条失败的路**可能已经登记过**；`dropFrameKeys`
存在的理由正是这个，原文却把它写成了"多余但保留"。已改为实述（发布在中段 ⇒ 失败路要清）。

**弧的进度**（可复现口径：`short-comment-census.py`）：短块 539 块 / 1,263 行（D151 的两处拆分
使总行数从 1,283 变为 1,263）；已逐块读完 1 区（96 行）；剩余 1,167 行中 655 行在工单上。
**筛子 ≠ 阅读**：工单外的 512 行是没有具体断言的设计理由，按区顺读时一并看。

| `b80fbf69` ＋ 本笔 | D152 | 短注释弧的机械筛子与抽样核对。两道筛子全干净：反引号标识符 288/288 在树内可解析、注释点名的 8 条路径全存在 ⇒ 没有"指向空气"的注释，腐烂只可能是语义级。把含数字/绝对量词的块排成工单（248 块 / 655 行）取代线性重读。抽查 5 处"会腐烂的具体断言"全部成立（`frame_off` 已退役、`z_hidden_param_count=3`、`setrt-cross.zig` 存在且内容相符、"Six is exact" 是上界推导、yield-direct 档描述与代码结构一致）。抓到并修掉一处：`lowerBody` 的 "registration only happens on the success road" 为假 —— 发布在 `emitPlan` 中段、其后还有两道可拒绝步骤，已改为实述 |

**追记（同一批次，答"`ZFnRecord` 为何 pub"）**：`pub` 只为一个模块外读者 —— `Zcu.zig` 的
`test "z_lower unit tests are reachable from the test graph"` 里那句 `_ = z_lower.ZFnRecord;`。
`z_lower` 的生产导入者（`PerThread`）不在测试图里，于是用一个类型引用把本文件拉进测试图，
让 16 个内联单测注册进来；锚点删掉，测试会**静默**从套件消失（注释里原本就写了这一条）。
记录本身从不跨模块边界：除声明外，全树只有 `zLowerFnBody` 里的一个栈上局部。这个理由原先只写在
**另一个文件**里，声明处没有指针，已补进 `ZFnRecord` 的 doc —— 判据要写在读它的地方旁边（D139 口径）。

## D153 测试锚点为什么钉在类型上，能不能改成函数引用 · 构建图 · 低危（已改）

**来路**（用户提问）：`ZFnRecord` 为什么要 `pub`？能不能用 `_ = &z_lower.zLowerFnBody;` 当锚点，
这样就不必暴露内部记录类型。

**先查机制**，别猜。测试进套件的路是：`Zcu.PerThread.ScanDeclIter.scanDecl` 扫描某个**命名空间**时，
把该文件的 `test` 声明收进 `namespace.test_decls` 并排进分析队列；`Compilation` 随后对
`zcu.test_functions` 里的条目排函数体分析。所以**触发条件是"这个文件的命名空间被扫到"**，而不是
"引用了哪个种类的东西"——引用该文件内任意声明都会让命名空间被扫。两个附带条件也读出来了：
只有 `comp.config.is_test` 且 `file.mod == zcu.main_mod` 的文件才收测试（依赖包的测试不进套件）。

**再用最小复现验证**（`work/tmp/u68/`，stock 0.15.2，`other.zig` 两个测试 ＋ 每个 driver 一个锚点测试）：

| driver | 锚点写法 | 跑到的测试 | 二进制里有 `bar` 符号 |
|---|---|---|---|
| `by_type` | `_ = other.Foo;`（类型） | 3/3 | 否 |
| `by_fn_ptr` | `_ = &other.bar;` | 3/3 | **是** |
| `by_fn_comptime` | `comptime _ = &other.bar;` | 3/3 | **是** |
| `by_plain_fn` | `_ = other.bar;` | 3/3 | 否 |
| `no_anchor` | 无 | **1/1**（只剩自己的） | — |

结论三条：① 锚点确实承重（删掉就掉测试）；② **`&` 不是必需的**：`&f` 会让被测函数真的被发射
（符号进二进制），而裸引用 `_ = f;` 只解析声明、不发射；③ 类型引用与裸函数引用等价（都不发射）。
顺带一句诚实边界：四个变体的二进制尺寸差异没有解释，不作为证据，只用符号存在性。

**据此改动**（而不是停留于"也可以"）：锚点改为 `_ = z_lower.zLowerFnBody;` —— 指向模块**真正的
入口**，`ZFnRecord` 随之收回为私有（D152 追记里那段"pub 的理由"因此不再需要，已删；追记保留原文
以便追溯）。`Zcu.zig` 的锚点注释同时写明为什么是**裸**引用：`&` 会发射函数体，而类型引用需要模块
另外暴露一个类型。

**验证**（源码改动 ⇒ 四条腿全量，新指纹 `f9a1224f58ececcce7099932378ebc6863945a1321a63c1f0cb7db762e573d22`）：

| 腿 | 读数 |
|---|---|
| 正例 | **558/558** |
| 拒降 | **70/70 ＋ 23 闸 `rc=0`**（`guards=49 covered=37 gaps=0 pins=16`、`audit 0 findings (83 impure scopes)`、`anchors=86 stale=0`、`tags=221 arms=194`、`emitBody arms 36`、`terminator-arms 11/3`） |
| 单元 | **70/70** —— 这条是本次改动的**判据**：z_lower 的 16 个内联测试若掉队，总数会是 54 |
| 探针 | **12 PASS ＋ 1 文档化崩溃**（`void-switch-plain`），`perf-` **8/8** |

**教训（写进纪律的那一条）**：锚点的正确形态是"命名空间被扫到"里**最窄**的那一种 —— 引用一个已有
意义的声明（这里就是模块入口），不用 `&`，也不为锚点专门导出一个类型。

**追记（D153 落地后）**：上面这条"pub 只为锚点"的说明**已随改动失效** —— 锚点改成
`_ = z_lower.zLowerFnBody;` 后 `ZFnRecord` 收回私有，doc 里那段 pub 理由已删。保留原文是为了让
"先记为 pub 的理由、再发现不需要"这条轨迹可查。

| `b9cf0efb` ＋ 本笔 | D153 | 测试锚点形态：机制读清（`ScanDeclIter.scanDecl` 扫命名空间时收 `test` 声明，且只收 `main_mod`）＋ 最小复现五变体（类型/`&f`/`comptime &f`/裸 `f`/无锚点 ⇒ 3/3、3/3、3/3、3/3、1/1；`&` 版本让被测函数进二进制，裸引用不进）。据此锚点改 `_ = z_lower.zLowerFnBody;`，`ZFnRecord` 收回私有，`Zcu.zig` 注释写明为何是裸引用。四条腿全量：558／70＋23 闸／单元 **70**（掉测试会是 54，这是判据）／探针 12＋1、`perf-` 8/8；新指纹 `f9a1224f…` |

## D154 短注释弧：Plan 层（196 行）两处说错 · 注释 · 低危

工单上的第一大区。逐块读完 Plan 层（`5737–7143`，短注释 196 行 / 87 块），两处说错：

1. **"屏障半边要扫读方 body 的每个成员"只对 local 成立**（`useIsLoopCarried`，
   6359–6362）。原文把这个当作"站点半边先答"的理由（"站点半边是便宜的那半"）。但
   `subjectRedefinedBefore` 自己的 doc 写得很清楚：**value 的重新定义判据是一次成员判断 ＋ 一次
   位置比较**（`body_of(def) == body_id` ＋ `def_pos < use_pos`），只有 **local** 才要扫成员。
   而 `spillAnalyze` 正是用 `.value` 提问的，于是"便宜的那半"在主力路径上恰好说反。
   已改成实述：站点半边先答是因为它是**必要条件**（没有站点能跟在读之后 ⇒ 直接否），
   屏障半边的代价按 subject 分两种。这条是性能弧（`InstTable` 稠密化/`setFresh`）留下的陈旧话。

2. **"两条路里的一条是 use walk 不报的"混了两种情形**（`brNamesContainer`，6693–6695）。
   原文："`br` 以两种 use walk **不报**的方式命名容器：它携带的 operand（这是对值的读），
   或它的 target（这是写容器槽的交付）。"——operand 这一路**恰好是 walk 会报的**普通操作数读，
   只有 target 不报。紧挨着的单测注释反而写对了（"A branch carrying the container's value
   reads it"）。已改成按事实分开陈述。

**本区逐条核过且成立的**（不逐一引用行号，按主题）：`FlatPlan` 的字段族（`pc_ty` 的稠密宽度与
`pcSlotType` 一致、`sites`/`site_rank` 的 `rank+1` 约定、`after_label`/`loop_body_of`、
`label_count` 的稠密区间、`unreported_ref` 的越界豁免）、`OrderWalk` 的 `seg_of`/`pos_of` 稠密性与
"后追加指令答缺席"（与 `InstTable` 的 `unset` 约定同源）、`users` 索引的三个交付点
（`placeReads` 恰好三个调用点：block/station/yield 交付）、`z_call` 臂"占位置不开段"、
`try` 臂"走查的是替身对"、`lowerTries` 的三条（先收集再追加、每 try 取视图、指针操作数走
`is_non_err_ptr`）、`LivenessSubject` 两种 subject 的差别、`parentBody` 的"entry 与 drain 都没有
container"（实测 `addBody(..., null, .drain_body, ...)`）、`buildUsersIndex` 的三条（未报引用即拒绝、
按 user 去重、`seg_of` 缺席即跳过）、`allocStaysOnStack` 的 demote 原因族与"第一原因先定、
其余入 census"、`allocUseIsPlainAccess` 的访问分类、`narrow_window_tags` 与
`payload_window` 的反射取值 ＋ 稠密性 comptime 检查、`brNamesContainer` 的 5 条单测、
打印器对照审计的"每轮重取视图 + 长度变化即停"与 `%N`/`%tN`/`%bN` 解析。

**弧的进度**：短块 539 块 / 1,263 行；已读 **292 行**（第一区 96 ＋ Plan 层 196），剩 971 行
（工单外仍有 512 行无具体断言的设计理由，随区读）。

| `d4293079` ＋ 本笔 | D154 | 短注释弧第二区 = Plan 层（196 行 / 87 块）逐块读完，两处说错、均注释级修正：`useIsLoopCarried` 的"屏障半边要扫成员"只对 local 成立（value 是一次成员判断＋位置比较，而主力路径恰是 `.value`），改为"站点半边是必要条件"的实述；`brNamesContainer` 把"walk 报的 operand 读"写成了"walk 不报"，改为按 target/operand 分开陈述。其余按主题逐条对过均成立（字段族、稠密表缺席语义、三个交付点、try/spawn 两条臂、去重、demote 原因、窗口表反射、审计解析等） |

## D155 短注释弧：Emit plan 层（184 行）一处双错、一处会腐烂 · 注释 · 低危

第三区 = `Emit plan`（`9249–10584`，短注释 184 行 / 87 块）。最要紧的一处是**整句两个分句都假**：

```zig
// A pseudo is the only value that crosses a suspend, and every station writes the shared result
// location, so the child result type must be the function's own result type.
```

- **"pseudo 是唯一跨挂起的值"**：早就不成立 —— 溢出计划让任意寄存器值跨挂起（`spillAnalyze` 对
  每个 `registerValue` 定义提问），非标量值同样走槽（`docs/zpass-open-issues.md` §1「非标量值跨挂起
  —— 已关闭」）。
- **"子结果类型必须是函数自己的结果类型"**：**反了**，而且有正例钉着它 ——
  `tests/zcall-child-result-type-free.zig` 开头就写"No Result gate applies to a z_call callee: the
  same z_fn may serve a caller whose result type differs… The station therefore delivers through a
  slot of the child's own type"。`decodeStationSite` 里的 `child_r_ty` 取的正是**pseudo 自己的
  `ty_pl.ty`**，没有任何与函数结果类型的比较。

已改为实述：解码前置是因为发射器需要被调方与参数类型、且解码本身可能拒绝；子结果类型是 pseudo 自己的，
落点由交付材料决定（并点名那个正例）。

**第二处（策略性，非误述）**：`planTables` 的 doc 写着"keeps the call site from having to carry
**sixteen** collections by hand"。今天 `PlanTables` 恰好 16 个字段，但这是个会腐烂的数字（D107 的
"eight-argument call" 已经栽过两次）。已改成"every collection that they fill"。

**本区其余逐条核过且成立**：`PlanTables` 16 个字段各自的"谁填谁读"（`site_of` 解码一次、
`dropped_store` 让走查跳过已填的站结果、`station_slot`/`yield_slot`/`loop_switch_slot`/`alloc_slot`
的分档语义、`value_free_yields`、`pseudo_target`）、`task_ty` 的两条（无站点就不读；root actor 在
平发射器唯一入口做 `TaskHead.resolve`、漂移即 panic）、`value_blocks` 的"单消费者直写 → 否则落槽"
四步、`loop` 与 `inline` 容器的交付、`ret_ptr`/`alloc` 的重定向、`yield` 的直读档与"再跨一次挂起才要槽"、
`blocksBetween`/`writersOf` 三条（原体长度、越界即合成物、站点表不是视图）、三处诊断为实时计量、
`emitFrameAccess`/`param`/`dispatch` 的顺序、以及 `emitPlan` 全段的阶段注释（scope gate、@task 重写、
loop_switch 槽、tables-before-frame、快照与收尾）。

**弧的进度**：短块 539 块 / 1,263 行；已读 **476 行**（96 ＋ 196 ＋ 184），剩 787 行
（下一区：Emitter 137 → Resume/cancel/spawn 93 → 其余小段）。

| `1e3e4951` ＋ 本笔 | D155 | 短注释弧第三区 = Emit plan（184 行 / 87 块）。一处**双错**：`planTables` 解码前的理由写着"pseudo 是唯一跨挂起的值"（溢出计划早已推翻）且"子结果类型必须是函数自己的"（与 `tests/zcall-child-result-type-free.zig` 相反、代码取的是 pseudo 自己的 `ty_pl.ty`）——改为实述并点名正例。一处会腐烂的数字："sixteen collections" 改掉（`PlanTables` 今天恰好 16 字段）。其余按主题逐条核过均成立 |

## D156 短注释弧：Emitter 层（137 行）只剩一处自相矛盾 · 注释 · 低危

第四区 = `Emitter`（`7409–8310`，短注释 137 行 / 72 块）。这一区**没有语义级错话**，只抓到一处
自相矛盾：`emitSwitch` 的 range 臂前两句说"range 需要**两次**比较、被 case 标签看成**一个**条件"，
第三句紧接着说"每 range 只发**一次**比较"。代码是 `cmp_gte` ＋ `cmp_lte` ＋ `bool_and`（两次比较
一个条件），所以第三句的 comparison 应为 condition。已改。

**本区逐条核过且成立的**（按主题）：

* `Emitter` 的 23 个字段doc：`result_ptr`/`child_ty` 的 null 语义、`done_id`/`yield_id` 的命名理由、
  `next_label` 只在本体内、`body` 的"没人读直到交回"、`loop_switch_head`、`tables`/`layout` 的只读
  归属、`store_by_def`/`loads_by_user` 的两个方向、`drains_used` 的 set 理由。
* 交付三档的落点：`valueBlockSlotPtr` 的"两处必居其一，都miss即不变量破"、`stationResultPtr` 的三路、
  `yield` 的直读/槽两档、`ret` 臂四路（`ret_load`/void/站结果/值在手）与其"yield 有运行期位时早已
  在改写处降级"的判断。
* 帧版式：`emitStation` 的"子帧 pc/参数在 call 前写完、resume 从 continuation 重新进入"、
  `emitCancelGuard` 的"无条件走 guard"与其对 `emitCancelGuard` 注释的引用、
  `drainBodyFor` 读的是 survey 自己的副本（因此 `needs no lock` 成立 —— 与 `zcu.z_drain_ranges`
  的锁纪律无关，D120 那张矩阵管的是另一条边）。
* 控制流：`while`/`block`/`loop` 三种 join，`repeat` 回跳，`loop_switch_br` 的重分派与零宽形状、
  range 臂的 first-match-wins、`br` 携带值写块槽、`?`/else 臂的 else 标签。
* 收尾：`emitPlan` 的 `twin tails`、`verifyEmittedBody` 前的"提交前检查"、`declineStep` 的"日志与
  用户报文同名同源"。

**弧的进度**：短块 539 块 / 1,263 行；已读 **613 行**（96 ＋ 196 ＋ 184 ＋ 137），剩 650 行
（Resume/cancel/spawn 93 · Pass entry 118 · Operand walker 73 · Emitted-body 68 · Pseudo 64 ·
Body survey 62 · Drive 48 · Lowering entry 38 · Self-check 34 · 其余 52）。

| `57acff8b` ＋ 本笔 | D156 | 短注释弧第四区 = Emitter（137 行 / 72 块）。无语义级错话；一处自相矛盾（range 臂"两次比较/一个条件"紧接着写"每 range 一次比较"，代码是 gte＋lte＋and）已改。字段族、三档交付落点、站/取消守卫、三种 join、range 的 first-match-wins、`drainBodyFor` 的"读 survey 副本所以无需锁"等逐条核过成立 |

## D157 短注释弧：展开层（93 行）全对，入口层（118 行）一处夸大 · 注释 · 低危

第五、六区连读。

**Resume/cancel/spawn 展开（`4579–5415`，短注释 93 行 / 45 块）零发现。** 逐条核过且成立：
两条 `SpawnSite` 记录的"z_call = R ＋ 内层 call 的尾随 Index"与"内层 call = 被调方 ＋ 用户实参
（尾部三个隐藏槽稍后回填）"（对照 `decode` 里的 `payload + 1` 与 `arg_count - z_hidden_param_count`）、
`EXP-A`/`EXP-B` 两段的分工（头/ctx/帧/结果槽 vs 第一条 drive 的状态分支）、`resolveChildFrameType`
的两条锁注释（"wait 返回时锁是自由的，所以失败路要自己重新持锁；成功路也必须重新持锁再读表"，
与代码的 `unlock → ensure → lock` 两处一字不差）、`decode` 只读 vs 合成追加（三条列表由
`SpawnSite.decode` 复制）、`alloc_align`/`frame_start` 的"两边各自算同一个函数而不是共享一个存储值"、
`[*]u8` 载体规则（`*u8` 上 `ptr_add` 会发出双索引 GEP）、`spawnSynthesisTag` 排除值容器。

**Pass entry / 帧布局 / prologue（`906–1823`，短注释 118 行 / 66 块）一处夸大。** `verifyBody` 的
递归预算守卫写着"**Deeper than any written body**"，与 `max_body_nesting` 自己的 doc 冲突：那个常量
明说"1024 层 ≈ 512 源级，520 源级的形状会被干净拒绝"。也就是说**写得出**比守卫更深的体，
只是它们在 survey 就被拒了；这句会把"这里不是嵌套上限、上限在 survey"这个真意思读成"上限不会拒真实程序"。
已改为实述（上限归 survey，这里是没走过 survey 的体的失控递归兜底）。

**本区其余逐条核过且成立**：`BaseRefs` 的"先取 actor ret（兼作 gate）"、`verifyBody` 与
`childrenOf` 共用解码所以不会漂、`verifyLoweredAir` 在回滚之后仍要跑的理由、`FrameLayout` 的六条
（`.none` 声明对齐的承诺、`pc_end`/`param_count` 是总量、组秩只许前进、每个槽都是运行期字段所以
value 列表保持 `.none`、`requireSlotAlign` 的两种来源、空组零宽与"mis-offset"告警）、
`emitFrameAccess`/`ParamLoad`/`ResultPointer`/`EntryDispatch` 的四段材料与其"只有一个调用方"、
`zLowerFnBody` 的两相与三处 `ice`、`reportDeclineAtSource` 的三种主语选择、残标问题的"三处提问、
两类划分、两个计数都钉住"、`switchArmOf` 的借用时机、`try`/`try_ptr` 共用槽位。
另：单测注释"spill group starts at slot three, not two"与场景吻合（pc=0、两个 local=1,2）。

**弧的进度**：短块 539 块 / 1,263 行；已读 **824 行**（96 ＋ 196 ＋ 184 ＋ 137 ＋ 93 ＋ 118），
剩 439 行（Operand walker 73 · Emitted-body 68 · Pseudo 64 · Body survey 62 · Drive 48 ·
Lowering entry 38 · Self-check 34 · 其余 52）。

| `798db8fb` ＋ 本笔 | D157 | 短注释弧第五区（展开 93 行）零发现；第六区（入口/帧布局 118 行）一处夸大：“Deeper than any written body” 与 `max_body_nesting` 的 doc 冲突（520 源级的体写得出、只是在 survey 被拒），改为“上限归 survey，这里是兜底”。两区的锁协议、EXP-A/B 分工、帧组规则、四种入口材料等逐条核过成立 |

## D158 短注释弧收束：余下 422 行全部读完，一处会腐烂的数字 · 注释 · 低危

本次连读余下五段：`1824–4578`（复合/站点解码 ＋ 操作数 walker ＋ 调查索引表 ＋ 伪指令写回，
293 行）、`8303–8917`（落盘体验证，69 行）、`5416–5728`（LowerWriter，27 行）、`8918–9248`
（入口与 plan 行走，33 行）。**唯一一处**：`UnenumeratedFieldReport.add` 的容量注释用
"the **seventeenth** field" 举例 —— 容量是紧邻的 `[16]`，把容量调大这条就立刻说谎（与 D155 的
"sixteen collections" 同类）。改为"超出容量的字段"讲规则。

**核过且成立的（挑重点）**：操作数反射的整张分类账（`ty_pl`/`pl_op`/`ty_op`/`no_op` 四族逐 tag、
`AggregateInit` 的元素表、`TryPtr` 的 ptr 在 extra、`Call` 的 args 表、`AtomicRmw`、`repeat` 的
四字节窗口与其 lockstep 闸、`container_fields` 两条"`Air.Inst.Index` 字段不是操作数"的记录）、
`UnenumeratedFieldReport` 的 comptime `@compileError` 与 `holdsNeedle` 的穷尽 kind 列表（未知 kind
停在编译期，不当作"不含"）、调查索引表的三条不变量（`InstTable` 越界答"无"、`body_of` 唯一占用者、
`UsersIndex` 句柄重读不持有切片）、`enclosing_loop` 的 parent-first 前提与其 ReleaseFast 告警、
五处 `comp.mutex` 纪律（表的读写、排空 range 的重指向、`DrainBodies` 的复制理由）、
伪指令搜索/定位/写回三者**必须同深**的论证、`cond_br` 双臂与 `switch` 全负载的重序列化、
`AssumeCapacity` 预留后 store 不再移动的链条、以及落盘体验证的支配树机器（入口分派是唯一
`zb_switch` 其 case 体在 `air_extra`，所以那条边必须补；RPO 支配、区间判可见、
`reachable` 先于区间、`verifySlotAlign` 的"对齐谎言"与 `@Vector` 的对齐移动）、
"每条指令只落盘一次"与"低索引＝源指令 / 越界＝合成材料"的判据。

**一道独立核对**：`appendZSwitchBr` 在整个文件里只有一处调用（`1404`，入口分派），
所以"入口分派是落盘体唯一的 switch"这句是**结构事实**而非印象。

## 弧的收束数字

工具按块枚举：**≤4 行短块 537 块 / 1,256 行**（D151 拆开一处 doc 后由 539/1,263 变为此数）；
按段读完后用区间覆盖复核：**未读块 0**。全程 11 处注释修错 ＋ 1 处记名未改
（`actorFieldRef` 改名，属代码改动）＋ 1 笔源码改动（测试锚点，D153）。
12 个区里 5 个区零发现，说明这套注释的准确率本来就高 —— 值得记下来的是那 11 处**都在
"性能理由反了"或"规矩写反了"这一类**，而不是错别字。

**2026-10-27 订正**：上面那处“记名未改”的改名已落地 —— `actorFieldRef` ⇒ `enumFieldRef`（14 处：
1 声明 ＋ 13 调用），参数 `actor_ty` ⇒ `enum_ty`，doc 改为按机制陈述（“both enums involved：
the task head's state union tag and the actor return”），并**去掉了 9/13 这个会腐烂的计数**。
判据同 D174：名字比判据窄会主动误导读者。本文件与 D 条目里保留的旧名是当时的判词，不改写。

| `b3940e2b` ＋ 本笔 | D158 | 短注释弧收束：余下五段（1824–4578、8303–8917、5416–5728、8918–9248）读完，一处 "the seventeenth field" 会随容量调整而说谎，改为规则表述；`appendZSwitchBr` 只被调用一次，独立验证了"入口分派是唯一 switch"。工具复核：537 块 / 1,256 行全覆盖，未读块 0 |

**水线刷新（同一指纹下四腿重测）**：注释编辑改变的是字节，所以 `z_lower.zig` 的指纹从
`f9a1224f…` 变成 `e1da7139…`，`.source-stamp` 与上面的水线表必须跟着换，否则 `run.sh` 会按
"树已改未重建"拒绝跑矩阵 —— 这是机器检查，不能靠"只是注释"口头豁免。重建（增量）后四腿全量：
正例 **558/558**、拒降 **70/70 ＋ 23 闸**、单元 **70/70**（`z_lower` 过滤 22/22）、探针 **12 ＋ 1**、
`perf-` **8/8**，且**每一条读数与 `f9a1224f…` 时逐项相同**（除 `source doc refs` 的 doc(s) 计数，
本笔只改既有文档所以也不变）。逐项相同才是这次要的证据：11 处注释修改没有碰到任何一行代码。

## D159 切分与顺序两项候选的调研：只抽诊断、只补契约 · 调研 · 结论入档

D150 风险表里的两项结构候选，先读清代码与逻辑再决定（新档
`docs/sessions/2026-10-26-layout-init-and-emitplan-order-reading.md`）。**本轮不改代码**，结论如下。

**① `Layout.init`（`9553–9772`，220 行 / 11 参数 / 唯一调用点）——只抽诊断，不抽阶梯。**
度量后分成三块：四条阶梯 120 行、三条普查 54 行、帧骨架与收口 46 行。四条阶梯外壳同形、**取值来源
四格无二相同**（判定函数三个、请求表四张、栈档产物"合成 alloca."／"什么都不合成就用 AIR 那条 `alloc`"／
"payload 本身就是槽"、帧档槽类型四种表达式、只有 alloc 带声明对齐），抽通用阶梯藏起来的正是这些差异；
而每条阶梯本体只有 15–25 行，抽出来是壳。**该抽的是三条普查**：纯读、对布局零影响、与
`reportFrameBytes` 同种，却夹在阶梯中间把帧序切成六段 —— 抽成 `reportTierCensus` 放在
`reportFrameBytes` 旁，日志顺序（alloc 提升 → 站 → 容器 → yield）逐行不变。附带把
`plan`／`order_walk`／`spill` 三参数换成 `run: *PlanRun`（D107 先例），11 → 9。预期 220 → 约 170 行。

**一处被推翻的初判（值得记）**：初稿以为三条普查在发布构建里被编译掉、属"白算"，可用
`logEnabled` 门掉。**错**：`work/build.sh:39` 写明 stage3 恒为 Debug（`ZIG_STAGE3_OPTIMIZE=Debug`，
理由是自家 panic 不许被优化成 unreachable）⇒ `log_level = .debug` ⇒ `log.debug` 的实参真的会求值；
门掉等于删诊断。故本次连"优化"都不做。

**② `emitPlan`（`10253–10587`，335 行）——文档化顺序，不切段。** 代码里真实是**十一段**（D150 记的
"八步"是近似，正好说明这张契约要按名字写、不按步数写）。逐段核了"依赖什么／挪动坏什么／谁钉住"：
悬垂切片（`main_owned` 必须在首次 append 前）、替身先于走查、走查先于建帧（溢出槽）、**发布先于扩展**
（自 spawn／互相 spawn 用 `z_frame_ty_of` 定子分配大小，三个用例钉住）、扩展后帧不重建但
`LayoutSignature.verify` 钉住同版式、`.arg` 与帧访问先于使用者（`checkLowered` → `checkEmitOrder` 成功路
检查钉住）、双尾必须在 `emitBody` 之后（函数体**直接落进**其后那块）、校验先于提交、排水契约最后。
**唯一缺口**：第 3 段那句 "no appends before this point" 只是注释，没有机器检查 —— 建议加一枚恒常钉
（进入时取 `air_len`，`lowerTries` 之前比一次，`ice` 点名契约；成本每体一次整数比较）。

**明确不做**：切 `emitPlan`（段间是直线流程，切点只能落在顺序上）；造通用阶梯；把普查编译期门掉；
给 `Layout.init` 的输出造结构体（五个输出分属三个归属，打包会造出第四种）。

| — | D159 | 两项结构候选调研（`docs/sessions/2026-10-26-layout-init-and-emitplan-order-reading.md`）：`Layout.init` 只抽三条普查（54 行）+ 参数 11→9，不抽四条阶梯（四格差异即设计）；`emitPlan` 十一段顺序逐段核出"谁钉住谁"，只补 doc 契约 + 一枚"首次增长前不许 append"的恒常钉。另推翻"普查白算"的初判：stage3 恒 Debug ⇒ `log.debug` 实参真的求值 |

## D160 `Layout.init` 落地：三条普查归位、参数 11 → 9 · 结构 · 低危

按 D159 的结论执行，未抽任何阶梯。

- 三条普查（站结果／值容器／yield 恢复值，共 54 行）抽成 `reportTierCensus(pt, sema, tables, layout)`，
  放在 `reportFrameBytes` 之后（同种、同处）：纯读、对布局零影响，日志顺序逐行保持
  （`alloc promotion` → `station delivery` → `value block slot` → `yield slot`）。
- `init` 里三条阶梯之间的两次插入没有了：值容器 → alloc → 站结果 → yield 四段阶梯现在连成一段，
  其后再是"溢出槽 ＋ 子帧槽 ＋ 收口"。
- 参数 `plan`／`order_walk`／`spill` 三个指针换成 `run: *PlanRun`（D107 先例），**11 → 9**；
  函数体 220 → 200 行（含签名），调用点同时少三行。
- 没动四条阶梯、没合并 `tables.*_slot` 与 `layout.*_stack`（归属不同，见 D159 §2.5）。

**验证**：`ast-check`／`fmt --check` 干净；四条腿全量在指纹 `b51a76a5…` 下逐项与上一水线相同
（558／70＋23 闸／单元 70／探针 12＋1、`perf-` 8/8）；**阳性对照**：`ZIG_CO_ZFLAGS="--debug-log z_lower"` 跑
`zcall-result-three-tier`，四条普查行按原顺序原样打出（该体两站一栈一帧：`stack=1 frame=1
stack_bytes=4 frame_bytes=4`），证明搬动后诊断仍然活着且读数一致 —— 这正是 D159 推翻"编译期门掉"
之后要守的东西。

| — | D160 | `Layout.init` 按 D159 落地：三条普查抽成 `reportTierCensus`（放在 `reportFrameBytes` 旁，日志顺序逐行不变）、四段阶梯连成一段、参数 11 → 9（`run: *PlanRun`）、220 → 200 行；不抽阶梯、不合并槽表。四腿逐项同水线（指纹 `b51a76a5…`）＋ 普查行阳性对照 |

## D161 `emitPlan` 顺序契约落地 ＋ 一枚恒常钉 · 结构/防御 · 低危

按 D159 §3 执行，**不动任何段的顺序，不新增 banner**。

1. **顺序契约**写进 `fn emitPlan` 的 doc：按名字列九段（plan layer → scope gate → first growth →
   layout → publish → expand → prologue → emission → verification），每段一句"为什么必须在这里"，
   不复述实现细节、不写步数字号（D150 的"八步"是近似，按名字写才不会腐烂）。
2. **恒常钉**：进入时取 `entry_air_len`，在 `lowerTries` 之前比一次，不等则 `ice`。它把 banner 上
   "no appends before this point" 从**说明**变成**可执行**：这半段若有人 append，坏的不是性能而是
   悬垂切片（顶部那份 body 拷贝、`view` 快照、按 Sema 期索引建的表），正是本文件最常引用的事故类型。
   成本：每个 z_fn 体一次整数比较。

**有牙证据（变异验证）**：在钉之前临时插一条真实 append（复制第 0 条指令的 tag/data），重建后跑
`zcall-result-three-tier` —— 编译器在该测试上以 `z_lower ICE: plan layer appended instructions before
the first growth: entry=… now=…` 中止，栈帧指向 `z_lower.zig:10385` 的 `emitPlan`；撤回变异后重建，
全部 558 例通过 ⇒ 钉子既不漏报也不误报。

**验证**：`ast-check`／`fmt --check` 干净；四条腿全量在新指纹 `dc2f838d…` 下：正例 **558/558**、
拒降 **70/70 ＋ 23 闸**（`guards=49 covered=37 gaps=0 pins=16`、`audit 0 findings (83 impure scopes)`、
`anchors=86 stale=0`、`tags=221 arms=194`、`emitBody 36`、terminator 11/3）、单元 **70/70**、
探针 **12 ＋ 1**、`perf-` **8/8**；`.source-stamp` 与树指纹一致。

| — | D161 | `emitPlan` 顺序契约（doc 按名字列九段：plan layer → scope gate → first growth → layout → publish → expand → prologue → emission → verification）＋ "首次增长前不许 append" 的恒常钉（`entry_air_len` 比对，`ice` 点名）。变异验证有牙（插一条 append ⇒ 单例 ICE 中止；撤回 ⇒ 558 全过）。四腿在新指纹 `dc2f838d…` 下逐项同水线 |

## D162 fork 默认值落地：`zig build` 默认打印全量摘要 · 行为 · 低危

按 `docs/discussions/2026-10-26-zig-build-summary-default.md` 实施（两提案中的第二个，先做小的那个）。

- `lib/compiler/build_runner.zig`（+10/−6）：非 watch 默认 `.failures` → `.all`，并写明为何 watch 保留
  `.new`；`printUsage` 五行同步（`all` = default、`new` = default with `--watch`、`failures` 去掉
  `(Default)`）；成功路注释从"默认沉默"改为事实。
- **不静默内部构建日志**：增量路径与 `cmake --build` 全量路径跑的是同一条命令、同一份
  `build/stage3.args`，只在 `work/build.sh` 里加 `--summary failures` 会让两条路径形状不同；而步骤树
  本身是"哪些 step 命中缓存"的证据，日志落在 `work/log/build-*.log`。
- **钉子**：新门 `work/tools/check-build-summary-default.sh`（`run-reject.sh` 第 **24** 道）。它读行为不是
  源码：默认成功必须出 `Build Summary`、`--summary failures`／`none` 必须沉默、`--help` 不得再称
  `failures` 是默认；自带 `--zig` 便于变异。**牙口**：把安装副本那一行改回 `.failures` ⇒ 门立即
  `FAIL: the default 'zig build' printed no summary`，恢复 ⇒ OK（安装副本在构建期读取，这一步不需要重建）。
- **账本**：`docs/upstream-diff-review.md` 追加第 36 节（修改的上游文件 36 → **37**），并注明 §1 的
  合计是上一次的时点读数、本机没有 `.git-official` 所以不重算。

**验证**：`cmp` 源码 ↔ 安装副本一致；`./zig build` 打出 `Build Summary: 1/1 steps succeeded` ＋
`install cached`；两条显式静默分支无输出。四条腿全量在指纹 `70d184dd…` 下：558／70＋**24 闸**／70／
12＋1、`perf-` 8/8，其余读数逐项不变。

| — | D162 | fork 默认值（提案二）：`build_runner.zig` 非 watch 默认 `.failures` → `.all`（watch 保 `.new`）＋ 帮助文本/注释同步；新增门 `check-build-summary-default.sh`（行为级，闸 23 → 24，安装副本变异验证有牙）；决定不静默内部构建日志；账本记 `lib/compiler/build_runner.zig`（36 → 37）。四腿在 `70d184dd…` 下逐项同水线 |

## D163 C/C++ 优化级别映射落地（提案一）· 行为 · 中危（改了产品默认）

- `src/Compilation.zig`：`addCCArgs` 的 `.ReleaseFast` **`-O2` → `-O3`**；`.ReleaseSafe` 原来
  "See the comment in the BuildModeFastRelease case…" 的交叉引用在被引用的那句消失后会悬空，
  改为自足表述。`Debug`/`ReleaseSmall`/`Lld.zig` 未动。
- `src/main.zig`：`.optimize` 分支把所有级别都转发进 `cc_argv`（原来只转发未知级别，
  `-O1/-O2/-O3/-Ofast` 全被吞掉），`-O4` 归一化为 `-O3`（Clang 视其为 deprecated alias）。
- **新门** `work/tools/check-c-opt-flags.sh`（第 **25** 道闸）钉三层：`zig cc` 九级参数表、
  `build-exe` 四模式映射（`-O3/-O2/-Os/-O0`）、以及两条路**端到端跑起来**（转发若弄坏参数列表，
  只有这一层会红）。
- **牙口**：改前用同一个门跑旧编译器 ⇒ `FAIL: 'zig cc -O1' reaches Clang as '-O2', expected '-O1'`；
  `--zig /usr/local/bin/zig`（stock）复现同一条 ⇒ 门读的是真编译器。改后 ⇒ OK。
- **缓存**：独立缓存目录下 O1/O2/O3 三次编译留下 **3 条** C 对象缓存条目（改前共用一条）；
  探针在 O2/O3 下机器码相同，所以判据是缓存条目数与参数表，不是哈希。
- **一处副作用已记**：`addCCArgs` 的另一调用方 `src/libs/wasi_libc.zig` 在 wasi 目标下也拿到
  `-O3`，本仓语料不含该目标。
- **腿的口径（本轮显式收窄）**：只编译 .zig 的语料走不到 `addCCArgs`，所以 `run-tests`/`run-probe`
  无判别力（正例跑了一次 558/558 仅作旁证）；判别层 = 新门 ＋ `run-unit` **70/70**。
  这个口径写进了水线表，避免以后把"跑过全量"误当成"这条路径被验证过"。

| — | D163 | 提案一落地：`addCCArgs` `ReleaseFast` → `-O3`（`.ReleaseSafe` 交叉引用注释改自足）、`zig cc` 全级别转发 ＋ `-O4`→`-O3`；新门 `check-c-opt-flags.sh`（闸 24 → 25，三层：参数表/模式映射/端到端运行），牙口用改前编译器与 stock 双重复现；缓存条目 1 → 3。腿按判别性收窄：门 ＋ 单元 70/70，z 语料不构成证据（已记入水线） |

## D164 撤销 `-O4` 归一化：`zig cc` 原样转发 · 行为 · 低危

D163 初版按提案 §4.2 把 `-O4` 改写成 `-O3`（理由"避免每次 deprecated 告警"）。实测后撤销：

1. **告警是用户唯一的换代信号**：`zig cc -O4 -c` ⇒ `zig: warning: -O4 is equivalent to -O3
   [-Wdeprecated]`（rc=0）；`-Werror` ⇒ `zig: error: -O4 is equivalent to -O3
   [-Werror,-Wdeprecated]`。改写等于替用户决定"不必知道这个拼写已弃用"。
2. **改写一个拼写是没人要求的策略**：`-Ofast`/`-Os`/`-Oz` 都原样转发，只有 `-O4` 例外会让人问
   "为什么单它例外"；别名表归 Clang 维护，写死在 fork 里就多一份要跟上游同步的负担。
3. **它本来就不由我们决定**：cc1 行里两种做法都是 `-O3`，归一化唯一可观测的差别是告警与"缓存键记
   `-O4` 还是 `-O3`"——后者反而更值钱（键记录调用方原话）。
4. **代价讲明白**：既有 `-O4 -Werror` 项目改后会失败（改前静默按 `-O2` 编）。报错直接给出修法，
   而旧行为是既不遵守请求也不告知。

门随之改钉"原样转发"这个性质：`zig cc -O3` 与 `-O4` 在同一隔离缓存里必须留**两条**条目（改写会合
成一条），并带对照——同一拼写编译两次仍是一条，证明计数可信。实测：门绿；`-O3`/`-O4` 两个条目、
重复 `-O3` 不增条目。

| — | D164 | 撤销 `-O4` → `-O3` 归一化：`zig cc` 原样转发（实测 `-O4` 给出 `[-Wdeprecated]` 告警、`-Werror` 下报错并给修法）；门改钉"原样转发"（`-O3`/`-O4` 各一条缓存条目 ＋ 同拼写两次仍一条的对照）；代价（`-O4 -Werror` 项目会失败）已写明。指纹 `0ed17c17…`，25 闸、单元 70/70 |

## D165 上游基线可复现：克隆命令 ＋ pin ＋ 时点对账 · 记录 · 低危

`.git-official` 一直是"本机有就有、没有就量不了"的隐藏依赖（裸 git-dir，`.gitignore` 已忽略它）。
本轮把它变成可复现的 recipe，并且顺手把欠着的合计变成实测值：

1. **recipe + pin**：`git clone --bare --depth 1 --branch 0.15.2`（36 MB、约 1 分钟），pin 是
   `e4cbd752c8c05f131051f8c873cff7823177d7d3`（tag `0.15.2` 指向的 commit，实测 `git ls-remote` 亦有
   `3eac10ac…` 的 tag 对象）。新脚本 `work/tools/fetch-upstream-baseline.sh`：缺则克隆、核对 pin、
   修前置条件、打印合计。
2. **两个静默前置条件**（第一次踩到）：裸克隆 `core.bare=true` 时 `--work-tree` 被忽略；且裸克隆没有
   索引，`git diff <commit>` 据索引判断工作树，索引为空则整树报删除 —— 实测 `0 added / 949986 deleted`。
   修法 `config core.bare false` ＋ `read-tree HEAD`，已写进文档与脚本。
3. **时点对账**（不是"估增量"）：用同一条命令在 `96abf22c` 的树上复现，得到旧记录的 **36 / +3,598 /
   −124**（与本文件 §1 旧表逐位一致），当前 pin 上测得 **39 / +3,759 / −142**；差集是三个新文件
   （`build_runner.zig`、`parser_test.zig`、`Compilation.zig`），逐文件 19 行对账表已进
   `docs/upstream-diff-review.md` §1。派生量随之更新：新增总量 14,530、`z_lower` 占比 73.2%、
   改写强度 3.6%、有删除的文件 17。
4. **纠正一处自造错误**：D162 的 §36 写"36 → 37"，实测应是 39 —— `parser_test.zig` 的 43 行在
   `c5f019c5` 就已落地。已在 §36 标注"增量靠猜正是下次要对账的原因"，而不是悄悄改数。
5. 不进版本控制的理由写进文档：基线可由 URL + pin 重新导出，把可重导出对象塞进仓库只换来一份没人
   review 的 pack；契约是 recipe，不是 pack。源码零改动 ⇒ 指纹仍是 `0ed17c17…`。

| — | D165 | 上游基线可复现：新工具 `fetch-upstream-baseline.sh`（clone ＋ pin 核对 ＋ 两个静默前置条件 `core.bare`/`read-tree`）；合计从"上次时点读数"改为实测 39 文件 / +3,759 / −142（旧 36 / +3,598 / −124 用同命令在 `96abf22c` 树上复现，逐文件 19 行对账）；纠正 §36 的"36 → 37"；派生量更新（14,530 行、73.2%、3.6%）；基线不入库的理由写明（可重导出，契约是 recipe ＋ pin）。源码零改动 ⇒ 指纹 `0ed17c17…` 不变 |

## D166 发射后验证层精读：验什么、漏什么、凭什么可信 · 记录 · 中危（它自己是薄弱点）

详细记录：`docs/sessions/2026-10-26-emitted-body-verifier-reading.md`。要点：

1. **定位纠正**：它不是"第二套 lowering"，不重算计划 / 不重跑 liveness / 不重发射，只从**成品体**上
   重验**关系**。真实职能是"这个形状我证明不了安全 ⇒ 明确拒绝"这条 decline 契约的可执行判据。
2. **验五条**：单次落位、槽对齐声明、支配可见性、未上报操作数记账、drain 已消费（末项是 `ice`）。
   历史证据 5 例（`2026-09-16-handoff-morning.md` §19：4 例同段直读 `z_call` 结果、1 例 `alloc`→
   `store` 漏改），修后 rollbacks 5 → 1。
3. **"成熟编译器没有这层"是错的**（实测行数）：LLVM `Verifier.cpp` 7,758、Swift SIL 7,162、
   V8 2,297、Cranelift 1,963、rustc `validate.rs` 1,565、Go `ssa/check.go` 631；协程 pass 自己更有
   自白 —— `CoroSplit.cpp:1192-1196` 的 `#ifndef NDEBUG` + "we don't entirely trust this pass"。
   本仓分工一致：L1 通用良构由 LLVM Verifier 承担（`check-ir-verifier.sh` 钉住无条件在场，付 0 行），
   L2 z 专属关系 615 行（5.8%）。
4. **四个盲点**：语义错看不见（slot/pc/drain 值）、不可达块豁免、对齐检查只跟 frame 派生指针（口径
   已写明）、**真缺口：`z_lower.zig:8713` 的 `label_block.put` 无存在性检查** ⇒ 两个 `z_label` 共用
   同一 id 时后者覆盖前者，CFG 静默接错块；`pos_of` 的重复检测查的是同一 `Air.Inst.Index` 落位两次，
   抓不到这种。当前 id 由计数器分配（"不可能发生"），但那是**靠构造不靠检查**的假设。
5. **强化计划**：P1 = Debug-only 故障注入（照 `auditPrintedOperands` / `ZIG_CO_AUDIT_AIR_OPERANDS`
   既有先例）＋ 新门逐个注入断言"被指名拒绝"，顺带把 `dup-label-id` 从盲点变成 `gateFail`；
   P2（可选）= 把 Sema 无关半边抽成泛型纯函数，用手写坏体做单测。
6. 源码零改动 ⇒ 指纹仍 `0ed17c17…`；四腿无需重跑（纯文档落账）。

| — | D166 | 发射后验证层精读：定位纠正（结构检查器 + decline 契约的判据，不是第二套 lowering）；验 5 条 / 漏 4 类（语义错、不可达豁免、对齐跟随边界、**`label_block.put` 重复 label id 的真缺口**）；上游验证器实测（LLVM 7,758 / Swift 7,162 / V8 2,297 / Cranelift 1,963 / rustc 1,565 / Go 631，`CoroSplit` 自白）；P1 注入闸 ＋ P2 纯函数抽取计划。源码零改动 ⇒ 指纹 `0ed17c17…` |

## D167 参考扫描窗口的类型派生（P3）：可行，但消不掉映射表 · 记录 · 低危

记录而非实施。目标：把 `payload_window` 从"每 tag 一个字节宽度"升级为"每 tag 的 ref 字段区间表"。

1. **生成器可以很简单**：`collectUnenumerated`（`z_lower.zig:2743`）已在 comptime 断言"含 `Ref`
   的字段必须是成员的**直接**字段，`Index` 字段必须属具名容器集合"，违反即编译失败 ⇒ 字段图里只有
   直接 `Ref` 字段，`@offsetOf` 遍历足够。
2. **收益是消灭一类假命中**：union 成员写入不清尾部字节，按 `@sizeOf(member)` 全扫会读到上一条指令
   遗留的编码；针（bit 31 ＋ 索引 < `live_count`）恰好会被"遗留的真 ref"满足 ⇒ 假命中 ⇒ 无谓
   decline（ReleaseFast 形态下已实测出现过跨字段拼接）。精确区间后该类假命中在结构上消失。
3. **但"纯类型推导"消不掉手写表**：`Air.Inst.Data` 是**非 enum union**，tag 不携带成员，tag → 成员
   映射只存在于 `Air.zig` 的 per-tag 文档注释；当前仅对 4 个更窄成员（`no_op`/`un_op`/`ty`/`repeat`）
   维护 35＋8 行覆盖表，门 `check-air-data-lockstep.py` 用那份文档反推集合做锁步。准确形态因此是
   **"按成员算精确区间（约 40 个成员）＋ tag → 成员映射表（约 221 行，由既有门校验）"**。
4. **顺序**：P1（注入闸）→ 修 `dup-label-id` → P3 →（视需要）P2。源码零改动 ⇒ 指纹 `0ed17c17…`。

| — | D167 | P3 记录：参考扫描窗口改类型派生 —— comptime 生成器简单（`collectUnenumerated` 已禁嵌套形状）、收益是消灭"尾部未初始化字节"类假命中，但**消不掉** tag → 成员映射表（`Air.Inst.Data` 非 enum union，映射只在 `Air.zig` 文档里），准确形态 = 精确区间（约 40 成员）＋ 221 行映射表（既有门校验）。顺序 P1 → `dup-label-id` → P3 → P2。源码零改动 ⇒ `0ed17c17…` |
| `45b8f877` | D168 | **参考扫描的交叉验证精度复核 ＋ `dup-label-id` 盲点修复**。验证层档（`docs/sessions/2026-10-26-emitted-body-verifier-reading.md` §5.4）记下第四个盲点：`verifyEmittedBody` 用 `label_block.put` 收集 label id，第二个同 id 的 `z_label` **静默覆盖**第一个，所有引用该 id 的分支于是走到错误的块，由该块得出的支配结论随之错；而查重复的那段探针比较的是 `Air.Inst.Index`（两个 label 是两个不同指令），对这类重复完全失明。修复：`getOrPut` ＋ `found_existing` ⇒ `gateFail("duplicate z_label id")`。**判据**：id 来自单一计数器，重复说明**计数器**错了（是 pass 的错，不是程序的），采用 decline 会把编译器 bug 报成“不支持这个形状”；这也与 `branchTargetBlock` 在同一区域对“分支指向不存在的 label”的处理一致。**牙已实测**：把 `after_label` 的值钉成 0 后，真实的 `loop` 体编译 abort 并打出 `gate-guaranteed invariant violated: duplicate z_label id`；撤掉钉子后指纹精确回到四腿树 `45b8f877`（558/558、70/70 ＋ 25 闸、70/70、12 探针 ＋ 1 例文档化崩溃） |
| `750f72f1` | D169 | **验证器的拒绝变成可判读的，并证明它会开火（P1）**。缺陷：`verifyEmittedBody` 每个拒绝点只 `log.debug("decline step=...")` 就 `return false`，**从不**告诉 `decline`，于是用户报文一律是漏斗兜底名 `"emit"`——而 `emit_shape` 变体的 doc 自己写着“carries the name of whichever of the emitter's refusal steps stopped, because a message that named only the kind could not tell them apart”。四个点（`duplicate`、`missed-ref`、`dominance`、`slot-align`）现已交给 `declineMark`（first-cause-sticks，`walk_unsupported` 仍优先）。**同处一个语义错误**：walk 的 `ok=false` 既表示“tag 解不出”，也表示“操作数在该使用点不可见”，而该点一律 `markWalkUnsupported` ⇒ 把**支配失败**报成“不支持这个指令”，读者会去找缺失的特性而不是错序的体。原代码已有扫描（找哪个候选不可见）却跑在打标**之后**；现改为先扫、由扫描结果选名字。**仪器**：注入点 `mutateEmittedBody`（照 `auditPrintedOperands` 形状：`comptime enable_debug_extensions` ＋ `ZIG_CO_ZVERIFY_MUTATE`），四种植入 `duplicate`／`drop-label`／`dominance`／`align`；新门 `work/tools/check-zverifier-teeth.sh` 逐个断言“被**指名**拒绝”＋ 无注入时必须编过并**跑过**。**牙的实测**：`--zig /usr/local/bin/zig`（不认该变量）⇒ 门在第一个注入上 FAIL；本仓编译器 ⇒ 四种植入分别打 `emit-verify-duplicate`／`branch target without a label block`（ICE）／`emit-verify-dominance`／ `emit-verify-slot-align`，控制组 `n=3` 跑通。闸 25 → **26**。**边界**：`dup-label-id` 无法经注入点造（label id 在 `air_extra`，要改就得污染整条 AIR），其守卫的证据是源码变异（D168） |
| 未做（调研后否决） | D170 | **P3（参考扫描窗口改类型派生）调研后否决**——交接档把它列为第 3 步，我原也同意做，三条证据把判断翻了过来。**设想**：`payload_window` 从“每 tag 一个字节宽度（`@sizeOf(member)`）”升级为“每 tag 的 ref 字段精确区间”，约 40 个成员算区间 ＋ 约 221 行 tag→成员映射表（由 `check-air-data-lockstep.py` 校验）；收益是消灭“成员尾部未初始化字节”的假命中 ＋ 扫描更便宜。**证据一（结构）**：假命中要求解码出的 u32 通过 `Air.Inst.Ref.toIndexAllowNone`，而它只接受 **bit 31 置位**且非 `.none` 的值（`Air.zig`）。最常见的成员 `ty_pl{ ty: Ref, payload: u32 }` 两个字段都是 bit31=0——`ty` 是 `InternPool.Index`（< 2^31），`payload` 是 extra 下标——**所以最常见成员结构上不可能假命中**。含真 `Ref` 的成员（`bin_op`/`pl_op`/`un_op`）扫到的是真 ref，walk 会报告。**证据二（实测）**：四个代表性用例（`control-yield-in-loop`、`perf-wide-arms-400`、`many-stations-wide-dispatch`、`stress-mix-everything`）命中数全为 **0**；历史日志里搜到 20 个含该报文的文件，**全部是 zig 缓存里存的 `z_lower.zig` 源码字面量**，不是运行时输出（即仪器差点被自己的源码骗过——这是第五次同类教训）。**证据三（性能）**：`scanUnreportedRefs` 每 `lowerBody` 一次、扫整个函数 AIR，成本是 **O(z_fn 数 × air_len)** 而非 O(body²)；`perf-wide-arms-400`（801 AIR bodies）基线 3.6 s，该扫描量级远在噪声之下。**结论**：收益≈0，代价是 221 行表 ＋ 该表本身要进门（增加被守面积）。把它留给**实证驱动**：真观测到假命中再加精确区间，那时才有驱动依据 |
| 未做（自检无发现） | D171 | **26 道闸自检：无重复、无失效；修掉一处读数形状**。方法与读数：① 逐门收集读数量级（全部有实质，无一空转）——annotation `cases=70`／duplicate-diag `logs=70`／guard `guards=49 covered=37`／zon `fixtures=3`／ir-verifier `sites=2`／section-map `sections=17`／glossary `anchors=86`／source-doc-refs `171 source file(s), 216 doc(s)`／operand-audit `902 insts over 6 pins`／air-data `tags=221 narrow=35 cited=8 arms=194`／walk `tags=221 visit=217`／terminator-arms `11 consulting, 3 skipping`／zir-data `25 fields, 25 members`／borrows `85 impure scopes`／zverifier-teeth `4 injections`。② **重复嫌疑**（21 `check-air-data-lockstep`／22 `check-walk-lockstep`／24 `check-tag-placement` 都碰 `visit` 的臂）**查证不成立**：三者判据来源不同——22 对**上游 `Air/Liveness.zig`**、21 对**`Air.zig` 文档 ＋ window 表**、24 对 **`emitBody` 的臂**（不读 `visit`）。21 与 22 都读 `visit` 但读**不同方面**（成员 vs 槽）。③ **失效嫌疑**（`check-spec-refs.py` 读数 `0 over 0 (file,section) pair(s)`，像空转）**查证为误**：它是棘轮，允许列表已空、零引用正是目标状态；实测加一行 `// spec 5.2` ⇒ 门红并指名文件行号与要求（exit 1）。**处置**：该读数形状确实会误导（`all allowlisted` 在零条时语义是错的），已改报 `none in the corpus, allowlist empty (that is the target state)`；改后重验红路径不变。**一并记录的信息缺口**：26 道门里 **13 道**的 doc 未写“牙已验证会红”（不是缺陷，是记录缺口；本轮实测了 `check-spec-refs.py` 与 `check-zverifier-teeth.sh` 两道） |
| `afc2e802` | D172 | **三个上游文件的注释普查：1 个发现**。范围先量后定：`Zcu.zig` 4,923 行/820 注释、`Air/Liveness.zig` 2,080/159、`Air/Legalize.zig` 2,925/153，共 46 个 ≥5 行块；对上游基线 `e4cbd752` 的足迹是 **+154/−0**（纯新增，未改任何上游行）⇒ 普查对象锁定这 154 行（978 行上游注释不是本仓责任）。**机械筛（五维中的三维）**：backtick 失效引用 13 条**全为假阳性**——`b`、`x`、`b.instructions`、`a.extra` 是参数名；冗余 0；计数陈述 22 条均为自然语言（如 `one of the inputs`），非结构断言。**逐行核对通过**：① 注释反复依赖的前提“analysis runs every job as `PerThread.Id.main`”成立——`processOneJob` 全仓唯一调用点在 `performAllTheWork` 主循环（`Compilation.zig:5017`），而 `workerUpdateFile` 虽在 thread pool 上跑并 `activate(@enumFromInt(tid))`，只做 AstGen 不跑 Sema；② `z_ctx_validated` 称“the three readers are semantic assertions” **准确**（`z_lower.zig:688/1442/5272`）；③ `assertSafetyTagLayout` 的“two probes use different fields”与代码一致（`pl_node` vs `pl_tok`）。**发现**：`Air/Legalize.zig` 的 `legalizeBody` 把 9 个 tag 收进一个 `=> {}` 臂，两行注释分别解释了residue（6 个）与 `z_br`/`z_condbr`，**`z_label` 两类都不属于**——它既不是被 pass 展开的 pseudo，也不是 terminator。改为按 `Air.zig` 已有的两个谓词命名两类（`Air.isZResidueTag` / `Air.isZPlantedTag`），读者可据此 grep；判据来自 `Air.zig:1919/1927`。**查证为合理的重复**：`Air/Liveness.zig` 同一段 4 行注释出现两次（L688 `analyzeInst`、L990 另一函数），两个函数各自需要，读者可能只读其中一处，故保留而非改成交叉引用 |
| 无代码改动 | D173 | **其余 36 个上游侵入文件的注释：0 个新发现**。范围：对基线 `e4cbd752` 全仓 **39 文件 / +3,760 / −142**；其中我们新增的注释行 **1,140 行**（`Sema.zig` 444、`codegen/llvm.zig` 160、`AstGen.zig` 114、`Air.zig` 103、`Zir.zig` 66，五个文件占 78%）。**方法（三层，不是逐行）**：① 机械筛三维（backtick 失效引用 21 条／冗余 6 条／计数陈述）——失效引用**全为假阳性**，是泛型占位符（`T`/`A`/`B`/`S`/`N`）、参数（`a`/`b`/`r`）、语法标记（`_`）、slice sentinel（`s`）；冗余 6 条里 4 条是 TODO 或探针把代码行当注释，其余是上游注释不在范围内。② **最易腐烂的三类声明逐条核**（这是本轮的主体）：**结构数字** —— `llvm.zig` “three no-return arms ... the other two being `br` and `repeat`” **准确**（`br`/`repeat`/`switch_dispatch` 直接 return，`cond_br`/`switch_br`/`loop_switch_br`/`loop` 四处调用 `zTerminatorFollowedByLabel`）；`Air.zig` “the LLVM backend ... gives the three planted tags real arms” **准确**（`.z_label` L5273、`.z_br` L5219、`.z_condbr` L5224 各有臂）；`Sema.zig` “three layers (zirCall, zirBuiltinCall, analyzeCall)” **准确**（三个函数都在）；`Zcu.zig` “the three readers are semantic assertions” **准确**（`z_lower.zig:688/1442/5272`）。**跨文件符号** —— `Block.wantSafety`/`Block.wantSafeTypes` 都在（`Sema.zig:546/550`）、`resolved_ret_ty` 确在 `analyzeCall` 内（L8913）、`std.ztask.ActorRet` 变体序 `yielded`=0/`done`=1 与注释一致、`Air.isZResidueTag`（6 个）与 `Air.isZPlantedTag`（3 个）如注释所述分工。**时间性声明** —— 全仓仅 7 条含 `today`/`currently`，其中 5 条依赖同一前提“analysis runs every job as `PerThread.Id.main`”；该前提**实测成立**：`processOneJob` 全仓唯一调用点在 `performAllTheWork` 主循环（`Compilation.zig:5017`），而 `workerUpdateFile` 虽在 thread pool 上跑并 `activate(@enumFromInt(tid))`，只做 AstGen 不跑 Sema。`build.zig` 的“only `-Donly-c` turns it off”与 `orelse !only_c` 一致。③ 大文件**首行扫描**（887 行 / 78%）确认每条注释都在讲机制而非复述代码。**覆盖边界（诚实）**：不是逐行读完 1,140 行，而是“结构化核对 ＋ 可腐烂声明逐条核 ＋ 全量首行扫描”；剩余约 250 行小文件注释只经过机械筛与首行扫描 |
| `333ce50f` | D174 | **`AllocDemote.later_segment` 改名 `different_segment`：名字比判据窄**。触发点是从外面读这段代码时被误导：判据写的是 `if (user_seg != alloc_seg)`，而理由是 `later_segment` —— **不等**，不是**更晚**。在发射顺序里 container 的 child body 先于其后的成员落位，所以 `user_seg < alloc_seg` 是真实形状（那时日志写 `later_segment`，而 use 在**更早**的段）；保守方向没错，但读日志的人会以为只有更晚的段才降级。**改动**：变体名（3 处：声明 ＋ `first` 赋值 ＋ `fired.insert`）＋ 变体 doc 写明 `an inequality, not an order test` 并解释 child body 的先落位。**活文档同步**（AGENTS.md：改名要扫全仓，只有 dated snapshot 豁免）：`docs/review-zlower.md` ×2（`.local` 兜底描述、七变体清单）、`docs/zpass-final.md`（**规格契约** 读它的指令与它同段，否则 …）、`docs/zpass-perf-baseline.md`（理由分布读数行）—— 后者的**数值仍是当时测得的**，只有名字同步。**冻结豁免**：`docs/sessions/**` 6 个文件保留旧名（dated snapshot，AGENTS.md 明文豁免）。**工具**：`work/tools/rename-identifiers.py`，需 `--allow-undeclared` —— 它的声明检查只认 `fn`/`const`/`var`，enum 变体是裸标识符加逗号，不在其内；这是工具的能力边界而非纪律松动，故用 grep 补上声明存在性的证明（L6524 声明、L6615/6616 使用 = 3 处，与工具报的 3 处一致）。**安全性先查后改**：`reason=` 名字不被任何门读取（`check-carrier-reach.py` 只用 `loop_carried`）、`frame-bytes-census.py` 的 `DEMOTE_RE` 是 `reason=(\w+)` **通配**抓取 ⇒ 改名自适应。**验证**：`--verify-sweep later_segment --except docs/sessions/` ⇒ `OK 21260 files`；`fmt --check` ＋ `ast-check` 通过；水线 `333ce50f7461574edd23fda1b043599ab7e249ebcd9890157d7c9c4c4ddcb66e`；四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋ 1 例文档化崩溃 |

## D175 门的牙：13 道没有红路径实证的闸，逐个用污染输入证明会红 · 一次性审计 · 无语义改动

动机：D171 的自检发现 26 道闸里有 13 道只有"绿过"，没有"被观测到红过"的证据 —— 而绿不
区分"读代码的检查"与"总返回成功的检查"。方法：每道闸污染**一个**输入，要求 ① 退出码非零
② 报文点到**预期规则**（不是崩溃/无关错），然后把输入还原；全程不碰源码语义，指纹
`333ce50f…` 不变。

四类注入路径（闸对输入的开放程度不同）：路径参数（`audit-borrows.py`、两个 lockstep 闸、
`--file`/`--glossary`/`--root`）、临时根目录（两个 doc 闸）、日志目录（两个诊断闸）、就地植入后还原
（ZON fixtures，闸自己定位路径）。

| 闸 | 污染 | 观测到的报文 |
|---|---|---|
| `audit-borrows.py` | 追加 `const stolen_handle = body_handle.get();` | `bound_get CHECK! line@… bound get() result` |
| `check-air-data-lockstep.py` | `.alloc` 覆盖行 `"ty"` → `"bin_op"` | `alloc: table says bin_op, Air.zig documents ty`（并 `override says …`） |
| `check-walk-lockstep.py` | `.atomic_load` 臂读成 `.reduce` | `atomic_load: visit reads reduce, liveness reads atomic_load` |
| `check-body-container-lockstep.py` | `container_tags` 去掉 `.dbg_inline_block` | `container_tags is missing containers the walk knows: dbg_inline_block` |
| `check-tag-placement.py` | `non_register_tags` 加 `.breakpoint` | `non_register_tags members with no arm in emitBody: breakpoint` |
| `check-zir-data-lockstep.py` | `FieldEnum` 删 `pl_node` | `Data/FieldEnum are not in lockstep (25 fields, 24 members)` |
| `check-glossary-anchors.py` | 锚点 `emitDriveSequence` → `…Gone` | `stale anchor: emitDriveSequenceGone` |
| `check-ir-verifier.sh` | `assertions_on` → `false` | `ir verifier: FAIL -- the flag is set to false somewhere …` |
| `check-source-doc-refs.py` | 临时根里注释写 `docs/design.md` | `doc reference in source: …/planted.zig:1: design.md` |
| `check-spec-refs.py` | 正例目录里种 `// spec 5.2` | `new spec reference: tests/zz-teeth-spec-ref.zig spec 5.2 (line 1)` |
| `check-zon-z-keywords.sh` | 负例 fixture 换成正例内容 | `zon-z-call.zon: expected a refusal, exit 0` |
| `check-reject-annotations.sh` | 真实 reject 日志删掉 `error:` 行 | `annotation check: FAIL … matched=0 mismatch=1` |
| `check-duplicate-diagnostics.sh` | 真实日志里把同一 `error:` 行再印一次 | `duplicate diagnostics check: FAIL  duplicate(s)=1 over 1 log(s)` |

**读数**：13/13 都在污染后红，且报文点名预期规则（无一是崩溃或无关错）。此后输入全部还原，
`git status` 干净。

**固化为工具**：`work/tools/gate-teeth-sweep.sh`（不进 `run-reject.sh`，理由写在头注释里：每个
case 依赖它守住的那行源码，行移动就要跟着改 —— 这个成本属于审计，不属于矩阵）。没有
`work/log/run-reject` 时两个日志闸 **skip 并报 skip**，不伪装成 pass。

**边界**：这是"闸会对它声称的输入响"的证据，不是"闸覆盖完整"的证据；后者由各闸自己的盲区小节
（`check-spec-refs.py`、`check-source-doc-refs.py`、`check-glossary-anchors.py` 等）声明。
| `333ce50f` | D175 | **13 道闸的牙逐个实测**：污染一个输入 ⇒ 要求非零退出 ＋ 报文点到预期规则 ⇒ 还原。13/13 红且指名（`bound_get`／`alloc: table says bin_op…`／`atomic_load: visit reads reduce…`／`container_tags is missing…`／`non_register_tags members with no arm…`／`(25 fields, 24 members)`／`stale anchor: emitDriveSequenceGone`／`ir verifier: FAIL -- the flag is set to false`／`doc reference in source`／`new spec reference`／`expected a refusal, exit 0`／`matched=0 mismatch=1`／`duplicate(s)=1`）。输入全部还原、`git status` 干净、指纹不变。固化为 `work/tools/gate-teeth-sweep.sh`（手动，不进矩阵：case 依赖被守的那行源码，行移动需同步改） |

## D176 spills 侧的按需比率：候选 8,365 → 槽位 207（2.5%），槽位复用的战场不在 spills · 源码小改 ＋ 全量实测 · 低危

动机：交接档把"spills 侧加一条比率读数"列为下一步（小、可量化、为槽位复用提供判据）。此前只有
`frame bytes: spills=<字节>`，没有"多少定义被判定需要槽位"的分母，所以"按需省了多少"无法量化。

实现（`work/zig-src/src/z_lower.zig`）：

- `spillAnalyze` 数**候选**：`registerValue(tagOf(def))` 且 `seg_of` 有值的定义，记进
  `SpillPlan.candidates`；`PlanRun.reset` 清零。
- 读数打在 **`Layout.init` 落槽处**，不是分析处：计划重建（spawn 展开后）会用**相等的集合**重跑
  `spillAnalyze`，打在分析处会把一个体算两次，而这个比率正是槽位复用论证要用的数。
- 形状：`spill promotion: defs=<候选> slots=<已得槽位>`，仅当 `candidates > 0` 时打；`slots` 取
  `spill.defs.items.len`（一个 def 一个槽位）。
- `frame-bytes-census.py` 新增一节（`SPILL_RE`）与自检：`slots > defs` 立即退出（读错了要响）。

实测（`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh`，轮次 `run-tests-1027-110039`，
558 例）：

| 量 | 值 |
|---|---|
| 候选 | **8,365**（989 个 planned body / 552 例） |
| 槽位 | **207（2.5%）** |
| 留寄存器 | **8,158（97.5%）** |
| `spills` 组字节 | **1,260 / 12,207（10.3%）**，均帧 **1.3 B**（993 帧） |

**判断（回答交接档第 4 项"槽位复用，先确认收益"）**：只做 spills 的槽位复用，天花板是这 1,260 B
（全帧 10.3%、均帧 1.3 B）；而 97.5% 的候选根本没进帧。**槽位复用若要做，主战场是 `locals`
（3,753 B / 30.7%）**，而 locals 侧缺同形状的"候选 vs 槽位"分母 —— 那是下一个要补的读数，不是本文
的结论。这条判断把"要不要动帧版式"从直觉变成了可比的数字。

**水线**（本机，指纹 `0233bea0…`）：正例 **558/558**（含一轮 `--debug-log` 跑）＋ 拒降 **70/70 ＋ 26 闸**
（`zverifier teeth OK` 用新二进制重跑）＋ 单元 **70/70** ＋ 探针 12 PASS ＋ 1 例文档化崩溃。
| `0233bea0` | D176 | **spills 按需比率读数**：`SpillPlan.candidates` ＋ 落槽处 `spill promotion: defs=… slots=…`（不在分析处打：计划重建会重算），`frame-bytes-census.py` 新增该节与自检。实测 **8,365 → 207（2.5%）**、97.5% 留寄存器；`spills` 组 1,260 B / 12,207（10.3%，均帧 1.3 B，993 帧）。结论：只做 spill 槽位复用的天花板 = 全帧 10.3%，主战场在 `locals`（3,753 B / 30.7%，缺同形状分母）。四腿 558/558 ＋ 70/70 ＋ 26 闸 ＋ 70/70 ＋ 12 探针 ＋ 1 崩溃 |

## D177 locals 侧的按需比率：926 候选 → 537 槽（58.0%），槽位复用的规模在 locals 不在 spills · 源码小改 ＋ 全量实测 · 低危

动机：D176 把 spills 侧变成了比率，结论是"只做 spill 槽位复用天花板 10.3%"，于是要看 locals 侧
—— 但它缺同形状的分母（站结果／容器／allocs／resume 各有自己的阶梯行，没有合计）。

实现（`work/zig-src/src/z_lower.zig`，`reportTierCensus` 末尾）：

- 候选 = `pseudo_target.count()` ＋ `station_slot_req.items.len` ＋ `value_blocks.items.len` ＋
  `alloc_insts.items.len` ＋ `yield_slot_req.items.len` ＋ `loop_switch_slot.count()`。
- 槽位 = `station_slot` ＋ `block_slot` ＋ (`alloc_insts` − `alloc_stack`) ＋ `yield_slot` ＋
  `loop_switch_slot`。
- 形状：`local promotion: defs=<候选> slots=<槽位>`，`candidates > 0` 时打；`frame-bytes-census.py`
  新增该节 ＋ `slots > defs` 自检。

**两次修正都来自"与阶梯行对账"**（这条读数最值得留的部分）：

1. 第一版站结果只数 `pseudo_target` —— 它只装**直接投递**的那一档；改用 `station_slot_req` 又漏掉
   直接档。正确是**两者相加**：`pseudo_target`（直接）＋ `station_slot_req`（要槽位的，随后分栈/帧）。
   证据：`t_arraylist-local-cross`（direct=0／stack=2 ⇒ 漏 2）与 `t_branch-promote-if-else`
   （direct=2／stack=0 ⇒ 漏 2）分别把两个方向暴露出来。
2. 对账口径是"四条阶梯线的候选/槽位之和"，与聚合行比：**911 / 522 vs 926 / 537**，差额
   **15 / 15** 恰是循环 switch 那一档（没有自己的阶梯行，且只有帧档）。差额相等 ⇒ 聚合没有漏掉
   第二个未登记的阶梯。

实测（`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh`，轮次 `run-tests-1027-115942`）：

| 阶梯 | 候选 | 槽位 | 未进帧 |
|---|---|---|---|
| `alloc` | 437 | 391 | 46（栈） |
| 站结果 | 306 | 81 | 225（栈 177 ＋ 直接 48） |
| 值容器 | 109 | 43 | 66（栈） |
| resume 值 | 59 | 7 | 52（直接） |
| 循环 switch | 15 | 15 | 0 |
| **合计** | **926** | **537（58.0%）** | **389（42.0%）** |

帧字节（同轮，993 帧）：`locals` **3,753 B / 12,207（30.7%）**、均帧 **3.8 B**；一个本地槽平均 ≈7.0 B。

**判断（槽位复用）**：规模在 locals（537 槽 / 3,753 B），spills 只有 207 槽 / 1,260 B。但本读数
**不回答"复用能省多少"**：那需要槽位生命周期的重叠信息（哪些槽区间不相交），这一层还没有读数；
不要把槽位数当收益。若要做复用，下一个读数是"每帧最大同时在用槽位数"。

**水线**（本机，指纹 `0ee93a9c…`）：正例 **558/558** ＋ 拒降 **70/70 ＋ 26 闸**（`zverifier teeth OK`
用新二进制）＋ 单元 **70/70** ＋ 探针 12 PASS ＋ 1 例文档化崩溃。
| `0ee93a9c` | D177 | **locals 按需比率**：`local promotion: defs=… slots=…` 覆盖站结果／容器／allocs／resume／循环 switch 五档，`frame-bytes-census.py` 新增该节与自检。全量 **926 → 537（58.0%）**，389（42.0%）未进帧；`locals` 组 3,753 B / 12,207（30.7%，均帧 3.8 B）。两次修正来自与阶梯行对账：站结果候选 = `pseudo_target`（直接）＋ `station_slot_req`（要槽位）；合计与四阶梯之和差 15/15 = 循环 switch 档（无独立阶梯行）。判断：复用规模在 locals，但重叠信息还没有读数。四腿 558/558 ＋ 70/70 ＋ 26 闸 ＋ 70/70 ＋ 12 探针 ＋ 1 崩溃 |

## D178 槽位复用的上界：整个语料最多 942 B，80.6% 的 body 只有 0 或 1 个本地槽 · 源码小改 ＋ 全量实测 · 结论：不做

动机：D176/D177 给出了两侧的候选→槽位比率，但"复用能省多少"仍缺一个数。完美复用的**上界**不需要
生命周期分析：每帧至少留一个槽，所以省下的字节 ≤ `locals_bytes - max_slot_bytes`。

实现（`reportTierCensus`，同一行内补齐）：`local promotion: defs=… slots=… frame_fields=… bytes=…`
`max_slot=…`。`bytes`/`max_slot` 从 `layout.frame` 的 locals 区间逐字段 `abiSizeSema` 求得
（区间终点按 spills → child → 组尾的顺序取，与 `reportFrameBytes` 的分组一致）。

**三处对账（工具内置，不符即退出）**：

1. `slots == frame_fields`：537 / 537，494 body 零不符 ⇒ 五个台阶之外没有 `appendLocal`。
2. 槽字节合计 3,753 = `frame bytes: locals=` 3,753 ⇒ 两个读数在量同一批字节。
3. 与四条阶梯线之和比：911 / 522 vs 926 / 537，差额 **15 / 15** = 循环 switch 档（无独立阶梯行）。

实测（`run-tests-1027-122644`，558 例 / 993 帧）：

| 量 | 值 |
|---|---|
| 复用上界 | **942 B**（494 body）＝ 均 1.91 B/body、0.95 B/帧 |
| 0 或 1 个本地槽 | **398 / 494（80.6%）** |
| 槽数分布 | 0:145、1:253、2:63、3:24、4:3、5:2、8:1、10:1、16:1、30:1 |

**结论**：槽位复用从待办移除。上界已小于 1 B/帧，真实值只会更小（重叠、大小/对齐兼容都只会进一步
压缩）；80.6% 的 body 连共享的机会都没有。若重开，需要的证据是语料形状改变，不是更细的读数。

**水线**（本机，指纹 `d60efd11…`）：558/558 ＋ 70/70 ＋ 26 闸 ＋ 70/70 ＋ 12 探针 ＋ 1 崩溃；
13 闸牙 sweep 13/13。
| `d60efd11` | D178 | **槽位复用上界实测（结论：不做）**：`local promotion` 补 `frame_fields`／`bytes`／`max_slot`；上界 = `bytes - max_slot`，全语料 **942 B**（494 body，0.95 B/帧），**80.6% 的 body 只有 0 或 1 个本地槽**。三处对账入工具：`slots == frame_fields`（537/537）、槽字节 == 帧表 `locals`（3,753）、与四阶梯之和差 15/15（循环 switch 档）。四腿 558/558 ＋ 70/70 ＋ 26 闸 ＋ 70/70 ＋ 12 探针 ＋ 1 崩溃；闸牙 sweep 13/13 |

## D179 验证器弧线的两项待定按判据结案：P2 与语义 oracle 都不做 · 仅文档 · 无风险

用户 2026-10-27 决定：两项都不做。记在这里是因为它们此前以"仍待定"挂在
`docs/sessions/2026-10-26-emitted-body-verifier-reading.md` §8 的 3/4 位。

**P2（Sema 无关半边抽成泛型纯函数 ＋ 手写坏体单测）—— 不做**。这半边没有已知缺陷；抽取的收益只是
可测性，而 558 例端到端语料 ＋ 验证器 ＋ 注入闸已经在压它。抽取还要维护**第二套计划形状**（手写坏体
必须跟真实计划同形），与 D170 否决 221 行表的理由同型：维护面涨、判别力不涨。
**重开判据**：在 CFG／idom／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用。

**语义 oracle（解释 plan 对照发射体）—— 不做**。它要 1–2k 行、等于计划语义的第二实现；能抓的四类
（丢标签／形状不符／支配／对齐）已由验证器＋四种植入（D169）＋13 道闸牙（D175）覆盖，且**没有任何
它独有的错误类被命名**。**重开判据**：先点出一个编译期＋执行测试都抓不到、只有独立解释器能抓的错误类。

至此验证器弧线的四个决定点全部有结论（1/2 已实施，3/4 按判据否决，P3 见 D170），不再有"待定"项。
| `8dd56954` | D179 | **验证器弧线结案**：P2（纯函数抽取＋坏体单测）与语义 oracle 均按判据**不做**（用户 2026-10-27 决定），各留重开判据；连同 D170（P3 否决），§8 四个决定点全部有结论，无"待定"。仅文档 |

## D180 leaf/compositor 已不是 lowering 分支：代码核对一致，残留只有措辞与一个标识符 · 只读核对 · 低危

核对问题（用户提出）：`z_lower` 里是否还有 leaf 与 comp 的区分？答案：**没有分支，只有"计划里有没有
child"这一结构差异**。证据：

- `ZFnRecord`（57）只有 `is_z_fn` ＋ 六个 pseudo 计数 ＋ `lowered`，没有 kind/leaf/comp 字段。
- 唯一入口 `zLowerFnBody`（1425），调用点一处（`Zcu/PerThread.zig:3038`）；两相流水线吃下全部形状。
- `leaf` 作为标识符 0 处；`\bcomp\b` 的 35 处命中里 31 处是 `zcu.comp` 族（Compilation，与组合子
  无关）、4 处是注释；另有 `compChildCall`（声明＋调用 2 处，下表的唯一标识符残留）。
- 结构差异只有 child：`LowerParams.child_ty: ?Type`（7529，"Null for a leaf body"）、`ChildSlot.ty`
  默认 null（9642）、`FrameLayout.has_child/child_start`；`child_ty` 的唯一来源是 `z_call` 站点
  （9653/10746）。即 leaf ＝ 计划里没有 `z_call` 的 z_fn，不是另一种体。
- 仍然真实的区分是**混用禁令**（1514：`z_yield_count > 0 && z_call_count > z_spawn_count` ⇒ ice），
  那是 spec §1.1 的**源码分类约束**，不是 lowering 路由。

残留（措辞层面，非功能）：

| 位置 | 内容 | 判定 |
|---|---|---|
| `z_lower.zig:1837`、`7828` | 标识符 `compChildCall`；段头 "Composite call and union helpers"；doc "Synthesize a compositor child call" | **唯一标识符残留**，改名候选：`synthesizeChildCall` |
| `949` | "every comp domain gates on this" | comp 已退役，改述"每个 z_fn body" |
| `2982`、`3140` | "comp switch container" | 8 月旧词，读者无法解码 |
| `4616` | "compositor/root boundary" | 同上，改述 actor 边界 |
| `7661` | "A comp cannot / An actor can" | 语义对（只含 `z_call` 的体），词已退役 |
| `4966` | "registers the frame through the leaf hook" | **机制名已不存在**（无 leaf hook；现行即 `zLowerFnBody`） |
| `Zcu.zig:191` | "inlined compositor child frames" | 同上，改述 child frame |
| `z_lower.zig:81` | "leaf sites stay untouched" | 歧义（此处想说的应是"无需 decline 的站点"） |

文档侧一处**失效**（不是措辞问题）：`docs/zpass-port-checklist.md` §3 写"三处 emit-listed-else-drop：
`grep -n "else => {},"` 定位 leaf 首段／comp top-kept／prologue 三处"。实测该 grep 现在命中 **12 处**，
且 `top_kept` 在代码里 **0 处**、不存在 leaf/comp 两个发射段。现行对应物是
`non_register_tags` 集合 ＋ `check-tag-placement.py`（D175 有牙证据）。下次上游拉取会按这条失效指引
做事，应重写。

不变项：`docs/zpass-final.md` §1.1 的 compositor/leaf 是**源码形状分类**（混用禁令），仍然有效；
`docs/zpass-glossary.md` 已写明"不再是 lowering 路由"，与代码一致。

**处置（2026-10-27，用户批准清理）**：

1. `compChildCall` → `synthesizeChildCall`（`rename-identifiers.py`，声明＋调用共 2 处；**该名在 D181
   再改为 `appendChildCall`**，理由见 D181 的动词家族对照）；段头改
   "Child call and union helpers"。
2. 上表 8 处注释重写；`Zcu.zig:191` 的 "compositor child frames" 改 "child frames"；
   `zpass-glossary.md` 两行（hidden args 锚点改新名、prologue 锚点去 "leaf/comp"）。
3. `zpass-port-checklist.md` §3 改为：`grep 'else => {},'` 逐处定级（fail-closed 通过／fail-open
   必须显式 reject），未列出标签由 `non_register_tags` ＋ `check-tag-placement.py` 兜底。

**门抓到的（值得留）**：改名后 `check-section-map.sh` 立刻 FAIL ——
"entry 3 disagrees: map line 19 says 'Composite call and union helpers', banner line 1833 says
'Child call and union helpers'"。我只改了 banner、没改文件顶部的导航图，这正是该闸存在的理由；
"没改逻辑"不等于"不用跑门"。已同步两者，闸转 OK（sections=17）。

**sweep 的合法豁免**（叙述旧名的历史行，与 D174 的 `later_segment` 同例）：

```bash
python3 work/tools/rename-identifiers.py --verify-sweep compChildCall \
    --except docs/sessions/ --except docs/archive/ --except docs/review-zlower.md \
    --except docs/discussions/
# sweep: OK  21223 file(s) scanned, no occurrence of: compChildCall
```

**验证**（用户裁定：无逻辑改动 ⇒ build ＋ 抽样即可）：build OK；抽样 **113/113**
（`zcall spawn drain cancel`）；`run-reject.sh` **rc=0**（70/70 ＋ 全部闸绿）；未跑全量四腿。
| `d9655194` | D180 | **leaf/comp 核对**：lowering 只有一条路（`ZFnRecord` 无 kind；单入口 `zLowerFnBody`；结构差异只有 child：`child_ty`/`ChildSlot`/`has_child` 均源于有无 `z_call`）；`leaf` 标识符 0 处（`\bcomp\b` 35 处：31 处 `zcu.comp`、4 处注释）。残留：标识符 `compChildCall`、8 处注释（含已不存在的 "leaf hook"、"comp switch container"）。文档失效 1 处：`zpass-port-checklist.md` §3 的"三处 else-drop/`top_kept`"已不存在（grep 12 处，`top_kept` 0 处），应按 `non_register_tags` ＋ `check-tag-placement.py` 重写。**已清理**（`synthesizeChildCall`、8 处注释、port checklist §3 重写）；`check-section-map.sh` 当场抓到漏改的导航图（闸有牙的又一例）。build ＋ 抽样 113/113 ＋ reject rc=0 |

## D181 "synthesize" 一词从代码里清除：命名要落在动词家族上，不落在来源描述上 · 改名 ＋ 注释重写 · 低危

起因：D180 把 `compChildCall` 改成了 `synthesizeChildCall`，用户问"这个词是否足够好"。核对后判定**不够好**，
理由有三条，第二条是决定性的：

1. **同文件同动作已有两个动词**：`LowerWriter.appendCall`（通用单条 `.call`）与本函数（子调用＋隐藏
   三件套）。一个 `append`、一个 `synthesize`，读者会以为它们分属两个阶段。
2. **`synthesize` 在本文件里是"来源属性"，不是"构造动作"**：注释里的 "a synthesized instruction" 指
   "源码里没有、pass 造出来的"，用来修饰**产物**；把它用作"造一条指令"的动词，等于让名字承担注释的活。
   上游 Zig 本身几乎不用这个词（`src/` 里除 z 注释只有 clang 的一个 flag 名）。
3. **跨编译器惯例**：构造 IR 的主流动词是 create／build／emit／lower —— LLVM `IRBuilder::CreateCall`、
   `TargetLowering::LowerCall`；Clang `CodeGenFunction::EmitCall`；GCC `build_call_expr`／`gimplify_call_expr`／
   `expand_call`；rustc `lower_call`／`Builder::call`；Swift `emitApply`／`createApply`；Cranelift
   `InstBuilder::call`；Go `walkCall`／`ssagen.(*state).call`。"synthesize" 在各家多用于**产物**
   （synthesized conformance／impl），不作构造动词。

落点：**`appendChildCall`** —— 与 `appendCall`／`appendFieldPtr`／`appendStore` 同族（单条 AIR），
`Child` 一词承担与 `appendCall` 的差异（隐藏三件套）。次选 `emitChildCall`（与 `emit*` 同族，但与已有的
`emitChild`＝发射**子体**易混）；`buildChildCall` 跨编译器最熟但本文件没有 `build` 动词，等于新造约定。

**"代码里不再出现 synthesize"** 的执行范围（用户要求）：我们拥有的源码 —— `z_lower.zig`、`Air.zig`、
`Sema.zig`、`Zcu.zig`、`codegen/llvm.zig`、`lib/std/ztask.zig`。第一轮只查了动词原形
（`grep synthesiz`），漏掉大写开头与名词族；补查 `grep -i synthesi` 后又清掉 `Synthesis`／`synthesis`
（decode／synthesis 两半 → decode／**emit** 两半）与标识符 `spawnSynthesisTag`。

残留 **13 处全部是上游原文**，用 `.git-official` 基线逐文件比对证明（同文件计数相同、内容未动）：
`link/Wasm.zig`×1、`link/Wasm/Flush.zig`×1、`link/MachO/InternalObject.zig`×2、`link/MachO/Object.zig`×4、
`arch/sparc64/CodeGen.zig`×4、`clang_options_data.zig`×1。

具体改动：

| 类别 | 数量 | 例 |
|---|---|---|
| 标识符 | 2 | `synthesizeChildCall` → `appendChildCall`（2 处）；`spawnSynthesisTag` → `spawnExpansionTag`（3 处） |
| 局部变量 | 12 | drive 序列累加器 `synthesized` → `sequence`（`emitDriveSequence`／`expandResumeOne`／`expandCancelOne`） |
| 注释 | 35 | "synthesized z_call" → "z_call … added by the front end"；"hand-synthesized" → "built by hand"；"synthesized store" → "store the pass inserts"；"synthesis half" → "emit half"；"Synthesize drive" → "Build the drive" 等 |
| 诊断/ice 文本 | 3 | `failed to synthesize @Task() type` → `failed to build …`；两条 spawn 断言改 `built` |
| 工具 | 1 | `guard-coverage-allowlist.txt` 的 pin 文本随消息同步（否则守卫覆盖门会以"未覆盖"报错） |

**验证**：`grep -rni synthesi` 在上述 6 个自有文件 **0 命中**；其余 13 处经基线比对为上游原文。
build OK；抽样 **113/113**（`zcall spawn drain cancel`）；`run-reject.sh` **rc=0**（70/70 ＋ 26 闸，
含被消息改名牵动的 `check-guard-coverage.sh`）。

**教训**：改名要问"这个名字属于哪一个动词家族"，而不只是"它是否描述了这件事"。`synthesize` 描述的是
**来源**，`append` 描述的是**动作**；函数名该说动作。
| `711219ed` | D181 | **`synthesize` 词族从自有源码清除（D180 的命名复议）**：`synthesizeChildCall` → `appendChildCall`（与 `appendCall` 同族）；`spawnSynthesisTag` → `spawnExpansionTag`；12 个 `synthesized` 局部变量 → `sequence`；35 处注释（含 decode／synthesis → decode／emit 两半）＋ 3 条诊断/ice 文本改为 build/append 动词；allowlist pin 与 `zpass-open-issues` 的活锚点同步。跨编译器对照：create/build/emit/lower 是构造 IR 的主流动词，synthesize 只描述产物。验证：`grep -i synthesi` 在 6 个自有文件 0 命中，残留 13 处经 `.git-official` 比对为上游原文；build ＋ 抽样 113/113 ＋ reject rc=0 |
| `f4f1231c`＋`63f89453`＋`243389a4` | D182 | **处置办公室交接里的可做项（spec 漂移 3 处 ＋ 文档/语料 4 条）**。来源：`docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md` §3/§4 与 `2026-10-27-evening-frame-layout-doc-drift.md`；用户裁定“设计口径 5 条是预期内的”、“spec 漂移处理一下”、“可直接做的开始”。**spec 三处漂移：判词是“代码对、spec 行文滞后”**（不是实现违背 spec），依据逐条实测：① `spills` 原写“条件站结果”，但 `appendSpill` 全文件**只有一处调用**（由 `spillAnalyze` 的 `registerValue` 定义喂），而 `z_call` 在 `non_register_tags` 里 ⇒ 站结果槽走 `appendLocal`（`locals` 组）；② `locals` 原写“只有跨挂起的 alloc”，但 `appendLocal` 有**五个调用点**（loop_switch 操作数／值容器结果／失败留栈的 alloc／站结果／yield resume 值）；③ `child` 的 tie 原写“取 abiAlign 最大”，实际 `maxUnionTy` **只比 `abiSize`、等大保留先者**，对齐是 `childSlotSummary` 另取所有候选的 max。同步改 `FrameLayout` 自身 doc 的 spills 措辞。**文档/语料 4 条**：`open-issues` 的 `state` 变体序 `running`→`spawning`（那一节讲的是按名证明，`TaskHead.resolve` 校验名字 ＋ 索引 ＋ 类型 ⇒ 读者照旧名改实现会直接 ICE；代码与 spec 都是 `spawning`）；`tests/lib/epoll.zig` 两条注释被证伪（“generic 体内 `@resume`/`@cancel` 不下降”、“drive 靠同体 spawn 链解析”）—— 证伪者是 `tests/resume-cross-function.zig` 自己的头注释（“Nail for the driver no longer needing the spawn chain in scope”）与泛型/数组/跨函数驱动；`z-guide` 补 `on_finish`（签名、三条终态路线、tag-先于-钩子的顺序不变量、钩子后不得再读 task）、`Task.free`（只在终态、同一 allocator）、refcount/`launch` 模式（`ctx` 上用户态计数、`on_finish` 就是执行流的 `unref`）、body 嵌套包线（1024 层 body ≈ 约 512 层源级 `if`，520 层干净拒绝，**宽度不受限**）。**包线那条逼出一个诚实修正**：§5 标题原称“下列全部有 `tests-reject/` 钉子”，而包线**没有钉子**（`tests-reject/` 无 nesting 用例），改为“a)–e) 全部有钉子；f) 是深度包线、由前端自身递归先挡住”。**新钉子** `tests/task-ctx-recover-small-align.zig`：语料原只有 align-8 ctx（`task-ctx-refcount` 含 `Allocator`）⇒ `@fieldParentPtr` 不需要 cast；补 align-4 ctx（纯 `u32`）＋ align-8 head 的边界 —— 正是 `@alignCast(@ptrCast(p))` 这个能编译但错的写法所在（ctx 偏移实测非 0）。断言只对**回推的指针**、不写死偏移，所以 `Result`/`ResumeArg` 变大不会让它说谎；actor 与 driver 两侧各回推一次。**探针转正 4 个**（`resume-in-catch-body`／`resume-in-if-arm`／`spawn-in-if-arm`／`zcall-child-declared-later`）：断言未改，只改头注释语气；`tests-probe/` 收敛到 8 个 `perf-*` ＋ `void-switch-plain`（文档化崩溃对照，不动）。**3.4（README 水线数字）经查已由 `4fd694cd` 修掉** —— README 现在只留一行指针指向 `zpass-open-issues.md`，不复制数字。**验证口径（用户授权）**：本轮**无逻辑改动**（`z_lower.zig` 只改一行注释）⇒ build ＋ 抽样，不跑全量。水线 `f337361986e9cc6e238f32924ce8ed4bc1fe2fffa693cb9945d534758e303bfd`；抽样 `tests` **13/13**（`task-ctx*/resume-in-*/spawn-in-*/zcall-child*`）＋ `net-` **12/12**；`run-probe` **8 pass ＋ 1 例文档化崩溃**（perf 子集 8/8）；`run-reject` **exit 0**（70/70 ＋ 26 闸）；`run-unit` **70/70** |
| `12d94265`＋`160fa7f2` | D183 | **`Task.fromCtx`：契约式丢 const（C `container_of` 同构），用户裁定方案 A**。签名 `pub fn fromCtx(ctx: *const Context) *@This()`，实现一句 `@alignCast(@fieldParentPtr("ctx", @constCast(ctx)))`。**为什么需要特例**：`@fieldParentPtr` 按参数 const 传播，`*const` 进就 `*const` 出 ⇒ 想要可变结果必须显式丢。**为什么丢得正确**：契约而非便利 —— 参数必须是**某个活任务的 `ctx` 字段**，而那种值永远可变（`@spawn` 分配了它、`context init` 写它、用户代码可写它）；`*const Context` 只是调用方的只读视角，不是不可变对象。doc 把前提与破裂条件（独立副本、已释放任务 ⇒ UB）写在一起。**写测试时挖出的关键事实（比 API 本身更值钱）**：Zig **明确拒绝**手写`@alignCast(@fieldParentPtr("ctx", const_ptr))` —— 报 `error: @fieldParentPtr discards const qualifier`。⇒ 手写路径**根本收不了只读视角**，只有 helper 能收（且只在一处丢）。这就是 API 存在的实证理由，不是省字。两个钉子因此各钉一条路并断言相等：`task-ctx-recover-small-align.zig`（align-4 ctx ＋ align-8 head，只读视角走 `fromCtx`、可变指针走手写 cast）与 `task-ctx-refcount.zig`（推荐用法）。**decl literal 实测可行**：`const t: *@Task() = .fromCtx(ctx);` —— 先用模拟类型隔离验证“预期类型是指针时 decl literal 仍能解析到 struct 的 decl”，再用真实 `@Task()` 由全量测试确认。**规范缺口一并补上**：`禁 @constCast` 此前只写在三份会话交接里（`docs/sessions/2026-09-17-handoff-morning.md:264` 等），`AGENTS.md`／`conventions.md`／`zpass-policy.md` 均无此条，`z_lower.zig` 里 0 次使用 —— 一条靠记忆遵守、靠运气破例的规矩。现补入 `AGENTS.md` §4 新增 “Casts” 小节：禁令 ＋ 唯一特例（契约式回推：一处、doc 写前提、写明值为何可变，`Task.fromCtx` 为参照例）＋ `@fieldParentPtr` 优于 `@ptrCast` 的理由（字段偏移 comptime 可知且可能非 0）。**代价与验证**：`lib/std/ztask.zig` 是编译器契约 ⇒ 本轮**真源码改动**，跑全量。水线 `74c2b48c327959593c342ece1b036f3a3bd8788a51a72c8e12835fbd5afff88c`；四腿：`tests` **563/563**（558 ＋ 4 探针转正 ＋ 1 新钉子）、`run-reject` **exit 0**（70/70 ＋ 26 闸）、`run-unit` **70/70**、`run-probe` **8 pass ＋ 1 例文档化崩溃** |
| `50508c6d` | D184 | **`actorFieldRef` ⇒ `enumFieldRef`：两天提交里的唯一真欠账（名字比判据窄，D174 同族）**。来路：2026-10-26 短注释弧在 `zpass-open-issues.md` 记了一句“另记 1 处改名（属代码改动，未做）”，**却没写是哪个符号**；本次盘点差点因此又漏掉它，靠 `review-zlower.md` D151 的判词才定位到 `actorFieldRef`。**缺陷**：doc 原写“An enum value of `actor_ty`…the actor-return comparison and the state union tag”，但 13 个调用点里 **9 个传的是 state 联合的 tag 类型**（`z_state_*`），只有 4 个传 ActorRet（`z_actor_*`）⇒ 名字与 doc 都只覆盖了少数用途；D151 当时只修了 doc、把改名留作代码改动。**改法**：`work/tools/rename-identifiers.py` 替换 **14** 处（1 声明 ＋ 13 调用，工具读数 14）；参数 `actor_ty` ⇒ `enum_ty`；doc 改为按机制陈述（“Callers need it for both enums involved：the task head's state union tag and the actor return”），并**去掉 9/13 这个计数** —— 站点数会随实现增长，写死的数字就是下一处会腐烂的注释（D173 的结论：结构数字最易烂）。**为何先改名而不是保留**：判据（任意 enum 的第 n 个字段 ⇒ AIR ref）从不涉及 actor，`enumFieldRef` 与 Zig 术语 `Type.EnumField` 对齐；窄名会主动让读者排除真实形状（D174 判词）。**历史引用处置**：`review-zlower.md` 里 7 处旧名（U26 范围清单、D151 判词、弧收束统计）**全部保留原文**，按“追加不覆写”另加订正段；`--verify-sweep actorFieldRef --except docs/sessions/` 因此仍报 FAIL 7 处 —— 这是**预期读数**，它标注的是历史判词而非活引用，已逐处确认。**验证**：水线 `50508c6d68015151964bbf2bfdf8fb5095a487ad46e007c84ee4e583ff2d6dae`；四腿 `tests` **563/563**、`run-reject` **exit 0**（70/70 ＋ 26 闸）、`run-unit` **70/70**、`run-probe` **8 pass ＋ 1 例文档化崩溃**；`fmt --check` CLEAN、`ast-check` OK；diff 自审确认 13 个调用点纯改名、无夹带 |
