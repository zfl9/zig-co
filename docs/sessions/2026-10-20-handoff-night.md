# 2026-10-20 夜间交接（回家后第二轮复核会话）

本文件记录回家后这一段会话的落点、验证读数，以及明天到公司继续的入口。机器状态：工作区
`/home/zfl9/zig-co`，编译器源码 `work/zig-src`，stage3 编译器 `work/zig-src/build/stage3/bin/zig`。
上一份交接（办公室机器 `/root/zig-co`，水线 `e896741e`）见 `docs/sessions/2026-10-20-handoff-evening.md`。

## 一、当前状态（可直接开工）

- 分支 `master`，已与 `origin/master` 同步、工作区干净；HEAD `1fe2bf1f`。
- 构建指纹：`1d397fa08fc3eb5109f28c10b84fb9e3dcc79c697301fcdb91f6ec58c3b5675f`
  （重算：`(source work/tools/source-stamp.sh; zig_co_source_fingerprint work/zig-src)`）。
  它是**注释改动**后的重测值：`e896741e` → `e06f068c`（两处 doc 指针改实述）→ `1d397fa0`（把重复的
  说明合并成一段）。三次构建之间源码语义零差异，四条腿每次都重测。
- 水线（均在 `1d397fa0` 上实测，退出码全 0，**17 闸**）：

  | 项 | 读数 |
  |---|---|
  | 正例 | **553/553**（`./work/run-tests.sh`） |
  | 拒降 | **63/63 ＋ 17 闸**；注解 `cases=63 annotations=64 matched=64 uncovered=0 mismatch=0`；pseudo residue `OK`；守卫 `guards=30 covered=25 gaps=0 allowlisted=5`；借出 `0 findings (59 impure scopes)`；术语 `anchors=82 stale=0`；**spec refs `0 occurrence(s) over 0 (file, section) pair(s)`**；四形状 `switch=1 indirectbr=0 blockaddress=0`；`demote: loop_carried=9`；`coverage: 902 instruction(s) over 6 pin(s)`；air data `tags=222 narrow=35 overrides=35 cited=8 arms=195`；walk `tags=222 visit=218 live=222 extra_rows=34 abstain=4` |
  | 单元 | **64/64** |
  | 探针 | **8/8**（`perf-` 组） |

- `z_lower.zig` 现 8957 行（合并一段注释后少一行）；`docs/review-zlower.md` 1932 行；
  `docs/sessions/` 计数 **142**（本文件加入后）。
- scratch 读数：`work/tmp` **2.1G**、`work/log` **1.3G**（清理范围仍待裁定，见 §三）。

## 二、本段会话做完的事（12 个提交）

### 1. spec 节号棘轮闭环：62 处改写 → 45 处清空 → 基线排空（17 闸）

- `09fa5a79`/`55585f38`：把 62 处同句 `// Spec 1.1 …` 按**规则实述**改写（“1.1”在本仓至少三种含义：
  must-contain-z / mix ban / 分类约束，禁止盲 sed），同时新增 `work/tools/check-spec-refs.py` 棘轮门：
  基线缺失、重复、作废、新引用四向 FAIL（新门加进 `run-reject.sh`，16→17 闸）。
- `68d69af1`/`4746a450`：余下 **45 处**一次性改成实述（35 个文件 ＋ `tests-reject/README.md` 2 行活索引），
  allowlist **排空**（只留说明头）。从此任何新引用第一次跑就 FAIL；加行＝有理由的例外，不是图省事。
  顺带修了工具显示 bug（作废条目提示曾打印 `None`，现在打印真实 allowlist 路径）。
- `tests-bug/README.md` 的 9 处属**已毕业案例的按日期历史记录**，与 `docs/sessions/**` 同性质，
  门按设计只扫 `tests*/**/*.zig`；边界写在工具 docstring 的 Blind spots。

### 2. 台账收口核查（`9b6992f6`）

机械核查确认 **D1–D43 全部有处置行、Q1/Q2 已关闭**，台账顶部加“状态（2026-10-20 收口核查）”节，
写明当时唯一保留项是 D23 的 45 处余额（随后在本段清空，故现为“按裁定保留的待办：无”）。

### 3. README 补账 ＋ 水线口径统一（`6f6dc720`）

sessions 计数 140→141 校对；`docs/zpass-open-issues.md` §2 立“现行水线（唯一基准）”一节，
避免多处读数各自漂移。

### 4. 第二轮（处置增量复核，档位 C）开章 ＋ U25（`786e2747`）

- 基线量化：现行 `z_lower.zig` 相对第一轮精读范围 **+934/−511 行、187 hunk、58 个顶层声明被触碰**，
  其中逻辑改动 ≥5 行的 39 个（占现行 57%）；来源 18 笔提交全部是上一轮处置的落地。
- 台账新增 `# 第二轮：处置增量复核（档位 C）`：开轮依据表、五问方法（目的／只覆盖声称的路／新契约／
  自检前件／锚点覆盖失败路径）、**处置↔落地提交对照表（18 行）**、覆盖表 U25–U36 ＋ U37+（z 栈扩面）。
- 单元切法改为**按函数切**（旧 U1–U24 的行边界已被 934 行改动整体挪动），发现续号 D44 起。
- **U25（TaskHead 族）核对通过**：`resolve` 返回 `TaskHead`（不再 `?`）、六次 `fieldIndex` 各自
  `orelse ice`、索引漂移 `ice` 点名双方值、`variantMatches` 已删、三处消费点无 decline 分支。

### 5. D44：源码注释不许指路 doc 文件（`048bcdd3` 修 ＋ `ce7d4bbf` 关账）

- 发现：`z_lower.zig` 两处注释（197 行 TaskHead doc、1480 行 pseudo residue）又用
  `docs/zpass-policy.md` ＋ 节名指路，由 `96d596df`(Q1) 与 `59c9d24c`(D43) 新写进来 —— D23 的形状
  随新代码长回来了（D23 当时只人工横扫、没配门）。
- 处置取 **(a)**：两条注释改规则实述；`grep -n "docs/\|\.md\b" work/zig-src/src/z_lower.zig` 现在无输出。
- **(b) 源码侧指针门（扫 `work/zig-src/src/z_*.zig`，17→18 闸）留待裁定**，尚未实施。

### 6. Q2 前件首次实测：跨模块探针（`81534e87`）

- 问题：“一个编译只有一个 `ZTaskContext`”此前只有论证（代码 `doImport(…,"root")`=`zcu.root_mod`，
  `PerThread.zig:1985`）。新增 `tests-probe/multi-module-context/{a.zig,b.zig}`：两模块各声明
  `ZTaskContext` 且各自有 `on_finish`，编译 rc=0、输出 **`hook=A` ×2**、无 ICE ⇒ 单槽即全部真相。
- 跨模块探针**不在 suite glob 内**（engine 每 case 只编译一个文件），手工命令与期望输出写在
  `tests-probe/README.md` 的 “Not run-probe runnable (2026-10-20)” 节。
- 记录级观察：模块级 `ZTaskContext` 被静默忽略是**规格承诺**（只承诺 root），非缺陷；
  `docs/z-guide.md` 是否补一句待定。

### 7. U26 ＋ U27 复核（`ce7d4bbf`、`5ea816fb`、`1fe2bf1f`）

- **U26（460–958）通过**：D42 视图窗口（`emitTerminalSequence` 两处 payload 回填＝size 走读 →
  `ensureUnusedCapacity` → `appendSliceAssumeCapacity` → `setPayload`（活取 `dataPtrOf`），中间不持视图）；
  `outer_else` 六槽精确；`verifyLoweredAir` 在 `comp.mutex` 内迭代 drain，`verifyBody`→`assertChildren`
  只读 tag/data/extra，无自锁死。
- **U27（960–1690）通过**：帧布局族 ＋ `zLowerFnBody`（本轮风险最高段）。要点：
  - 混用守卫两条 ICE 中 `call < spawn` **不可达** —— Sema 把 `Air.ZSpawn.call` 建成 `.@"z_call"`
    （`Sema.zig:8189-8195`），恒有 `call ≥ spawn`；另一条只在前端放行它自己禁止的体时触发。
  - 两相收敛“no cap”成立：`expandDrive` 每轮要么展开一个、要么记入 `skipped`，必有进展；
    每轮 `verifyLoweredAir` 是 O(指令数) 的 tripwire，整体平方级但 n = 站点数，注释已写明。
  - **D8 的认领条件已随两相消失**（`pseudos_none` 没了）：现在“无站点体”由 `emitPlan` 不 decline 来认领，
    由两个转正用例（`zfn-pruned-yield.zig`、`zfn-pruned-yield-actor.zig`）＋ 553 钉住。
  - 计数器如今只服务三处：混用守卫（call/yield/spawn）、展开开关（spawn/resume/cancel）、诊断行。
  - Q2 入口检查只查 `z_ctx_validated == .none`，**不读任务字段表**（D8 教训）✓
- **自伤与更正**：D44 的第一版修改在 `zLowerFnBody` 里**新增**同义段落而不是替换旧段落，同一件事说了两遍
  （`5ea816fb`）。教训入账：注释类修改也要整段读一遍再落笔。
- 记录级观察：`z_task_count` 唯一读者是 debug 诊断行（D39 删掉的 `yield_count` 是零读者），保留；
  若诊断行改格式它会退化成 D39 的形状。

## 三、台账与待裁定批次

- 台账 `docs/review-zlower.md`：第一轮 U1–U24 全读 ＋ D1–D43 全处置；**D44 已关**；Q1/Q2 已关；
  “按裁定保留的待办：无”。第二轮覆盖表：**U25/U26/U27 已读 ✅**，U28–U36 ＋ U37+（z 栈扩面）未读。
- 待用户裁定（都在等一句话，不阻塞复核推进）：
  1. **D44 候选 (b)**：源码侧 `docs/`/`*.md` 指针门要不要上（扫 `work/zig-src/src/z_*.zig`，17→18 闸）。
  2. `docs/z-guide.md` 是否补“模块级 `ZTaskContext` 被忽略（只认 root）”一句。
  3. **scratch 清理保留范围**：`work/tmp` 2.1G、`work/log` 1.3G。建议保留：最近 5 次完整 `work/log`
     运行、文档引用的证据目录、`work/tmp/commit-msg-*.txt`、D43 复现件 `work/tmp/rej-typeerr-in-zfn.zig`。
  4. 发布五件仍留到 release point，按 `docs/zpass-roadmap.md` 执行。

## 四、明天的下一步

1. **U28 = `decodeStationSite`（1692）/ `ZSite`（1788）/ `Walker`（1815）/ `collectUnenumerated`（2332）**，
   对照三条落地提交：`ecc1bc43`（spawn 记录改在 `extra()` 里解码并挂闸行）、`80334419`（loop 体尾不是
   repeat 就拒）、`1845a090`（只读站点统一走只读实例）。风险点：解码器与生产者（Sema 写 `extra` 的形状）
   必须逐字段对账；`Walker` 的 `sema` 借用是“每次读活取”形状（D42 同族），要确认没有跨 append 持有。
2. U29–U36 按台账覆盖表推进；U36 后扩半轮到 z 栈其它文件（`Sema.zig` z 面、`Zcu.z_ctx_validated`、
   `lib/std/ztask.zig`）。
3. **每次源码改动的固定流程**：`./work/build.sh` → 核指纹 → `./work/run-tests.sh` →
   `./work/run-reject.sh`（**查 exit code**，现 17 闸）→ `./work/run-unit.sh` → `./work/run-probe.sh -j8 perf-`
   → 记账 → 提交 → push。纯文案/改名可只跑 build ＋ 代表例。

## 五、关键文件锚点（现行行号）

- `work/zig-src/src/z_lower.zig`（8957 行）：`verifyLoweredAir` 887 · `FrameLayout` 966 ·
  **`zLowerFnBody` 1332** · `countZPseudos` 1552 · `firstResidueTag` 1565 · `switchArmOf` 1579 ·
  `surveyBodyMembers` 1597 · `compChildCall` 1652 · **`decodeStationSite` 1692**（U28 起点）·
  `ZSite` 1788 · `Walker` 1815 · `RefWalker` 2262 · `collectUnenumerated` 2332 · `expandDrive` 3124 ·
  `findUnskipped` 3518 · `emitPlan` 7882。
- 生产者侧：`Sema.zig` `ZSpawn` 构造 8180-8225（`.call` 被建成 `.@"z_call"` 就是混用守卫不可达的根据）、
  `zcu.z_ctx_validated` 发布 7419；`PerThread.zig:1985`（`"root"` → `zcu.root_mod`）。
- 门与工具：`work/tools/check-spec-refs.py`（基线已排空）、`work/tools/spec-refs-allowlist.txt`（只留说明头）、
  `work/tools/README.md`（工具索引与状态）、`work/run-reject.sh`（17 闸序列）。
- 交接相关：`docs/zpass-open-issues.md` §2“现行水线（唯一基准）”、`docs/zpass-policy.md`
  （“In-process failures” 节，注释为何不许指路 doc 的裁决依据）、`tests-probe/README.md`
  （跨模块探针的手工命令）。

## 六、建议回读顺序

1. 本文件 → `docs/zpass-open-issues.md` §2（水线与闸读数）。
2. `docs/review-zlower.md` 的第二轮章节：开轮依据表 → 五问方法 → 处置↔提交对照表 → U25/U26/U27 记录
   （读 U27 的“更正”小节，那里有本轮唯一一次自伤）。
3. `docs/sessions/2026-10-20-handoff-evening.md` 的 §二（Q1/Q2/D43 与 `zLowerFnBody` 禁读字段表那条坑）。
4. 动手前只读一处代码：`z_lower.zig` 的 `decodeStationSite`–`Walker` 区间（1692–2332），配合
   `git show ecc1bc43 80334419 1845a090` 三笔 diff 对账。
