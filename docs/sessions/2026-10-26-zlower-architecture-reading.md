# z_lower.zig 架构账：10,575 行分别用在哪、为什么、值不值

**日期**：2026-10-26（office 机，HEAD `073c12f6`）
**对象**：`work/zig-src/src/z_lower.zig`（10,575 行，含 338 行前导）
**仪器**：`fn-census.py`（区段与函数规模）、`dead-decl-scan.py`（死声明）、`audit-borrows.py`（借出）、
`zlower-smell-census.py`（形态）、`grep`（接口面与失败路径计数）。数字都可复现，命令在 §8。

**一句话**：这是"一个导出函数 + 十条流水线阶段 + 五个材料容器 + 三族自检"的 pass 子模块。
按角色分九区，**没有哪一区能整块删掉**；真正需要盯的是**容器税**和**步骤顺序语义**，不是行数本身。
另：台账（`review-zlower.md`）D1–D149 全部有处置行或裁定行，无"未处置"条目 —— 其中五条是
"有据不改"的裁定（D116 记录不计修、D117 撤回、D118 记录不对称、D149 的第四读者、
`reportFrameBytes` 的调试日志早退），其余是已落地提交或门。

---

## 1. 接口面：10.5k 行背后的东西只有两个声明

```
$ grep -rn 'z_lower\.' work/zig-src/src --include=*.zig | grep -v '^src/z_lower.zig'
src/Zcu.zig              -> ZFnRecord           (记录字段)
src/Zcu/PerThread.zig    -> zLowerFnBody(...)   (唯一调用点)
$ grep -c '^pub ' src/z_lower.zig
2
```

**这是全文最重要的架构事实**：模块面 = `pub const ZFnRecord` ＋ `pub fn zLowerFnBody`，
调用点一个（`Zcu/PerThread.zig`，在 `analyzeBody` 交回 AIR 之后）。所以它不是"工具函数堆"，
而是一个**子系统**：输入是刚分析完的 AIR 三段（`air_instructions`/`air_extra`/`air_datas`）＋
`InternPool` 里已发布的表，输出是原地改写的 AIR ＋ 一个已注册的帧类型。内部怎么切是它的自由。

流水线（`zLowerFnBody` 192 行 → `lowerZFnBody` → `emitPlan` 335 行）：

| # | 阶段 | 落点 | 产出 |
|---|---|---|---|
| 1 | 伪指令普查 + 位置断言 | `zLowerFnBody` 前段 | 六个计数器；`z_yield`/`z_task` 越界即 `ice` |
| 2 | 快照（仅 z_fn） | `ZSnapshot.capture` | 失败可整段回滚（含展开） |
| 3 | 相一：驱动伪指令展开 | `expandDrive`（`z_resume`/`z_cancel`） | 原地改写；plain 体也走 |
| 4 | 规划：survey → 标签 → try 降级 → 溢出 → 栈档 | `planBegin`/`planWalk` | `FlatPlan`/`SpillPlan`/`OrderWalk` |
| 5 | 建帧：分组顺序 + 槽表 | `Layout.init` + `planTables` | `FrameLayout` → tuple 帧类型，**发布** |
| 6 | 相二：spawn 展开 | `expandSpawn` | 追加 task 头/帧/入口调用，**改写 AIR 长度** |
| 7 | 重建并核对 | `PlanRun.reset` + `LayoutSignature.verify` | 计划按新体重推；帧**不重建**（签名证明足够） |
| 8 | 材料：帧访问/结果指针/prologue | `emitFrameAccess`/`ResultPointer`/`BodyPrologue` | 槽指针、参数装载、溢出移位 |
| 9 | 发射：主 switch + 容器臂 | `emitBody`/`emitStation`/`emitSwitch` | flat 指令序列 |
| 10 | 发射后验证 | `verifyEmittedBody`（支配区间） | 每次定义-使用可见性；不过即 `ice` |

阶段 3/6 是**仅有的两处会改 AIR**的入口；6 之后 4/5 的产物要么被证明仍成立（7），要么作废。

---

## 2. 九区预算：钱花在哪

按角色归并 18 条 banner（行号连续、无重叠）：

| 区 | 区段 | 行数 | 占比 | 作用 | 必要性与代价 |
|---|---|---|---|---|---|
| ABI 与 AIR 纪律 | 1–905 | 905 | 8.6% | Task 头/终端钩子常量、`icro`/`declIndex` 按名定位、`airViewOf`、`tagOf`/`setData`、`BodyRef`/`BodyCursor`、`ice`/`assertAlways`、`emitTerminalSequence` | **必要**。`BodyRef` 是"body 切片在 append 后失效"的唯一对策（事后无 dangling 全赖它）；`TaskHead` 族坚持"不按位置信任" |
| 帧与入口 | 906–1823 | 918 | 8.7% | `FrameLayout`（分组顺序 + 五档 append + 7 个单测 122 行）、`emitFrameAccess`/`ParamLoad`/`ResultPointer`/`EntryDispatch`、`zLowerFnBody`、拒绝报文、残留普查 | **必要**。帧版式是 ABI 契约，`FrameLayout` 的秩顺序是唯一执行点；270 行单测是全文件最便宜的保险 |
| 站点、体模型、手术 | 1862–2014, 3151–4578 | 1,581 | 15.0% | `ZSite`/`decodeStationSite`、`Survey`（observe-only）、`InstTable`/`UsersIndex`、drive 解码与合成、伪指令定位/写回（`locatePseudoRec`/`writeBodyAt`/`writeSwitchBody`/`spliceAtLoc`） | **必要但可替代**：这是"文字手术"层，代价源于 AIR 体寄居共享 `air_extra`（见 §4.3） |
| 操作数遍历 + 自检工具 | 2015–3150 | 1,136 | 10.7% | `Walker.visit`（361 行、221 臂，`Air.Inst.Data` 唯一穷尽点）、`RefReader`、未枚举字段报告、`ZSnapshot` 回滚、`checkLowered`、`checkEmitOrder` | **必要**。单点穷尽换成多函数就丢了"新 tag 必须表态"的性质；远程 D128 已独立确认 |
| 展开 | 1824–1861, 4579–5415 | 875 | 8.3% | `expandResumeOne`/`expandCancelOne`/`expandSpawn`、`SpawnSite.decode`、`resolveChildFrameType`、task 头/帧/ctx 合成、`spawnSynthesisTag` | **必要**。每个伪指令族一个合成器，拒绝路径零分配（D107） |
| Plan | 5729–7395 | 1,667 | 15.8% | 15 个 tag 投影（8 表 + 7 谓词）、`FlatPlan`/`SpillPlan`/`OrderWalk`、`lowerTries`、`allocStaysOnStack`、`blockStaysOnStack`、`planBuild`/`planAudit` | **必要**：pass 最难的语义问题（谁必须进槽）就在这里，四问（liveness/站后读/重定义/容器）各有判据 |
| 发射 | 5416–5728, 7396–8302 | 1,220 | 11.5% | `LowerWriter`、`Emitter`（898 行）、`emitBody` 主 switch + 7 个 `emit*` 臂、`emitStation`/`emitSwitch` | **必要**。主 switch 保留 tag 形状（臂 = 调用 + `return true`）是刻意的 |
| 发射后验证 | 8303–8917 | 615 | 5.8% | `VerifyVisibility`、`dominatorIntervals`（+3 单测）、`verifyEmittedBody`、`verifySlotAlign`、`resolveInferredEu` | **必要**（"零静默错编译"的根因选择），但它是**第二套实现**，自身也要可信 |
| 编排 + 帧实现 + prologue 材料 | 8918–10575 | 1,658 | 15.7% | `PlanRun`/`LayoutSignature`、`PlanTables`（235）、`Layout.init`（220，帧槽分组装配）、`BodyPrologue`（326）、`emitPlan`（335）、`collectSites`、`rewriteStorage`/`emitSpills` | **成本最高的一区**：装配说明书。`emitPlan` 的八步顺序**就是语义**，进一步切分只会把契约拆散 |

合计 10,575 行。**没有"整块无用"的区**：最可疑的"手术层"是外部数据结构的函数（§4.3），
最可疑的"自检"是设计目标本身（§4.6）。

---

## 3. 形态：20 个大步 + 一堆命名小步

```
299 个函数，中位 10 行；top20 = 39% 的函数行；top40 = 56%
  1– 5 行:  74   6–10: 80   11–20: 49   21–40: 49   41–80: 26   81–160: 17   161–400: 4
16 个 test 块（271 行，占 2.6%），全部钉纯函数与数据结构（帧版式/支配区间/walker 扫描窗/tag 集合）
行构成：代码 7,364（69.6%）· 注释 2,781（26.3%）· 空行 430（4.1%）
```

四个 >160 行的函数：`visit` 361（不可拆，见上）、`emitPlan` 335（八步装配）、
`Layout.init` 220（13 组槽）、`zLowerFnBody` 192（两相 + 收尾报告）。
这是**健康的长尾**：一半函数 ≤10 行，但 40 个函数担了 56% 的代码 —— 说明复杂度集中在
流水线的关节上，而不是均匀摊在几千个小函数里（后者才是难读的形态）。

注释 26% 不是噪音：`ice` 89 处、`assertAlways` 25 处、`gateFail` 22 处、`declineMark` 10 处、
`log.debug` 73 处 —— 每条失败路径都点名，注释解释的是"为什么是这个判据"，不是"这行做了什么"。
`TODO/FIXME/HACK` 计数为 **0**。

---

## 4. 六条判断（每条带证据）

### 4.1 分层是按流水线阶段切的，数据单向流动 —— 合理

18 条 banner 的边界与 §1 的十个阶段几乎一一对应，且没有反向依赖：`planTables` 早于 `Layout`，
`Layout` 早于 `emitPlan` 的材料，材料早于 `emitBody`。唯一"回头"的地方是有意的、且被命名：
spawn 展开后 `PlanRun.reset` 重建计划、`LayoutSignature.verify` 证明帧仍成立（D149 复核过）。
**判断：这是这套设计最干净的一面**，应作为后续改动的约束保留。

### 4.2 关键不变量被做成结构（而不是注释）—— 合理，且是这份代码最值钱的部分

| 不变量 | 结构承载体 | 失效时的表现 |
|---|---|---|
| body 切片在 append 后失效 | `BodyRef`/`BodyCursor`（偏移句柄，唯一持 body 的方式） | 编译期无法绕过；`audit-borrows` 0 findings |
| 解码只读、合成才追加 | `SpawnSite.decode`（拒绝路径零分配） | 类型系统区分两半（`!?SpawnSite`） |
| 帧已发布 ⇒ 重建不得改槽集 | `LayoutSignature.verify`（有序比较 spill 列表） | `ice`，不是静默错版式 |
| 重建时计划层的内存归属 | `PlanRun.reset`（不 deinit 槽映射） | 顺序错则编译期看不出，但结构上无法写错 |
| 帧槽顺序 = 五档秩 | `FrameLayout` 单秩推进 + `audit` | 单测 + 运行时 `audit` 双钉 |
| 新增 AIR tag 必须表态 | `tag_count` 守卫 + comptime 集合关系 + 3 道门 | **编不过**，不是静默归类 |

### 4.3 手术层 485 行是 AIR 表示的固有代价 —— 可替代，但替代不划算

`writeBodyAt`/`writeSwitchBody`/`spliceAtLoc`/`OwningBodyWindow` 存在的原因只有一个：
body 寄居在共享的 `air_extra` 里，只能"重新指向 + 复制 + 拼接"，不能原地长。
**备选方案**：每个体维护独立的可增长数组，发射前再拼回。代价是每次读体都要重定位（或全量复制），
且 `Survey`/`OrderWalk`/`UsersIndex` 都按 AIR 索引稠密建表，换表示要重写三层。
**判断：维持现状**，把这层当作"适配器"读；它的复杂度上限由 `spliceAtLoc` 的调用点数（3）钉住。

### 4.4 容器税：五个容器、四种形状、15 个 `deinit` / 69 处 `defer … .deinit(`

| 容器 | 行数 | 何时建 | 持有什么 |
|---|---|---|---|
| `PlanRun` | 87 | 一开始 | 计划层五件的所有权 + 重建策略 |
| `PlanTables` | 235 | 建帧前 | 站/块/帧槽映射、pinned 表 |
| `Layout` | 240 | 建帧时 | 帧字节、栈档四表、溢出/子槽映射 |
| `BodyPrologue` | 326 | 发射前 | 帧访问/结果指针/溢出材料的 13 个字段 |
| `Emitter` | 898 | 发射时 | `tables` + `layout` 指针 + 23 字段 |
| 合计 | 1,786 | — | **同一份材料在四种形状间流动（17%）** |

这是全文件最大的结构成本，也是 C1 那一步（13 个只读 forwarder → `tables`/`layout` 指针）值钱的原因。
**没有第五个容器可用**：每一层的生命周期确实不同（计划 → 表 → 帧 → 材料 → 发射）。
**判断：合理性取决于"每层只增字段不复制"**；`Layout` 目前的 `alloc_stack`/`station_stack`/`block_stack`/
`yield_direct` 与 `PlanTables` 的 `*_slot` 是"栈档"与"槽位"两个问题，不是同一份数据的两次拷贝 ——
值得在这条边界上留一条注释（本轮未改，仅记录）。

### 4.5 tag 分类"分散但有机器检查"—— 不建议合并

15 个投影（`container_tags`、`non_register_tags`、`emitted_nothing_tags`、`no_read_tags`、
`kept_void_tags`、`audit_skip_tags`、`narrow_window_tags`、`payload_window` ＋ `containerTag`/
`registerValue`/`emitsNothing`/`structuralRefTag`/`wantPseudoTag`/`spawnSynthesisTag`/`payloadWindow`）
看着像"一个事实的十几次手抄"，但实际性质是反的：

```
comptime { auditTagSetsDisjoint(&container_tags, &non_register_tags);      // 互斥
            auditTagSet(&no_read_tags, &emitted_nothing_tags);             // 子集 ×3
            … 三条单例成员检查 …
            if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != tag_count) @compileError(…); }
外加三道门：check-tag-placement / check-body-container-lockstep / check-terminator-arms
```

也就是说：**上游新增一个 tag，编译在这里断**，而不是被静默归到某个默认答案。
合并成"一张 comptime 大表 + 派生视图"会更好读，但会把已经证明的性质换成"读起来整齐"，
而 `kept_void_tags`/`no_read_tags` 这类集合本来就是**部分分类**（注释明确写了"不是全集"），
大表反而要引入更多例外列。**判断：不合并**。这是"以美观换已验证性质"的典型陷阱。

### 4.6 自检约 950 行（9%）—— 是根因选择，不是冗余

三族自检彼此独立：`checkLowered`（发射前的引用完整性 + 嵌套体解码）、`checkEmitOrder`（真发射序 DFS）、
`verifyEmittedBody`（支配区间上的定义-使用可见性）。它们**不共享实现**，所以一个的盲区不会被另一个继承。
对"零静默错编译"的目标，这 9% 是最便宜的一笔支出；代价是它本身是第二套实现，
其正确性靠 3 个单测（支配区间）+ 阳性对照（先证明它真的会报错）维持。

---

## 5. "是否必要"的硬证据

```
dead-decl-scan.py  -> dead (0)
容器方法无引用者    -> 1（zLowerFnBody 自身：调用点在别的文件）
TODO/FIXME/HACK    -> 0
audit-borrows.py   -> 0 findings (83 impure scopes)
```

前两条一起回答了"有没有历史遗留的僵尸代码"：**没有**。容器内部的孤立方法（`dead-decl-scan` 的
已知盲区）也查过：全文件只有导出的那个函数没有同文件引用者。这跟"退役弧"（旧发射器、`PlantSurvey`、
`isLive`、`appendCarriers` 全族删除）的结果一致。

---

## 6. 剩余风险排序（按"影响 × 不可见性"，不按行数）

1. **1,283 行短注释从未被人读过**（远程交接 §4③）：机械维度已覆盖（D148 读了 ≥5 行的 183 个块），
   1–4 行的短注释是唯一既没被读、也没有门钉住的文本。它们最容易"说对了写的时候、说错了改的时候"。
2. **四个 >160 行函数的"步骤顺序"**：`emitPlan` 的八步、`Layout.init` 的 13 组、`zLowerFnBody` 的两相、
   `visit` 的 221 臂。它们各自的顺序都是语义，而顺序只能靠读——没有门能钉住"这两步不能换"。
3. **`lowerValue` 的 tuple 零位字段分支**（D149 记录的第四读者）：今天不可达，将来"合成 tuple 的常量"
   一旦出现就活。
4. **自检的阳性对照**：`verifyEmittedBody` 的盲区只能靠"喂一个坏体看它报不报"来证明，
   而语料里没有这类样例；支配区间那 3 个单测是唯一带牙的自检证据。
5. **容器税**：不是错误风险，是每次动流水线都要重新确认的"谁释放、谁借用"（借出审计 0 findings，
   但 69 处 `defer` 的阅读成本真实存在）。
6. **注释 26% 的维护成本**：一条规则改了，解释它的三处注释要一起改；`review-zlower` 里多次
   "注释改实述"就是这个税在交。

---

## 7. 下一步候选（若要继续动结构）

| 候选 | 规模 | 收益 | 风险 | 我的排序 |
|---|---|---|---|---|
| 读 1,283 行短注释，只改"说错的" | 阅读 1.3k 行、改动预计 <5 处 | 高（唯一没有门的文本面） | 低（纯注释） | **①** |
| `Layout.init` 按槽组分段（pc/参数/locals/站/溢出/子槽） | ~220 行挪位 | 中（每段 15 行、可各自命名） | 中（帧版式是契约，需全腿） | ② |
| `emitPlan` 再切一刀 | ~335 行 | 低—中（八步顺序是语义，切开后要靠 doc 重建） | 中高 | ③ |
| 合并 15 个 tag 投影 | ~300 行改写 | 低（当前已被机器检查） | 高 | **不做** |

理由：§6 的①是唯一"既没有门、也没被读过"的面；②③是阅读性收益，而它们承载的顺序语义在切开后
只能靠文档重建，属于"以结构换文档"；合并 tag 投影会拿掉已验证性质（§4.5）。

---

## 8. 复现

```bash
python3 work/tools/fn-census.py work/zig-src/src/z_lower.zig --top 20
python3 work/tools/fn-census.py work/zig-src/src/z_lower.zig --tsv | wc -l
python3 work/tools/dead-decl-scan.py work/zig-src/src/z_lower.zig
python3 work/tools/audit-borrows.py work/zig-src/src/z_lower.zig
grep -c '^// ==== ' work/zig-src/src/z_lower.zig        # 17 条 banner
grep -rn 'z_lower\.' work/zig-src/src --include=*.zig | grep -v ':src/z_lower.zig:'
```
