# 2026-10-18 深夜交接 —— `z_lower` 逐行精读弧（U1–U16 / 24）与待裁定批次

> 接续点：`a06afff0`（与 `origin/master` 同步 ✓）· 工作树干净 ✓。
> 本档只记 10-18 **晚间**这一段（`z_lower.zig` 逐行精读弧）。白天三段已各自成档：
> 性能弧收尾（`0cf73c9b`…`d407bafd`）见 `2026-10-18-spill-cost-census.md` ＋ `2026-10-18-pass-residual-and-envelope.md`；
> 一致性与清账（`60cba0b9`…`f2f54d45`）见 `docs/review-report.md` 的收口行与 `zpass-perf-baseline.md`。

---

## 一、水线（当前）

- **构建指纹**：`919f54d956f3153d35e521f93095e1d6f23cfb0ce04e45adeb32f3db3337b1f5`（短号 `919f54d9`）
  - 读法：`cat work/zig-src/build/stage3/.source-stamp`；生成与核实走 `work/tools/source-stamp.sh`（`LC_ALL=C`，跨机可比）。
- **未变理由**：自 `e0ab7769`（15:17，指纹落地那笔）之后，改动只落在 `docs/`、`tests-probe/`、`work/tools/`
  （`git log --since='2026-10-18 15:17:12' --name-only` 已核），全部在 stamp 覆盖范围之外
  —— stamp = `work/zig-src` 的 `src/` ＋ `lib/std/` ＋ `build.zig` 里的 `*.zig`（见 `work/tools/source-stamp.sh`，内容指纹、`LC_ALL=C`）
  ⇒ 指纹不动、水线未重跑（上一次声明仍有效）。
- **最后一次水线读数**（指纹 `919f54d9`，即 `e0ab7769` 收尾那次）：
  - 正向 **539/539** ✓
  - reject **16 门全过** ✓（注解 `63·64·0·0`；pseudo residue OK；守卫 `30·25·0·5`；借出 0 findings（58 impure scopes）；
    air lockstep `222·35·35·8·195`；walk lockstep `222·218·222·33·4`；operand audit `902 instruction(s) over 6 pin(s)`；
    anchors `83 searched=5 stale=0`）—— 跑 `./work/run-reject.sh` 时**必须核对退出码**。
  - 单测 **64/64** ✓；探针 **8/8** ✓（选择器 `./work/run-probe.sh -j8 perf-`；staged 探针不参与）。
- **公司机接续第一步**：`./work/build.sh`（增量 ~2–4 分钟）→ 核指纹与上串一致（不一致就先别信上次水线）→ 需要时重跑水线三件套。

## 二、本轮落地（按提交）

### A. `z_lower` 逐行精读弧：U1–U16（台账 16 笔 ＋ 探针 staging 2 笔）

| 单元 | 行区间 | 读到的内容 | 提交 |
| --- | --- | --- | --- |
| U1 | 1–260 | 文件头/导航图/布局常数/`TaskHead.resolve` | `3a1ee53a` |
| U2 | 261–876 | AIR reader helpers、`BodyRef`/`BodyCursor`、`ice`/`gateFail`、prologue 自检族 | `936ae9fd` |
| U3 | 877–1372 | `BaseRefs`、`verifyBody`、`pcSlotType`、`FrameLayout`（＋单测） | `372f484c` |
| U4 | 1373–1662 | `zLowerFnBody` 三路由与残余判定 | `429b8374` |
| U5 | 1663–1804 | `compChildCall`、`maxUnionTy`、`decodeStationSite`、`ZSite` | `fa6dc949` |
| U6 | 1805–2401 | 泛型 `Walker`/`RefWalker`、枚举完备性门与单测 | `c0e96436` |
| U7 | 2402–2639 | `ZSnapshot`、`assertLowered`/`assertChildren`/`assertEmitOrder` | `dd5142a1` |
| U8 | 2640–3164 | `dropFrameKeys`、`InstTable`、`UsersIndex`、`Survey`、`expandDrive`、drive 解码 | `c78bdf5e` |
| U9 | 3165–3403 | `driveActorInner`（发射次序、guard 语义、ABI） | `9adc356a` |
| U10 | 3403–3784 | resume/cancel 展开全套（`PseudoLoc`、`spliceAtLoc`、`writeBodyAt`…） | `4c448dd0` |
| U11 | 3785–3818 | `expandSpawn` 循环与 `spawnSkip` | `413f1368` |
| U12 | 3819–4260 | `expandSpawnOne`（441 行：载荷六字段、隐藏三参数 ABI、Plan-B 分配） | `ef6014c5` |
| U13 | 4261–4557 | Part 18 `LowerWriter` ＋ 45 个发射助手 | `baba8daa` |
| U14 | 4558–4923 | Part 19 前言：`FlatPlan`、标签集 `comptime` 审计、`SpillPlan`、`OrderWalk` | `2e44bee4` |
| U15 | 4924–5189 | `lowerTries`、`LivenessSubject`、`commonLoopBody`、`useIsLoopCarried`、`buildUsersIndex` | `19ea26d5` |
| U16 | 5190–5450 | `spillAnalyze`、`allocStaysOnStack`（`AllocDemote`）、`pseudoReadsStayInRun`、`brNamesContainer` | `a06afff0` |

探针 staging 两笔：`e3c22d1c`（D8 的 comptime 剪枝对）· `252bc2e4`（D17 的 switch 臂 drive/search 边界 5 例）。

### B. 白天三段（已归档，不重复记账）

1. **性能弧收尾**：② `InstTable` 稠密化（`0cf73c9b`）→ ⑥ 屏障 `.value` 半边（`6a21d857`）→ ④ 反向边索引（`b047167e`）→ 包线 `max_body_nesting` 256→1024（`0006f9f4`＋`74d9bbce`＋`83551f57`）→ verify 支配树重写（`03963c19`＋`0fb490da`＋`d407bafd`）。
   四条热点形状全部回落到前端主导（arms-400 2.79/3.16s、seq-400 2.82/2.88s）。
2. **一致性与清账**：行话清扫（`60cba0b9`）· B8 宽分派形状悬崖修复（`e0ab7769` ＋ 回归钉 `tests/many-stations-wide-dispatch.zig`）· B7 `dead-decl-scan.py` 自指盲区（`f98f72de`）· B 组文档账（`1b7cad9b`）· D 组工具索引（`c0017872`）· R2-01…42 ＋ R3-01…23 全条处置收口（`b4be8b2e`）· 垃圾 pc 校验免做 ＋ FIND-13 收口（`f2f54d45`）。

## 三、台账与待裁定批次（明天最可能先问的事）

- **唯一记录处**：`docs/review-zlower.md`（覆盖表 24 单元 / 发现 D1–D30 / 疑点 Q1–Q2 / U1–U16 逐单元记录）。
  `docs/review-report.md` 冻结为历史，本轮**不再追加**。
- **节奏口径（用户令）**：发现与疑点**先入账、后统一处置**；今天没有做任何修法，也没有改任何源码。
- 待裁定批次（按类，明细见台账；括号里是已入账的倾向）：
  - **结构/行为类**：D8（comptime 剪枝缝，三选项）· D17（switch 臂 drive/spawn 缺口，两方向）· D10（死赋值，两读法，倾向 (a)）·
    D13（只读 `Walker` 实例，倾向 ②）· D12＋D16（失败路径孤儿分配，建议一并补 `errdefer`）· D15（`.z_spawn` 四槽 vs 六字段，三选项）·
    D11（形参名与 ABI 顺序错位）· D22（3888 解包无 kind 守卫）· D6（`verifyBody` 容器集合窄 ⇒ 复用 `assertChildren`；**待 U20 对入口分派 case 体**）· D1（Part 4 空壳 banner）。
  - **注释/文档类**：D2 · D5 · D9 · D14 · D21 · D23（源码引 doc/spec 节号 3 处）· D25 · D28 · D29 · D30。
  - **死码/命名/冗余类**：D3 · D4 · D7 · D24 · D26 · D27。
  - **锁与诊断类**：D18（`dropFrameKeys` 无锁）· D19（驱动层诊断面）· D20（`condArmOf` 域宽）。
  - **疑点**：Q1（编译器自身不变量违反的处置不统一：decline vs `ice`/`gateFail`）· Q2（`resolveTerminalHook` 依赖 Sema 签名校验；待 spawn-meta 横切）。
- 探针挂账：`tests-probe/` 两组 staged（D8 两例、D17 五例），promotion 等各自裁定；
  **D22 的探针仍在 scratch `work/tmp/zfn-fnptr-spawn.zig`**，转正 `tests-reject/` 等你点头。
- 活文档待订正（裁定后）：`docs/zpass-roadmap.md` 头部"无已知形状缺口"与 `docs/z-guide.md` §5"拒绝清单全部有钉子"两句，已被 D17 证伪。

## 四、下一步（按台账覆盖表，24 单元还剩 8 个）

1. **U17（5450–5867）**：站点/槽助手与操作数自检族（`blockStaysOnStack`、`allocUseIsPlainAccess`、`dataHoldsRef`、`reportMissedRef`、`scanUnreportedRefs`）、标签集审计与差分审计（`auditPrintedOperands` 等）—— U16 已顺读其头部，可热启动。
2. 之后：U18（5868–6092 `planBuild`/`planAudit`＋`walkUser`/`relinkSiteArgs`）→ U19（6093–7072 survey/verify 助手）→ **U20（7073–7400，顺带对 D6）** → U21（7400–7472）→ U22–U24（`emitPlan` 主体 7473–8535）。
3. 每单元读完**立即**落一笔 `docs(review): record the Nth z_lower unit (…)` 提交并 push；发现先入账、不动代码；覆盖表标 ✅ 时附"读到的提交"（= 开始读时的 HEAD）。
4. 其余挂账（等用户发起）：统一裁定批次 · D22 探针转正 · 探针 2 调试暴露的"可疑前端行为"单独验证 · scratch 清理（`work/tmp` 1.9G / `work/log` 5.0G，清单已给待批）· 发布五项继续封存。

## 五、关键文件锚点（当前树）

- **主审对象**：`work/zig-src/src/z_lower.zig`（8535 行 / 122 顶层 fn / 最长 `emitPlan` 1063 行）。
- **台账**：`docs/review-zlower.md`（方法纪律 / 覆盖表 / 发现 D1–D30 / 疑点 Q1–Q2 / U1–U16 记录）。
- **探针**：`tests-probe/README.md`（Graduated 与 Staged 分段、探针编写陷阱）＋ `zfn-pruned-yield{,-actor}.zig`、`resume-in-switch-arm.zig` 等 5 例 ＋ 8 个计时探针。
- **仪器/工具**：`work/tools/README.md`（34 文件四分类）；生成器 `gen-deep-shape.py` / `gen-station-shape.py`；门脚本 `check-walk-lockstep.py`、`check-air-data-lockstep.py`、`audit-borrows.py`、`check-operand-audit.py` 等。
- **策略/参考**：`docs/zpass-final.md`（规范，判据最高）、`docs/conventions.md`（术语与借用纪律）、`docs/zpass-perf-baseline.md`（性能基线）、`docs/zpass-open-issues.md`。

## 六、建议回读顺序（公司机快速上手）

1. `docs/review-zlower.md` 头部"方法纪律"＋覆盖表（5 分钟，恢复记录格式与十面镜子/九条横切链的口径）。
2. 同档最近两单元（U15 `19ea26d5` / U16 `a06afff0`）＋发现索引 D26–D30（10 分钟，接上下文最紧）。
3. `./work/build.sh` ＋核指纹 ⇒ 直接开 U17。
