# 交接：P2-5b S1 落盘＋L2-driver 块嵌套（cond 臂）＋early-ret 既有红实证（2026-09-07 晚）

> 状态：HEAD `9ea9d6d8`（J1）＋工作区未提交 WIP（`z_lower.zig` +485/-85）。
> ⚠️ **二进制是旧的**：`build/stage3/bin/zig`（80MB，18:16）＝纯 HEAD 构建（对照实验用），
> 与 WIP 源码不一致。**下轮第一步必 `./work/build-fast.sh`**（约 5 分钟），再跑探针。
> 本轮未提交、未记 step1 §7.32（等 early-ret 方案定＋pure-min 诊断完再记再交）。

## 1. 本轮做了什么（WIP 全在 `work/zig-src/src/z_lower.zig`）

### 1.1 P2-5b S1（comp 侧，`bnd-zcall-in-cond` 已绿）
条件位调用形：Sema 把 `if (z_call leafB(1))` 包成多语句容器 `block{dbg, z_call, cond}`。
- main_body `var` 化＋`norm_body` 容器归一（2327 行附近）：仅“末项 cond＋余项直码
  （dbg/纯数据/store/z_call）”内联；嵌套控制流保留容器→旧机。
- `npre` 前缀分区（sites 主序＝main 序，pre 恒前缀）；`is_5c` 加 `npre==0`；
  `is_5b`＝arms==2＋npre==1＋sites==1＋co_cond 直指 marker。
- pre-chain（setup→R→slot-direct site_res→call→挂起存 pc→select EXIT/NEXT）；
  RSEL/SINK 标号（`S_pre_j/RSEL/SINK` 进 ids）；arm-done→SINK（pre_post 一次＋
  res_store＋跳 DONE）；R_sel 改帧 load；zret 门（常量/post 内定义）；tail loop
  以 npre 为界、rid 扣减；P1 alloc 跳 pre。
- **norm 铁律**（2355 行 `has_zcall`）：块内须**直含 z_call**才内联。无 marker 的纯
  if（如 early-ret 的 `if(!c)return`）溶解会破坏下游 5a 容器透视——此条是本轮
  根治一条“溶解过 aggressive”回归未遂（见 §3）。

### 1.2 L2-driver 块嵌套（drive＋spawn，`bnd-zcall-in-cond` 的 resume 在 cond 臂内已绿）
- `Arm = enum{body,then_b,else_b}`（5571；`else` 是关键字故用 `else_b`），
  `MarkerLoc = {owner:?Index, arm:Arm, pos:usize}`（owner null＝main）。
- `findUnskipped/findUnskippedRec`（5584/5591）：递归 DFS（main＋block/loop 体＋
  cond 双臂；switch 臂不进；depth 限 8 超限停；只读无 append）。drive/spawn 的
  find 循环已统一调它（迭代栈版本已删）。
- `locateMarkerBody/locateMarkerRec`（定位，decode 期只读）；
  `condArmOf/ownerBodyOf`（读）＋`writeBodyAt`（回写：整段体重指／cond 重建整载荷，
  hints 快照保留，体序 then→else 不变）＋`spliceAtLoc`（读→插→写统一）。
  `spliceAtMain/spliceAtOwner` 保留为 thin wrapper。（后续：两者均已删除，见
  docs/sessions/2026-09-07-zlower-code-review.md §13.8。）
- `DriveDecode.pos/owner` 合并为 `loc:MarkerLoc`；spawn 四定位要求 owner＋arm 双一致，
  双点 splice 经 `ownerBodyOf/writeBodyAt`。
- Liveness 结论：cond 臂 splice 首跑即过（drive 展开是直线码＋内嵌 block，无发散臂，
  用户 cond 的 mirror 数学不受影响）——**无新定律**。

### 1.3 实证战果
- `bnd-zcall-in-cond` **PASS**（resume 在 `main→block35→loop36→block37{cond72}→then臂`
  4 层深，递归 finder＋臂 splice 命中；`resume expanded`＋`spawn expanded` 双日志）。
- 旧 spawn 静默跳过根因已清：**当时 5b 未完工→callee plant 失败→frame 查表 miss→
  decode-fail**（sp3/sp4 检查点现全过即证；检查点 TEMP 已删）。
- tests-probe 全矩阵（WIP，17:59 构建）：**84 PASS / 33 REJECT / 0 crash / 0 runfail，
  total=117**。reject 表见 §4。

## 2. 对照实验结论（HEAD 原生也有红，非我回归）

`git stash` → build-fast（18:16）→ `run-probe comp-early-ret-min comp-if-yield-min`：
**pass=1（yield-min）reject=1（early-ret-min）** → early-ret 在 HEAD 同样红。
已 `git stash pop` 切回（`a7f7a66` dropped，WIP 完整，`M z_lower.zig` 唯一修改）。

## 3. early-ret 红根因（已钉死形状，方案待定——需用户拍板，不擅自扩展 scope）

- comp AIR（gate-dump 实证）：main＝[args×4,save_err,dbg,**block6**,dbg,z_call14,dbg,
  load16,dbg,ret18]；**block6＝[not7,cond11]（两体）**。
- 死路（HEAD 与 WIP 逐字同）：主扫描 block 透视要求体恰一条 cond（len 2 不合）→
  `compPureData(.block)` 无论 true/false 都在扫描或 survey（`body_len!=1→false`）/
  臂收集（`found orelse→false`，臂内无 marker）处静默 false。log 止于 `5a-gate`，
  无 `5a-arms`。
- 含义：**marker-less 早退 cond（`if(!c) return 999`）＝未设计形**（1b-5 扩展）。
  透明回放不可行：then 臂以 ret 发散＋else 空续行＝P0 原生 bug 形（发散/空不对称
  破坏 mirror），重放进 R0 脊柱即复活 P0。支持它＝新发射设计（R0 内 early-exit
  求值＋done 返回），属方案选择，停下等拍板。
- 备选（供选）：A. 本轮 scope 外→记 known-reject（探针头期望 PASS 与现状背离要同步改）；
  B. 立项 1b-5-early-exit（R0 条件求值设计）。**在拍板前不动此块**。
- 另：step1 §7.31 “附带收复 early-ret（数值断言全过）”与 HEAD 实测矛盾；可能系 J1
  验证时序（先验证后微调未重跑全矩阵）或中间态。记此存疑，不深究。

## 4. tests-probe reject 全表（WIP 84/33 轮，zprobe_1051902 附近）
arity2, arity, bnd-addr-local, bnd-defer-suspend, bnd-early-ret, bnd-errdefer-fired,
bnd-errdefer-suspend, bnd-errunion-ret, bnd-event-loop, bnd-for-yield, bnd-loop-yield,
bnd-nested-block, bnd-panic-parity, bnd-slice-derive, bnd-switch-yield,
bnd-task-canceling, bnd-try-yield, bnd-while-capture, bnd-while-cond,
**comp-early-ret-min**（§3 既有红）, **comp-if-pure-min**（§5 待诊断）,
comp-loop-call-min, comp-loop-nospill-min, comp-whiletrue-min, ct2, empty, ext,
fnptr2, fnptr, inl, mix, plaincall, t7b-plaincall-seg。
（注：基线称 83/34 含 early-ret 绿；现 84/33 含 bnd 绿＋early-ret 红 → 另有一例由红转绿，
发行时未逐项 diff，需补一次“HEAD 全矩阵 vs WIP 全矩阵”reject 集合 diff，见 §6.4。）

## 5. comp-if-pure-min 仍红（下轮首要诊断）
- main 双 `@spawn` 在 `{}` 块内（非顶层）。spawn owner 支持已就位但仍 REJECT，
  原因未查（可能是同体顺序门、callee plant、或 drive 侧残留；`11:1,21:5` 的
  z_call TODO 预期内但 spawn 链为何不动需看日志）。
- 诊断起手：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-probe.sh comp-if-pure-min`，
  看 `spawn expanded`/静默跳过位置（可参照本轮 sp1-sp5 检查点法，破案即删）。

## 6. 下轮清单（按序）

1. `./work/build-fast.sh`（WIP 生效，消化 18:16 的 HEAD 旧二进制）。
2. 删 TEMP：`z-tmp5e`＋两处 `gate-dump`（2327-2336 行，`drv-dump/sp1-sp5` 已清零，
   全文件 `grep -c z-tmp\|drv-dump\|gate-dump` 应仅剩 gate-dump 3 行待删）。
3. 诊断 pure-min（§5）→ 修→跑目标探针。
4. HEAD 全矩阵 vs WIP 全矩阵 reject-diff（确认除 early-ret/bnd/pure-min 外零漂移；
   `run-probe.sh` 全量约 10-15 分钟）。
5. early-ret 方案拍板（§3 A/B）→ 记档 step1（§7.32 5b＋L2-driver 节；§7.31 收复注存疑）。
6. 提交（`z_lower.zig`＋本文档；`docs/sessions/2026-09-07-zlower-code-review.md`
   是他人遗留 untracked，别碰）。
7. 之后：t7b 归宿→删旧机（plan §3，-1000 行）。

## 7. 附：本轮纪律执行与已知坑

- tests/ 的 `run-all.sh`（13/320）**不是门**：0903 全绿用的是 master 架构 `/root/zig`；
  tests/ 系 master 时代旧用例，与 z-pass AstGen 新门（空 z_fn 拒、`@resume` 元数等）
  系统性冲突。`fail-spawn-not-zfn` 的 `abort_compiler` 是**既有 Sema 缺口**
  （`Sema.zig:1308` zirZSpawn 对非 z_fn 走 `unreachable`，崩溃栈零 z_lower 帧），
  记入 Sema fail-loud 批量 hardening，不在本轮修。
- self-review 教训：一次 edit 把 `const zcu` 删错行＋函数头重复（已修；ast-check
  即 catches）。多 edit 同批时 oldText 必须互不重叠、锚点给足上下文。
- `Arm.else` 非法（关键字），已用 `then_b/else_b`；`locateMarkerRec` 的 owner/arm
  形参因“命中即在调用帧返回”而冗余，已删（教训：递归携带 vs 调用帧返回二选一）。
- 有用命令：`./work/run-probe.sh <name>...`（多名过滤）；`--debug-log z_lower` 经
  `ZIG_CO_ZFLAGS` 走脚本；`work/log/run-probe-*.log`；`ls -td work/run/probe/zprobe_*`。
