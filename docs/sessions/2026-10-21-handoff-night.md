# 2026-10-21 交接（办公室 → 回家接续；第二轮复核 U30 ＋ D49–D53 处置）

本段在办公室机器 `/root/zig-co` 上完成；回家接续请先 `cd /home/zfl9/zig-co && git pull --ff-only`。
本文件记录落点、实测读数与下一入口。上一份交接见 `docs/sessions/2026-10-20-handoff-night.md`。

## 一、当前状态（可直接开工）

- 分支 `master`，与 `origin/master` 同步、工作区干净。代码与测试两笔：`fa65779d`（D49–D53）、
  `80b59fed`（switch else 锚点转正）；其前是 `118a9d95`（U30 记录 + staged 探针）、`3e63feb1`（标签清单顺序）。
- 构建指纹：`c52bc60897f235a72335303da5801b58b318a3c814e8ddcee791374b7d9e5a2e`
  （`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
- 水线（本指纹**按抽样纪律**测量，不是全量；退出码全 0，18 闸）：

  | 项 | 读数 |
  |---|---|
  | 正例 | **557/557**（`5bb61a85…` 的全量 556 ＋ 新钉 `tests/resume-in-switch-else.zig` 单跑 PASS；**未做全量重跑**） |
  | 正例抽样 | `run-tests.sh resume switch spawn drain` **81/81**（含新钉）、`run-tests.sh zcall zfn cancel defer` **134/134** |
  | 拒降 | `run-reject.sh zfn residue drain` **16/16** ＋ 18 闸 `rc=0`（`pseudo residue check: OK`、`guards=30 covered=25 gaps=0 allowlisted=5`、`audit done: 0 findings (59 impure scopes)`、`anchors=82 stale=0`、`source doc refs 0 over 171`、`air data tags=222 … arms=195`、`walk tags=222 visit=218 live=222`） |
  | 单元 | **66/66**（`./work/run-unit.sh`） |
  | 探针 | **8/8**（`./work/run-probe.sh -j8 perf-`）；`tests-probe/` 现 13 例（12 过、1 例 `void-switch-plain` 崩溃，见 §五） |

- `work/zig-src/src/z_lower.zig` **9403 行**；`docs/review-zlower.md` **2360 行**；`docs/sessions/` 计数 **143**
  （本文件加入后）。

## 二、本段做完的事（4 个提交）

1. **`3e63feb1` 伪指令标签清单改按因果排序**：10 处清单统一成 `z_yield` → `z_call` → `z_spawn` →
   `z_resume` → `z_cancel` → `z_task` → `z_task_ty`（planted 三枚仍排尾）；8 处 125–129 列的 `unreachable`
   守卫顺手折行到 ≤110 列；`Air.isZResidueTag` 的注释写明"按因果、不按 enum 声明顺序"作为唯一口径。验证：构建、
   单元、`spawn cancel drain zcall zfn switch` 187/187、`zfn recursive residue` 16/16 ＋ 全局闸。
2. **`118a9d95` U30 复核**：读 `driveActorInner` → `expandCancelOne`（3337–4185，自 `d5f17fdb` 起逐字节未变），
   四处跨层核对（`Air.unwrapSwitch` 的读取次序 ↔ `writeSwitchBody` 的写入/预留；`z_drain_ranges` 三处扫描 ↔
   写入；`z_drain_ranges` 与 `Air.SwitchBr` 的字数；`std.ztask.Task` 的键 ↔ `Zcu.z_task_ty` 的自述）＋ 一次实测
   （`switch` else 臂里放 `@resume`）。记录与 D49–D53 全部入账。
3. **`fa65779d` D49–D53 处置**：三处注释改实述（`expandDrive` 的"top-level / in plain fns / deny-listed"、
   四处"codegen `todo()`"、"`@Task()` 按 actor 签名键控"）；`abiSizeSema` 的 `OutOfMemory`/`AnalysisFail` 从
   "当成形状不符吞掉"改为 `log.debug("fail step=… err={s}")` ＋ 上抛（5 处），drive 侧唯一保留的 decline
   （`z_actor_ret_ty == .none`）带上名字 `step=drive-no-actor-ret`；`spliceAtLoc` 加 `inserted` 标志 ＋
   `gateFail("splice position not in its body")`（`4081`）。
4. **`80b59fed` switch else 锚点转正**：`tests-probe/probe-switch-else-resume.zig` →
   `tests/resume-in-switch-else.zig`（钉 `writeSwitchBody` 的 `.switch_else` 定长、`locatePseudoRec` 的 else
   扫描、`ownerBodyOf` 的 `.switch_else`），正例计数 556 → 557。

## 三、U30 读后的结论摘要（供回家快速对齐）

- **switch 回写与读取侧逐字同形**：`SwitchBr{cases_len, else_body_len}` → hint 袋 → 每 case（3＋items＋
  ranges×2＋body）→ else body，正是 `Air.unwrapSwitch` 的 `branch_hints_start`/`cases_start` 读法；预留量与随后
  全套 `AssumeCapacity` 的消耗**字数相等**。预留后重建 `airViewOf`，源在老板载、目标在店尾 ⇒ 无重叠。
- **drain 的搜索/定位/写入三方对称**：三处都在 `comp.mutex` 下取条目、同读 `air_extra`；递归用与主搜索同一套容器表
  ⇒ 到达集合逐位相同；defer 被克隆进侧子块分析，"referenced by no body"，所以不会与主 body 重复。
- **`sameBody`／`Arm` 闭合**：四元组（owner/arm/drain_site/case_idx）判"同一 body"，`pos` 不参与；六种 `Arm`
  在 `ownerBodyOf`/`writeBodyAt` 里各有去处，switch/drain 两族都带 `orelse gateFail`。
- 五条发现的定性与处置理由见 `docs/review-zlower.md` 的 D49–D53 各节（本段已全部落地）。

## 四、台账与待裁定

- **D1–D53 全部有处置行**；Q1/Q2 已关。本段无新增疑点、无待裁定批次。
- 唯一"欠账"是**水线的全量重跑**：本指纹正例的 557 是"556 全量 ＋ 新钉单跑"的合成数（按你"只抽样"的指示）。
  下次方便时跑一次 `./work/run-tests.sh` 把它落实，读数写回 `docs/zpass-open-issues.md` 的现行水线。

## 五、下一步

1. **U31（`expandSpawnOne`，4250 起，约 350 行）**：本段之外最密的函数，D40/D41/D46/Q1 都碰过它。重点看
   "alloc 形状解码 / head init / 首驱 call / 状态分支"四段与 `spawnSkip` 的逐条命名，以及它与 U30 的
   `locatePseudoBody`/`spliceAtLoc` 契约（位置、同体、`task_init_pos` 上界）。
2. 之后按覆盖表：U32（4600–5900 溢出/借用族）、U33（`planBuild`/`planAudit`/投递分级）、U34（`Emitter`）、
   U35（`verifyEmittedBody`/`lowerBody`）、U36（`emitPlan`，9 笔提交触碰）、U37+（z 栈扩面：`Sema` z 面、
   `Zcu.z_ctx_validated`、`lib/std/ztask.zig`）。
3. 仍挂着、等你裁的两件旧事：scratch 清理范围（`work/log`/`work/tmp`）、release 五件（tag/artifacts/版本串/
   release notes/上游关系）。
4. `void-switch-plain` 探针崩溃（我方 rc=134、系统 Zig 0.15.2 rc=139）仍未定性：需要给它贴"预期崩溃"标签或
   移出探针矩阵。

## 六、关键锚点（现行行号）

- `z_lower.zig`：`expandDrive` 3227 · `driveActorInner` 3340 · `findUnskipped` 3639 · `locatePseudoBody` 3717 ·
  `writeDrainBody` 3920 · `writeSwitchBody` 3940 · `spliceAtLoc` 4063（断言 4081） · `expandResumeOne` 4095 ·
  `expandCancelOne` 4120 · `expandSpawn` 4216 · `expandSpawnOne` 4250。
- 新钉 `tests/resume-in-switch-else.zig`；相邻锚点 `tests/resume-in-label-switch-arm.zig`、`tests/drain-resume.zig`、
  `tests/drain-spawn.zig`、`tests/cancel-drain-two-sites.zig`。
- 水线：`docs/zpass-open-issues.md` §"现行水线（唯一基准）"；台账：`docs/review-zlower.md`（U30 记录 ＋ D49–D53）。

## 七、纪律提醒（本段踩到过的）

- `z_lower.zig` **不是 `zig fmt` clean**，别跑 `zig fmt`；改完用
  `git diff -U0 -- work/zig-src | grep '^+' | awk 'length($0)>111'` 自查列宽。
- 注释类改动不设新钉；错误路径改动也进不了正例（D51 的证据 = 构建 ＋ 单元 ＋ 抽样 ＋ 拒降腿的全局闸）。
- 台账冻结：只追加带日期的处置行，不改写原文；`docs/review-zlower.md` 与 `docs/report*` 同理。
- 抽样纪律：本轮你明确"别跑全量"，水线表已按此写清"哪条是实测、哪条是沿用"，别把合成数当实测数。

## 八、建议回读顺序

1. 本档 §一、§五；2. `docs/zpass-open-issues.md` 现行水线；3. `docs/review-zlower.md` 的 U30 记录与 D49–D53；
4. `z_lower.zig` 的 `spliceAtLoc`/`writeSwitchBody`/`expandDrive` 三个函数头注释（本段改过的三处口径）。
