# 2026-09-14 夜间交接：纯派生准入入库 ✓ + 降层错误研究成立（D9 待拍板）

> **一句话状态**：`tests/` **421**（forward，双模式；见 §2 出处）、`tests-reject/` **37/37 + `gaps=0`** ✓、
> `tests-bug/` **30**（29 reject + 1 runfail，crash=0 ✓）、`tests-probe/` **1**（故意 REJECT 的边界钉）。
> 本日入库四件：**return-dispatch 尾** ✓、**纯派生准入**（2 例转正）✓、**C 本体设计草案** ✓、**降层错误研究（D9）** ✓。
> 工作区干净、master 与 `origin/master` 同步、无未推分支遗留 ⇒ 回家 `git fetch --all` 即可续作。
> 唯一挂起项 = **D9 建议 (a)：是否执行阶段 0 spike**（§5 备好精确接力指令）。

---

## 0. 回家后第一件事（TL;DR）

1. **拍板 D9**（`zpass-open-issues.md` §5.0 D9）三选一：
   - **(a) 先做阶段 0 spike（推荐 ✓）**：AIR flatten 成 CFG + 最小统一发射器，只覆盖 if 族 4 例，**不动绿路径、可丢弃**；
     用数据决定"重构 or 继续堆"。接力指令见 **§5**。
   - **(b) 直接全面重构**（阶段 1，数日核心重写）：风险＝现绿用例代码质量回退，需阶段 2 省略层兼底。
   - **(c) 继续逐形状补丁**（现状）：实测 **150–340 行/例**且**组合增长**。
2. **若不拍板 D9，可先做 C1**（if 族 4 例臂模型扩展）：但注意与 D9 耦合——**若打算重构，C1 应在统一表示下施工**，
   否则等于再往形状动物园里添一族（见 §6 的施工纪律）。
3. 命令速查（**build 与 run 分两次调用，且不加 `|tail`**）：
   ```bash
   ./work/build.sh                                   # 无参 = auto（含 stage3 构建 + 内容哈希缓存）
   ./work/run-tests.sh [-jN] [keyword...]            # tests/ 正例（关键词筛选；无参 = 全量）
   ./work/run-bug.sh   [-jN] [keyword...]            # tests-bug/ 在账例
   ./work/run-reject.sh                              # tests-reject/ 期望拒绝 + 注解对账 + 守卫覆盖
   ```

---

## 1. 起点 / 授权 / 提交链

- 起点 HEAD `eff78ffe`（2026-09-13 夜间交接终点）⇒ 终点 HEAD **`227166f6`**（已推 `origin/master` ✓）。
- 新提交 **25** 条（首父链 22 条，其余来自 `wip-load-tail-arm` 合并）。
- 授权：长期"无需授权（除架构/方案选择）"✓、push 默认允许 ✓；本日方案类问题均已按"提案 + 拍板"处理（D1 裁定、A 切片批准）。

| 主题 | 提交 |
|---|---|
| D-1b 收尾合并 | `0c70aa68`（merge `wip-load-tail-arm`）、`0b2fa8ee`、`6aa7dcdf` |
| D1 裁定与账户刷新 | `19a72bce`、`16ef8038`、`a4d64bfd` |
| D1 迁移（62 例改写 + 工具） | `e5f5e4d6`、`238c7580`、`a4d64bfd` |
| spawn-meta 修复 + lint | `96bdaf14`、`c7696d92`、`1688d783` |
| spec 澄清（spawn 门 / IES 规则） | `1ecb28ee`、`fb3553fd`、`9634d219` |
| net-epoll 卫生 + inbox 普查 | `c8075b84` |
| **catch-join 首期** | `9410aeae`（5 例转正） |
| **return-dispatch 尾** | `20b3c39d`（2 例转正） |
| **纯派生准入（A 切片）** | `de76ed06`（2 例转正） |
| 研究文档（C 设计 / 降层错误 D9） | `92d5a20b`、`cbe71894`、`a68b728d`、`227166f6` |

---

## 2. 当前水位与分支状态

| suite | 数 | 出处（要点：**并非全部单次全量**） |
|---|---|---|
| `tests/` | **421** | 419 例**全量** `run-tests.sh`（rc=0）+ 转正后 2 例**关键词**复跑 PASS（`bitops-u64-cross`、`structarray-elem-cross`）；转正后未再跑全量（无编译器源码改动，按纪律省下） |
| `tests-reject/` | **37/37**，`gaps=0` | 全量 `run-reject.sh`（守卫 30、覆盖 25、缺口 0；此后无源码改动） |
| `tests-bug/` | **30** = 29 拒 + 1 runfail | 本日全量 `run-bug.sh`（带 `--debug-log z_lower`，用于取坐标）；唯一 runfail = `cancel-defer-unwind`（G6，item 17/18） |
| `tests-probe/` | **1** | `cs-if-fallback.zig`：catch fallback 形状边界钉（**故意 REJECT**，属在册资产） |

分支：

| 分支 | 位置 | 状态 |
|---|---|---|
| `master` | `227166f6` | 干净 ✓ 已推 ✓ 日常主力 |
| `z-pass` | `16912edf` | 保留（用户 FF 合并后的存档）|
| `wip-load-tail-arm` | `0b2fa8ee` | 已并入 master（`0c70aa68`）；可留作历史 |
| `origin/wip-drain-bisect` / `wip-drain-crash` / `wip-drain-snapshot` | `b1a82582` / `c7286f3a` | item 18（cancel drain）期遗留、**未验证、勿 rebase**；本日未触碰 |

---

## 3. 机制结论（本日"新知识"，续作前务必读）

### 3.1 降层错误（D9 的结论）

`z_lower` 在**结构化 AIR 层**（`block`/`loop`/`cond_br`/`switch_br`）做本应在 **CFG 层**做的协程劈分，因此必须
**反推容器形状**才能决定"值如何跨站交付" ⇒ 形状动物园。四实现（LLVM `CoroSplit`、GCC actor、rustc `StateTransform`、
zig 0.10.1 `gen_suspend_begin`）都在**已展开的 CFG/MIR** 上变换：挂起点 = 块/标签，恢复 = resume index switch，
跨挂起值一律进帧。论证与仓内源码锚点见 `docs/discussions/2026-09-14-uniform-lowering-study.md`。

### 3.2 我方分派编码（一次口径纠正，术语表已固化）

- **不是**"跳表 + indirectbr"，而是**无表的"基址 + 偏移"计算 goto**：
  - 挂起点写 pc：`[z_labeladdr(R) 取址, sub(R − base), trunc u32, store pc, z_br(exit)]`（帧首槽 `u32`）
  - entry 派发：`[pc load, intcast u32→usize, add base, z_indirectbr([0, resume ids…])]`
  - 锚点：`z_lower.zig:2713`（帧首字段）/`:2751`（base）/`:2804`（entry）/`:2809`（存 pc）；后端 `llvm.zig:6154 airZLabelAddr`、`:6169 airZIndirectBr`
  - **函数内除 entry 外全静态** `z_br`/`z_condbr`（原生化 P3/P4 已完成；见 `docs/sessions/2026-09-08-zpass-native-goto-plan.md`）
- 结论：**轴 B（调度）不是形状 bug 来源**，动态派发面仅 entry 一处；仅轴 A（变换单元）需改。
- 已固化到 `docs/zpass-glossary.md`（`dispatch`/`pc` 两条）——**此后以术语表为准**。

### 3.3 发射端结构不变量（上一轮返工的病根，务必遵守）

后端 `codegen/llvm.zig:6412 airCondBr` **不建续接块**（"No need to reset the insert cursor since this instruction is
noreturn"）。因此臂路若要以 `store + z_br(DONE)` 收尾，必须先**汇入一个 join 块**（`appendCondBr` 注释：
"re-entry arms always end with br to converge, a structural requirement"），否则 LLVM 报
`error: Invalid instruction with no BB`。
⇒ **纪律：先验证发射形状能降，再写准入识别器**（return-dispatch 片 survey 侧一次通过、发射假设错两次）。

### 3.4 catch fallback 的形状边界（探针实测）

同一源码形式 `z_call f() catch X`：
- `X = 常量 7` → **PASS**（站 + `is_non_err` 都在容器 `block` **内**）
- `X = if (err == …) … else …` → **REJECT**（站仍在块内；fallback 臂 = 嵌套纯值块 + 两个 `unwrap_errunion_err`）
- `X = switch (err)` → **REJECT**（站**移出**容器；`switch_br` fallback，`.cold` else 调 `corruptSwitch`）
⇒ 形状识别器**原理上无法穷尽**。钉在 `tests-probe/cs-if-fallback.zig`。

### 3.5 纯派生准入的判据（A 切片）

`compRematOk` 可收的族：**操作数的确定性函数 + 无副作用 + 无控制**（按段重放必得同值）。
本次加入：位内省（`clz`/`ctz`/`popcount`/`byte_swap`/`bit_reverse`）、元素·字段派生
（`struct_field_val`/`struct_field_ptr[_index_0..3]`/`ptr_elem_ptr`/`ptr_elem_val`/`slice_elem_ptr`/`slice_elem_val`/
`optional_payload_ptr`）、指针谓词（`is_null_ptr`/`is_non_null_ptr`）。**每个门各自持有白名单，不动 `compPureData`**。

### 3.6 形状动物园量化（D9 证据）

`z_lower.zig` 13288 行 / 125 函数；`plantSurveyShape` **2070 行**；`PlantSurvey` **33 字段 = 10 形状族**；
发射代码 `survey.<shape>` 查询 **268 处**；41 个 decline 点；42 个 `*Holds/*Ok/*Of` 谓词；
近 8 个功能提交 +339/-10、+340/-52、+221/-6… ⇒ **每 1–2 例 ≈ 150–340 行**。

---

## 4. 本日完成清单（含验收）

| 条目 | 提交 | 验收（实测） |
|---|---|---|
| catch-join 首期（站提到容器外，值选择留容器内） | `9410aeae` | 5 例转正（`zfn-const-catch`、`zfn-catch-var`、`zfn-catch-cross-unwrap`、`inferred-catch-cross-suspend`、`net-epoll-errors`） |
| return-dispatch 尾（双臂 br 进 join 块，终站投递整值） | `20b3c39d` | `run-bug.sh ret-dispatch-min zfn-erru-nested` PASS；关键词全量 5/5；2 例转正（tests 417→419） |
| 纯派生准入（A 切片） | `de76ed06` | `run-bug.sh bitops-u64 structarray-elem` 2/2 PASS；全量 `run-tests.sh` pass=419 reject=0；`run-reject.sh` 37/37 gaps=0；转正 2 例（tests 419→**421**，inbox 32→**30**） |
| 中途回退（纪律） | — | 试把 `pureFlowBodyOk` 基谓词换成 `compRematOk`（把 `stress-bigframe-manylocals` 从 `%93` 推到 `%153`），因目标例未转绿而**回退** |
| C 本体设计草案（17/24 例坐标 + A/B/C + C1–C5 切片） | `92d5a20b` | — |
| 降层错误研究（四实现对照 + 其他 8 项设计问题 + 分阶段方案） | `cbe71894`、`a68b728d`、`227166f6` | 已固化进术语表与 D9 |
| D1 迁移 / spawn-meta / IES spec / net-epoll（本日前半段） | 见 §1 表 | 62 例混用改写、残留混用 0；spawn-meta 3 修 + lint；net-epoll 2 例转正 |

---

## 5. D9 阶段 0 spike 精确接力指令（若拍板 (a)）

**目标（唯一）**：验证"把 AIR 展开成 CFG 后，站位于容器臂内**不再是特例**"——用最小代价换一个**可否决重构的判据**。

**不变量**：
1. **不动绿路径**：不修改现有识别器/门的语义；spike 代码走独立路径或独立分支（建议 `git checkout -b wip-flat-cfg-spike`，与
   `wip-load-tail-arm` 同规格：**可随时丢弃**，通过后推分支再谈合并）。
2. **范围**：只覆盖 if 族 4 例（`branch-promote-both`、`branch-promote-else-yield`、`opt-if-capture-orelse`、`zcall-as-if-cond`）。
3. **交付简化到极致**：跨站值**一律**走帧槽（不追求零成本），目的是证明"形状无关"而非性能。

**步骤（建议）**：
1. 用现成 `CfgSurvey`（`z_lower.zig:6513` 附近）把 comp body 的容器展开成"块 + 标签"图：`block`/`loop`/`cond_br`/`switch_br`
   各自固定套路；每块分配 label id；站（z_call）所在块记录"续接点 = 本站之后的块首标签"。
2. 站的发射统一成三段：**S 段**（首进入 setup + call）、**R 段**（恢复：重派生 args + call + 结果入帧槽）、
   **续接**（`z_br(cont_label)` 回到臂内续接点；值从槽 load）。
3. entry 保留现有 pc 派发（`z_indirectbr`），**不必**改 switch（轴 B 与本次无关，见 §3.2）。
4. 只把这 4 例接到新路径（其余仍走旧路径），跑关键词验收：`./work/run-bug.sh branch-promote opt-if-capture zcall-as-if-cond`
   → 期望 4/4 PASS；再跑 `./work/run-tests.sh` 全量确认 421 不破。

**度量（写进会话记录）**：
- 新路径**新增行数** vs **可删除的旧形状代码行数**（含门豁免点数量）
- 4 例是否**天然通过**（若仍需形状判断 ⇒ "层错误"不是唯一根因，需重估）
- 现绿用例的帧大小/指令数（`-O2` 下）是否回退，以及回退幅度（决定阶段 2 省略层的必要性）

**放弃判据**：若展开必须重写 > ~500 行共享机械（`plantFrontAssemble`/`plantFlatSegments`/`plantElseTail` 等），
或 4 例仍各需专门判断，则**停下来重新评估**，不要惯性投入。

---

## 6. C 本体切片表 / 非形状待办 / 建议顺序

切片（详见 `docs/discussions/2026-09-14-container-interior-station.md`，坐标见 §1 表）：

| 片 | 内容 | 预期收口 | 代价 |
|---|---|---|---|
| C1 | 臂模型扩：单臂站 + 臂内 `store` 后置码 + 每臂投递；解除"二臂"硬编码 | 4 例（if 族前四） | M |
| C2 | 非 void 子值 + 站后尾码（局部槽在臂内，尾站读它） | `net-retry` 等 7 例中视形状可达者 | M–L |
| C3 | N 臂（switch）：`appendZSwitchBr` 或 index 分派（参照 `lowerCompSwitch`） | 3 例 | L |
| C4 | 环内站续接标签（`repeat` 边不动） | 8 例 | XL |
| C5 | 嵌套容器（臂内再嵌纯容器/块值 join） | 2 例 | L |

**施工纪律（每片）**：① 先验证发射形状能降，再写准入（§3.3）；② 每片只动**一个**硬编码点，不夹带放宽；
③ 收口判据 = 目标例双模式 PASS + `tests-reject/` 37/37 `gaps=0` + `tests/` 不破；④ **无测试收益不下放**。

非形状待办（**不计入重构理由**）：leaf `z_yield` 1（`vector-shuffle-splat`，item 23 `@shuffle`/`@splat`）、spawn 语义 2
（`nested-spawn-two-level`、`zfn-loop-spawn-pool`，D2）、运行时缺陷 1（`cancel-defer-unwind`，D3/item 17/18，
需先在 `wip-drain-bisect` 上二分 item 18 的崩因）。

建议顺序：**D9 拍板 →（(a) 则先 spike）→ C1 → C2 → C3 → C4/C5**；非形状项可并行插入（互不依赖）。

---

## 7. 环境、纪律与清账

### 7.1 构建与运行
- `./work/build.sh`（无参 = auto，含 stage3 + 内容哈希缓存；源码未变时应秒级缓存命中）。
- `run-*.sh` 默认 `ZIG_CO_JOBS=16`；**不要**传 `-j16`/`--incremental`；`[-jN] [keyword...]` 支持关键词筛选。
- **build 与 run 分两次 bash 调用**；**不要**加 `|tail`/管道过滤（会吞 exit status）。
- zig 官方调试选项经 `ZIG_CO_ZFLAGS` 传：`--verbose-air`、`--debug-log z_lower`（**两参数形式**；`--debug-log=scope` 被拒；
  两选项**同用会互相吞输出**）。

### 7.2 纪律（与本仓 AGENTS.md 一致）
- **改编译器源码才 build + 全量回归**；**纯测试文件改动**只跑受影响关键词。
- 提交/推送后**不重建、不重跑**测试；push 默认允许（已提交即可推）。
- 中文只允许出现在 `docs/`、`ref/`、根 `README.md`；源码/注释/提交信息全英文。
- 不篡改历史：`docs/sessions/**`、`docs/archive/**`、`docs/discussions/**`、`docs/progress.md` 旧条目不回改；
  台账只加 dated 行（**例外**：当天自己新写的行可当场纠正，本日已用于数字口径统一）。
- 临时 debug 探针必须在本轮结束前清除（本日加的 6 处 `comp survey tmp` 已全清）。
- 不使用 `/tmp`（用 `work/tmp`）；有价值工具放 `work/tools/`（入库）。

### 7.3 磁盘二进制与缓存状态
- 磁盘 stage3 二进制 `work/zig-src/build/stage3/bin/zig`（17:16）与当前源码**一致**：`de76ed06` 之后编译器源码**零改动**
  （`git diff de76ed06..HEAD -- work/zig-src/` 为空），且当时的重建为**内容哈希缓存命中**（证明内容与现值相同；
  文件 mtime 晚于二进制只因回退改写）。
- 续作前可先跑 `./work/build.sh`：若秒级命中即无需重建。

### 7.4 工具与日志
- 工具：`work/tools/zfn_bodies.py`（z_fn 体扫描）、`rewrite-mixed-zfn.py`、`census-mixed-zfn.py`（D1 迁移）、
  `check-spawn-meta.py`（spawn ResultType 约定 lint）、`check-guard-coverage.sh`（守卫↔钉子对账）、`peak-rss.sh`。
- 日志：`work/log/run-<suite>-<MMDD-HHMMSS>/`（每次运行目录自我维护，矩阵日志在其 `matrix.log`）。

---

## 8. 锚点索引（续作最常查）

| 主题 | 位置 |
|---|---|
| 研究结论 / D9 证据 / 四实现对照 | `docs/discussions/2026-09-14-uniform-lowering-study.md`（§2 对照、**§2.1 我方分派编码**、§4 其他设计问题、§6 路径） |
| C 本体坐标与切片 | `docs/discussions/2026-09-14-container-interior-station.md`（§1 坐标、§4 C1–C5、§5 待拍板） |
| 决策台账 | `docs/zpass-open-issues.md` §5.0（D1–D9，**D9 = 降层错误**） |
| 术语（权威） | `docs/zpass-glossary.md`（`dispatch`/`pc`/`shape zoo`/`station`/`segment`…） |
| 本日全过程 | `docs/sessions/2026-09-14-d1-mix-migration.md` §10–§12.6 |
| 发射端结构不变量 | `work/zig-src/src/codegen/llvm.zig`（`airCondBr` 注释 / `appendCondBr` 契约） |
| 快照回滚 / 断言 | `z_lower.zig`：`ZSnap`、`assertLowered`、`assertEmitOrder` |
| 形状动物园主体 | `z_lower.zig:7029+`（`plantSurveyShape`）、`PlantSurvey`（`:6513` 附近的形状字段族） |
| catch-join / return-dispatch | `z_lower.zig`：`catchJoinHoists`/`catchJoinStationOf`/`rewriteCatchJoin`、`RetDispatch`/`retDispatchOf`/`rewriteRetDispatch` |
| 原生化（扁平标签 + 直接跳转） | `docs/sessions/2026-09-08-zpass-native-goto-plan.md` |
