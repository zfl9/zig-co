# 会话交接：2026-09-06 夜 → 09-07 公司继续（z-pass / comp 1b-5a）

> 交接点 HEAD=`b29e908e`（分支 `z-pass`，工作区干净）。矩阵 **80 PASS / 35 REJECT /
> 0 crash / 0 runfail（total=115）**。构建器 `0.15.2+ztask.b29e908e`（`./work/build-fast.sh`
> 绿，日志 `work/log/build-fast-llvm-0907-010937.log`）。

## 1. 一句话状态

- **P0（唯一前沿，待用户决策，已 skip）**：`tests-probe/comp-if-pure-min.zig`
  （1b-5a 纯形：双臂各一 void `z_call`＋尾常量 `return 42`）已走通门全程，卡 codegen
  `error(liveness_verify): %6: different deaths across branches`。
  诊断3–18 已定性为 **plant 独有形状问题**（见 §2），四候选根治方向记于
  `docs/sessions/2026-09-06-zpass-comp-1b-plan.md` **§6（D 推荐，需拍板）**。
- P1/P2/P3 全前置于 P0（见 plan §5），通宵模式无可推进项，已休眠等决策。

## 2. P0 取证结论（2026-09-07 晨，18 组诊断）

- **AIR 实形**（`--verbose-air` 实证，Sema 把 if 包成 block）：
  `%6=block{cond_br{then:[dbg,setup,R,call,cmp,内层cond,br],else:[…同构]}}`，其中内层
  cond（%50/%69）`then＝[存pc,跳EXIT]（z_indirectbr 终结）／else＝空续行（纯形）`。
- **liveness 侧**（`--debug-log liveness`＋两轮 TEMP 诊断，已回退）：内层 cond 镜像死亡
  不对称（`else_deaths=[%22,%19,%20]`，then 空；`%22`=块后 `store 42` 仍需的 result 指针）→
  外层 %6 verify 回放 mismatch（首臂 record `{}` vs 次臂 live `{%22}`）。分析侧自洽，
  分歧只在 verify 回放。
- **根因一句话**：内层 cond 的挂起 then 臂以 `z_indirectbr` 终结、else 空续行，双臂
  不对称破坏 mirror reconcile（EXP-B/F3 同源：flat 重入体／空续行破坏数学；原生双臂恒
  br 结尾重置 live；`appendCondBr` 契约已明文重入臂须 br 结尾）。
- **对照实验**（诊断3–18，全用一次性 `tests-probe/comp-if-pure-diag.zig`，测完即删，
  工作区无残留）：原生 plain-fn 复刻（noreturn-call 终结／可返回 call／块后 store／
  optional_payload 链／block 包裹／内层 then 非空／halt 终结）**全 PASS**；唯
  `z_indirectbr` 终结形无原生对照（上游无此终结器），系 plant 独有。
- **试错回退**（均已 revert，工作区干净）：`z_indirectbr` 走 `analyzeFuncEnd`（致 block
  结尾 `measured<num_deaths` 断言崩）；`z_blockaddr` verify 禁跳过＋`mustLower` 恒
  lowering（误诊，print 证 `%48/%67` 本就有 `!` 死亡标注）；内层 else 改 br 汇聚
  （无 join 模型，悬空 `block_inst=undefined` 占位，不可提交）。

## 3. §6 四候选（等拍板，推荐 D）

- A）else 空续行改 br 汇聚——需 join 标号，plant 无 join 模型，新结构高风险。不推荐。
- B）挂起 then 臂改普通分支（store pc＋br 外层 block，挂起改外层统一跳 EXIT）——改重驱
  语义模型，牵连 1b-3/1b-7。不推荐。
- C）Sema try 同形（outer Block＋else-br，F3 同款）——每站点一层 block，结构重但全已验。备选。
- **D）5a/5c 统一模型（推荐）**：臂内站点不原位 splice，改 cond 外提——站点落主路直线
  脊柱式（R 统编号，pre/post 切分由 5c 本就要做）。消灭“臂内 cond”整类形状，与 §2
  “R＝重驱”正交（重驱点位臂内→主路，语义不变）。代价：5a/5c 合并，纯形探针重标为 5c 首例。

## 4. 本夜已落地 commit（15 个，可 `git log --oneline -16` 回看）

- `b06a154e` 脚本误报根治（`run-probe.sh`/`run-bug.sh` 同构 `crash_hint`＋`first_error_line`；
  `--verbose-air` 下误报 CRASH→正确 REJECT；`run-all.sh` 不动）。
- 门形升级 `85088a12`（单层 block 透视唯一 cond＋`cond_wrap`）、`compPureData` 纳 dbg 系、
  诊断链（`dce538b6`→`f48ce78e`→`de129d31`→`b32ac5aba`→`f2d080f1`→`d29dbc3f`）。
- 根治三件：`c06d10bd`（param 预验容 cond 条件位）、`fb92f890`（改写期切片卫生）、
  `2c1b74ea`（发射保留包裹 block，臂尾 br 目标）。
- 探针 `e9c18118`（`tests-probe/comp-if-pure-min.zig` 纯形；混合形 `comp-if-yield-min` 仍是
  1b-5c 目标）。
- 待办＋决策记档 `7588c737`（§5 P0–P3）、`b29e908e`（§5 取证更新＋§6 四候选）。

## 5. 待办（plan §5，全前置 P0 决策）

- P1：zres 统一回迁（plant port `3291e57c`：删 `max_zres_ty`/`zres_slot`，
  `spill_base=child_slot+1`；site_res 改 prologue 精确 R 栈 alloc；段内 remap／跨段 done 臂
  store＋逐段取；4c“zres 免存”优化顺手删；5a void-only 不动；step1 §7.21/7.23/7.26 作废另记
  §7.30）。用户已裁定两档规则（A 档段内直连／B 档跨挂起 spill），见 §5 P1 原文。
- P2：1b-5c 混合形（`comp-if-yield-min`）＋1b-5b 条件位消费（`bnd-zcall-in-cond`）＋旧机删除。
- P3：1b-6 嵌套 comp → 1b-7 cancel 透传 → 44 红收敛 → 全矩阵＋ReleaseFast → phase-2。

## 6. 公司继续操作手册

```sh
cd /home/zfl9/zig-co && git pull && git log --oneline -3   # 到 b29e908e
./work/build-fast.sh 2>&1 | tail -n 2                      # 绿
./work/run-probe.sh comp-if-pure-min 2>&1 | tail -n 5       # 复现 REJECT+LivenessInvalid
# 取证（如需重看 AIR）：
ZIG_CO_ZFLAGS="--verbose-air --debug-log z_lower" ./work/run-probe.sh comp-if-pure-min
# AIR: work/run/probe/zprobe_*/x_comp-if-pure-min.c.log（搜 comp-if-pure-min.comp）
```

- 关键文件行号（HEAD 时）：门 `work/zig-src/src/z_lower.zig`（survey5～2400，arm 收集
  2440–2540，支配门 2600–2700，frame 版式 2871–2890，prologue/dispatch 2930–3020，
  5a 发射 3050–3200，主装配 3185–3210）；`lowerCompPlant1b1` 门～2380；`appendCondBr`
  契约 5518；`Air/Liveness.zig`（z_indirectbr categorize 518／analyze 1172）；
  `Air/Liveness/Verify.zig`（cond 545，block 493，`verifyMatchingLiveness` 652）。
- 探针：`tests-probe/comp-if-pure-min.zig`（P0 首绿目标）、`comp-if-yield-min.zig`（5c）、
  `comp-early-ret-min.zig`、`comp-loop-{call,nospill}-min.zig`、`comp-whiletrue-min.zig`。
- 决策后：D→重写 5a 发射（cond 外提，纯形探针重标 5c 首例）；C→内层 cond 包 block。
  首绿后：全矩阵（expect 81/35/total116）→记档 step1 §7.29→P1。

## 7. 纪律（延续）

- 禁 `/tmp`（用 `work/tmp`）；有价值用例放 `tests-probe/` 根，禁 ignore 目录。
- 禁手造 zig 命令（除 ast-check），一律 `work/*.sh`（自带重定向，无需手动重定向）。
- edit→`git diff` 自审→ast-check→build；小刀推进，仅架构/方案停下。
- 禁魔术值；bug 根治禁补丁；port-friendly；debug 三件套
  `--verbose-air/--verbose-llvm-ir/--debug-log`。
- 诊断性 TEMP/对照探针用完即删，不进主线（本夜已做到，工作区干净）。
