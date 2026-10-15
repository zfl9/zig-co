# 交接 2026-09-28（公司机 → 家里）

> 今日四条线全部落地并推送。工作树干净，与 `origin/master` 同步。
> 家里接续：先 `git pull --ff-only`，确认 `HEAD=76ae2ee6`，再按 §5 往下走。

## 0. 当前状态

* `HEAD=76ae2ee6`，已推，工作树干净。
* 编译器：`work/zig-src/build/stage3/bin/zig` 现构建（指纹 `e606725c…`，重建于 17:24，
  对应当前源码；`run-*.sh` 的新鲜度守卫直接过，无需 `ALLOW_STALE`）。
* 水线（终版二进制实测）：正向 **513/513**、reject **60/60**、单测 **63/63**、
  `tests-bug/` 为空、`tests-probe/` 只剩 README。

## 1. 今日提交（4 个，按序）

| 提交 | 内容 |
|---|---|
| `b1871084` | `test`：inline/comptime `z_call` 三例转正（§2） |
| `114ccd2a` | `feat`：具体 z_fn 推断错误集支持（§3）；含 fs-write 转正 |
| `7f2ac0d2` | `docs`：非标量误导源清理 + 泛型 IES 精确表述 |
| `76ae2ee6` | `docs`：活文档历史瘦身 + 代号退役（§4） |

## 2. comptime 中间地带（结论：本来就支持）

* 用户原问题：`inline for` 内 `res += z_call foo(item)` 及 comptime if/while 应支持。
* 实测：`block.isComptime()` 在 `inline for/while` 体内为 false（`@yield` 版早已转正即证据），
  `z_call` 同款守卫同样拦不住；`if (comptime c)` 臂内亦然。禁区只有显式 `comptime {}` 块（语义正确）。
* 转正三例：`tests/inlinefor-zcall-body.zig`、`tests/comptime-if-zcall.zig`、
  `tests/inlinewhile-zcall.zig`（末者修过一处探针 bug：`inline while` 条件须是 `comptime var`）。
* 中途乌龙：首跑 `got 60` 被误判为失败，实为探针期望值算错（`0×10+…+3×10=60`），编译器是对的。

## 3. 推断错误集（本轮主菜：调研 → 实施 → 全绿）

* 旧判断（台账 item 21，09-13）：“改声明期时序不变量，工作量大风险高，本轮不做”。
  本轮重测后下调：`ActorRet` 与 task 类型都不依赖 R，只有 `z_fn_user_ret_types` 要 R，
  且消费者全容忍未 resolve 的 EU（marker 指令类型可直接携带；仅帧 Result 需尺寸，而 pass
  跑在体 Sema 之后）。用户裁定实施。
* 改动（`114ccd2a`）：
  ① `InternPool.getFuncDeclIes` 加 `func_return_override` 键 + 返回 `{func, error_union}`；
  ② 守卫收窄到泛型，具体者在声明后登记未 resolve 的 EU；
  ③ `resolveInferredErrorSet` 经注册 R 恢复 carrier（否则读错 union 字段 panic）；
  ④ pass 在 station 解码 + 帧 Result 处只读记忆换具体集，空则响亮 decline；
  ⑤ spawn Result 检查由全等放宽到 coercion（payload 一致、错误集按子集、`anyerror` 置顶；
  非 EU 路径保持全等，`rej-spawn-result-type-mismatch` 原钉不动）。
* 实施中抓到真 bug 一枚：`.func` 键哈希/eql 无条件 `errorUnionPayload(func return)`，
  ActorRet 直接 panic（fs-write 首跑 core dump）。修为只 strip 真 EU，同修两处。
* 验证：`tests/zfn-inferred-errset-fs-write.zig` 转正（真实 fs IO 端到端）；
  两泛型钉保留。泛型守卫的精确含义已实证：只有模板**自身**的集解不出
  （`@typeInfo` 点名 + `||` 合并必报上游原错，6 个 scratch 探针已撤），逐实例传递正常，
  实例化路径是未来的独立工作。
* 教训：首轮验证误用了 `ZIG_CO_SUITE_DIR` 环境 hack 跑 reject 用例；正确姿势是
  copy 到 `tests-probe/` 走 `run-probe.sh`（纪律：不手造 zig 命令行，用 `work/*.sh`）。

## 4. 文档瘦身（用户指令：活文档不做历史账本）

* 台账 2220 行 → ~120 行、路线图 1200+ 行 → ~40 行，只留活状态（待办/契约/看守/命令）；
  代号家族（item/D/G/B/C/L/S/P/R/FIND）退役，解码表删除（git 历史可查）。
* 修了三个悬空引用：roadmap §17.5→spec §5.1、roadmap §17.19→git/同期 sessions、
  B2 "unreachability" 条（根本不存在）→ 台账内 3 行 drain 防御实名节（源码注释未动，避免重建）。
* 附带：裸 `fn` 跨挂起定性（`var f: fn..` 与运行时 `if` 选 fn 均被上游拒；const/形参/` *const fn`
  皆通，白名单禁 `.fn` 是到不了的防御代码，**严禁顺手放行**——下游 `abiSize` 是 `unreachable`）。

## 5. 家里待办（按序）

1. `git pull --ff-only`，对 `HEAD` 与 §0 水线。
2. 泛型 z_fn + `!T` 实例化路径是否立项（§3 遗留的唯一开放项；先读 item 21 现文）。
3. `work/tmp/probe-*` scratch（今日本轮的 `.zig` + 二进制 + 旧探针残留）：hygiene 由用户手动清，
   本轮未动。
4. 发布五项（tag 名/产物/版本串/发布说明/上游关系）与函数末 drain 防御：继续等方案决定（本轮未碰）。
   注：旧代号 B0（= 发布口径事项）、B2（= 函数末 drain 防御）已退役，此处用实名。
5. 代号残留清理批（用户指令：看着难受，必须清完）：源码注释与用例头注释里还剩约 30 处
   退役代号，处理时按条改写（只改注释/头注，不动语义；改到编译器源码才需重建+抽检，
   只改用例头注则免重建）。清单：
   - `work/zig-src/src/z_lower.zig:6683`：`item 23` → 实名（台账 item 23 节仍在，可先留锚点或改写）
   - `tests/erru-{aggregate,error,station,value}-cross.zig`、`nested-region-aggregate-cross.zig`：
     `[item 24 remainder]` → 删（形状自述已足够）
   - `tests/zcall-arm-family.zig`：`[item 22 recheck]` → 删
   - 两泛型 IES 钉 + `rej-zfn-recursive.zig`：`item 21`/`item 20` → 台账节名
   - `tests/cancel-{after-done,idempotent}.zig`：`[B1]` → spec 条款号（已在注中，删代号留条款）
   - 约 17 处 `G2/G3 inbox`、`V59/V80/V81/V82`、`B3/bug#N`（`atomic-store-cross` 等）：
     `Promoted from X` → 删，`[VNN graduated]` → 删（转正即毕业，毕业注记无保留价值）

## 6. 纪律备忘（本轮新明确的三条，沿用）

* 动手前先只读调研；`git diff` 自审；不手造 zig 命令行（`./zig ast-check` 除外），走 `work/*.sh`；
  build 与 run 分步执行；非架构议题自动推进。
* 状态修改（add/commit/push/pull）此前逐项授权；本轮末两推均已确认。
* 台账只追加 dated 行、不回改历史数字；历史叙事不再进 `docs/` 根（git log + sessions 承载）。
