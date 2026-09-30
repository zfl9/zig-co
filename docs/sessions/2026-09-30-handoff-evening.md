# 2026-09-30 晚间交接 —— R2 review P0/P1 处置收口

> 承接 `docs/sessions/2026-09-29-handoff-evening.md`。本轮把 `docs/review-report.md`
> 的 R2 发现从 P0 推到 P1 全部关闭。工作树干净，`master...origin/master` 同步。

## 水线（当前修复版）

- 正向 **518/518**、reject **62/62**（`crash=0`、annotation `uncovered=0 mismatch=0`、
  `marker residue check: OK`）、单测 **63/63**、`anchors=76 searched=5 stale=0`。
- stage3 `BUILD OK`，二进制与源码指纹一致（无 stale）。

## 本轮落地（按 R2 编号）

| R2 | 处置 | 提交 |
|---|---|---|
| already-failing 残留路径 | `zLowerFnBody` 残留分支返回裸 `error.AnalysisFail`（不挂第二条诊断）⇒ transitive failure、不进 codegen | `c115fd37` |
| 新门 | `work/tools/check-marker-residue.sh` 扫 reject transcript，出现后端 backstop 文案即失败；接入 `run-reject.sh` | `cadfebf0` |
| already-failing 文档 | 记录修复与实证（回退 ⇒ `uncovered=21`；修复 ⇒ `uncovered=0`） | `275b1c1b` |
| R2-08 drain 别名 | `assert(extra.len - index == body_len)` 钉住 splice/计数一致 + 三层契约注释 | `f9ff1631` |
| R2-31 terminator panic | 收窄到 z_fn（`zTerminatorFollowedByLabel` 首行 `if (!self.is_z_fn) return false`） | `15a4a345` |
| R2-29 liveness | 判据 `!air.hasZTag()`；先修 cancel gate block 自环（真实 pass bug） | `32e73b36`、`57610a6d` |
| R2-32 deliveness 审计 | `airErrReturnTrace` 核为安全（`set_err_return_trace` 是 `mustLower` 且支配读），不需 0 路 | `379e73dd` |
| R2-13 静默回退 | `z_body_ret_ty` 全 miss 改恒开 `std.debug.panic` | `1f1a144b` |
| R2-39 吞 OOM | `z_frame_ty_of.put` 的 `catch {}` 改 `try`（`SemaError` 已含 `OutOfMemory`） | `6d74c053` |
| R2-17 查表重复 | 抽 `Zcu.zUserRetTypeOf`（内部持锁），4 处查表点统一；register 侧暂留 | `ef9efb57` |
| R2-41 工作上界 | `1024` 提为具名 `max_bodies` 并注明非形状检查 | `4cb61aad` |
| R2-35 alloc_size | 补“32 位够用”注释（真正收窄在 `z_lower.zig:3723` 的 `@intCast`） | `4f01e227` |
| R2-10 tuple 统计 | `dumpStatsFallible` 的 `.type_tuple` 补对齐尾，与 `.type_union` 同构 | `ee27ad50` |
| R2-05 对称断言 | 隐藏三参补 `assert(hidden_expected == hidden_param_inst)` | `95c62941` |
| R2-26 dump 完整性 | `writeZSpawn` 补 `ctx_value`/`init_fn`/`init_args` | `c3957d03` |
| R2-27 校验缺口 | `.z_call` 补 `checkType` + 校验被切出的内层 `.call`；`.z_spawn` 补 ctx/init/args | `19393e89` |
| R2-03 结果位置 | 核为**非缺陷**（与上游 `.call` 一致），仅加 port NOTE（`AstRlAnnotate.zig`） | `ea5e9842` |

早前同弧线：`f56fcba5`（`Air.ZSpawn.ctx`→`ctx_value`）、`283393e2`（`state.resuming` 钉子）、
`48f925eb`（deliveness 边界与审计义务文档）。

## 关键机理 / 裁定

- **deliveness 边界 = `!air.hasZTag()`**，不是 `is_z_fn`：liveness 能跑的充要条件是 body 无 z tag
  （`Air.Liveness` 对每个 z tag `unreachable`）。残留标记体必须跳过，否则 `Liveness.analyze` 崩。
- **cancel gate block 必须自环 `br`**：pass 合成的 AIR 也要满足“非 noreturn block 是分支目标”这条
  AIR 不变量（此前被全局关 liveness 掩盖）。
- **失败必须响亮**：内部不变式（R2-13）走恒开 panic；用户可见路径走 Sema 诊断；OOM 直接传播。
- **R2-03 关闭（用户裁定）**：与上游保持一致，不给 `.z_call` 结果位置；上游 `.call` 的 TODO 兑现时
  一起改，已在 `.z_call` 分支留下指向该 TODO 的 NOTE。
- **R2-17 register 侧未抽**：注册点键不同（`analyzeCall` 用 `func_instance`+`shadow_owner`；
  非 IES 模板注册 nav-only；task 类型与 user ret 成对），抽 helper 会牵动 `comp.mutex` 作用域与
  `zGetTaskInfo` 调用点，收益/风险比不高，留 P2 观察。

## 下一步

1. **P2 批**（`docs/review-report.md`）：R2-17 余项（register 抽 helper）、R2-16（`zEvalGenericRetTy`
   与 `analyzeCall` 的 poison 臂双份）、R2-22（`zCallExpand` 切点断言）、R2-21（drain 时序耦合反向钉子）、
   R2-20（`"function is a z_fn; call it with 'z_call'"` 文案三处重复）、R2-23（`zGetTaskTypes` 的
   `TODO: Sema-level memo`）、R2-19（shadow 实例专项测试确认）。
2. **review 未逐行**：Part 18/19 约 3500 行发射器主体、Part 17 展开机制全链。
3. 死文档/死注释/死函数继续扫；`work/tools/` 逐个试用。
4. `z_lower_fns`（只写不读）疑似死数据，评估清理。
5. 发布五项继续封存，用户主动发起。
6. hygiene：`work/tmp/probe-*`、`work/tmp/*.out` 等 scratch 由用户手动清。

## 关键文件锚点

- 门：`work/tools/check-marker-residue.sh`、`work/run-reject.sh`、
  `work/tools/check-reject-annotations.sh`（`uncovered` 非致命，理由指向新门）。
- 核心：`work/zig-src/src/z_lower.zig`（`zLowerFnBody`、`assertLowered` 的 `max_bodies`、
  `emitPlan` 的 `zUserRetTypeOf`）、`work/zig-src/src/Sema.zig`（`zirZDeferDrain`、`zCallExpand`、
  `zUserRetTyOfCallee`、`resolveInferredErrorSet`）、`work/zig-src/src/Zcu.zig`（`zUserRetTypeOf`）、
  `work/zig-src/src/Zcu/PerThread.zig`（`z_body_ret_ty` panic）、
  `work/zig-src/src/Air/types_resolved.zig`、`work/zig-src/src/Air/print.zig`、
  `work/zig-src/lib/std/zig/AstGen.zig`（`zEmitSiteDrain`、隐藏三参）、
  `work/zig-src/lib/std/zig/AstRlAnnotate.zig`（`.z_call` port NOTE）、
  `work/zig-src/src/InternPool.zig`（tuple 统计）、`work/zig-src/lib/std/ztask.zig`（`alloc_size`）。
- 文档：`docs/review-report.md`（R2-01..42，P0/P1 状态已更新）、`docs/zpass-final.md §5.6`、
  `docs/z-guide.md §7`、`docs/zpass-glossary.md`（`deliveness` 行）。
