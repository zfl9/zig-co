# 2026-10-15 晚间交接 —— R3 精读收口、嵌套包线 256、内联 marker 修复、R3-11 定位

> 承接 `docs/sessions/2026-09-30-handoff-evening.md`。本轮把 `docs/review-report.md` 的 R3-01..13
> 全部处置或入账：先修 R3-06/07（P0），清完批 B，给 R3-02 定值并评估包线，实施方案 B（64→256 +
> 自解释报文），补上 R3-12/13（内联 marker 不可见 + tripwire 臂覆盖），最后定位 R3-11 的超线性代价
> （修法未实施，用户令"先记着"）。工作树干净，`master...origin/master` 同步。

## 水线（当前）

- 正向 **525/525**、reject **62/62**（exit 0；annotation `uncovered=0 mismatch=0`、marker residue OK、
  borrows/锁步/术语/投递/可达/操作数/走查全门绿）、单测 **64/64**、`tests-bug/` 空池、anchors 76/5/0。
- stage3 指纹 `0.15.2+ztask.2dea7f43…`（与工作树源码 stamp 一致；临时实验后把源码改回原内容，
  构建直接命中缓存恢复同指纹）。
- HEAD `9dbd40b6`（已推）。

## 本轮落地（按提交）

### A. 远端 pull 与 R2 收尾（`f37d4540`..`dfcd8275`）

- P2 批（`5e27b063`）：抽 helper、补断言、删 `z_lower_fns` 死 map、锚点测试；入账 `5df5027e`/`dfcd8275`。
- tuple 声明对齐三项（`8780e4c9`/`0a914a7d`/`dbd53b85`）；`z_yield` 改 must-lower（`f37d4540`，
  leaked marker 必须撞后端 backstop）。
- R2-14 收尾（`dc4f5953`：`pub` 收回私有 + `z_expand_active` 跨线程 skip 注释）；Part 17/18/19
  近读发现入账（`85f5a8da`/`1dc1f9da`）。

### B. R3-06/07（P0）修复与门效证明（`08a6947e`/`d9fe3009`/`11711695`/`6d49e0b4`）

- R3-06 = 共享 station 参数只给首个站点重连 ⇒ 其余站点读旧值：改 **per-site `relinkSiteArgs`**（收
  marker，只重写该 site）。
- R3-07 = 门缺 dispatch 边 ⇒ LLVM `Instruction does not dominate all uses!` 崩溃：`blockTargets` 增建
  `switch_br` case 边（`switchBodyTargets`/`branchTargetBlock`），缺 label 响亮
  `gateFail("branch target without a label block")`。
- 门效证明顺序：先装 07 ⇒ 顺序探针 CRASH→`emit-verify-dominance` decline；再装 06 ⇒ 三探针全 PASS。
- 三例毕业进 `tests/`：`zcall-shared-arg-two-sites`、`zcall-shared-arg-branch-arms`、
  `zcall-shared-spill-arg-two-sites`。

### C. 批 B：R3 简单项 + 新发现 R3-10（`a08fd1c3`/`088d374f`）

- R3-01 删死 forensics 循环；R3-03 删 `expandSpawn` 死参 `func_index`；R3-04 删 `verifyBody` 死 `seen`
  （含 3 处递归透传；构建曾因漏删 cond_br then 路失败一次）；R3-05 `expandSpawn` 每轮首补
  `verifyLoweredAir`；R3-08 `decodeStationSite` 锁块重排成 `expandSpawn` 形状；R3-09 `site_rank` 注释。
- **R3-10（同轮新发现，P1/P2）**：`decodeStationSite` 正常路 `swapRemove` 原先未持锁（`defer
  zcu.comp.mutex.lock()` 到作用域退出才执行）⇒ 数据竞争（UB）；随 R3-08 重排修复。
- 插曲：`audit-borrows.py` 的 `slice_return` 正则会把多行参数表误判（body 切片参数排在有括号类型之后
  即命中）⇒ 按文件既有约定把 `switchBodyTargets` 参数序改成 `(sema, case_body, view, ...)`，不改工具。

### D. R3-02 定值与包线评估（`09bee04b`/`33fe6ce7`/`5677f9b2`）

- 五处上限收敛为单个 `const max_body_nesting = 64`（`verifyBody`、`assertEmitOrder`、`Survey.walkBody`、
  `findUnskippedRec`、`locateMarkerRec`），一处定义、其余引用。
- 评估（实测）：包线**不是防崩的**——8MB/1GB 栈下 plain 与 zfn 的崩点一致（上游 AstGen/Sema 先耗尽栈，
  5000 层在 cap=64 下照样上游崩，gdb 停点 `compiler_rt.stack_probe`）；它实际是**工作量包线**：把
  "站点 × 深度"的超线性编译时间关在笼子里（400 层构造 4s 秒拒）。
- 现值 64 过紧（≈29 层源码构造即拒，机器生成的 `else if`/分派链可踩到）⇒ 建议方案 B。

### E. 方案 B：包线 64→256 + 专属报文（`b51c7bee`/`0fb5d5a7`）

- `max_body_nesting` 改 **256**，doc 重写为"服务包线，非栈保险；256 = 测试最深形状 4× 余量"。
- `.nest_depth` 走专属报文：`z pass could not lower {tag}: control-flow nesting deeper than {d} levels is
  not supported`（其余 survey reason 仍打印标签）。
- 边界复验：**60 层构造（≈130 层）由 REJECT 变 PASS**；**200 层构造（≈440 层）秒级 REJECT** 且报文如上。

### F. R3-12/13：内联 marker 支持 + tripwire 收敛（`c3c4d549`/`0205479e`）

- R3-12：`inline fn` 可携带 `@spawn`/`@resume`/`@cancel` 进入**调用者** AIR，marker 落在
  `dbg_inline_block` 体的 `air_extra` 窗口里；census 平铺扫表看得见，但展开器两处遍历只下探
  `block`/`loop`/`cond_br` ⇒ 找不到 ⇒ 残留 `z_call` ⇒ `z pass could not lower z_call: unknown`。
- 修法 **(a) 支持**：新增 `singleBodyWindow`（唯一的单体内层容器解码点：`block`/`loop` 的
  `Block{body_len}` 与 inline 体的 `DbgInlineBlock{func, body_len}`），`findUnskippedRec`/
  `locateMarkerRec`/`verifyBody` 三处共用；写入侧 `ownerBodyOf`→`ownBodyOf`、`writeBodyAt` 的 `.body`
  路→`writeOwnBody`（**保留 inline 体的 `func` 字**）；`setPayload` 的 `ty_pl` 集合补 `dbg_inline_block`
  （此处原先直接 ICE：`gateFail("payload-carrying container tag only")`，是门抓出来的）。
- R3-13：tripwire 现下探 inline 体（越界报文 `single-body window out of range`）；`switch_br` case/else
  体仍有意不在结构遍历内（体在 per-case extra，靠 residue 响亮拒绝而非错降），该事实只在
  `singleBodyWindow` 的 doc 声明一次。
- 回归测试两例：`tests/inline-helper-spawn-resume.zig`（普通 fn 内联助手 spawn+resume+cancel，两个调用点、
  含循环体内调用）、`tests/inline-helper-resume-in-zfn.zig`（z_fn 经内联助手驱动子任务）。

### G. R3-11 定位（`9dbd40b6`，修法未实施）

- 环境无 `perf`/`callgrind` ⇒ 用 `eu-stack -p <zig-pid> -d -n 30` 采样（临时把包线设 1e6 构建
  `e2a6224f…`，事后已回退）。400 层 `if`：埋站 **39.3s** vs 顶层站 **11.4s**（差 ≈28s）。
- 埋站样本 **87% 含 `z_lower` 帧，最内 `z_lower` 帧 36/46 = `parentBody`**；链
  `emitPlan → spillAnalyze → useIsLoopCarried → stationRunsAfterUse → commonLoopBody → parentBody`，
  自耗时几乎全在 `body_of` 哈希查找 + wyhash；对照组只 3/9 进 `z_lower` 且无一走 `commonLoopBody`。
- 机制：`spillAnalyze` 是 `(def × 全指令)` 的 N² 双重循环，`commonLoopBody(a,b)` 每次调用都沿
  `parentBody` 爬完整条祖先链（每层一次 `body_of.get`，O(depth)）；单站点时 `seg_of` 让几乎每对都进去
  ⇒ ≈ 1M 对 × 平均 ~200 层 ≈ 2×10⁸ 次哈希 ≈ 28s（量级吻合）。
- 修法建议（未实施）：① `commonLoopBody` 换**每体预计算的 loop-祖先链**（无循环 ⇒ 空链 O(1) 早退，
  去掉每对的 depth 因子；最小、收益最大）；② 把 `station_body`/`station_pos` 等与 use 无关的量提出循环；
  ③ `body_of`/`pos_of` 按体缓存。
- 与包线的关系：256 层内实测 120 层构造埋站 **5.7s** vs 顶层站 4.9s（差 0.8s）⇒ 超线性区已被包线挡在
  **不可达**；① 应在"将来抬包线"之前做，现在做收益 <1s。

## 关键机理 / 裁定

- **包线语义**：`max_body_nesting`（现值 **256**，≈128 层源码构造）是**工作量**包线，不是栈保险；更深的
  输入由上游 AstGen/Sema 先崩；超限是 decline（专用报文），不是错码。
- **为什么不能靠 AstGen/Sema 预打标"这个 fn 要不要跑 z pass"**：`z_fn` 位本身早在函数类型上（静态），
  但"有没有待展开的 marker"是 **post-analysis 事实**——内联会把 marker 带进调用者（census 证据：
  调用者 `is_z_fn=false markers call=1 spawn=1 resume=1`）；另外标记集是逐实例的，三路由选择与残留报告
  都基于最终 AIR。hook 在 `Zcu/PerThread.zig` 的 `analyzeFnBodyInner` 收尾处**对每个被分析的 func
  instance 无条件调用**；普通 fn 只做原地展开（无 frame/dispatch/更低），z_fn 才 `lowerBody`。
- **`@spawn` 自身完成第一次驱动**：leaf 无 yield 时 spawn 返回即 `.done`（一次 resume 都没有）；每多一个
  yield 恰好多一次 resume。写测试期望值时以此为准。
- **失败必须响亮**：内部不变式走恒开 `gateFail`/`ice`（例：`setPayload` 的容器标签集、
  `single-body container expected`）；用户可见路径走 Sema 诊断；OOM 直接传播。
- **R3-06/07 方案**：per-site relink + 门建 dispatch 边；禁止"两站共享值就 decline"这类窄门绕过。
- **switch 臂**：marker 在 `switch_br` case 体内仍是记录在案的 out（residue 拒绝），不在本轮范围。
- **z_fn 不能 inline**（AstGen 门）；inline fn 内可以有 `@spawn`/`@resume`/`@cancel`，本轮已支持。

## 下一步

1. **Pass C**（`z_lower.zig` 行 1–1713 逐行）与 **Pass D**（Part 15/16 重读成逐行或明确记为机制级已核）。
   高风险区：裸指针/`@ptrCast` reader 族、`routeTopInst`/`seg*`、`FrameLayout` 偏移数学、
   `emitEntryDispatch`/`emitResultPointer`。
2. 若要抬包线：先做 **R3-11 ①**（loop-祖先链预计算），再做边界测试与文档口径更新。
3. R2-15 保持观察；R2-17 register 侧维持暂缓。
4. 死文档/死注释/死函数继续扫；`work/tools/` 逐个试用。
5. 发布五项继续封存，用户主动发起。
6. hygiene：`work/tmp/` 本轮 scratch（`gen-deep-nesting.py`、`sample-stacks.sh`、`agg-stacks.py`、
   `samples-*.txt`、`time-*.txt`、`commit-msg-*.txt`）由用户手动清；R3-11 的采样命令已写进 report。

## 关键文件锚点（当前树）

- `work/zig-src/src/z_lower.zig`（7788+ 行）：`max_body_nesting:97`、`setPayload:348`、`verifyBody:899`、
  `findUnskippedRec:3182`、`locateMarkerRec:3228`、`singleBodyWindow:3293`、`writeOwnBody:3316`、
  `ownerBodyOf:3339`、`writeBodyAt:3347`、`parentBody:4751`、`commonLoopBody:4758`、
  `stationRunsAfterUse:4833`、`spillAnalyze:4849`。
- `work/zig-src/src/Zcu/PerThread.zig`：hook `z_lower.zLowerFnBody`（`analyzeFnBodyInner` 收尾）。
- `work/zig-src/lib/std/zig/AstGen.zig`：z_fn 门（inline/export/cc/variadic、yield⊕z_call、隐藏三参）。
- 新测试：`tests/inline-helper-spawn-resume.zig`、`tests/inline-helper-resume-in-zfn.zig`、
  `tests/spawn-deep-nesting-12.zig`、`tests/zcall-shared-arg-two-sites.zig`、
  `tests/zcall-shared-arg-branch-arms.zig`、`tests/zcall-shared-spill-arg-two-sites.zig`。
- 文档：`docs/review-report.md`（R3-01..13 + "2026-10-15 — 嵌套深度包线评估" + "决定与落地"）、
  `docs/zpass-final.md`（构造维度；未承诺深度）、`docs/z-guide.md §7`、`docs/zpass-glossary.md`。

## 建议回读顺序（回家后快速上手）

1. `docs/review-report.md` 的 R3-05..R3-13 与"嵌套深度包线评估"节（本轮全部结论都在那）。
2. 本档 §关键机理 + §下一步。
3. `git log --oneline a0a3eef2..HEAD`（本轮 24 个提交的完整序列）。
