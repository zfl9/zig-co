# 2026-09-16 早间交接（z-pass 新架构 / flat CFG 发射器）

> **⚠️ 勘误（2026-09-17 夜，用户裁定 ✓）**：本文件 §29.1 提到的“**允许只含 `@spawn` 的 z_fn**”✗
> **已被否决并回退** ✓ —— spec 原语表（`docs/zpass-final.md:66-71` ✓）明写 `@spawn`/`@resume`/`@cancel`
> 的可用位置为**任意** ✓，而 `z_fn` 由**含 `@yield` 或 `z_call`** 定义 ✓（`:57-59` ✓）⇒ “只 spawn”的体
> 就是普通 `fn` ✓。回退与测试覆盖面补齐见 `docs/zpass-open-issues.md` §0 的 2026-09-17 夜更正 ✓ 与
> `docs/sessions/2026-09-17-handoff-evening.md` §8.4 ✓。

> 面向"无缝接手"的会话交接。本文记录**当前状态、最近落地、关键决策、未完成项与恢复路径**。
> 更细的逐步实证在 `docs/sessions/2026-09-15-evening-leaf-emitter.md`（§9 续一…续九）与账本
> `docs/zpass-open-issues.md` §0.2；规约看 `docs/zpass-final.md`（**优先级最高**）。

---

## 0. 一句话状态

**flat CFG 发射器的"产值消费"缺口已关闭 ✓**：`block`/`loop` 的结果与 `z_call` 站的结果现在都作为
普通值（**帧槽 + 每个使用处读回**）流动 ✓；矩阵从 `pass=149 reject=7 crash=0` 变为
**`pass=156 reject=0 crash=0`** ✓，手写套件 **424/424** ✓，全部安全网绿 ✓。
下一步是**继续扩大 flat 覆盖**（`yield-value` → 单臂容器 → 产值 loop + 站 `break`）与**快路合流清理**。

**恢复动作（30 秒）**

```bash
cd /home/zfl9/zig-co
git log --oneline -3                 # 期望 HEAD = f4230406
./work/build.sh                      # 缓存命中秒回；未命中约 3.5 min ⇒ 期望 "==== BUILD OK"
./work/run-tests.sh                  # 期望 "pass=424 reject=0 ... crash=0 (total=424)"
```

---

## 1. 仓库 / 分支状态（本文写作时刻）

| 项 | 值 |
|---|---|
| 工作目录 | `/home/zfl9/zig-co`（工作区**干净** ✓，无 stash ✓） |
| `master` | **`f4230406`** ✓ 已推送 ✓（`origin/master` 同步 ✓） |
| 提交链（本轮） | `5fcccf40`（verifier 尝试记录）→ **`3cddb3c2`**（verifier 落地 ✓）→ **`d0a92e14`**（ⓢ 落地 ✓）→ **`f4230406`**（下一步卡片 ✓） |
| 本地仅存分支 ⚠️ | `wip-drain-bisect` @ `b1a82582`、`wip-drain-crash` @ `c7286f3a`、`wip-drain-snapshot` @ `c7286f3a`（后两者同一提交 ✓） |
| 远端分支 | 交接前 `origin` 上**只有 `master`** ✗ ⇒ 三个 `wip-drain-*` 曾在上游，后被删除（`upstream: gone` ✗）⇒ **本地是该状态的唯一副本** ⚠️ |

**纪律（务必遵守）**：这三个 `wip-drain-*` 分支**禁止 rebase / 改写历史** ✗。它们是"命名空间 drain
扫描崩溃"（item 18 / D3 / G6 的前置）的现场：`bisect` 停留在 R1–R3（AstGen hollow / Sema hollow /
`print_zir` revert 尝试），`crash`/`snapshot` 是**未验证**的 cancel-drain 发射侧工作。需要时只在其上
继续提交、或另开分支，别动它们的祖先。

> 交接动作：本次已把三个分支重新推回 `origin`（见 §8 命令表末行）。

---

## 2. 水线（本文档时刻的**最新实测**）

判定只认脚本自身摘要（`BUILD OK` / `==== <suite> summary ====`）✓，历史日志在 `work/log/`。

| 套件 | 命令 | 实测 | 含义 |
|---|---|---|---|
| 手写用例 | `./work/run-tests.sh` | **pass=424 reject=0 runfail=0 timeout=0 crash=0 (424)** ✓ | 主回归网 |
| 形状矩阵 | `python3 work/tools/gen-shape-matrix.py run` | **pass=156 reject=0 crash=0 (156)** ✓ | 覆盖度量（基线 `102/54/0` ⇒ 本轮累计 **+54 格** ✓） |
| 语义拒绝 | `./work/run-reject.sh` | **37/37** ✓ + `annotation check: OK` ✓ + `guard coverage: OK gaps=0` ✓ + `audit done: 0 findings` ✓ | 拒绝路径 + 守卫覆盖 + borrow 审计 |
| 探针 | `./work/run-probe.sh` | **pass=0 reject=1 (1)** ✓ | 在册 REJECT（`cs-if-fallback.zig` ✓） |
| bug 观察池 | `./work/run-bug.sh` | **pass=1 reject=28 runfail=1 (30)** | triage 池；1 个 runfail = `cancel-defer-unwind` ✓（已知 ✗） |

目录规模：`tests/` 424 ✓、`tests-reject/` 37 ✓、`tests-probe/` 1 ✓、`tests-bug/` 30 ✓、
`tests-gen/` 156 ✓（**gitignored** ✓，新克隆后先 `gen` ✓）、`tests/lib/` 1 ✓。
注意：`tests-fail/` 与 `work/run-fail.sh` **已不存在** ✓（历史遗留说法可忽略 ✓）。

矩阵形状：13 个 scenario（`tail-return`、`if-one-arm-return`、`if-one-arm-store`、`if-expr`、`nested-if`、
`switch-arms`、`loop-body`、`block-break`、`catch-const`、`if-both-arms-*`、`try-unwrap`、`if-one-arm-store-other-const` 等）
× 14 个 profile（`u32`/`i32`/`u64`/`f64`/`bool`/`void`/`err-u32`/`opt-u32`/`ptr-u32`/`slice-u8`/`arr4`/`struct2`/
`union-tag`/`vector`）的可生成组合 = 156 ✓。`err-u32` 家族是**最后一个被关闭的大族** ✓。

---

## 3. 最近做了什么（可按提交读）

### 3.1 `3cddb3c2` — 发射端 verifier 落地 ✓（安全网）

`flatCfgVerifyBody` + `flatCfgBlockTargets`：在 `setMainBody` **之前**检查即将提交的 flat 体 ✓，两条不变量：

1. 同一 Air 指令**只能落一次** ✓（重复 ⇒ 后端会有两个定义，使用者跟谁不确定 ✗）；
2. 每条指令的操作数在其**所在块里已被定义**（支配 ✓）——从 entry 逐块 BFS，切掉被考察块的出边，
   剩下**不可达**的块就是它支配的块 ✓。

定点过程中修掉**三处 verifier 自身 bug**（发射器无辜 ✓）：

1. `z_indirectbr` 的**尾随 id 表**在 `payload + @sizeOf(Air.ZIndirectBr)/@sizeOf(u32)` ✓（`payload` 指向
   `ZIndirectBr` 本体 ✗）；我最初在修 `@intFromEnum` 编译错时顺手删了 `+1` ✗ ⇒ 分派边全错 ✗。
2. **支配标记写反** ✗（真根因 ✓）：切掉被考察块出边后应标**不可达**集合 ✓，我标成了可达集合 ✗
   ⇒ prologue 里的定义被误判为不支配任何块 ✗。
3. `z_labeladdr` 是**常量表达式**（`blockaddress` ✓）⇒ 不受支配约束 ✓，加豁免 ✓。

手法沉淀（很值钱 ✓）：verifier decline 时对失败指令**逐个候选 ref 反查**（`RefWalker{.find = candidate}` ✓）
并打印 `tag` / `emitted` / `def_pos` / `use_pos` / `def_block` / `use_block` / 可达性 ✓ ⇒ 两轮就把
"模型错"与"发射器丢指令"分开 ✓（结论是前者 ✗）。

### 3.2 `d0a92e14` — ⓢ 落地 ✓（站/容器结果 = 普通值）

**设计**（与 spill 同构 ✓）：定义支配全部**使用** ⇒ 读放在**使用处** ✓，槽指针在 prologue ✓ ⇒ resume 边也安全 ✓。

- 非 void `block`/`loop`：结果由**退出它的 `br`** 写进自己的帧槽 ✓，`flatCfgPlaceReads` 把每个消费者
  重写为"就地 `load` + 换 operand" ✓。
- `z_call` 站：**子 actor** 通过投递指针写入 **caller 侧帧槽** ✓（帧里无 result 特殊字段 ✓，符合用户裁定 ✓）；
  每个消费者同样"就地读回" ✓。
- 两者共用 `flatCfgPlaceReads` ✓ 与 spill 的 `use_loads` ✓；**必须同步 `site.args`** ✓ ——
  站的参数是从计划里的副本拷进子帧的 ✗，旧码漏了这半 ✗。
- **快路保留**：单一消费者且是投递形状（`ret` / `br`-into-value-block / store ✓）⇒ 仍**直接投递** ✓
  （= 基线语义 ✓，含 `dropped_store` 的 store 省略 ✓）；其余（零消费 ✓、多消费者 ✓、非投递形状消费者 ✓）
  走槽 ✓。

顺带关掉两个洞 ✓：

1. `save_err_return_trace_index` 被当成"无码装饰" ✗——它**有值**（错误轨迹索引 ✓），跨 suspend 使用时悬空 ✗
   ⇒ 归回**寄存器值** ✓（进 spill 分析 ✓，且在 walk 里照发 `def_store` ✓）。
2. **flat 站缺协作取消守卫** ✗✗（本轮最大意外 ✓）：spec 5.5.4 要求 `z_call` 的 done 路**先查 `t.canceling`** ✓；
   旧路 `plantDoneSegmentGuard`（注释里**直接点名** `net timeout/graceful-shutdown` 回归 ✓）早就解决过同一问题 ✓，
   flat 路漏了 ✓ ⇒ 新增 `emitCancelGuard` ✓（done 路先跳到 guard 标签 ✓，再 `z_condbr(canceling, done_tail, after)` ✓），
   并把 Task 真型查找抽成共享 `zFnTaskType` ✓（注册表 miss ⇒ 新 decline `task-ty` ✓）。

### 3.3 `f4230406` — 下一步卡片 ✓（文档）

---

## 4. 架构现状（flat CFG 发射器，可用的心智模型）

- **执行模型**：compositor = 状态机 `{pc, params, spills}` + dispatch 表；resume = fresh entry 经 `z_indirectbr`
  跳回 continuation ✓；actor ABI = 3 个尾部隐藏指针 `task/frame/result` ✓；驱动 = load `t.entry` → 间接 `.call` ✓。
- **帧布局**（`FrameLayout` ✓，comp 与 leaf 共用一套构造器 ✓）：`pc` + params + value-block 槽 + alloc 槽 +
  **station 槽**（本轮新增 ✓）+ 跨 suspend spill 槽 + `child?`（**必须最后** ✗，var 组只能 append 在 child 之前 ✗）；
  构造器返回字段序号 ✓；`.loop`/`.block` 的 join 标签来自 `FlatPlan.after_label` ✓。
- **发射器结构**：`flatCfgEmitPlan`（计划 + prologue + 重写 + 递归发射 ✓）→ `FlatCfgEmitter.emitBody`（按计划
  递归下降 ✓）→ `flatCfgVerifyBody`（提交前自检 ✓）→ `setMainBody` ✓。
- **投递（本轮定稿）**：
  - 容器结果：`br` 退出容器时写容器自己的槽 ✓（`blockPtr` ✓）；其它消费者就地读 ✓。
  - 站结果：`deliveryPtr` 决定孩子往哪写 ✓——快路（`result` / `block` / `store` ✓）或 station 槽 ✓。
  - 表驱动区分：`marker_target` ✓（快路）、`station_slot` ✓（槽路）、`dropped_store` ✓（快路里被孩子写掉的 store ✓）。
- **重写时机（关键 ✗）**：所有 operand 重写（参数 ✓、alloc/ret_ptr ✓、spill ✓、容器值 ✓、站结果 ✓）都必须在
  **任何 label / dispatch 落地之前**完成 ✓——`RefWalker` 对 `z_*` 形状会 abstain ✗。**同时必须同步 `site.args`** ✓。
- **取消**：站 done 路必查 `t.canceling` ✓（`emitCancelGuard` ✓）；`z_cancel` 自身仍不在 flat 覆盖内 ✓
  （命中即 decline ✓ ⇒ 走旧路 ✓）。
- **decline 代价（仍成立 ✓）**：flat **晚期** decline 会留下 marker 残留 ✗ ⇒ 旧路 fallback 可能直接报
  `TODO (LLVM): z_call marker reached codegen` ✓（= REJECT，不是回滚 ✓）。因此"准入与发射必须同批落地" ✓，
  且新 decline 都要先回答"回退后旧路还能跑吗" ✓。

**当前 decline step 账本**（按站点细分 ✓，`work/run-gen.sh <kw>` 或 `--debug-log z_lower` 可看 ✓）：

- 计划期：`no-actor` / `no-ret-ty` / `empty-main` / `arg-count` / `body-members` / `decode` / `child-ty` /
  `station-arg` / `station-site` / `station-cont` / `station-child` / `no-stations` / `spill-type` /
  `child-type-mix` / `rewrite` / `alloc-rewrite` / `ret-ptr-void` / `ret-ptr-rewrite` / `spill-find` /
  `spill-rewrite` / `order-walk` / `yield-value`；
- **本轮新增** ✓：`station-find` / `station-rewrite` / `block-find` / `block-rewrite`（读放置 ✓）、
  `task-ty`（取消守卫需要 Task 真型 ✗）、`emit-verify-duplicate` / `emit-verify-dominance`（verifier ✓）；
- 发射期：`body-walk-*` 一族（`block-body`/`block-join`/`then-body`/`else-body`/`cond-site`/`yield-cont`/
  `yield-value`/`loop-body`/`loop-join`/`repeat`/`br-source`✗已删/`br-join`/`ret-result`/`ret-operand`/
  `switch-range`/`switch-case`/`switch-else`/`switch-operand`/`no-join`/`container`/`tag`）；
- **已消失** ✗：`marker-use count={d}`（仅剩"零位宽 + 多消费"一种 ✓）、`marker-use store-shape`、
  `body-walk-br-source`、`body-walk-ret-operand`、`spill-load`、`block-find`/`block-rewrite`（作为独立站点名 ✗
  ——现在由站点名 `block-*` 承载 ✓）。

**关键锚点**（函数名优先 ✓，行号随编辑漂移 ✗）：`flatCfgEmitPlan`、`FlatCfgEmitter.emitBody`、`emitStation`、
`emitCancelGuard`（新 ✓）、`deliveryPtr`、`blockPtr`、`flatCfgPlaceReads`（新 ✓）、`flatCfgVerifyBody`（新 ✓）、
`flatCfgBlockTargets`（新 ✓）、`flatCfgRegisterValue`、`FlatOrderWalk`、`flatCfgSpillAnalyze`、`flatCfgPlanBuild`、
`flatCfgPlanAudit`、`FrameLayout{appendPc,appendParam,appendVar,appendChild,appendSpillLike}`、
`zFnTaskType`（新 ✓）、`plantDoneSegmentGuard`（旧路同义守卫 ✓）、`lowerLeaf`/`lowerCompPlant`/`lowerCompositor`、
`zLowerFnBody`（leaf 路由 ✓）、`assertLowered`（安全网 ✓）、`RefWalker`（`.find`/`.replace`/`.verify` ✓）、
`ZSnapshot`。

---

## 5. 本轮关键决策（**明天需要一起对齐的项已标 ★**）

1. **verifier 作为永久安全网** ✓：只在真破损时点火 ✓（424 + 156 均无误伤 ✓）。它把"LLVM 崩溃"变成
   "带归因的 decline" ✓ ⇒ 后续放宽必须先过它 ✓。
2. ★ **投递机制：混合（快路 + 槽）而非纯统一** ✓。实测对照：纯统一版（全部走槽 ✓）**矩阵 156/156** ✓
   但两个网络用例 **runfail** ✗（当时**还没有**取消守卫 ✗）；加上守卫后混合版两者全绿 ✓。
   ⇒ "统一 + 守卫"的**对照复测未做** ✗ ⇒ 列为清理项（见 §6.4）✓。若同绿，可删 `MarkerTarget` /
   `dropped_store` / `flatCfgStoreDeliveryOk` ✓ 让机制唯一 ✓。
3. **`save_err_return_trace_index` = 寄存器值** ✓（不是装饰 ✗）：判据是"发射器会不会为它落码" ✓，
   凡是落码的指令都必须参与跨 suspend 分析 ✓。
4. **flat 站必须做协作取消检查** ✓（spec 5.5.4 ✓）：新能力与 ⓢ 放宽**同批落地** ✓（否则会把两个网络用例
   从"走旧路 ✓"推到"走 flat ✗ 且语义错 ✗"）✓。
5. **`task-ty` 是正当 decline** ✓：拿不到 Task 真型 ⇒ 无法守卫 ⇒ 宁可不 flat ✓（当前无副作用 ✓：全部套件仍绿 ✓）。
6. **准入放宽的代价意识** ✓：放宽分母会改变哪些函数走 flat ✓ ⇒ 必须跑全量 + 矩阵 + 安全网 ✓，
   不能只看目标格子 ✓（本轮两次踩到 ✓：网络用例 ✗、4 个 `--void` 格子 ✗）。

---

## 6. 未完成 / 阻塞（按建议顺序 ✓）

1. **③ `yield-value`（resume head）** ✓（`decline step=yield-value` 已就位 ✓）：`z_yield` 的 resume 值带运行时位时
   下降 ✓；规律同 ⓢ（resume 值也是"值" ⇒ 帧槽 + 恢复后读回 ✓），注意 resume head 的 pc 重建 ✓。
   **已落地 ✅（2026-09-16 上午，见 §10）** ✓。
2. **④ 单臂容器** ✓（`arm-count count=1` ✓）：让单臂 `cond_br`/`switch` 退化为直筒 ✓（少一套臂标签 ✓）。
3. **产值的 loop + 站 `break`** ✗（NYI ✓，发射乱序 ⇒ `dangling operand ref` ✓）：需与准入同批 ✓。
4. **快路合流（清理 ✓）**：见 §5.2 ★；先跑"统一 + 守卫"对照 ✓，同绿则合并机制 ✓，有回落就保留混合 ✓。
5. **F②（decline 后 marker 残留 ⇒ 旧路救不回 ✗）** ✓：现在矩阵 decline 面 = 0 ✓ ⇒ 优先度下降 ✓；
   但 `tests-bug/` 仍有 28 reject ✓ ⇒ 值得做一次"回退健康"测量 ✓（决定是否值得修 fallback ✓）。
6. **切片 ②（裸顶层 `switch_br` / `taggedunion-local-cross`）** ✗：搁置 ✓；根因 = `7405` "survey 必须有顶层 ret" ✓，
   需 A/B/C 拍板 ✓。
7. **item 18（命名空间扫描崩溃，D3/G6 前置）** ✗：需加 2 个 ZIR tag（`z_defer_drain` / `z_defer_drain_end` ✓）
   + 接线 ✓ ⇒ `compiler_rt`/`std.zig` 扫描期崩溃 ✗；现场在 `wip-drain-*` ⚠️（**勿 rebase** ✓）；M–L ✓。
8. **item 23 `vector-shuffle-splat`** ✗：walker 与下行必须同批落地 ✓。
9. **T2.5（`z_call` 方法语法，item 26）** ✗：延后 ✓。
10. **G5 2 例（需 D2）** / **G6 1 例（被 item 18 阻塞）** / **F2 / F5**（不按动物园方式补 ✗，留给统一路径 ✓）✓。
11. 全覆盖后的收尾（不变 ✓）：删 `lowerLeaf` + 旧 comp 面 ⇒ 单一 `FrameLayout` 构造器 ⇒ 关
    `enable_flat_cfg_spike` 复跑全链路 ✓。

---

## 7. 环境 / 工具速查

**构建与检查**（`ast-check` 只查语法 ✓）：

```bash
./work/build.sh                       # 缓存命中秒回；~3.5 min 未命中；--full 重建 bootstrap（仅在改语法/内建时需要）
./zig ast-check work/zig-src/src/z_lower.zig
```

**套件**（`run.sh` 是 **engine** ✗，必须带 `ZIG_CO_SUITE_DIR` + `ZIG_CO_SUITE_MODE`，否则只打印错误 ✗）：

```bash
./work/run-tests.sh [kw...]           # tests/
./work/run-reject.sh                  # tests-reject/ + annotation + guard coverage + borrow audit
./work/run-probe.sh                   # tests-probe/
./work/run-bug.sh                     # tests-bug/
./work/run-gen.sh [kw...]             # tests-gen/ 薄封装（默认 ZIG_CO_ZFLAGS="--debug-log z_lower"）
python3 work/tools/gen-shape-matrix.py gen|run|report|metrics [--filter kw]|list
```

**环境变量**：`ZIG_CO_SUITE_DIR` / `ZIG_CO_SUITE_MODE`、`ZIG_CO_ZFLAGS`（`--debug-log z_lower`、
`--verbose-air`，可并用 ✓）、`ZIG_CO_LOG_KEEP`、`ZIG_CO_CACHE_KEEP` / `ZIG_CO_CACHE_BUDGET_M` /
`ZIG_CO_GLOBAL_CACHE_BUDGET_M`、`ZIG_CO_FLAT_CFG_SPIKE=1`、`ZIG_CO_ALLOW_STALE=1`。

**日志**：`work/log/run-tests-<stamp>/`、`work/log/run-gen-<stamp>/`、`work/log/run-bug-<stamp>/`、
`work/log/build-<stamp>.log`；每例 `t_<case>.c.log`（编译 + tracer）、`.r.log`（运行）；摘要 `matrix.log` ✓。
`log.debug` 行带 `debug(z_lower):` 前缀 ✓，AIR dump 段无前缀 ✓。

**其它工具**：`work/tools/{check-reject-annotations.sh, check-guard-coverage.sh, guard-coverage-allowlist.txt,
rename-identifiers.py, zfn_bodies.py, census-mixed-zfn.py, check-spawn-meta.py, source-stamp.sh,
audit-borrows.py}`；`work/ztest.sh`。

**三条最常踩的坑** ✗：

1. `./work/run.sh` 不带 `ZIG_CO_SUITE_DIR`/`MODE` ⇒ 只打印错误 ✗，且**禁止**用 `> /dev/null` 掩盖 rc ✗；
2. **一次 bash 只做一种任务** ✓（禁 `A && B`、`A; B`、`A | tail` 混搭 ✗——`&&` 守卫会静默失效 ✗）；
   判成败**只认脚本自身摘要** ✓；
3. 编译器与源码不一致时套件 rc=2 + `ERROR: compiler … does not match the current sources` ✓（stale 守卫 ✓）。

**纪律（简版 ✓，全文见 `docs/agent-discipline.md` / `docs/conventions.md`）**：全中文对话 ✓、源码/注释/日志/提交
全英文 ✓；禁 `/tmp` ✓、禁阶段标记（`Phase 1`/`P2`/`v2_fix` ✗）；禁魔术值 ✗；行宽 ≤110 ✓；禁 `@constCast` ✓；
`{}` 对 Index/bool/usize 需 `{d}`/`{s}` ✓；**编辑后三连**（`git diff` 自审 → `ast-check` → build ✓）；
测试即规约 ✓（spec `docs/zpass-final.md` > 钉子测试 > 实现 ✓）；放宽准入必须同时保证不变量成立 ✓；
诊断探针**用完即删** ✓（findings 入 docs ✓）；push 默认允许 ✓；未推送提交可 `--amend` ✓（已推不改 ✗）；
范围纪律 = **只优化 `z_lower.zig` 内部实现** ✓（`docs/unified-frame-and-lowering.md` §0.1 ✓）；
上下文预算见底时**不得启动多编辑源码改动** ✓，停手必须留接力卡 ✓。

---

## 8. 交接动作清单（本次执行 ✓）

```bash
git add docs/sessions/2026-09-16-handoff-morning.md
git commit -m 'docs(zpass): add the morning handoff for the value delivery rework'
git push origin master
git push -u origin wip-drain-bisect wip-drain-crash wip-drain-snapshot   # 恢复被删的上游 ⚠️ 只推不改写
```

---

## 9. 建议的下一步（若只做一件事 ✓）

**做 ③ `yield-value`** ✓：它与 ⓢ 同构（resume 值也是"值" ✓），能直接复用本轮的 `flatCfgPlaceReads` +
`use_loads` + 站槽机制 ✓，且会解锁"带 resume 值的 yield"这一整族形状 ✓。
做之前先读 `docs/sessions/2026-09-15-evening-leaf-emitter.md` §9 续九 ✓ 与本文 §4/§5 ★ 项 ✓。

---

## 10. dated 更新：③ `yield-value` 已落地（2026-09-16 上午，另一台机器 `/root/zig-co`）

§6 第 1 项与 §9 的那一件事**已完成** ✓。

* **做法** ✓：带运行时位的 `z_yield` 不再 decline —— 它像站/容器结果一样拿一个帧槽（`appendVar` ✓，
  `yield_slot` ✓），续接标签处发新 `FlatCfgEmitter.emitYieldResumeHead` ✓（`bitcast(*Task, task)` →
  `field_ptr(state)` → `struct_field_ptr_index_2`（= `resuming` 载荷 ✓）→ load → store 进槽 ✓）；
  每个消费者由 `flatCfgPlaceReads` 在使用处读回 ✓（槽跨后续 suspend 仍有效 ⇒ `plant-yieldval-multi` 那种
  `v1` 跨第二次挂起的情形自然成立 ✓）。零宽/void 的 yield 仍走 `value_free_yields` ✓（不变 ✓）。
* **新增 decline** ✓：`yield-task-ty`（带值 yield 但拿不到 Task 真型 ⇒ 读不到载荷 ⇒ 宁可不 flat ✓）。
* **验收** ✓：Debug **424/424** ✓ + **ReleaseFast 424/424** ✓（resume 值投递属语义承重 ⇒ 做了里程碑级复测 ✓）；
  矩阵 **`156/156`** **逐格不变** ✓（矩阵无语料覆盖带值 yield ⇒ 增量在手写用例面 ✓）；
  reject **37/37** ✓ + annotation OK ✓ + guard `gaps=0` ✓ + audit `0 findings (75 impure scopes)` ✓；
  probe = 在册 REJECT ✓；bug **30**（1 pass + 28 reject + 1 runfail ✓，与基线一致 ✓）。
* **关键形状（全部由旧路转 flat 且绿 ✓）**：`l2c-yield-arg`、`l2c-yield-spill`（值跨第二次挂起 ✓）、
  `plant-yieldval-multi`（`return v1 + v2` ✓，最强一例 ✓）、`plant-yieldval-{min,var,ifexpr,retdirect}`、
  `plant-yieldval-zerowidth{,-nested}`、`plant-loop-val` ✓（共 9 例 ✓）。
* **census** ✓（全量 `--debug-log z_lower`）：`flat cfg emit` **530** ✓、`yield-value` **消失** ✓；
  余下 decline = `child-ty` 114、`body-walk` 38、`body-walk-tag` 37、`station-arg` 19、`order-walk` 15、
  `body-walk-switch-range` 1 ✓。
* **下一片** ✓：④ 单臂容器（旧路 `arm-count count=1` ✓）→ 产值 loop + 站 `break` → 快路合流对照 → 收尾
  （删 `lowerLeaf` ⇒ 单一 `FrameLayout` 构造器 ⇒ 关 `enable_flat_cfg_spike` 复跑全链路 ✓）。

---

## 11. dated 更新：② `child-ty` 已落地（2026-09-16 上午，`/root/zig-co`）

§6 第 2 项（“④ 单臂容器”）与我的实测不符 ✓：`arm-count count=1` 是**旧 comp 快路**
（`admitLoadTailDelivery` ✓）的 decline ✓，而 `if-one-arm-{store,store-other-const,return}` 三个矩阵场景
**早已全走 flat** ✓（矩阵 156/156 ✓）。真正的账本按 flat 自身 decline 拍优先级 ✓。

* **② `child-ty` 已落地 ✅**（见 §0.2 同名条 ✓）：该门禁是**第一片 flat 的残留** ✗（`a567ee12` 时唯一
  投递路径就是共享 `result_ptr` ✗），且**违背 spec §1.2** ✓（“z_call callee 返回无限制…**不设 ResultType 门**” ✓）。
  改为**直写落点逐站校验**（`flatCfgDirectDeliveryOk` ✓）+ 不匹配降到**按 `child_r_ty` 定型的站槽** ✓。
* **顺带排掉一个潜在崩溃** ✗：`void` 孩子 + `.block` 落点 ⇒ 指向**无槽 void 块** ⇒ `blockPtr` panic ✓
  （`bnd-switch-yield` 被套件当场抓到 ✓）⇒ 修正为：**`void` 结果的孩子在快路之前短路** ✓；
  **零宽非 void** 孩子**不能**同待 ✓（它确实会写指针 ✓，短路会变成空指针 ✗）。
* **验收** ✓：tests **424→426** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 在册 ✓、bug **30→29** ✓（`net-retry` 毕业 ✓ = spec 意义上的合法程序先前被误拒 ✓）；
  census ✓：`flat cfg emit` **530→573** ✓、`child-ty` **114→0** ✓。
* **下一步** ✓（按本机 census 重新排序 ✓）：`child-type-mix` 52 ✓ → `station-arg` 34 ✓ →
  `body-walk-tag tag=unreach` 33 ✓ → `order-walk` 20 ✓ → `z_task` 7 ✓。

---

## 12. dated 更新：共享子帧槽已落地（2026-09-16 上午，`/root/zig-co`）

§11 末尾的“下一步”第一项（`child-type-mix` ✓）**已完成** ✓。

* **做法** ✓：不再要求全函数子帧型一致 ✓，照旧路口径用 **`maxUnionTy` 按最大尺寸取一个槽** ✓
  （子任务一定先于父完成 ⇒ 各站不重叠 ✓，而每站本来就按 `site.child_ty` 从该槽重新 bitcast ✓）；
  **多出的对齐需求仍 decline** ✓（`child-type-align` ✓ = 旧路同义的对齐拒绝 ✓）。两条路对子帧布局的
  口径就此一致 ✓。
* **效果（本切片最大意外 ✓）**：`tests-bug/` 的 G3 队列**一次解锁 8 例** ✓ ——
  `block-mixed-suspends`、`block-multi-zcall-result`、`branch-promote-both`、`branch-promote-else-yield`、
  `fmt-allocprint-cross`、`string-slice-cross`、`zcall-as-if-cond`、`zcall-switch-promote` ✓；
  它们都同时调“**有值**孩子 + `yield_leaf`（void ✓）” ⇒ 旧门必拒 ✓。全部是**规约意义上的合法程序** ✓
  （用 `yield_leaf` 承载裸挂起 ⇒ 不违反 spec 1.1 一原语禁令 ✓），断言均为实值检查 ✓，
  实测运行值 `branch-promote-both` 打印 `10`/`20` ✓。
* **探针归零** ✓：`tests-probe/cs-if-fallback` 由 REJECT 转 PASS ✓ ⇒ 按该目录 README 预定的条款
  （“catch 第二阶段接纳容器错误臂任意纯值代码后即毕业” ✓）升为 `tests/zcall-catch-if-fallback.zig` ✓，
  三例全走 flat 零 decline ✓。
* **验收** ✓：tests **426→435** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  bug **29→21**（`pass 1→9` ✓ = 8 毕业 + 1 旧 pass ✓，reject 19 ✓ + runfail 1 ✓）、probe **1→0** ✓。
* **剩余队列** ✓：G3 **18**（17 `z_call` + 1 `z_yield` ✓，全是“两条路都 decline ⇒ marker 泄漏”同一族 ✓）；
  G5 1（`zfn-loop-spawn-pool` ✓）；G6 1（`cancel-defer-unwind` ✓）。
* **census** ✓：`flat cfg emit` **573→650** ✓、`child-type-mix` **52→0** ✓；余下 = `body-walk` 42、
  `station-arg` 34、`unreach` 34、`order-walk` 20、`z_task` 7、`switch-range` 1 ✓
  ⇒ 下一自然切片 = `station-arg` ✓（站的实参必须是直接形参 ✗ ⇒ 需要跨段值也能作实参 ✓）。
* **一例既存遗留观察** ✓：`net-epoll-fanout` 的 void leaf 上 verifier 报 `emit-verify-place/operand/
  dominance tag=call` ✓（引用了一个不在 body 内的 `z_call` ref ✓）。经查与本切片无关 ✓
  （无站函数上 `child_ty_max` 新旧计算等价 ✓；leaf 已由既存 L2c 路由覆盖 ✓），且 `assertLowered` 把它优雅
  兜住 ✓（回退旧路 ✓、用例仍绿 ✓）。价值：可能是 verifier 的**假阳性**或 leaf 侧一处遗留 ✗ ⇒ 后续单独查。

## 13. dated 更新：`@task()` 进 flat 路 + 命名订正（2026-09-16 下午，`/root/zig-co`）

§12 末尾点名的下一片（`station-arg` ✓）**未先做** ✗：改做更小的 `z_task`（7 例 ✓，同一族里最容易 ✓，
它是“站前取标记 ⇒ 跨挂起分析报 marker”的问题 ✓，而 `station-arg` 需要改 walker + 发射器的实参来源 ✓）。

* **做法** ✓：flat 面在**站点解码前**把 `@task()` 标记原地重写为 `bitcast(task_arg)` ✓
  （`task_arg` = 已解析出的隐藏任务形参 ✓，与 `lowerLeaf` / `plantPrepare` **同一改法** ✓）⇒ 走查器按普通值发射 ✓、
  跨段分析按普通值看待 ✓。`collectBodyTagged` 本就递归 ✓（block/loop/cond_br/try/switch ✓）⇒ 嵌套臂内也覆盖 ✓
  （`cancel-basic` 那类形状因此也一起进 flat ✓）。
* **验收** ✓：tests **435→436** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 0 例 ✓、bug **21→20** ✓（`1 pass + 18 reject + 1 runfail` ✓）。
* **census** ✓：`flat cfg emit` **650→658** ✓、`z_task` decline **7→0** ✓；余下 = `station-arg` 34、`unreach` 34、
  `order-walk` 20、`switch-range` 1 ✓。
* **度量口径订正 ⚠️（重要 ✓）**：`flat cfg emit` 日志**先于** `assertLowered` ⇒ **被回滚的尝试也算进 emit 计数** ✗；
  所以历次记录的“`flat cfg emit` N”是**上界** ✗，诚实口径 = `emits − “zassert: dangling operand”` ✓
  （本轮 658−2 = 656 ✓）。当前回滚 2 例：`net-epoll-fanout`（§12 已记 ✓）、`task-pointer`（本轮**新暴露** ✓：
  原先它在 `z_task` 处**干净下降** ✓，现在会先发射再被 `assertLowered` 回滚 ✓，卡在 `emit-verify-* tag=aggregate_init` ✓）。
  `task-pointer` 的**行为仍正确** ✓（回退旧路 ✓、用例绿 ✓），只是多一次无用尝试 ✗ ⇒ 可作后续小切口 ✓。
* **verifier 诊断有假阳性 ✗**：`emit-verify-*` 报出的候选 ref 是**从 0 开始扫、首个匹配即 break** ✓，而
  `def_pos=56` = `body.len` ⇒ 实际是**不在 body 内**的假阳性 ✓；真正的不可见操作数反而没被报出 ✗。
  修法（未做）：让候选反查排除“index 出现在非 ref 位置”的误配 ✓，或直接报“未找到” ✓。
* **用例缺陷（非编译器回归 ✓）**：`cancel-in-loop` 放宽后可编译 ⇒ 它用 `rt.state.done` 在 `.canceled` 激活时读
  **非活动 union 字段** ✗（Debug panic ✓、rc=134 ✓）。spec 5.5.4 = 站 done 路查 cancel 并切断体尾 ✓ ⇒
  终态是 `.canceled`、返回值按设计丢弃 ✓；已按 `tests/cancel-basic.zig` 已钉口径做**最小**修复（只钉 `.canceled` ✓，
  **不**新造数值期望 ✗）并毕业 ✓。同一缺陷类在 `zfn-erru-cancel` 已出现过 ✓ ⇒ 记入 `tests-bug/README.md` ✓。
* **命名订正 ✓**（用户裁定：`xxxOf` 只能是取值语义 ✓）：`setTagOf`（纯 setter ✗）→ `setTag` ✓；
  `fieldPayloadOf`（名为查询却 `addExtra` 写共享 `air_extra` ✗）→ `appendFieldPayload` ✓；其余 `*Of` 复核后
  **保留** ✓ —— `dataPtrOf`/`tagOf`/`dataOf` 均是取值（或取指针 ✓），`regionPatchOf` 是 caller 传入集合的
  get-or-create ✓，`catchJoinStationOf`/`earlyRetOf`/`loopSiteOf`/`switchSiteOf` 只改自己返回的局部结构 ✓。
  文档里的旧名出现在 dated 快照中 ✓ ⇒ 按纪律**不回改** ✓。
* **下一片（按 census 性价比 ✓）**：① `station-arg` 34 ✓（勘察已定 ✓：`RefWalker` 的 `.@"z_call"` 分支
  只走内层 `call` 的 ref ✗，**没进展**内层 call 的**实参表** ✗；`flatCfgPlaceReads` 会同步 `site.args` ✓ 但
  **spill 重写块不同步** ✗；目标是让 walker 进实参表（唯一真相源 ✓）并让 `emitStation` 从**活 AIR** 读实参 ✓，
  然后删掉 plan 期的 `station-arg` 门 ✓；`emitBody` 在 tag 分派**前**就发 `use_loads` ✓ ⇒ 跨段值作实参在机制上可行 ✓）；
  ② `unreach` 34 ✓（需要定终结指令语义 ✓，候选 `z_br(exit_id)` ✓）；③ `order-walk` 20 ✓（是**发射器**不支持的
  容器 tag ✓，与 `body-walk-tag` **互补** ✓，**不是**镜像缺口 ✓）；④ `switch-range` 1 ✓。

## 14. dated 更新：`station-arg` 已落地（2026-09-16 下午）

§13 末尾点名的下一片（`station-arg` 34 ✓）**已完成** ✓，是本阶段收获最大的一片 ✓。

* **形状** ✓：站的实参**不是直接形参** ✗（循环捕获、if 捕获、累加器…）⇒ 实参是一个“站前定义、跨 resume 边"的**值** ✓。
  旧 comp 面能处理 ✓（resume 时 re-call ✓ 并把首驱写入的子帧形参槽值传回 ✓）；flat 面则在 plan 期一刀拒 ✗。
* **根因（两层 ✓）**：
  1. **内层 `.call` 不是 body 成员** ✗ —— Sema 把内层 call 从 block flow 里剪掉（`Sema.zig:7395` 附近的
     `block.instructions.items.len = inner_pos` ✓），它自己的实参表只存在于那个孤儿指令上，而所有 body 扫描
     （`seg_of` 过滤 ✓）都碰不到它 ⇒ 跨段值作实参时**从未被找到、更未被重写** ✗；同时发射器读的是 plan 期
     拷贝 `site.args` ✓，而该拷贝只在机制 A 中被同步过 ✗、在 spill 重写块（机制 B）中**没同步** ✗。
  2. **更深的一层** ✓：`emitStation` 在 `emitLabel(cont_id)` **之后**才发 `compChildCall` ✗ ⇒ 实参在 **continuation 块**
     被使用 ✗；而 dispatch 的 `z_indirectbr` 也进入该块 ✓ ⇒ 站前的值不支配它 ✗。verifier 报的 `emit-verify-place/
     -dominance` 与 LLVM 的 “does not dominate all uses” **都是对的** ✓（读 `codegen/llvm.zig:6138` 的 `airZLabel`
     确认：标签必开新块 ✓，未终结时先插 `br` ✓）。
* **修法（三层 ✓）**：① `Walker.visitStationArgs` + flat 专用 `flatCfgWalkUser`（**作用域化** ✓，不动共享 `visit` ✗）；
  ② `flatCfgRelinkSiteArgs` 统一机制 A/B 的 plan 拷贝同步 ✓；③ **调用实参改从子帧形参槽读回** ✓（在 continuation
  之后 `field_ptr(1+arg_pos) + load` ✓，槽已在标签前由 setup 写好 ✓；resume 拿到首驱值 ✓ = 旧路 resume re-call 同义 ✓）。
  plan 期 `station-arg` 门删除 ✓。
* **关键教训（已实测 ✓）**：不得把放宽做进**共享** `RefWalker.visit` ✗。试过：旧 comp 面立即 `comp plant bail site=survey` ✓
  且该组 7 例全部转 **REJECT** ✗（旧路自查失败 ⇒ 标记残留 ⇒ codegen TODO ✓）。共享 walker 的“视野”本身就是 pass 契约的一部分 ✓。
* **勘误 ✓**：§13 “让 `emitStation` 从**活 AIR** 读实参”**不安全** ✗ —— 活切片指向 `air_extra` ✓，而 `emitStation` 自身会 append
  （可重分配 ⇒ slice 悬垂 ✗）⇒ plan 拷贝**必须存在** ✓；正确做法是**同步**它 ✓（已做 ✓）。
* **验收 ✓**：tests **436→446** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 0 ✓、bug **20→10** ✓（`pass 1→11` ✓：10 例毕业 ✓）；**ReleaseFast 446/446 ✓**（里程碑 ✓）。
* **census** ✓：`flat cfg emit` **658→711** ✓（+53 ✓）、`station-arg` **34→0** ✓；`unreach` 34→38 ✓（露出 ✓）、
  `order-walk` 20 ✓、`switch-range` 1 ✓；回滚 2→7 ✗（新增 5 例“发射后 decline” ✗ = 固有 ✓，有快照兑底 ✓）。
* **毕业生（10 ✓）**：`control-for-array-suspend`、`control-loop-continue-label`、`control-while-opt-iter`、
  `multi-task-loop-zcall`、`opt-if-capture-orelse`、`stress-bigframe-manylocals`、`stress-loop-zcall`、
  `stress-mix-everything`、`zcall-in-loop`、`zfn-print-multi` ✓ —— 全部带**实值断言** ✓，
  且它们的运行值在本次之前**从未被观测过** ✓（一直是编译期拒 ✓）⇒ 绿即运行时证据 ✓，不只是准入变化 ✓。
* **下一片** ✓：`unreach` **38** ✓（最大剩余项 ✓，需定终结语义 ✓）；然后 `order-walk` 20 ✓。

## 15. dated 更新：无后继终结符（`unreach`/`trap`）已落地（2026-09-16 傍晚）

§14 末尾点名的下一片（`unreach` 38 ✓）**已完成** ✓。

* **发现 ✓（最小改动的关键）**：plan 的 CFG **已经**把 `.ret/.ret_safe/.ret_load/.unreach/.trap` 当作终结符
  （`flatCfgBlockTargets:14668` ✓）⇒ 缺口只在 `emitBody` 的拒绝名单里 ✗。
* **改法 ✓**：命中时照 AIR **原样发射** ✓ 并像 `.ret`/`.repeat`/`.br` 一样**就地结束该体** ✓
  （后面成员属死区 ✓；`assertLowered` 的 `defined` 集合是整个 AIR body ✓ ⇒ 跳过它们安全 ✓）。
  不做语义化改写 ✓：`trap` 必须真停 ✓、`unreach` 是 UB ✓，都不应变成“安静回驱” ✗。
* **顺带根治的潜在 bug ✓（本片最大价值 ✓）**：`flatCfgRelinkSiteArgs` 原本只要**任一** user 命中就回写 plan 拷贝 ✓
  ⇒ 生效的是**最后一个**命中 user 的 load ✗（与遍历顺序耦合 ✗）。一旦那个 user 落在终结符**之后**
  （未发射 ✗），setup 就会存一个**悬空引用** ✗（实测：`def_block=8 use_block=5` ✓、`ref=61 tag=load` ✓）。
  修正 ✓：只在 `site_of.contains(user)`（该站自己的标记 ✓）时 relink ✓ —— plan 拷贝镜像的是**站自己的调用** ✓，
  只能由为该站放置的读代替 ✓。效果：回滚 11→5 ✓（修掉的 6 例里包含**既存**回滚 ✗ ⇒ 旧 bug 确实一直在 ✓）。
* **诊断增强 ✓**：`emit-verify-operand` 现在同时报**引用者**（`user=`/`user_pos=` ✓）。
  之前只说“缺哪个 ref” ✗（还可能是候选反查的首个假阳性 ✗），不足以定位 ✓。
* **验收 ✓**：tests **446→450** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 0 ✓、bug **10→6** ✓（`pass 1→5` ✓：4 例毕业 ✓，均带实值断言 ✓：`done!=112/21/23/36` ✓）。
* **census** ✓：`flat cfg emit` **711→749** ✓、`unreach` **38→0** ✓、回滚 11→5 ✓；余下 = `order-walk` 20 ✓、
  `emit-verify` 5 ✓、`body-walk` 3 ✓、`switch-range` 1 ✓。
* **毕业生** ✓：`catch-errswitch-cross`、`slice-fill-cross-suspend`、`taggedunion-local-cross`、
  `zcall-switch-enum-payload` ✓。
* **下一片** ✓：`order-walk` **20** ✓（最大剩余项 ✓，= `FlatOrderWalk` 与 `emitBody` 都不支持的**容器 tag** ✓，
  两者互补 ✓；需先列出具体 tag 再切片 ✓）。

## 16. dated 更新：`try` 容器实验（已回退 ✗）与正确设计（2026-09-16 夜）

`order-walk` 20 的归属已查明 ✓：**全是 try 族容器** ✗（`try/try_cold/try_ptr/try_ptr_cold` ✓ ——
文件为 `err-chain-try-3depth`、`plant-try-min`、`try-unwrap-snapshot`、`erru-chain-nested`、`zfn-try-call`… ✓）。

**实验方案（已实现并回退 ✗）**：既然读代码得知 `codegen/llvm.zig:lowerTry:6555` 会 `fg.genBody(body)` **自己发射错误路径** ✓，
就试了“**原样保留 try 指令、不下潜**”✓：order walk 只 `record` ✓、`emitBody` 只 `append`（+ `def_store` ✓）、
`flatCfgRegisterValue` 把 try 族当寄存器值 ✓（后端发射体确实靠它 ✓）、并在 plan 期加“该 try body 未被 flat 触碰”门 ✓。

**结果 ✗（重要反面证据）**：tests **450→442 pass / 6 reject / 1 runfail / 1 crash** ✗。
* `alloc-free-cross`：**编译器崩溃** `LLVM ERROR: Broken module found, compilation aborted` ✗；
* `plant-try-min`：运行值错 ✗；另 6 例 reject ✗。
* **根因 ✓**：`lowerTry` 自己发的 body 里的 `ret` 是**普通 AIR `ret`** ✗ —— 而 actor ABI 下每个 `ret` 都必须被改写为
  “写调用方结果位 + `z_br(done)`” ✗ ⇒ 残模块或错值 ✗。

**教训（本片最大价值 ✓）**：**flat 自己不发射的部分，就完全逃过它的验证器** ✗ ——
`flatCfgVerifyBody` 只检查**发射体** ✓、`assertLowered` 只检查引用完整性与发射顺序 ✓，
两者都**看不到** try body 内部的 actor-ABI 非法构造 ✗ ⇒ “原样保留容器”这个手法只有在能证明
**后端语义安全**时才成立 ✗，而 try 不满足 ✓（它内部含 `ret` ✓）。
推论 ✓：凡是一个容器会带着**会被 flat 改写语义的指令**（`ret`/station/被换掉的值 ✓），就必须**下潜自己发射** ✗。

**正确设计（已定 ✓）**：在 AIR 层**实质下降** try ✓ ——
1. 对操作数发 **`is_non_err`** ✓（已有 AIR tag，Sema 为 `catch` 就用它 ✓，见 `catchJoinStationOf` ✓）；
2. 用 **`z_condbr`** 分流 ✓：错误臂 → try body 的 label ✓，成功臂 → 继续 ✓；
3. 发 **`unwrap_errunion_payload`** 作为该指令的值 ✓；
4. try body 像 `.cond_br` 那样**下潜发射** ✓（其中 `ret`/station 得到正确改写 ✓）；`try_ptr` 族多一步“从指针读错误联合”✓。
这同时把 try 纳入现有机制 ✓（body 下潜 = `emitBody` ✓、结果跨挂起 = `flatCfgRegisterValue` ✓、结算位置 = `after_label` ✓）。
**已核实的确切形状 ✓（供直接施工）**：`Air.zig:452` 明确写：`try` 的语义就是“as if `unwrap_errunion_payload` was
  executed on the operand” ✓ ⇒ **把 try 原地改写成 unwrap 是语义保真的** ✓（与 `z_task` → `bitcast` 同一手法 ✓），
  改写后所有原有使用者自动指向 payload ✓。两个 AIR tag ✓：
  * `.is_non_err`：**`un_op`** 数据 ✓（`block.addUnOp(.is_non_err, operand)` ✓，`Sema.zig:7511` ✓），结果类型 `bool` ✓；
  * `.unwrap_errunion_payload`：**`ty_op{ .ty = payload_ty, .operand = operand }`** ✓（`block.addTyOp(...)` ✓，`Sema.zig:7532/9498` ✓）；
  * `try_ptr` 族：`.is_non_err_ptr` + `.unwrap_errunion_payload_ptr` ✓（`Sema.zig:9579/9587` ✓，后者 ty = 指针类型 ✓）。
  故施工顺序 ✓：取原操作数 → 发 `is_non_err` ✓ → **原地**把 `inst` 改成 unwrap ✓（保留原 `ty_pl.ty` = payload 类型 ✓）→
  `z_condbr(err, body_label, cont_label)` ✓ → `emitBody(try_body, after_label)` ✓ → `emitLabel(cont_label)` ✓ → 继续成员循环 ✓。

**第二次尝试也失败 ✗（2026-09-16 深夜）—— 教训：不能就地改 Data 变体**。按上述设计实现后 ✓：
**432 pass / 18 crash** ✗（编译器 panic：`access of union field … while field … is active` ✓）。
根因 ✓：`surveyBodyMembers` 对 `.try_body` **按槽硬编码读 `pl_op.payload`** ✗（不看 tag ✓），
而我把数据改成了 **`ty_op`** ✗ ⇒ 它在发射体下潜读该 body 时读到错误的活跃字段 ✓（按 tag↔Data 变体
固定配对读取者不止一个 ✓，就地改写必须保持同一变体 ✓）。
**正确手法（已定 ✓）**：**不发地改 tag** ✗，而是：
1. 合成**新**指令 `unwrap_errunion_payload`/`_ptr`（ty = 原 try 的 `ty_pl.ty` ✓，operand = 原操作数 ✓）；
2. 用已有的 `RefWalker` `.replace` 机制把该 try 的**全部使用者**改指到新指令 ✓（与现有读重置同一套 ✓，覆盖 walked bodies ✓）；
3. 发射体里**跳过** try 本体 ✗（不发它 ✓），只发合成指令 + `is_non_err` + branch + 下潜 body ✓。
当前状态 ✓：已回退到 `a6297b19` ✓、重建指纹 `9a2c5ca7…`（与回退前一致 ✓）、全量复验 **450/450** ✓。

## 17. `try` 切片已落地（2026-09-16 夜）——上述正确手法，全绿

**实现（全部在 `z_lower.zig`）**：
1. `FlatTryLowered{flag, payload}` + `FlatPlan.try_lowered` ✓（plan 里记下每处 try 的两个替身 ✓）。
2. `flatCfgLowerTries` ✓：遍历 survey 各 body 的成员找 try 族 ✓（**先收集再合成** ✗ —— 借用切片期间不能 append ✓），
   对每条合成 `is_non_err(operand)` ✓ 与 `unwrap_errunion_payload[_ptr]{ty = 该 try 的结果类型}` ✓，
   再用 `RefWalker` 把**全部使用者**改指到 payload ✓（`ZSnapshot` 快照 tags+data+extra ✓ ⇒ 回滚安全 ✓）。
   在 `order_walk.walk(0)` **之前**调用 ✓。
3. `FlatOrderWalk.walk` 的 try case ✓：`record(flag)`、`record(payload)` ✓、**不记 try 本体** ✗、下潜错误 body ✓。
4. `emitBody` 的 try case ✓：`appendWithReads(flag/payload)` ✓ → `def_store(payload)` ✓ →
   `z_condbr(flag, cont, body_label)` ✓ → 下潜 body ✓ → `join` + `cont` ✓；新增 `FlatCfgEmitter.appendWithReads` ✓。

**四个关键点（均已实测 ✓）**：
* try 指令**原样不动** ✓ ⇒ `surveyBodyMembers` 照旧能读 `pl_op.payload` ✓（正是上次崩溃的根因 ✓）。
* 结果类型只能用 `view.typeOfIndex(inst, ip)` ✓ —— `pl_op` **没有 ty 字段** ✗（sema 是 `{operand, payload}` ✓）。
* 合成指令**必须被 walk 记录** ✓（拿到 `seg_of` 条目 ✓），否则跨挂起读不会被替换 ✓ ——
  机制（`flatCfgPlaceReads` 与 spill 重写 ✓）都按 `seg_of` 过滤 ✗。
* 合成指令**不是 body member** ✗ ⇒ 它们的读不能用 `emitBody` 的成员钩子 ✗，得用 `appendWithReads` 手动带出 ✓。

**两个已修的失误**：
* 分支方向 ✓：`is_non_err` 为真 = **非错** ⇒ 应走**续路** ✓；第一版写成“真 → 错误路” ✗，
  测出 5 例 runfail ✓（`plant-try-min`/`err-chain-try-3depth` 等取到错路 ✓），改成 `z_condbr(flag, cont, body)` ✓ 即绿 ✓。
* 零位 payload 的保守门（已删 ✗）：我一度加“payload 无运行时位就 decline” ✗（7 例落此 ✓），
  实测后端 `codegen/llvm.zig:airErrUnionPayload:8076` **本就与 `lowerTry` 同款处理** ✓ ⇒ 去掉该门 ✓，7 例转绿 ✓。

**水线（全实测 ✓）**：tests **450/450** ✓；**ReleaseFast 451/451** ✓（里程碑实测，含新毕业例 ✓）；emits **759 → 778** ✓；`order-walk` **20 → 1** ✓；
rollbacks **5 不变** ✓；matrix **156/156** ✓；reject **37/37** + `gaps=0` + `audit 0 findings` ✓；
probe 0 ✓；bug **6 → 5** ✓（`arraylist-local-cross` **毕业到 `tests/`** ✓ —— try 切片把它修好了 ✓，
其实值断言 42 现在真的跑过了 ✓）。

**教训（新增 ✓）**：容器“原样保留 + 另发替身 + 改指使用者”可行且安全 ✓，
而“就地改 Data 变体”会撞上按槽硬编码的读取者 ✗ —— 且这类读取者不止一个 ✗。

## 18. 剩下的 `order-walk`（1 例）= `.dbg_inline_block`：语义对了，调试信息坏了 ✗

**定位 ✓**：全量同轮日志里 `step=order-walk` 只剩 `tests/call-mod-cross.zig` 的 leaf（`bodies=2` ✓，
其 `@call(.always_inline, pl, .{6})` ✓）。survey 把它表为 `inline_body` 槽 ✓，而 `FlatOrderWalk.walk` 与 `emitBody`
**都没有 `.dbg_inline_block` 的 case** ✗ ⇒ 落到 `flatCfgContainerTag` 兜底 decline ✓。

**尝试（已回退 ✗）**：按 `.block` 同形处理 ✓ —— walk `record` + 下潜 `inline_body` ✓；emitter 发 body + `after_label` join ✓；
并把 `.dbg_inline_block` 加入 `value_blocks` ✓（`isValueCarrier` 是类型判定的 ✓，`br` 出走即写它的帧槽 ✓）。

**结果 ✗**：`order-walk` **1→0** ✓、emits **778→782** ✓、rollbacks 5 不变 ✓，**但 1 例 REJECT** ✗：
`call-mod-cross` 的 LLVM 模块被拒 ✓ —— `conflicting debug info for argument` ✓：
`#dbg_declare(ptr %4, !48924, …)` 与另一个 `DILocalVariable(arg: 1, scope: …)` 冲突 ✓
（`!48924 = DILocalVariable(name: "x", arg: 1, …)` = 内联函数 `pl(x: u32)` 的形参 ✓）⇒
`warning: ignoring invalid debug info in BitcodeBuffer` → 目标文件未生成 ✗ → `Failed to parse bitcode` ✗。
**根因（定位到入口，未细究到底 ✓）**：后端的**内联作用域与形参编号是在 `airDbgInlineBlock` 里设的** ✓
（`codegen/llvm.zig:7351` → `lowerBlock(inst, func, body)` → `genBodyDebugScope(maybe_inline_func, …)` ✓，
并 `arg_inline_index = 0` ✓），**而 flat 自己把 body 铺下来了 ✗、从未进那个入口** ✗ ⇒
内联函数的形参调试变量被按外层作用域编号 ✓ → 冲突 ✓。
（附带观察 ✓：flat 本来就跳过 `.dbg_var_val/.dbg_var_ptr` 与 `.arg` ✓，且 rollbacks 未增 ✓ ⇒
内联 body 的**值流是好的 ✓**，坏的只是调试信息 ✓。）

**下次入口建议 ✓**：先用 `-femit-llvm-ir` / `--verbose-air` 把该函数的发射结果抄下来 ✓，
确认重复的 `arg: 1` 变量到底由谁产生 ✓（本轮未能确定 ✗ —— flat 既然跳过 dbg 指令 ✓，就很可能是
内联 body 的调试作用域/参数记录需要与 block 指令配对 ✓）；再决定是“发射 block 指令本身、不自己铺 body”（
—— 但若内联体含 station ✗ 这条又会变成 `try` 那种“原样保留”陷阱 ✗）还是“为内联 body 抑制调试产物 ✓”。
**当前状态 ✓**：已完全回退 ✓（`git checkout --` ✓），重建指纹 `facad3a8…` ✓ 与提交态逐字节一致 ✓，
tests **451/451** ✓（无需重跑 ✓，指纹即身份 ✓）。

## 19. `emit-verify` 五例的精确定位（2026-09-16 夜）

同轮 census 把 5 例 rollback 逐个指名 ✓（水线未变 ✓ —— 它们是回滚 ✓ 不是失败 ✓）：

| 测试 | 操作数 | 使用者 |
|---|---|---|
| `bnd-addr-local` | `ref=5 tag=alloc` ✗ | `store` ✓ |
| `net-epoll-fanout` | `ref=11 tag=z_call` ✗ | `call` ✓ |
| `params-side-effect` | `ref=17 tag=z_call` ✗ | `mul_safe` ✓ |
| `task-pointer` | `ref=6 tag=z_call` ✗ | `aggregate_init` ✓ |
| `zcall-chain-result` | `ref=6 tag=z_call` ✗ | `cmp_neq` ✓ |

**重要修正 ✓**：那 4 例的操作数不是“内层 `.call`” ✗，而是 **`z_call` 标记本身** ✓
——`emit-verify-operand` 打印的是**操作数的 tag** ✓。也就是说：**同一段（segment）里的使用者**直接读了站点结果 ✗，
而它没被重写成读 `station_slot` ✗。计划里的交付规则是：**只有一个使用者且它是交付形状** ⇒ 子任务直写该位置 ✓；
否则结果落 **caller 侧帧槽**、每个使用者就地读回 ✓（见 `flatCfgEmitPlan` 里的 `marker_target`/`station_slot_req` ✓）。
这 4 例说明第二条路的读重写没覆盖到它们 ✓（且它们与服务之间的段距为 0 ✓ ⇒ spill 分析也不会插手 ✗）。
**下一次入口 ✓**：在 `flatCfgEmitPlan` 的 station `flatCfgPlaceReads` 调用处看这几个形状为何未被列入 ✓
（重点：使用者计数/形状判定是否把它们归到了“直写”路而实际不是 ✓；以及 `site_of.contains(user)` 守卫是否把它们挡在外面 ✗）。

**旁证 ✓**：每个案例后面的 `emit-verify-place def_pos=… def_block=4294967295` ✓ 就是已记录的诊断假阳性 ✓
（`def_block=4294967295` = “未找到” ✓，真正的隐形操作数已在上一行被 `operand` 诊断指名 ✓）。

**另一项独立缺口 ✓**：`bnd-addr-local` 的 `alloc` → `store` ✓ —— `alloc` 被 flat 从体里丢掉 ✓
（体里 `.alloc, .ret_ptr => {}` ✓），prologue 的 alloc 重写（`for (0..inst_count)` 全量遍历 + `RefWalker` 替换 ✓）
本应改掉该 store 的 ptr ✗ ⇒ 待查为何该 store 漏网 ✓（可能它在重写之后才被创建 ✓，
即它是某机制（spill/station 交付）**新造**的 store ✓ —— 那些新造体要用已重写的 slot_ptr ✓）。

**四例 z_call 已修 ✓（同一夜）**：修法 = 新增 `flatCfgCountReads` ✓ —— 对 AIR **全量指令**用 `flatCfgWalkUser` 统计 `def` 的读 ✓
（跳过 `.dbg_var_val/.dbg_var_ptr` ✓，因为体行走会丢弃它们 ✗），并把直写路条件从 `uses == 1` 收紧为
**`uses == 1 and all_reads == 1`** ✓（`uses` 仍是“交付形状”计数 ✓）。多算只会把直写降级为帧槽路 ✓（同样正确 ✓），
不会漏改 ✓，所以保守方向是安全的 ✓。
**实测 ✓**：tests **451/451** ✓；emits **778 → 785** ✓；**rollbacks 5 → 1** ✓（四例 z_call 全中 ✓）；
matrix **156/156** ✓；reject **37/37** + `gaps=0` + `audit 0 findings` ✓；bug 5 不变 ✓；probe 0 ✓。
剩余 `emit-verify` 只剩 `bnd-addr-local` 的 `alloc`→`store` 那一例 ✓。

## 20. 夜间：剩下四次 decline 的点名 + `bnd-addr-local` 的两次失败实验

### 20.1 census 点名（同轮日志 ✓）

| decline | 测试 | 锚点 |
|---|---|---|
| `order-walk` | `call-mod-cross` | `.dbg_inline_block` ✓（§18 ✓） |
| `body-walk-switch-range` | `control-if-else-chain` | `case=0 ranges=1` ✓（真特性缺口：范围 case ✗） |
| `body-walk-no-join` ×2 | `bnd-nested-def-use`、`bnd-event-loop` | 均 `body=0` ✓ = **主函数体落到无终结符** ✗（`join == null` ✓） |
| `emit-verify-*` | `bnd-addr-local` | `alloc` → `store` ✓ |

**注意 ✓**：`step=body-walk`（外层 ✓）是**重复行** ✗ —— `no-join`/`switch-range` 拒绝后外层又记一条 ✓，
所以“`body-walk` 3”不过就是那 3 例 ✓，不是第三种病 ✓。

### 20.2 `step=body-walk-no-join body=0` 的含义 ✓

`emitBody` 的尾巴是 `const target = join orelse { decline }` ✓ —— 一个**没有终结符的自然落下** ✗。
主函数体（`emitBody(0, null)` ✓）的 `join` 为 `null` ✓，而其“落下”就是**紧随其后的双尾**（`z_label` + `ret done` ✓）✓
—— 也就是说这两例只要**不补 `z_br`、直接返回 true** 就对了 ✓（待验证：`assertLowered` 的顺序规则 ✓、
`flatCfgBlockTargets` 已把 `ret/unreach/trap` 当终结符 ✓）。这是一个**低风险、只影响覆盖率**的小切片 ✓。

### 20.3 失败实验 A ✗：发射前再幂等跑一遍重定向

**想法 ✓**：把 alloc/ret_ptr 重写抽成 `flatCfgRedirectDefs` ✓，材料建完后、发射前**再跑一遍全量** ✓。
**结果 ✗**：**138 例崩溃** ✗（pass 451→313 ✗，emits 785→467 ✗）。
**根因推测 ✓**：那一时刻 AIR **已经**被 plan 消费过 ✓（`order_walk.seg_of`/`site_of`/`spill.slot_of`/
`use_loads`/`def_store` 都记了**旧**索引与旧操作数形状 ✗），事后改 AIR 会让它们与体不一致 ✗。
**新律 ✓**：**AIR 变更必须发生在所有 plan 构建之前** ✓（与“合成指令必须被 `FlatOrderWalk` 记录”同族 ✓）。

### 20.4 失败实验 B ✗：alloc/ret_ptr 改为“整段 AIR”收集

**想法 ✓**：诊断显示该 alloc **不在** `alloc_insts` 里 ✗（没有任何 `alloc-unreplaced` / `alloc-rewrite` 输出 ✓），
所以把收集面从“survey 成员”扩到“整段 AIR” ✓。
**结果 ✗**：**33 例崩溃** ✗（emits 785→747 ✗），**而 `bnd-addr-local` 的回滚一点没变** ✗ ——
说明：① 多收的那些 alloc 里有些**不该由 flat 认领** ✗（会让本应走旧路的函数进入发射器 ✓）；
② 更关键：**即使把每个 alloc 都收进来，那个 store 仍然悬空** ✗ ⇒ 它不是“漏收”问题 ✓，
下一步应换问法 ✓：直接记录**发射体里那个 store 的 AIR 来源** ✓（是原 AIR 指令 ✓，还是某机制合成的 ✓ —— 合成件不在 AIR 里 ✓），
这能一刀分清“重定向漏了它”还是“它本来就是合成件、只是带了个旧操作数” ✓。

### 20.5 状态 ✓

两个实验均已回退 ✓，重建指纹 **`bcc2e73c…`** ✓ = 提交态 `bbead630` 逐字节一致 ✓ ⇒
tests **451/451** Debug ✓ + **451/451 ReleaseFast** ✓、matrix 156/156 ✓、reject 37/37 + `gaps=0` + `audit 0` ✓、bug 5 ✓、probe 0 ✓。
emits **785** ✓，rollbacks **1** ✓。

## 21. 落地 ✓ `body-walk-no-join body=0` → 0（主函数体的自然落下）

**改动一行级 ✓**：`emitBody` 尾巴从
`const target = join orelse { decline }` ✓ 改为 **`const target = join orelse return true`** ✓ ——
子体必须回到它的 join ✓，主函数体没有 join ✓，其“落下”本来就是**紧随其后的双尾**
（`emitBody(0, null)` 返回后立刻 `appendSlice(z_label + ret done + …)` ✓）✓ ⇒ 无需补 `z_br` ✓。
**实测 ✓**：tests **451/451** ✓（rc=0 ✓）；emits **785 → 787** ✓；`body-walk-no-join` **2 → 0** ✓；
rollbacks 仍 **1** ✓；matrix 156/156 ✓；reject 37/37 + `gaps=0` + `audit 0` ✓；bug 5 ✓；probe 0 ✓。
剩余 decline ✓：`order-walk` 1（`call-mod-cross` ✓ 内联块 ✓）、`body-walk-switch-range` 1（`control-if-else-chain` ✓ 范围 case ✗）、
`emit-verify` → `bnd-addr-local` ✓（`alloc` → `store` ✗）。

## 22. 剩下两个 decline 的入口（下次直接从这里开始）

### 22.1 `bnd-addr-local` 的 `alloc` → `store`（真实悬空 ✓，最后一例 verifier 回滚 ✓）

**已确定的事实 ✓**：
1. declining 的函数是 **`leaf(p: *u32)`** ✓（非 `comp` ✓；`flat cfg emit func=23066 bodies=1 sites=1` ✓）。
2. `emit-verify-operand` 的 `user_pos` 是**发射体里的位置** ✓，而 `candidate_usize = 5` 是**真 AIR 下标** ✓
   （verifier 直接扫 `0..sema.air_instructions.len` ✓）⇒ 那个 store **就是一条 AIR 指令** ✓，不是合成件 ✓，
   而它引用的 `%5` 的 `tagOf` 就是 `.alloc` ✓。
3. 在**原位置**的重写循环上挂的 `flat cfg note=alloc-unreplaced`（临时诊断 ✓，已清除 ✓）
   **一次都没触发** ✗ ⇒ 对 `leaf` 而言，**那个 alloc 根本不在 `alloc_insts` 里** ✗（循环没跑到它 ✓）。
4. 把它改成“整段 AIR 收集”后 ✓，重定向确实跑到了它 ✓ —— **但回滚依旧** ✗ ⇒
   重写后该 store 仍指 alloc ✗ ⇒ 极可能是 `RefWalker.visit` 对某个 tag **不查那个操作数** ✗
   （`.ok = true` 只说明 tag 认得出 ✓，不说明它看了全部操作数 ✗ ✓）。

**下一次运行该带的三条诊断 ✓**（一条构建一次 ✓，比再猜一轮便宜得多 ✓）：
- 保留 `alloc-unreplaced` 注记 ✓ 并在“整段收集”下重跑 ✓ —— 若触发 ✓ 就把那个 store 的 **tag 与两个操作数** 一起打出来 ✓；
- 同时在“整段收集”的崩溃上取**第一条**崩溃日志 ✓（33 例 ✗）—— 它们应当都是“本不该由 flat 认领的 alloc” ✓，
  这决定了收集面该用什么谓词 ✓（例如“只收被成员引用的 alloc” ✓）；
- 若确为 walker 漏查 ✓，修它是**补漏**（加一个操作数 ✓）而非**放宽视野**（改 visit 的接受面 ✓）——见 §14 的教训 ✓。

### 22.2 `control-if-else-chain` 的 `body-walk-switch-range`（真特性缺口 ✓）

`unwrapSwitch(inst)` 的每个 case 的 `.ranges` 非空时目前直接拒绝 ✓ ✗。要做就得**合成比较** ✓：
对整型操作数 `x` 与区间 `[lo, hi]` ✓ 造 `x >= lo` ✓、`x <= hi` ✓、`bool_and` ✓，再把该 case 当成普通 case 分支 ✓；
区间端点来自 `air_extra`（需 `internedToRef` ✓），且必须像现有代码一样**先把 borrow 的切片拷进本地列表** ✓
（`case_items`/`case_body_ids` ✓）再 append ✓ —— 否则 `appendInstIndex` 会让 borrow 失效 ✗。

## 23. `bnd-addr-local` 的 `alloc` → `store` **已修 ✓**（verifier 回滚清零 ✓）

**定位链条 ✓**（两条新诊断都是永久保留的 ✓，它们正是破案的关键 ✓）：
1. `flat cfg verify-store air=31` + 新的 `flat cfg plan func=… air_len=18` ✓ ⇒
   那个 store **是合成件** ✗（31 ≥ 18 ✓），而 `alloc` 在 5 ✓（源指令 ✓）。
2. 新注记 `flatCfgNoteAllocStore`（四个候选合成点：`block-value`/`ret-deliver`/`station-param`/`spill-def` ✓）
   给出 **`site=station-param idx=5`** ✓ ⇒ 是**站点参数**在把**本地的地址**当参数传下去 ✗。

**根因 ✓**：`site_of` 的 `site.args` 是**另一份副本** ✓，重定向只改了 AIR 指令 ✓，没改它 ✗
—— 与 `station-arg` 那次同构 ✓（“计划的副本必须一起改” ✓，见 §14 ✓）。
旁证 ✓：同一个 `flatCfgEmitPlan` 里，**参数**（`.arg`）的重写早就已经同时补丁 `site.args` 了 ✓
（`arg_slot.* = param.load.toRef()` ✓）—— 这次只是把同一条纪律补给 alloc/ret_ptr ✓。

**修法 ✓**：在 alloc 重写循环与 ret_ptr 重写循环里 ✓，各加一段 `site.args` 补丁 ✓（同一形状 ✓）。
**实测 ✓**：tests **451/451** ✓（rc=0 ✓）；emits **787 → 788** ✓；**rollbacks 1 → 0** ✓（清零 ✓）；
`store-of-alloc` **0** ✓（不再有任何合成件拿 alloc 当地址 ✓）；
matrix **156/156** ✓；reject **37/37** + `gaps=0` + `audit 0 findings` ✓；bug 5 ✓；probe 0 ✓。
剩余 decline 仅 **2** ✓：`order-walk`（`call-mod-cross` 内联块 ✓）、`body-walk-switch-range`（`control-if-else-chain` ✓）。
**ReleaseFast 里程碑 ✓**：`ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` → **451/451** ✓（rc=0 ✓）。

## 24. 范围 switch 已落地 ✓（最后一个**特性** decline ✓）`ca218b4d`

---

## 25. dated 更新：**L2d 退役旧路径已落地 ✓**（2026-09-16 夜，`/home/zfl9/zig-co`）

> 本片由**家里机器**完成 ✓（先 `git fetch` 同步 `1cef5c03` ✓，本地重建后基线 **451/451** ✓ 与远端一致 ✓）。
> 入口 = 晚间交接 §5.1 ✓。

### 25.1 前置测量（先证“旧路已死” ✓ 再动手 ✓）

同轮日志普查（`ZIG_CO_ZFLAGS="--debug-log z_lower"` ✓）：`tests/` **emits 790 / dangling 0 / declines 0 / 兜底 0 次** ✓，
与远端晚间数字**逐项一致** ✓；bug 池（5 例）里只有 **1 例** decline ✓ = `vector-shuffle-splat`（item 23 ✓ 已知 ✗），
且它**不经过旧 comp 路** ✓（无 `comp plant func=` ✓）⇒ 旧路在全部可测形状上确为**死代码** ✓。

### 25.2 落地内容（四个提交尺度合一 ✓）

1. **删门** ✓：`enable_flat_cfg_spike` 常量 + 两处判门（`zLowerFnBody` 的 leaf 路由 ✓、`lowerCompPlant` 开头 ✓）。
2. **删旧 leaf 路** ✓：`lowerLeaf` 全函数（含 Part 8 分区头 ✓）**−1338 行** ✓。
3. **删旧 comp 路** ✓：`lowerCompPlant` 截为 flat-only ✓ → 再把 `lowerCompPlant`/`lowerCompositor` 一并删除 ✓，
   与他俩合并为 `flatCfgLowerBody` ✓（快照 + `flatCfgEmitPlan` + 失败即 `restore` + `dropFrameKeys` + `false` ✓）。
4. **删纯重复探针** ✓：`flatCfgSpikePlanProbe` ✗ —— 它重建一遍计划 + 跑一遍审计只为打日志 ✓，
   而 `flatCfgPlanAudit` **已在 `flatCfgEmitPlan` 内强制执行** ✓（`:13679` ✓）⇒ 对每个 comp 函数**省掉一次计划构建** ✓。
5. **死码不动点普查** ✓：以“名字在 `src/**.zig`（去注释 ✓）中仅出现 1 次 = 只有定义 ✓”为判据 ✓，
   迭代到不动点 ⇒ 新死 **79 个顶层声明** ✓（基线对照 = **0** ✓ ⇒ 全部由本次退役产生 ✓）：
   `PlantCtx`/`PlantSurveyOutcome`/`ZYieldMat`/`retDispatchOf`/`segOf`/`segFlowHolds`/`guardOf`/`traceRestoreOf`/
   `lowerCompLoop`/`lowerCompSwitch`/`plantPrepare`/`plantFrontAssemble`/`plantFlatSegments`/`plantElseTail`/
   `plantEmitResumeHead` 等 ✓。

### 25.3 度量与验收（全绿 ✓）

| 项 | 值 |
|---|---|
| `z_lower.zig` | **15784 → 5780 行** ✓（`1 file changed, 528 insertions(+), 10532 deletions(-)` ✓） |
| 二进制 | **76,817,400 → 74,937,056 B** ✓（−1.9 MB ✓） |
| `tests/` Debug | **451/451** ✓ |
| `tests/` ReleaseFast（里程碑 ✓ `-OReleaseFast` ✓） | **451/451** ✓ |
| 同轮 census（ReleaseFast ✓） | `emits 790` ✓ / `dangling 0` ✓ / `declines 0` ✓ —— 与退役前**逐项一致** ✓ |
| shape matrix | **156/156** ✓ |
| `tests-reject/` | **37/37** ✓ + annotation OK ✓ + `guards=30 covered=25 gaps=0` ✓ + `audit 0 findings (55 impure scopes)` ✓ |
| `tests-bug/` | **1 pass / 3 reject / 1 runfail** ✓（与退役前逐格一致 ✓） |
| `tests-probe/` | 空 ✓ |

（`impure scopes` 由 79 降到 55 ✓ = 被删旧路里的作用域 ✓；guard 覆盖**没有**出现 `gaps` ✓ ⇒ 守卫不住在旧路里 ✓。）

### 25.4 方法论沉淀（下次直接用 ✓）

1. **编译期是死码删除的完备检查** ✓：本 pass 的每个声明都在 `src/` 内（静态）被引用 ⇒ 名字一消失就是编译错 ✓；
   Zig 无名字反射 ✓ ⇒ 漏删/错删必被发现 ✓。所以“删除”比“改写”安全得多 ✓。
2. **但“名字计数不动点”仍会漏检使用者** ✗：本轮 `ZLoopSite` 被误删 ✓（它仍有存活使用者 `PlantSurvey` ✓）
   ⇒ 修法是**拿编译错误回补** ✓（从基线 `git show <rev>:<file>` 取回声明 ✓ 插到第一个仍存活的使用者之前 ✓），
   不要试图手动补丁 ✗。
3. **删除脚本的两个坑** ✗：`const X = struct {...};` 的结尾是 `};` 而不是 `}` ✓；单行声明（`const k = 1;` ✓）
   没有 `}` ✓ ⇒ 必须分情况定界 ✓，否则会一口气吞掉后面的代码 ✗。另：删声明时要连带**它的 doc 注释** ✓ 与
   尾随空行 ✓，否则留下“未附着文档注释”编译错 ✗；并额外清理**孤立分区头**（`// ==== Part N` ✓）。
4. **落地顺序** ✓：`census（先证死） → 删 → ast-check → build → 关键词冒烟 → 全量 → matrix/reject/bug/probe` ✓；
   每步只认脚本自身摘要 ✓（`BUILD OK` / `==== <suite> summary ====` ✓）。

### 25.5 本片之后的状态与下一步

* flat 发射器是**唯一**的下降道路 ✓；`FrameLayout` 只剩一个构造点 ✓（**S0′ 顺带达成 ✓** ✓）。
* 新增/变动锚点 ✓：`flatCfgLowerBody`（新 ✓，两路唯一入口 ✓）、`zLowerFnBody`（leaf/comp 路由均直调它 ✓）。
* 下一步（接晚间交接 §5.2 与早间 §6 ✓，**优先度已重排** ✓）：
  1. **`vector-shuffle-splat`（item 23 ✓，仅存 decline ✓）** —— walker 与下行同批落地 ✓；
  2. **item 18（命名空间 drain 扫描崩溃 ✓）** —— 现场在 `origin/wip-drain-*` ⚠️ **勿 rebase** ✓；
  3. **失败实验台账里的旧结论需重估 ✓**：`try` 就地改 Data 变体那条 ✗ 是针对**旧 survey**（`surveyBodyMembers` ✓）
     的 ✓，该函数已随退役删除 ✓ ⇒ 若今后还要动 try 形状 ✓，结论要重验 ✓；
  4. 旧文档里对 `plantDoneSegmentGuard`（已删 ✗）的引用 = 历史 ✓，现等价物 = `emitCancelGuard` ✓。

---

## 26. dated 更新：**item 23 已关闭 ✅（向量槽对齐）**（2026-09-16 夜，`/home/zfl9/zig-co`）

> 结论：`tests-bug/vector-shuffle-splat.zig` **PASS（49 ✓）** ✓ 并已**转正入 `tests/`** ✓。
> 真因不是向量语义 ✗，而是**帧槽指针声明的对齐超出了运行期保证** ✗。

### 26.1 真因 ✓

* 帧是 `spawn_alloc`（= `a.alloc(u8, n)` ✓）给的 `[]u8` ✓ ⇒ **只有 1 字节对齐契约** ✓；
  而帧槽指针沿用了 pointee 的自然对齐（向量 = 16 ✓）✗ ⇒ LLVM 发对齐指令 ✓ ⇒
  缓冲区未落在 16 边界时 **General protection exception（“no address available”= 典型 misalign ✓）** ✗。
* **关键漏点 = `alloc` 重写处的槽指针** ✓（`:5560` ✓）：它直接把 `alloc` 自己的 `*T` 当槽指针类型 ✓（对齐 = 16 ✗）⇒
  向量 `load` 走对齐指令 ✗。AIR 里指针类型**只挂在 ref 上** ✓、使用处无类型约束 ✓ ⇒ 改成 `*align(1) T` 安全 ✓。
* 定位路径 ✓：先试“帧槽指针 align(1)”（未含 `alloc` 重写 ✗）⇒ **崩溃不变** ✗；
  再用**对照探针**（同形无 `@shuffle` ✓）证“向量槽跨挂起本身是好的” ✓ ⇒ 把嫌疑收窄到
  **槽指针的对齐声明** ✓ ⇒ 补上 `alloc` 重写处后 **PASS** ✓。
* 同时修正旧注释的错误归因 ✓：崩溃在 **`@shuffle` 首次执行时** ✓，与挂起无关 ✗。

### 26.2 落地内容 ✓

* `RefWalker` 新增 `shuffle_one` / `shuffle_two` 两臂 ✓（掩码 = `vectorLen` 个 u32 ✓，其后接 1 / 2 个 operand ref ✓；
  掩码项不是 Ref ✓，故意不碰 ✓）。
* 新增 `frameSlotPtrType(pt, pointee)` ✓（`InternPool.Alignment.fromByteUnits(1)` ✓；**不能**用
  `std.builtin.Alignment` ✗ —— bootstrap 阶段的 builtin 没有它 ✗），接到**全部帧派生槽指针** ✓：
  `blockPtr` ✓ / station 槽 ✓ / yield 槽 ✓ / 帧基指针 ✓ / `alloc` 重写槽 ✓ / spill 槽 ✓ / 参数槽（`appendParamLoad` ✓）。
* 用例转正 ✓：`git mv tests-bug/vector-shuffle-splat.zig tests/vector-shuffle-splat.zig` ✓；
  `tests-bug/README.md` 补一段 dated 记录 ✓、症状行更新 ✓。

### 26.3 验收 ✓（全套网）

`tests/` **452/452** ✓（+1 转正 ✓）；矩阵 **156/156** ✓；reject **37/37** ✓ + annotation OK ✓ +
`guards=30 covered=25 gaps=0` ✓ + `audit 0 findings (55 impure scopes)` ✓；`tests-bug/` **4**（1 pass / 2 reject / 1 runfail ✓）；
`tests-probe/` 空 ✓。**flat decline 普查从“只剩 1 例”变为 0** ✓（唯一残留已关闭 ✓）。

### 26.4 遗留与教训 ✓

1. **教训（写进下次 ✓）**：AIR 的“指针类型只在 ref 上”意味着**重写时可自由降对齐** ✓；
   而“帧派生指针”的对齐必须跟**运行期分配**一致 ✓ —— 任何从帧得来的指针都不应声称超过 1 ✓。
2. **可跟进 ✓**：更根本的修法是让运行期按帧类型对齐分配帧 ✓（现在 `spawn_alloc` 只拿到尺寸 ✓，
   对齐是 comptime 参数 ✗ ⇒ 需 Sema/pass 传递或改成单态化 helper ✓）；本轮先用 1 字节声明 ✓（正确 ✓，x86 无实际代价 ✓）。
3. **流程提醒（自我记录 ✗）**：本轮又两次把不同类任务串在一条 bash ✓（ast-check+build ✓、bug+probe ✓）——
   违反“一次 bash 一类事” ✗，后续严格分开 ✓。

## 27. dated 更新：**帧槽对齐类：补完 + 编译期 tripwire ✅**（2026-09-16 深夜，`/home/zfl9/zig-co`）

> 顺着 §26 的同一类缺陷再做一遍**全类清查** ✓，把“靠人记得加对齐”换成“**verifier 强制**” ✓。
> 水线：tests **453/453** ✓（+1 新钉子 ✓）、矩阵 156 ✓、reject 37 ✓ + `gaps=0` ✓ + audit 0 ✓、bug 池 4 ✓（同前 ✓）。

### 27.1 新发现并修掉的过对齐点 ✗（全部属于“帧/子帧是字节对齐” ✓）

| 位置 | 过去声称 | 为何是真洞 ✗ |
| --- | --- | --- |
| `emitResultPointer` ✓ | `*R` 自然对齐 ✗ | callee 写结果的指针指向 **caller 的帧槽** ✓ ⇒ 向量结果会发对齐存储 ✗ |
| `base_refs.u32_ptr_ref` ✓（`:391`）与一个局部同名 ✓（`:3235`） | `*u32` 对齐 4 ✗ | 二者**只**用于帧 pc 字段指针 ✓ ⇒ 一律降为 **1** ✓ |
| 子帧基指针 ✓（`child_mut_ty_ref` / `child_mut_site_ref`） | `*ChildFrame` 自然对齐 ✗ | 子帧同样来自 `spawn_alloc` 的字节切片 ✓ |
| 子帧**参数槽**指针 ✓（setup / resume 两处） | `*ParamT` 自然对齐 ✗ | 写入子帧参数槽 ✓ |

### 27.2 新 tripwire ✓（verifier 的第三条不变量）

`flatCfgVerifyBody` 在“落一次” ✓ 与“支配” ✓ 之后新增：**凡本体**解引用**的槽指针 ⟹ 其类型必须恰好等于 `unalignedPtrType(pointee)`** ✓
（覆盖：以主帧基为 base 的 `struct_field_ptr` ✓ + 结果指针那个 cast ✓）。违例 ⇒ 新 decline step `emit-verify-slot-align` ✓（响亮弃权 ✓）。
实现要点（下次别踩 ✓）：
* `struct_field_ptr` 的基址**不在** `bin_op` 里 ✗，在 extra 的 `Air.StructField.struct_operand` ✓（写错会**真崩编译器** ✗ —— 本轮实测 rc=134 ✓）；
* AIR 取类型用 `view.typeOfIndex(inst, &zcu.intern_pool)` ✓（`sema.air` 不存在 ✗，且 `typeOfIndex` 需要第二个参数 ✗）；
* `unalignedPtrType` 与 `singleMutPtrType` 除 alignment 外 flags 全同 ✓ ⇒ 用**类型相等**判定 ✓ 干净 ✓。
**它当场抓到子帧那批漏点** ✓（`step=emit-verify-slot-align tag=struct_field_ptr` ✓）—— 这就是 tripwire 的价值 ✓。

### 27.3 新钉子 ✓ `tests/vector-result-cross.zig`

向量**结果**跨站（callee 写 → caller 帧槽 ✓）⇒ 转正为正式用例 ✓。（先写成 `tests/` 再跑单例 ✓：`./work/run-tests.sh <kw>` ✓ 支持关键字过滤 ✓。）

### 27.4 根部修法 ✗：**必须用户拍板** ✓（新论据 ✓）

现在一片的 `align(1)` 声明**正确** ✓，但保守 ✓；根部的“诚实”修法是**让运行期按帧类型对齐分配帧** ✓。
* 为什么不能自主做 ✗：`spawn_alloc(a, n)` 是**用户可见 hook** ✓（`lib/std/ztask.zig:19` ✓），尺寸由 pass 回填 ✓、对齐却是 comptime 参数 ✗ ⇒ 要么改 hook 签名 ✓（= spec 级 ✗），要么 pass 改用 `alignedAlloc` ✓（= 废弃该 hook ✗）⇒ 二者都需拍板 ✓。
* **新论据（重要 ✓）**：`align(1)` 的槽指针会让**原子操作**的指针对齐语义变弱 ✗（x86 无所谓 ✓；ARM/RISC-V 上 `ldxr/stxr` 需自然对齐 ✗ ⇒ Port-friendly 目标受损 ✗）。
* 若采纳：帧分配按 `@alignOf(FrameTuple)` ✓ ⇒ 槽指针可恢复自然对齐 ✓ ⇒ 本轮 tripwire 与 `unalignedPtrType` 一并删除 ✓。

### 27.5 另两个待拍板项 ✓（本轮已量清 ✓）

* **投递机制唯一化** ✗：删掉单一消费者直投快路 ✓（`MarkerTarget`/`flatCfgStoreDeliveryOk`/`flatCfgDirectDeliveryOk`/`dropped_store` ✓，约百行 ✓）⇒ 机制唯一 ✓，但**每个站结果都要占帧槽** ✗（帧变大 ✓/变慢 ✓）⇒ 属方案选择 ✓，未自主落地 ✓。


**形状 ✓**：每个 case 的区间是 `ranges: []const [2]Inst.Ref` ✓（`Air.zig` 的 `CaseIterator.next` ✓）——
端点是**现成的 ref** ✓（不必 `internedToRef` ✓），且 Zig 要求区间端点为 comptime-known ✓ ⇒
它们总是不需重定向/不需 spill 的常量 ✓。

**实现 ✓**：
- 新增 writer 辅助 `appendCmpGte` / `appendCmpLte` / `appendBoolAnd` ✓（与既有 `appendCmpEq` 同形 ✓）。
- 收集阶段同时拷下 `case_range_counts` + 一个扁平的 `case_ranges` ✓（延续“先把 borrow 的切片拷走 ✓”的纪律 ✓）。
- 发射阶段 ✓：区间 `[lo,hi]` → `x >= lo` ✓、`x <= hi` ✓、`bool_and` ✓ 三件套 ✓，
  再用 `z_condbr(both, case_label, miss)` ✓ + `emitLabel(miss)` ✓ —— 与单项 case **完全同形的链** ✓，
  只是把等式换成合取 ✓；按**源码顺序**发射 ✓ ⇒ first-match-wins 保住 ✓。

**实测 ✓**：单测 ✓（值断言真过 ✓）；全量 tests **451/451** ✓（rc=0 ✓）；emits **788 → 789** ✓；
rollbacks **0** ✓；matrix **156/156** ✓；reject **37/37** + `gaps=0` + `audit 0 findings`（impure scopes 76 → **79** ✓ ⇒
flat 覆盖又扩了 ✓）；bug 5 ✓；probe 0 ✓。**ReleaseFast 451/451** ✓。

**剩余 decline 只剩 1 个 ✓**：`call-mod-cross` 的 `.dbg_inline_block` ✓（§18 ✓）——
语义上已验过 ✓（值流是好的 ✓，emits 会 +4 ✓），只有**内联作用域/形参编号**需要进 `airDbgInlineBlock` 的入口 ✓。

**本切片后的剩余 decline（同轮 census ✓，供下一片取用 ✓）**：`order-walk` **1** ✓、
`emit-verify-place` **5** ✓、`emit-verify-operand` **5** ✓、`body-walk` **3** ✓、`body-walk-no-join` **2** ✓、
`body-walk-switch-range` **1** ✓、`emit-verify-dominance` **5**（store/mul_safe/cmp_neq/call/aggregate_init 各 1 ✓）。
下一片优先 `order-walk` 剩余那 1 例 ✓（看它落到哪个容器 tag ✓），再做 `emit-verify` 系列 ✓（含 1 例真实缺口：
“store 存 `alloc` 结果”✗ —— flat 把 `alloc` 从体里丢了 ✗）。

### 27.6 dated 补充（2026-09-16 更深夜 ✓）
**① 新钉子 ✓**：`tests/vector-param-cross.zig` ✓ —— 向量**实参**跨站（caller 写入子帧参数槽 ✓、callee 读回 ✓、再以向量结果返回 ✓）一次钉住三处修复 ✓ ⇒ tests **454/454** ✓。

**② tripwire 的闭包化尝试 = 失败 ✗，但换回了更重要的结论 ✓**：
* 我试过把“帧派生”判定做成**闭包** ✓（沿 `struct_field_ptr` 与 `bitcast` 继续传播 ✓，以盖住子帧参数槽那批 ✗）⇒ **误伤了 `vector-value-cross`** ✗：那里过对齐的指针是**用户级类型** ✗（`&v` 得到 `*@Vector(4, u32)` ✓ 声称 16 ✗），**pass 无从改正** ✗（类型来自语义分析 ✓）。
* ⇒ 已**回退为有作用域版** ✓（只查“pass 自己从帧基取的字段指针” ✓ + 结果指针 ✓）：这是 pass **能守住的不变量** ✓，无假阳 ✓（tests 454 ✓、矩阵 156 ✓、reject 37 ✓、`gaps=0` ✓、audit 0 ✓）。残余缝隙（经位转换派生的子帧参数槽 ✓）已在源码注释里写明 ✓。
* **重大推论 ✓✓**：帧只有**字节对齐**这件事对**用户级指针类型同样是谎言** ✗ —— 向量局部量被提升到帧槽后 ✓，源码语言承诺的对齐就不成立 ✗ ⇒ LLVM 可能发对齐访存 ✗ ⇒ 这是**非确定性错码** ✗（现已通过 ✓ 只是因为帧恰好落高 ✓）。
  ⇒ **根部修法（帧按类型对齐分配 ✓）已从“清洁”升级为“正确性必需”** ✓✓ —— 请优先拍板 ✓。
  （采纳后：槽指针恢复自然对齐 ✓ ⇒ 删 `unalignedPtrType` ✓ 与 tripwire ✓；`vector-value-cross` 那类用户级声明也自动成真 ✓。）

### 27.7 dated 补充（2026-09-16 深夜末 ✓）

**① ReleaseFast 里程碑网 ✓**：本轮对齐修复后 `ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` = **454/454** ✓
（高优化下 LLVM 真会利用这些对齐声明 ✓ —— 这正是必须验的一环 ✓）；spawn 修完后同轮又重跑一次（见下 ✓）。

**② 审计揪出一个真 bug ✓（确定性复现 ✗）**：`@spawn` 合成路径把**用户实参写入子帧**时也用
`singleMutPtrType(arg_ty)` ✗（当时 `:3320` ✓；该体的帧基与主帧不同 ⇒ tripwire 管不到 ✗）⇒
新钉子 `tests/spawn-vector-arg.zig` ✓（`@spawn(alloc, inner, .{vec})` ✓）**当场 GPF** ✗
（`General protection exception (no address available)` ✓，位置 = `@spawn` 行 ✓）⇒ 改成 `unalignedPtrType` ✓ 后 **PASS** ✓。

**③ 新认知（重要 ✓）**：帧**不是**独立分配 ✗ —— 它是 **Task 分配的尾随内存** ✓（`ptr_add(task_bytes, frame_off)` ✓），
而 Task 同样出自 `spawn_alloc` = `a.alloc(u8, n)` ✓ ⇒ **Task 本身也是字节对齐** ✗ ⇒
连 `state` / `result` / `entry` / `canceling` 这些“任务派生”指针的自然对齐声明**同样是过声称** ✗
（标量在 x86 上无害 ✓ ⇒ 一直没被发现 ✗；但**任务内的原子操作**与向量同样中招 ✗，非 x86 更严重 ✗）。
⇒ **根部修法（按类型对齐分配 Task+帧 ✓）一次性让全部声明成真** ✓✓ ⇒ 决策队列该项优先级再次上调 ✓。

**④ 已记录未处理的同类点 ✗**：`@resume` 的 `ResumeArg` 载荷指针（当时 `:2680` ✓）基址是 Task 的 state 联合 ✓
（同属第③条 ✓）—— 若今后出现“向量 `ResumeArg` 跨 resume”的错码 ✗，先看该处 ✓。

**⑤ 水线（本轮末 ✓）**：tests **455/455** ✓（+`spawn-vector-arg` ✓）、矩阵 156 ✓、reject 37 ✓ + `gaps=0` ✓ + audit 0 ✓；
ReleaseFast 全量同轮已补跑 ✓。

---

## §28 通宵清池：P1（z_fn 内 `@spawn`）+ ReleaseFast 抓出真 UB ✓（2026-09-17 凌晨 ✓）

**目标与接力卡**：`docs/sessions/2026-09-16-overnight-bug-clear.md` ✓（含逐例方案／铁律／锛点／环境 ✓；
本节的展开过程均同步记在卡内 ✓）。池子起点 **3** ✓：`nested-spawn-two-level`（G5 ✓）、`zfn-loop-spawn-pool`（G5+must-contain ✓）、
`cancel-defer-unwind`（G6 ✓）。转正 `labeled-block-break-zcall`（本已绿 ✓）⇒ **456/456** ✓。

**§28.1 根因（侦察结论 ✓）**：三道门全在 `z_lower.zig` 的 `zLowerFnBody` 路由里 ✓ ——
leaf 路（`:782` ✓）与 comp 路（`:805` ✓）**都要求 `spawn==0`** ✗，只有**纯函数路**（`:828` ✓）会跑
`expandDrive`/`expandSpawn` ✓ ⇒ **含 `@spawn` 的 z_fn 体落不进任何路** ✗，marker 直达 codegen ⇒ 拒 ✗。
源码注释自己写着 “spawn inside z_fn belongs to the driver layer … left for later implementation” ✓ ⇒ 属**待实现**而非缺机制 ✓。

**§28.2 落地（actor 路 ✓）**：新增第三条路 —— `is_z_fn && (spawn>0 || resume>0 || cancel>0)` ✓：
先 `expandDrive` + `expandSpawn` 把 marker 展开为普通 AIR ✓，再交 `flatCfgLowerBody` ✓；
带 `ZSnapshot` 快照/回滚 ✓（decline 即还原 ⇒ 残留 marker 仍由 codegen 报 TODO ✓，与另两路同构 ✓）；
新增记账位 `lowered_actor` ✓。`nested-spawn-two-level` **一次跑绿** ✓（`ok p01: 111` ✓，无 rollback ✗）⇒ 转正 ✓。

**§28.3 ReleaseFast 抓到真 UB ✗✓（本夜最重要的一抓 ✓）**：里程碑跑 `-OReleaseFast` 全量 ⇒
**编译器自身**在 `nested-spawn-two-level` 上 **rc=134** ✗（Debug 全绿 ✗ ⇒ “释放后仍可读”的经典假象 ✓）。
栈：`Air.zig:1833 typeOfIndex` ← `z_lower.zig:3954 flatCfgLowerTries` ← `flatCfgEmitPlan` ✓。
* **根因**：`flatCfgLowerTries` **在循环外**捕获 `const view = airViewOf(sema);` ✗，而循环体内**自己会追加 AIR** ✗
  （`writer.appendInstIndex(...)` ✓）⇒ 数组重分配后视图仍指旧数组 ⇒ **读已释放内存** ✓（R5 违反 ✓；`airViewOf` 返回的是**指针副本** ✓）。
* **为何一直未现形** ✗：该循环通常只有 **1 个 `try`** ✓（读在首次追加之前 ✓）；≥2 个时（本 actor 体正好如此 ✗）第二轮就踩空 ✓；
  Debug 下旧内存未被复用 ⇒ **读到正确值 ⇒ 不报错** ✗；ReleaseFast 下被复用/优化 ⇒ 崩 ✓。
* **修法**：删循环外捕获 ✓，**每轮取新视图** ✓ + 源码注释写明原因 ✓（外科级 ✓）。
* **同类清查工具化 ✓**：新增 `work/tools/check-air-view-liveness.py` ✓（只报“末次使用晚于首次追加”的真险 ✗）；
  修复前 **1 真险 + 4 误报** ✓，修复后 **0** ✓。

**§28.4 验收（全绿 ✓）**：ReleaseFast 单例 `pass=1` ✓；**双模式全量 457/457** ✓；矩阵 **156/156** ✓；
reject **37/37** + `gaps=0` ✓ + `audit 0 findings` ✓；probe 空 ✓；池子 **2** ✓；census 同轮 emit **800** / decline **0** / dangling **0** ✓。

**§28.5 教训与新钉子 ✓**：**Debug 全量与 ReleaseFast 里程碑是两类证据** ✗ —— 本条只在后者现形 ✓；
`nested-spawn-two-level` 因此兼作该类 UB 的**确定性回归钉** ✓（修前必红 ✓ / 修后必绿 ✓）。
另：本轮曾一次把 `ast-check` 与 `build` 串在同一条命令里 ✗（违反“一次 bash 只做一种任务” ✗）⇒ 已自警 ✓。

---

## §29 通宵清池：P2（widen the must-contain gate, and a depth cap that hid a capability）✓

**§29.1 RULING（待否决心法 ✓）**：`zfn-loop-spawn-pool` 的 `mid` 是 **spawn+resume、无 `z_call`/`@yield`** ✗
⇒ 首错是 AstGen 的 `z_fn must contain z_call or @yield` ✗（`AstGen.zig:4624` ✓）。
裁定：**只 spawn 不 yield/z_call 的 z_fn 仍合法 actor** ✓（“派活并聚合”正是该形态 ✓；它正是本夜要清的池内用例 ✓）。
落地：`ZFnScope` 增 `has_spawn` ✓ + `@spawn` 处 `zNoteSpawn` ✓（非 z_fn 静默不记 ✓）+ 门条件加 `!has_spawn` ✓ +
**诊断文案同步拓宽**为 `z_fn must contain @yield, z_call or @spawn` ✓ ⇒ 两条 pin 旧文案的拒因用例同步改字 ✓
（`rej-zfn-empty` ✓ / `rej-zcall-in-plain-fn` ✓；规则变了 ⇒ 文案 pin 属 stale ✓）。**否决回退点**：门条件 + 文案 + 两处注解 + 用例退回池子 ✓。

**§29.2 第二层卡点 = 发射器的保守门 ✗**：`mid` 无任何站 ✓ ⇒ 撞上 `no-stations` 弃权门 ✗
（`site_of.count()==0 and yield_count==0` ✓）。但 **z_fn 体无论如何都是 actor** ✓（入口是隐藏 task/frame/result 参数 ✓ ⇒
prologue 与“置 done”尾必需 ✓）⇒ **删除该弃权** ✓（注释写明理由 ✓；确实不能携带的形状仍在本路快照回滚 ⇒ 残留 marker ⇒ codegen TODO ✓ 安全 ✓）。

**§29.3 真卡点 = 检索器深度上限 ✗（最有价值的发现 ✓）**：删门后新错为 `body-walk-tag tag=z_resume` ✗，
且 `decode-fail`/`inner-fail` **一条也没有** ✗ ⇒ `expandDrive` **根本没找到**该 marker ✓。看 AIR 才明白 ✓：
它嵌在**九层**容器里（`block→loop→block→cond_br→block→block→loop→block→cond_br→marker` ✓），
而 `findUnskippedRec` 写死 **`if (depth > 8) return null;`** ✗ ⇒ **恰好差一层搜不到** ✗；
而**发射器自身的 walker 上限是 64** ✓ ⇒ 两个上限**不自洽** ✗（“能落的形状却搜不到 marker” ⇒ 表现成“无路认领” ✗）。
**修法**：检索器上限对齐 walker 的 **64** ✓ + 注释说明为何保留门而非取消 ✓。
**教训（已写入卡内待办 ✓）**：此类“保守上限”必须与下游同量纲上限对齐 ✓，否则会**伪装成缺能力** ✗；
并连带记下 `loadTailRefOk`(:1525 ✓ 上限 8 ✗) 与 `assertEmitOrder`(:2166 ✓ 上限 32 ✗) 两个同类点待复核 ✓（后者是**验证空洞** ✓，更危险 ✓）。

**§29.4 验收（全绿 ✓）**：tests **458/458** ✓（Debug ✓ + ReleaseFast ✓）；矩阵 **156/156** ✓；reject **37/37** ✓ +
`annotation check: OK cases=37 annotations=38 matched=38` ✓ + `gaps=0` ✓ + `audit 0 findings` ✓；probe 空 ✓；
**池子 1** ✓（仅剩 G6 `cancel-defer-unwind` ✓）。decline step **`no-stations` 已退出账本** ✓（本夜删除 ✓）。

---

## §30 通宵收尾（2026-09-17 凌晨 ✓）：池子 3 → **1** ✓

**§30.1 结果一览**

| 池内用例 | 结果 | 关键机制 |
|---|---|---|
| `labeled-block-break-zcall` | **转正** ✓ | 本就绿 ✓（`f697da67` ✓）|
| `nested-spawn-two-level` | **转正** ✓ | 新增 **actor 路**（z_fn 内 `@spawn`/`@resume`/`@cancel` ✓）；同轮抓出并修掉一个**真 UB** ✗✓（`18281032` + `7414609c` ✓）|
| `zfn-loop-spawn-pool` | **转正** ✓ | 放宽 AstGen must-contain 门（**RULING ✓ 待否决** ✓）+ 删 `no-stations` 弃权 + 检索器深度上限 8→64 ✓（`593062f4` ✓）|
| `cancel-defer-unwind`（G6 ✓） | **仍 runfail** ✗ | **已精确定位** ✓（见 §30.3 ✓）；**前置 = item 18** ✗ |

**§30.2 水线（收尾实测 ✓）**：tests **458/458** ✓（Debug ✓；P1/P2 后 ReleaseFast 亦 **458/458** ✓）；矩阵 **156/156** ✓；
reject **37/37** + `gaps=0` ✓ + `audit 0 findings (55 impure scopes)` ✓；probe 空 ✓；**池子 1** ✓；
同轮 census：emit **800** ✓ / decline **0** ✓ / dangling **0** ✓（P1 后取数 ✓）。

**§30.3 G6（`cancel-defer-unwind`）精确定位 ✓ —— 本夜第二重要的发现 ✓**

`worker` 体：`defer g_d1 → z_call leaf() → defer g_d2 → return r+1` ✓；期望 `g_d1==1` / `g_d2==0` / 终态 `.canceled` ✓。
同轮 `--verbose-air` 取到的 AIR（已由 pass 落地为 z_label/z_condbr 形状 ✓）：
```asm
%52 = z_condbr(<leaf yielded?>, t=3, f=5)   ; t=3 => ret(.yielded)
%53 = z_label(5)
%55..%56 = load(<task.canceling>)
%57 = z_condbr(%56, t=2, f=4)               ; cancel road jumps straight to id=2
%58 = z_label(4)                            ; not-canceled road
   %28/%9 = compute r+1        ; return expression
   %10..%14 = defer g_d2 body  ; B
   %15..%19 = defer g_d1 body  ; A  <- must run on cancel
   %59/%60 = store result -> id=2
%61 = z_label(2) -> ret(.done)
```
⇒ **取消路把整段续体（含两个 defer 体）一并剪掉** ✗ ⇒ `g_d1` 永不执行 = 报告的 `DeferD1Skipped` ✓。
**重要澄清 ✓**：**终态 `.canceled` 已经是正确的 ✓**（drive 层已在 `main` 的 AIR 里做 `set_union_tag(.canceled)` ✓）——
缺的**只是“执行取消时已进入的 defer 链”** ✗（由 spec 5.5.4 明定 ✓）。
**为何不在本轮强攻 ✓**：正路 = 前端在 defer 体两侧发射 drain marker（`z_defer_drain`/`z_defer_drain_end` ✓，设计已在 WIP `c7286f3a` 中，**基于旧架构** ✗），
而该改动会撞 **item 18** ✗；其余路线 = 从 AIR 猜 defer 链边界 ✗ —— 续体里 **defer 体与 `return` 表达式的求值交错** ✓（见上 AIR ✓）⇒ 启发式脆弱且可能引入副作用差异 ✗ ⇒ **不取** ✓。

**§30.4 item 18 的定向侦察（未定论 ✓，但给出可检验的下一步 ✓）**

* **已排除的假设** ✗：**不是“版本串未覆盖 `lib/std`”** ✓ —— 版本串由 `-Dversion-metadata=$SOURCE_FP` 构成 ✓，而指纹**整目录**覆盖 `src/` + **`lib/std/`** + `build.zig` ✓（`work/tools/source-stamp.sh` ✓）⇒ 改 `lib/std/zig/Zir.zig` 一定会改缓存键 ✓。
* **已定位的**真隐患 ✗✓：`Zcu.loadZirCacheBody`(:2911 ✓) 在 **safety build**（我们 stage3 恒 Debug ✓）下不存 union 安全标记 ✓，读回时**按 tag 值查 `Zir.Inst.Tag.data_tags`** 重建 ✗ ⇒ **任何跨 `Zir.Inst.Tag` 顺序变更的 ZIR 序列化往返都会“tag 合法、载荷垃圾”** ✓✓ —— 与 item 18 的症状逐字吻合 ✓。
* **未证实之处 ✓**：本 fork 的 `Zcu` **只持有、不使用** `local_zir_cache`/`global_zir_cache` ✗（全文件仅定义 + close ✓）；`loadZirCache` 仅被 `main.zig:6529` 的 CLI 路径调用 ✓ ⇒ **主线崩溃是否走这条路未被证实** ✗。
* **下一步（可检验 ✓）**：下一次尝试 drain 时，**加 tag 后先清空全部 Zig 缓存**（项目 `zig-cache`/`.zig-cache` + 全局缓存 ✓）再跑 ✓ —— 若绿 ✓ ⇒ item 18 是缓存伪影 ✓（并应顺手把 tag 布局纳入缓存键 ✓）；若仍红 ✗ ⇒ 继续二分 `Zcu`/`Zir` 骨架 ✓（勿用宿主 zig ✓）。

**§30.5 待你拍板（本轮一律未动 ✓）**

1. **RULING 复核 ✓（本夜唯一规则层改动 ✓）**：允许“只 spawn 不 yield/z_call”的 z_fn ✓（`AstGen.zig` ✓）。**若否决** ✗ ⇒ 回退门条件 + 诊断文案 + 两处拒因注解 + `zfn-loop-spawn-pool` 退回池子 ✓。
2. **按类型对齐分配 Task+帧** ✓（正确性 ✓，非仅洁癖 ✓；已有确定性反例 ✓）。
3. **投递机制唯一化** ✗（删直投快路 ≈ 百行 ✓ vs 每站结果占帧槽 ✓）。
4. **新建议（低优先 ✓）**：只含 `@resume`/`@cancel` 的 z_fn 是否也放行 ✓；把 `Zir.Inst.Tag` 布局纳入 ZIR 序列化/缓存键 ✓。

**§30.6 下个会话的推荐顺序 ✓**：① item 18 一小时的“加 tag + 清缓存”实验 ✓（决定 G6 是“小任务”还是“先解崩溃”✓）；
② 若绿 ⇒ 按现行 `z_lower` 架构重做 drain（前端 2 tag + Sema 侧表 + 平坦发射器的取消路接 defer 链 ✓）；
③ 否则先做 §30.5 的第 2 项（对齐分配 ✓，它已是正确性项 ✓）。
