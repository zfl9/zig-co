# 交接：统一发射器的 leaf 半边（2026-09-15 晚）

状态：**L2a–L2c 已落地并推送，leaf 路由已开启，水线全绿**。本轮结束点是 `bab4fd6a`（= `origin/master`），
工作树干净。缩略语：flat = `z_lower.zig` Part 19 的扁平 CFG 发射器；leaf = 只有 `z_yield` 无 `z_call` 的
`z_fn`；comp = 含 `z_call` 的 `z_fn`。

指令背景见 `docs/unified-frame-and-lowering.md`（用户拍板：frame 与 lowering 统一，`z_lower.zig` 内部不再
区分 comp/leaf）。本轮的方案选择（用户确认）记在 `docs/zpass-open-issues.md` D9 ②进展：**方案 A —— 把跨
挂起值分析做成 flat 发射器的共享组件**。

---

## 1. 本轮提交

| 提交 | 内容 |
|---|---|
| `3b247d91` | 文档：ReleaseFast 频率策略（日常只 Debug；里程碑才 `-OReleaseFast`），写入 `docs/conventions.md` §2 |
| `93b941b6` | **L1**：flat 发射器补齐 leaf 侧形状（`z_yield` 站、`alloc`/`ret_ptr` 帧框架、值指令原地发射、`ret_load`、leaf 无 `child` 时省 union） |
| `f1f56c0e` | 文档：方案 A 与 L2 切片序落盘 |
| `bab4fd6a` | **L2a–L2c**：跨挂起分析 + `spills` 帧组 + 逐站 stores/loads + **leaf 路由开启** |

`93b941b6` 当时刻意**不开路由**（无观测变化）；实测开路由会崩 `replay-cmp-cross`：

```
LLVM ERROR: Instruction does not dominate all uses!
  %17 = icmp ult i32 %16, 10 ; br i1 %17, %ZLabel4, %ZLabel5
```

根因：`const b = x < 10` 是**跨挂起表达式值**（不是 `alloc`），resume 边从续接标签进入，挂起前的 SSA 定义
不支配该处。⇒ **“把 `alloc` 全放进帧”绕不过**，必须有跨挂起值层。这就是 L2a/L2b 的由来。

---

## 2. L2a–L2c 做了什么（`bab4fd6a`）

`work/zig-src/src/z_lower.zig`（现 **14836** 行）：

1. **发射次序行走** `FlatOrderWalk`（`:13705`）：扁平化之后，“发射次序”才是定义支配使用点的唯一次序
   —— 容器的子体排在它后面的兄弟成员之前。行走器只读，且**必须与 `emitBody` 下降同一批 tag**。
   `seg_of[inst]` = 该指令之前有多少个站（suspend segment）。
2. **跨挂起判据** `flatCfgSpillAnalyze`（`:13808`）：对每个“寄存器值”（`flatCfgRegisterValue`，`:13664`），
   若存在使用点落在**更晚的 segment**，则该 def 需要帧槽。判据是**数据流不是形状**（标量与聚合同路）。
   类型白名单与 leaf 老路一致（int/float/bool/enum/error_set/pointer/optional/union/struct/array/vector）。
3. **帧 `spills` 组**：`frame.appendSpillLike`（组序 `pc, params, vars, child, carriers, spill-like`）。
4. **逐站材料** `ZStationSpill`（`:13685`）：park 路径存（`z_br(EXIT)` 之前；`z_call` 则新增一条
   `z_condbr(cmp, park_label, after_label)` 分流），续接标签**之后** load。
   *关键*：store **不能**放在 resume 也会经过的路径上 —— 恢复后寄存器早没了，会把垃圾存进槽。
5. **使用点改写**：`(def, station) → load` 表（`ZSpillKey`，`:13679`），每个落在 segment `s` 的使用点改成
   `spills[s-1]` 的 load；改写在**任何 `z_*` 指令落地之前**完成（`RefWalker` 拒未知 tag）。
6. **leaf 路由**：`zLowerFnBody`（`:803`）leaf 分支先试 `flatCfgEmitPlan`，失败则 `restore` + `dropFrameKeys`
   回退 `lowerLeaf`。快照回滚是既有机制，已证有效。

---

## 3. 验收水线（本轮结束）

| 套件 | 结果 |
|---|---|
| `tests/` Debug | **424/424** |
| `tests/` ReleaseFast（里程碑一次性） | **424/424** |
| 形状矩阵 | 156 例：**pass=94 reject=62 crash=0**（本轮 **76 → 94**） |
| `tests-reject/` | 37/37；annotation OK（matched=38, uncovered=11, mismatch=0）；guard gaps=0；`audit done: 0 findings (71 impure scopes)` |
| `tests-bug/` | **30** = 29 reject + 1 runfail（`cancel-defer-unwind`，在册预期） |
| `tests-probe/` | 1：`cs-if-fallback` **故意 REJECT**（在册边界钉，见其 README；**不是**回归） |

转正：`tests-bug/leaf-aggregate-result-yield.zig` → **`tests/leaf-aggregate-result-yield.zig`**（leaf 聚合
返回缺口被本轮修掉；inbox 31→30，tests 423→424）。README 与台账已按“dated 追加”方式记录。

矩阵报告现况（`python3 work/tools/gen-shape-matrix.py report`）：`tail-return` 只剩 `void` 拒；`if-one-arm-store`
与 `if-one-arm-store-other-const` 整族 14 全拒；`loop-body` 整族 14 全拒；`if-expr` 拒 `arr4/struct2/err-u32`。

---

## 4. 当前 decline 分布（下一片优先级依据）

用 `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh` 统计全量（本轮共 **66** 次 `flat cfg emit`）：

| decline step | 次数 | 含义 / 下一片 |
|---|---|---|
| `body-walk` | 249 | `emitBody` 落到未实现的 tag（loop/repeat/try/未知容器/`.z_*`） |
| `void-result` | **152** | `flatCfgEmitPlan:14376`：void 结果没有结果位置 ⇒ **最划算的下一片**（矩阵 `void` 列整列） |
| `child-ty` | **114** | `:14444`：`site.child_r_ty` 必须等于函数结果类型 ⇒ comp 侧“异型/非标量站结果” |
| `order-walk` | 45 | `:14553`：`FlatOrderWalk` 拒 `.loop`/`.repeat`/`.@"try"`/`.dbg_inline_block` ⇒ 与 `loop` 切片联动 |
| `marker-use` | 45 | `:14498`：marker 使用点不等于 1（多处消费需重物化） |
| `yield-value` | 26 | `:14535`：valued yield（`ResumeArg` 有 runtime bits）⇒ 需要 resume head（L2b 未做的部分） |
| `station-arg` | 17 | `:14450`：站参数必须是 `.arg`（计算值参数需 load/重物化） |

---

## 5. 关键锚点（`work/zig-src/src/z_lower.zig`，行号为本轮结束态）

* `FrameLayout` `:552`（`appendVar :?`、`appendChild`、`appendSpillLike`、`spillBase`；组序 = stage 断言）
* `zLowerFnBody` `:803`（叶路由 `:847` 附近）
* `lowerLeaf` `:2309`（**仍是回退路径，勿删**；1350+ 行，其 spill 边分析 `:2495-2620` 可作对照参考）
* Part 19：`enable_flat_cfg_spike :13622`（现为 `true`）
* `flatCfgContainerTag :13653`／`flatCfgRegisterValue :13664`／`ZSpillKey :13679`／`ZStationSpill :13685`
* `FlatOrderWalk :13705`／`FlatSpillPlan :13789`／`flatCfgSpillAnalyze :13808`
* `flatCfgPlanBuild :13873`／`flatCfgPlanAudit :13912`／`flatCfgBodyRef :13968`
* `FlatCfgEmitter :13979`（`takeStationSpill :14012`／`emitStation :14076`／`emitBody :14143`）
* `flatCfgEmitPlan :14331`（decline 点全在此函数内，见上表行号）；`flatCfgSpikePlanProbe :14823`
* 调用点：`lowerCompPlant` 里的 `flatCfgEmitPlan`；leaf 侧在 `zLowerFnBody`

---

## 6. 环境与纪律要点（本轮踩过的坑）

1. **不要手造 `zig` 命令**（`docs/agent-discipline.md` §2）。项目根有 `./zig` 软链（指向
   `work/zig-src/build/stage3/bin/zig`）；`ast-check` 允许直接用，其余一律 `work/*.sh`。
2. `./work/build.sh` **不加** `--incremental`（默认就是优先增量）。
3. 诊断：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh <kw>`；日志在
   `work/log/run-tests-*/t_<name>.c.log`。`--verbose-air` 打印的是 zpass **之后**的 AIR（marker 已被改写，
   看不到 `z_yield`/`z_call`）；`--verbose-air` 与 `--debug-log` 同用会互相吞掉输出。
4. 日常只跑 Debug；`-OReleaseFast` 只在里程碑（`docs/conventions.md` §2）。
5. 改编译器源码 ⇒ `git diff` → `./zig ast-check` → `./work/build.sh`；只改测试文件不必重建。
6. 不要在一次 bash 调用里混 build/run/git/文件操作，也不要加 `| tail` 过滤（会吃掉 exit status；重定向到
   文件后再单独读可以）。
7. 临时文件放 `work/tmp/`（不用 `/tmp`）。

---

## 7. 风险与未决

1. **行走器/发射器重复**：`FlatOrderWalk.walk` 与 `FlatCfgEmitter.emitBody` 各自下降一遍容器。
   `emitBody` 新增可下降 tag 时，行走器必须同步，否则段号错位 ⇒ 漏 spill ⇒ 难以诊断的支配错误。
   *建议下一步把这个下降抽象成单一来源。*
2. **`takeStationSpill` 的隐式契约**：发射器访问站的次序必须与行走器完全一致（靠代码对称性维持，无断言）。
3. **`flatCfgSpillAnalyze` 是 O(n²)**：对每个候选 def × 每条指令调一次 `RefWalker.find`。当前函数不大尚可，
   大函数会拖慢编译。
4. **两个 `FrameLayout` 构造面仍在**：本轮的 flat 路径 + `lowerLeaf`/`lowerComp*` 旧面。S0′ 收敛（单一构造器）
   要等旧面删除。
5. **帧组序与文档 §2 不一致**：文档拟 `pc, params, spills, child`；现实现是
   `pc, params, vars, child, carriers, spill-like`（S0 落地时的形态）。收敛时需用户确认命名/次序。
6. **`body-walk` 249 次**是本轮最大头的 decline，但它是杂类（含 loop/try/未知容器）；要拆开统计才有指导意义。

---

## 8. 回家后的建议第一步（按性价比排序）

1. **`void-result`**（`flatCfgEmitPlan:14376`）：void 结果没有结果位置。改动面小：跳过 `emitResultPointer`，
   站的 `result_opt` 传 null，`ret` 直接 `z_br(done)`。预计一次解锁矩阵 `void` 列约 10 格。
   验收：424 例全绿 + 矩阵 pass 上升 + `tests-probe/` 仍为在册 REJECT。
2. **`loop-body` + `order-walk`**（`:14553` 与 `emitBody` 的 `.loop`/`.repeat`）：这是最后一个整族（14 格），
   需要回边（`repeat` → loop body 的 label）与循环携带量的跨挂起处理。
3. **`if-one-arm-store`/`if-one-arm-store-other-const`**（单臂站）：Sema 把站放在单臂容器内的形状。
4. **`child-ty`**（comp 侧异型站结果）与 **`yield-value`**（resume head）。
5. 全部覆盖后再做：删 `lowerLeaf` 与旧叶侧前导/交付 ⇒ 单一 `FrameLayout` 构造器 ⇒ `enable_flat_cfg_spike = false`
   复跑全链路（含一次 ReleaseFast）。

每片落地后按 §6.5 走三连，并按 `docs/conventions.md` 决定是否属于“里程碑”（大切片落地要跑一次
`-OReleaseFast`）。

---

## 9. 后续进展（dated 追加 ✓）

**2026-09-15 深夜：`void-result` 切片落地** ✓（`eac2cc1d` ✓）——即 §8 第 1 项 ✓。

* **做法** ✓：结果指针改为**可选**（`FlatCfgEmitter.result_ptr: ?ResultPointer` ✓）；void 体**不发**交付材料 ✓；
  站传 `null_opt` ⇒ 子调用**不写**任何东西 ✓；`ret` 只 `z_br(done)` ✓；
  **未消费的 void 站放行** ✓（`marker-use` 只在非 void 时要求恰好 1 个消费者 ✓）。
  返回指针重写处仍拒绝“有 `ret_ptr` 却无结果位置”的组合 ✓（不变式兜底 ✓）。
* **验收** ✓：Debug **424/424** ✓；矩阵 **`pass=102 reject=54 crash=0`**（94 → **102** ✓，+8 全在 `void` 列 ✓；
  `loop-body--void` 仍拒 ✓ —— 属 loop 整族，与 void 无关 ✓）；`tests-reject/` 37/37 ✓ + annotation OK ✓
  + guard `gaps=0` ✓ + `audit 0 findings` ✓；`tests-probe/` = 在册 REJECT ✓。
* **下一片** ✓：仍按 §8 顺序 —— `loop-body` + `order-walk`（14 格 ✓）→ 单臂站（28 格 ✓）→ `child-ty` ✓ → `yield-value` ✓。

**2026-09-15 深夜：void 切片后的 decline 普查刷新** ✓（全量矩阵 + `--debug-log z_lower`，156 例 ✓）

| decline step | 次数 | 含义 / 下一片 |
|---|---|---|
| `body-walk` | **90** | `emitBody` 落到未实现 tag（loop / try / 未知容器 ✓）⇒ 与 `order-walk` 一片联动 |
| `marker-use` | **63** | 站结果被“单个消费者”以外的东西消费（典型 = `store` ✓）⇒ **交货位置要泛化** ✓；`if-one-arm-store*` 族占 26 ✓ |
| `order-walk` | **1** | 仅剩 `loop-body--void` ✓ ⇒ **void 列已彻底干净** ✓（剩余均为 loop 整族之因 ✓）|

* 单臂站族细分 ✓（`t_if-one-arm-store*.c.log` ✓）：`marker-use` **26** ✓ + `body-walk` **16** ✓
  ⇒ 该族修完 = **两个 decline 都要过**（先“交货位置泛化” ✓、再补容器下降 ✓）。
* 优先级建议 ✓（按次数 × 改动面）：① **`marker-use`（store 交货）** ✓；② `body-walk` 中的 **loop 整族**（含回边 ✓，与 `order-walk` 同批 ✓）。
* 复现命令 ✓：`ZIG_CO_ZFLAGS="--debug-log z_lower" python3 work/tools/gen-shape-matrix.py run` ✓
  （日志在 `work/log/run-gen-<stamp>/t_<case>.c.log` ✓）；注意 `run` **不支持** `--filter` ✗（只有 `metrics` 支持 ✓）。

**2026-09-15 夜（续）：store 交付 + decline 细分普查 + 支配性发现** ✓

* **store 交付** ✓（`f16eb513` ✓）：站结果落在“消费它的 store”的目标上（prologue 已把它重定向到帧槽或
  caller 结果位 ✓），该 store 由 walk 丢弃 ✓；**volatile 目标**与**类型不符**仍拒 ✓（写事件的位置是语义 ✓）。
  验收 ✓：手写 **424/424** ✓；矩阵判定**逐格不变** ✓（该族卡在下一道 ✓）；`marker-use` 从 **63** 降到 **7** ✓。
* **decline 细分** ✓：`body-walk` 单桶改成逐站点 step，两个 catch-all 打印 AIR tag ✓ ⇒ 全量普查（156 例 ✓）：

| step | 次数 | 含义 |
|---|---|---|
| `body-walk-ret-operand` | **133** | **唯一大瓶颈** ✓：`ret` 的操作数早于某站定义、晚于它使用 ✓ |
| `order-walk` | **14** | loop 整族 ✓ |
| `marker-use` | **7** | 既非 br/ret 也非 store 的消费 ✓ |
| `body-walk-container` | **0** | 除 loop 外无用例撞上未实现容器 ✓ |

* **支配性发现（本片最重要的结论 ✓）**：把 `ret` 放宽为“任意操作数 ⇒ store 进结果位” ✗ 会让 8 个 `bnd-*` 用例掉红
  （6 × `LLVM ERROR: Broken module found` / `Instruction does not dominate all uses!` ✓、1 timeout、1 reject ✓）
  ⇒ 那个“受限分支”是**承重的** ✗，不是偷懒 ✓。已回退 ✓。
  * **根因** ✓：spill 的 **load 是“每段一个”、发在该段入口（站的 continuation）** ✓；而 continuation 可能落在
    **某条臂内部** ✗。后续段若经**另一条路径**到达（兄弟臂 / join ✓），这个 load 就不支配它的使用 ✗
    ⇒ 段的“线性发射顺序”假设在 `cond_br` 分叉处不成立 ✓。
  * **正确修法（下一片前置 ✓）**：spill **指针**是 prologue 材料（处处支配 ✓）⇒ 应**把指针留给使用点、
    在使用所在块现场 load** ✓（与值块槽同构 ✓），而不是复用“段入口那一个 load” ✓。
    在此之前 **不要**再放宽 `ret` ✗（会直接引爆 LLVM verifier 的支配检查 ✓）。
    ⇒ 这也是 `if-one-arm-store*` / `if-both-arms-store`（约 39 格 ✓）的前置：store 交付已就位 ✓，
    只剩 `return r`（`load` 在早段、`ret` 在晚段 ✓）过不了 ✗。

**2026-09-15 夜（续二）：把 spill 改为“定义处 store + 使用处 load”的尝试（当夜先回退 ✓，随后在「续三」重新落地并保留 ✓）**

* **动机** ✓：落实上一条根因（`body-walk-ret-operand` **133** ✓ 的唯一大瓶颈 ✓），并让 store 交付解锁 `if-*-store*` 族 ✓。
* **做法（四项 ✓）**：
  1. **store 移到定义处** ✓（定义支配其全部使用 ⇒ 每条到达 use 的路径都已写过槽 ✓，包括“不经过站”的路径 ✓）；
     随之删掉 per-station 的 `ZStationSpill` / `spill_mat` / `takeStationSpill` / `station_seq` ✓（净简化 ✓）。
  2. **load 移到每个使用点** ✓（新 `use_loads` 映射 ✓，在成员循环顶部、指令之前发 ✓）。
  3. 重新放宽 `ret`（任意操作数 ⇒ `store(result_ptr, operand)` ✓）。
  4. `br` 进值块：非站操作数一律**拷贝进块槽** ✓（`body-walk-br-source` 拒绝点取消 ✓）。
* **实测证据 ✓**（每一步都经全量 424 例）：
  * 4 个 `bnd-if-*-spill` 在旧机制下是“**侥幸正确**” ✓：load 发在站的 continuation 上、`v=0` 路径不执行
    ⇒ 使用点的 SSA 值悬空 ✗；改为定义处 store 后回归正确 ✓（说明旧机制本身有此潜伏缺陷 ✓）。
  * 但 8 例变 **REJECT** ✗：`catch-chain-cross` / `errset-merge-cross` / `errunion-param-cross` /
    `fmt-bufprint-cross` / `hashmap-param-cross` / `optional-param-cross` / `plant-yieldval-zerowidth{,-nested}` ✓
    —— 即 **error-union / optional / 聚合值** 的叶形状 ⇒ 新机制下仍有未定位的拒绝点 ✗（预算见底，未及诊断 ✗）。
  * 其中 `plant-yieldval-zerowidth` 的首次归因已得 ✓：`body-walk-br-source` ✗（`br` 进值块的操作数不再是“站” ✓），
    按第 4 项泛化后转为上述 8 例 ✗。
* **当夜已回退** ✓（工作树曾为 `f16eb513` ✓）；次日按同一设计重新落地并保留 ✓，见下「续三」✓。
* **下一步（按此继续 ✓）**：① 用 `ZIG_CO_ZFLAGS="--debug-log z_lower"` 对上述 8 例逐例取**细分 decline** ✓
  （重点看 `spill-type` / `spill-find` / `spill-rewrite` / `body-walk-*` ✓：error-union 与 optional 的操作数形状是否
  不被 `RefWalker` 接受 ✓）；② 8 例全绿后再跑矩阵 ✓（预期 `if-*-store*` 39 格一起转绿 ✓）。

**2026-09-15 夜（续三）：重新落地并保留 ✓（本轮收尾 ✓）**

* 按「续二」的设计重新落地 ✓，并新增一处修正 ✓：**`ret` 的站操作数**。
  零位宽 resume 值下 `return v` 里的 `v` 就是 `z_yield` 指令本体 ✓（`%5 = z_yield(U, @.void_value)` ✓），
  而 `site_of` 只登记 `z_call` ✓ ⇒ 放宽后的 `ret` 把它当普通值 ✗ ⇒ 发出 `store(result_ptr, %5)` 悬空引用 ✗
  （`z_yield` 本体不会被发射 ✓）。**是 `assertLowered` 安全网当场逮住 ✓**
  （`zassert: dangling operand ref` + 自动 rollback ✓ ⇒ 直接落回 TODO ✗，没漏进 LLVM ✗）；
  修法 ✓：`ret` 把 `z_yield` 操作数也视作“站”（无位可存 ✓；有位宽的 yield 早在 `body-walk-yield-value` 已拒 ✓）。
  另：`body-walk-br-source` 的归因实属 `plant-yieldval-zerowidth-nested` ✓（至今仍在该点拒 ⇒ 走旧路 ✓ 通过 ✓）。
* **验收 ✓**：手写 **424/424** ✓（Debug ✓）；矩阵 **`pass=135 reject=21 crash=0`** ✓（基线 `102/54/0` ⇒ **+33 格** ✓；
  且 21 例全部是**已登记瓶颈**：`loop-body` 整族 ✓、`*--err-u32`（child-ty ✓）、`nested-if` C5 ✓、`switch-arms` C3 ✓
  ⇒ **无新缺口** ✓）；`tests-reject` **37/37** ✓ + annotation OK ✓ + guard `gaps=0` ✓ + `audit 0 findings` ✓；
  probe = 在册 REJECT ✓。
* **净简化 ✓**：删 `ZSpillKey` / `ZStationSpill` / `spill_mat` / `takeStationSpill` / `station_seq` 与
  `flat cfg decline step=spill-load` ✓；`FlatSpillPlan` 只剩 `defs`/`ty_of`/`slot_of` ✓。
  4 个 `bnd-if-*-spill` 的“侥幸正确” ✗ 也一并修掉 ✓（旧机制的潜伏缺陷 ✓）。
* **下一片（优先级不变 ✓）**：① loop 整族（`order-walk` ✓）② `child-ty` ③ `yield-value` ④ 单臂容器 ✓。

**2026-09-15 夜（续四）：loop 整族（`order-walk`）✓ 已落地 ✓**

* 普查 ✓：`order-walk` **14** ✓（= `loop-body` 整族 ✓）+ `marker-use` **7** ✓ ⇒ 认领 loop ✓。
* 四项协同 ✓（发射与准入同批 ✓）：
  1. `FlatOrderWalk.walk` 增 `.loop` 臂（`record` + 下降 `loop_body` ✓）；
  2. 发射器 `.loop` 臂：跌入体 ✓、体尾 `repeat` 回体首 ✓、出环 `br` → `after_label` ✓、后置成员从 join 续下 ✓；
  3. 发射器 `.repeat` 臂（`z_br(body_label)` ✓），并从内层 decline 名单移除 ✓；
  4. `value_blocks` 纳入**非 void、非 noreturn** 的 `.loop` ✓（产值的 loop 由 `break` 投递 ✓）。
* **关键 ICE ✓**：`while (true)` 类循环的**类型是 `noreturn`** ✓ ⇒ 纳入值槽后 LLVM 在
  `abiAlignment(noreturn)` 处 panic ✗（**19 crash + 8 compile timeout** ✗）⇒ 修法 ✓：
  `isVoidInst` → **`isValueCarrier`**（`.void` 与 `.noreturn` 都无运行时值位 ✓），三处调用点与 `value_blocks` 同判据 ✓。
* **验收 ✓**：手写 **424/424** ✓（Debug ✓）；矩阵 **`pass=149 reject=7 crash=0`** ✓（基线 `135/21` ⇒ **+14 格** ✓
  = `loop-body` 整族 ✓，剩余 7 全为 `--err-u32` 族 ✓ = 下一片 ② `child-ty` ✓）；`tests-reject` **37/37** ✓ +
  annotation OK ✓ + guard `gaps=0` ✓ + `audit 0 findings` ✓；probe = 在册 REJECT ✓。
* **新发现（NYI，未修 ✗，诊断探针已删 ✓）**：**产值的 loop + 站 `break`** ✓，例如
  `const r: u32 = while (i < 3) : (i += 1) { if (i == k) break z_call child(1); } else 5;` ✓ ——
  发射**成功**但 `zassert: dangling operand ref %10` at `add_safe %43` ✓（乱序 ✗）⇒ comp 回退 ⇒ 报 TODO ✗。
  该形状**两条路都不支持** ✓（不是回归 ✓，旧 comp 面同样拒 ✓），且矩阵未覆盖（`loop-body` 场景的 loop 是 void ✓）。
* **下一片** ✓：② `child-ty`（comp 异型站结果 ✓）⇒ ③ `yield-value`（resume head ✓）⇒ ④ 单臂容器 ✓。

**2026-09-15 夜（续五）：站结果的通用消费（尝试 ✓ 已回退 ✗，入口已定 ✓）**

* **归因修正 ✓**：矩阵剩余 7 格**不是** `child-ty` ✗，而是**站结果被“非投递形状”消费** ✓。实証
  （`tests-gen/if-expr--err-u32.zig` 的 `worker` ✓，`--verbose-air` ✓）：
  ```
  %6 = block(error{ErrA}!u32, { %13 = cond_br(%0, { %10 = z_call(...); %11 = br(%6, %10) }, { %12 = br(%6, <1>) }) })
  %17 = is_non_err(%6)   %25 = is_non_err(%6)   %26 = ret_safe(%6)   %28 = ret_safe(%6)
  ```
  ⇒ `%6` 是**值块**（if 表达式结果 ✓），发射器**不落块本体** ✗ ⇒ `is_non_err(%6)` 引用悬空 ✗
  （`zassert: dangling operand ref %6` at `is_non_err %17` ✓）⇒ comp 回退 ⇒ 报 TODO ✗。
* **尝试的设计 ✓**（与 spill 同构 ✓）：**值块槽 + 使用处 load** ✓ —— 对每个 `value_blocks` 项，
  把它**每一个使用者**重写为该使用处的 `load`（记入 `use_loads` ✓），并删掉随后变成死路的 `ret` 块分支 ✓。
* **实测 ✓**：手写 **424/424** ✓（Debug ✓，机制在既有形状上无误 ✓），但矩阵 **149 → 136** ✗：
  `switch-arms` **整族 14 格**回退 ✗ + 2 例 **crash** ✗（`block-break--err-u32` / `if-expr--err-u32` ✓）。
  * switch 族根因已定位 ✓：`switch` 臂**自己**处理“块操作数”（`blockPtr` + 槽 load ✓），
    而重写已在使用处放了 load ⇒ 臂内分支成死路并落进 `body-walk-switch-operand` ✗；删该死分支后**仍拒** ✗（decline 点转移 ✗，未再定位 ✓）。
  * 2 例 crash 说明该机制在这些形状下发出的 AIR 会让 LLVM 后端炸 ✗（未定位 ✓）。
* **已回退** ✓：源码 = `82e7ed85` ✓，复验 **424/424** ✓ + 矩阵 **`149/7/0`** ✓。
* **下一片的正确入口（结论 ✓）**：把“容器本体不被落、其值只能经槽”统一到一处 ✓ ——
  值块 / `loop` / 站三类“非落指令”的**每个使用者**走同一套“使用处 load” ✓，**同时**把 `switch` / `cond_br` / `br` / `ret`
  四处臂内的专用块处理分支**删干净** ✓（否则旧路残留会把新路重新拒掉 ✗，本轮已实证 ✗）。这是跳站点的小重构 ✓，单独切片（M ✓）。
  另：`switch (z_call ...)` 的“块操作数”即属此类 ✓（`switch-arms` 14 格至今靠臂内专用分支 ✓）。

**2026-09-15 夜（续六）：ⓢ 变体 A（仅补无专用臂的消费者）+ 脚本 ✓**

* **新工具** ✓：`work/run-gen.sh`（薄封装 ✓，默认 `ZIG_CO_ZFLAGS="--debug-log z_lower"` ✓，可覆盖 ✓）
  ⇒ `./work/run-gen.sh <kw>` 取代手搓长命令行 ✓；日志落 `work/log/run-gen-<stamp>/` ✓。
* **变体 A** ✓：只给“**没有专用臂**”的消费者补使用处 load ✓（`switch_br`/`loop_switch_br`/`ret`/`ret_safe` 跳过 ✗，保留其既有槽读 ✓），不删任何旧分支 ✓。
  实测：手写 **424/424** ✓、矩阵 **`149/5/2`** ✗ —— 5 格仍拒 ✓，但 `block-break--err-u32` + `if-expr--err-u32`
  由 reject 变 **crash** ✗（与续五“全量重写”**同一对** ✓ ⇒ crash 与本机制同时到来 ✓，与 switch 耦合无关 ✓）。
* **崩溃铁证** ✓（`t_if-expr--err-u32.c.log` 尾 ✓）：
  ```
  Instruction does not dominate all uses!
    %22 = load i64, ptr %21, align 8
    store i64 %22, ptr %40, align 8
  LLVM ERROR: Broken module found, compilation aborted!
  ```
  ⇒ 值块槽的 load 与用它的 store **落在不同基本块** ✗（发射侧结构不变量只存在于注释里 ✓ 见
  `uniform-lowering-study.md` §4 P1#5 ✓）。两轮尝试已排除：非 switch 专属 ✗、非 `.ret` 专用分支专属 ✗。
* **已回退** ✓：源码 = HEAD ✓（二进制为该源码的缓存构建 ✓，前次 `424/424` + `149/7/0` 验收仍有效 ✓）。
* **正确的下一步（结论 ✓）**：先落**发射端 verifier**（不用等 L 级重构 ✓）——至少两条不变量：
  ①同一 Air 指令不得出现在两个 body；②每条指令的全部操作数在其所在块里已被定义（支配 ✓）。
  有了它，本轮这种“发射成功但 IR 非法”会变成**当场 decline + 可归因 tracer** ✓，而不是 LLVM 崩溃 ✗；然后再重试 ⓢ ✓。

**2026-09-15 深夜（续七）：发射端 verifier 首版（已实现 ✓，已回退 ✗，两个硬发现 ✓）**

* **已实现** ✓（`flatCfgVerifyBody` + `flatCfgBlockTargets` ✓，挂在 `flatCfgEmitPlan` 的 `setMainBody` **之前** ✓）：
  ①同一 Air 指令不得落两次 ✓；②每条指令的操作数在其分块里已被定义 ✓（从 entry 逐块 BFS，切掉被考察块的出边即得“不支配”集合 ✓）。
* **实测** ✗：手写 **423/1** —— `leaf-aggregate-result-yield` 由 pass 变 **REJECT** ✗；tracer 确证是我的检查点火 ✓：
  `zassert: dangling operand ref %20` + `flat cfg decline step=emit-verify-dominance tag=sub block=1` ✓；
  而该函数的 flat body **LLVM 本来是接受的** ✓ ⇒ **误判** ✓（模型比 LLVM 严 ✗），故已回退 ✓。
* **硬发现 ①（verifier 模型与后端不一致 ✓）**：我的分块规则是“**凡 label 即开新块**” ✗，
  而后端 `airZLabel` 只在“当前块已终结”时才新开块 ✓（否则 label 只是同一块里的一个跳转目标 ✓）
  ⇒ 两者对同一体得到**不同的 CFG** ✗。verifier 必须照后端口径分块 ✓（或干脆基于后端同源的块表 ✓）。
* **硬发现 ②（既存缺陷 ✗，独立于 verifier ✓）**：flat 的**晚期 decline** 会留下 marker 残留 ✗ ⇒
  随后的旧路 fallback 自己报错 ✗：`TODO (LLVM): z_yield/z_call marker reached codegen (z_lower NYI)` ✓
  （这正是枢纽注释里记的 “markers 残留 ⇒ TODO” ✗，本轮把它从“隐患”变成“实证” ✓）。
  影响 ✓：**任何 flat decline 都不再是零成本** ✗ —— 验证器、新 decline 分支、甚至回退尝试都要先答“回退后旧路还能跑吗” ✓。
* **已回退** ✓（源码 = HEAD ✓，二进制为该源码的缓存构建 ✓，`424/424` + `149/7/0` 仍有效 ✓）。
* **下次入口（已修正 ✓）**：①先对齐分块口径（laybel 规则 ✓）；②verify 失败时先**干净回滚**（marker 一并清 ✓）再落旧路 ✓，
  否则 verifier 会把“能跑的形状”变成 REJECT ✗。

**2026-09-16 凌晨（续八）：发射端 verifier **已落地且全绿** ✓**

* **落地** ✓：`flatCfgVerifyBody` + `flatCfgBlockTargets` ✓，挂在 `flatCfgEmitPlan` 的 `setMainBody` **之前** ✓。
  两条不变量：① 同一 Air 指令**只落一次** ✓；② 每条指令的操作数在其所在块里**已被定义**（支配 ✓）。
* **定位过程（三处 bug 全在 verifier 自身 ✓，发射器无尷 ✓）**：
  1. **`z_indirectbr` 尾随 id 表起点算错一位** ✗：`payload` 指向 `ZIndirectBr` 本体 ⇒ 表在
     `payload + @sizeOf(Air.ZIndirectBr)/@sizeOf(u32)` ✓（修 `@intFromEnum` 编译错时顺手把 `+1` 删了 ✗）
     ⇒ 分派边全错 ⇒ entry 标签块变得“不可达” ✗。
  2. **支配标记写反** ✗（真根因 ✓）：切掉被考察块的出边后，应当是**不可达**集合 = “被支配” ✓，
     我标成了**可达**集合 ✗ ⇒ prologue 里的定义被误判为不支配任何块 ✗。
  3. **`z_labeladdr` 是常量表达式** ✓（`blockaddress` ✓）⇒ 不受支配约束 ✓，加豁免 ✓。
* **验收** ✓：手写 **424/424** ✓；矩阵 **`149/7/0`** ✓（与基线逐格一致 ✓ ⇒ verifier 未误伤任何 flat 覆盖形状 ✓）；
  reject **37/37** ✓ + annotation OK ✓ + guard `gaps=0` ✓ + audit `0 findings` ✓；probe = 在册 REJECT ✓。
* **意义** ✓：今后 flat 发射若产出非法 IR ⇒ **当场 decline + 可归因 tracer** ✓，不再以 LLVM 崩溃收场 ✗
  ⇒ 续五/续六的 **ⓢ 崩溃面可以安全重试** ✓（预期：CRASH → REJECT（优雅报错 ✓），再逐步改到 pass ✓）。
  注意 F② 仍成立 ✓：decline 在“flat 独占形状”上 = REJECT ✓ 而非回滚 ✓；对 ⓢ 而言这是**净胜** ✓。
* **诊断手法沉淀** ✓（可复用）：verifier decline 时，对失败指令**逐个候选 ref 反查**
  （`RefWalker{.find = candidate}` ✓）并打印 `tag` / `emitted` / `def_block` / `use_block` / 标签 id / 可达性 ✓ ⇒
  两次就把“模型错”与“发射器丢指令”分开了 ✓（最终证明是前者 ✗）。

**2026-09-16 凌晨（续九）：ⓢ 落地 ✓（站/容器结果 = 值）**

* **设计（◯）** ✓：非 void `block`/`loop` 的结果与 **`z_call` 站的结果**，统一走
  “**槽 + 每个使用处读回**” ✓：容器结果由退出它的 `br` 写入自己的帧槽 ✓，站结果由**子 actor**
  通过投递指针写入 **caller 侧帧槽** ✓（帧里无 result 特殊字段 ✓，符合用户裁定 ✓）；
  两者都用 `flatCfgPlaceReads` 把每个消费者重写为“就地 `load` + 换 operand” ✓
  （复用 spill 的 `use_loads` ✓，并同步 `site.args` ✓ —— 站从计划里的副本拷参数 ✗，旧码漏了这一半 ✗）。
* **与 spill 同构** ✓：定义支配全部**使用** ⇒ 读放在使用处 ✓，槽指针在 prologue ✓ ⇒ resume 边也安全 ✓。
* **两个中间发现 ✓**：
  1. `save_err_return_trace_index` 被当成“无码装饰” ✗：它**有值**（错误轨迹索引 ✓），
     跨 suspend 使用时会悬空 ✓ ⇒ 归回“寄存器值” ✓（⇒ 进 spill 分析 ✓、`def_store` 照发 ✓）。
  2. **flat 站必须做协作取消检查** ✗（本轮最大意外 ✓）：spec 5.5.4 要求 `z_call` 的 done 路
     先查 `t.canceling` ✓；`plantDoneSegmentGuard`（`:10481` ✓，注释里**直接点名**
     `net timeout/graceful-shutdown 回归** ✓）早就解决过同一问题 ✓，flat 路漏了 ✓。
     ⇒ 新增 `emitCancelGuard` ✓（done 路先 jump 到 guard 标签 ✓ 再 `z_condbr(canceling, done_tail, after)` ✓），
     并把 Task 真型查找抽成 `zFnTaskType` ✓（与 yield-value 站共用 ✓；注册表 miss ⇒ 新 decline `task-ty` ✓）。
* **裁定（已入档）** ✓：落地**混合（H）**：单一消费者 + 投递形状（`ret`/`br`/store ✓）
  保持**直接投递**（= 基线语义 ✓ 快路 ✓ 含 `dropped_store` ✓）；其余（零消费 ✓、多消费者 ✓、
  非投递形状消费者 ✓）走**槽 + 读回** ✓。
  - 纯统一版（全部走槽 ✓）实测 **矩阵 156/156** ✓ 但两个网络用例 **runfail** ✗（无守卫时 ✗）；
  - 加上守卫后混合版两者全绿 ✓；**“统一 + 守卫”未复测** ✗ ⇒ 已列为后续清理项 ✓。
* **验收** ✓：手写 **424/424** ✓；矩阵 **`156/156`（`pass=156 reject=0 crash=0`）** ✓
  （基线 `149/7/0` ⇒ **+7 格 / reject 7→0** ✓，本轮总进度 `102 → 156` ✓）；
  reject **37/37** ✓ + annotation OK ✓ + guard `gaps=0` ✓ + audit `0 findings` ✓；probe = 在册 REJECT ✓。
* **step 账本** ✓：新增 `station-find` / `station-rewrite` / `block-find` / `block-rewrite` / `task-ty` ✓；
  **消失** `marker-use store-shape` ✗、`body-walk-br-source` ✗；`marker-use count={d}` 仅剩“零位宽 + 多消费” ✗。

**下一步（通宵后续，按价值排序 ✓）**：

0. ~~③ `yield-value`（resume head）~~ ✓ **已落地 ✓（2026-09-16 上午 ✓）**：带运行时位的 `z_yield` 现在按
   “帧槽 + 使用处读回”下降 ✓（`emitYieldResumeHead` ✓；`yield-task-ty` 为新增 decline ✓）。
   验收：Debug **424/424** ✓ + **ReleaseFast 424/424** ✓、矩阵 **156/156** 逐格不变 ✓、reject 37/37 ✓ +
   guard `gaps=0` ✓ + audit `0 findings` ✓、probe 在册 ✓、bug 30 一致 ✓；
   `plant-yieldval-multi`（`v1` 跨第二次挂起 ✓）等 9 例带值 yield 已全部转为 flat ✓。
   census ✓：`flat cfg emit` **530** ✓、`yield-value` **消失** ✓；余下 = `child-ty` 114 ✓、`body-walk` 38 ✓、
   `body-walk-tag` 37 ✓、`station-arg` 19 ✓、`order-walk` 15 ✓、`body-walk-switch-range` 1 ✓。
0b. ~~② `child-ty`（异型站结果）~~ ✓ **已落地 ✓（2026-09-16 上午 ✓）**：该门禁是**第一片 flat 的残留** ✗
   且**违背 spec §1.2** ✓（“z_call callee 返回无限制…不设 ResultType 门” ✓）⇒ 门禁删除 ✓，改在
   **直写落点**逐站校验（`flatCfgDirectDeliveryOk` ✓），不匹配则降到**按 `child_r_ty` 定型的站槽** ✓。
   实测暴露潜在崩溃 ✗（`void` 孩子 + `.block` 落点 ⇒ 无槽的 void 块 ⇒ `blockPtr` `unreachable` panic ✓，
   `bnd-switch-yield` 被套件抓到 ✓）⇒ 修正：**`void` 结果的孩子在快路之前短路** ✓（它不写东西 ✓），
   而**零宽非 void** 孩子仍走原路 ✓（它确实会写指针 ✓）。
   验收：tests **424→426** ✓（钉子 `zcall-child-result-type-free` ✓ + `net-retry` 毕业 ✓）、矩阵
   **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、probe 在册 ✓、bug **30→29** ✓；
   census ✓：`flat cfg emit` **530→573** ✓、`child-ty` **114→0** ✓。
   下一自然切片 ✓：`child-type-mix` 52 ✓（同函数多站调**不同** callee ⇒ 子帧型不一致 ✗ ⇒ 照旧路用
   `maxUnionTy` 合成共享子帧槽 ✓）。
0c. ~~`child-type-mix`（共享子帧槽）~~ ✓ **已落地 ✓（2026-09-16 上午 ✓）**：不再要求全函数子帧型一致 ✓，
   而是照旧路口径用 **`maxUnionTy` 按最大尺寸取一个槽** ✓（子任务一定先于父完成 ⇒ 各站不重叠 ✓；
   每站本来就按 `site.child_ty` 从该槽重新 bitcast ✓）；**多出的对齐需求则继续 decline**
   （`child-type-align` ✓，与旧路的对齐拒绝同义 ✓）。
   验收：tests **426→435** ✓（8 例 G3 毕业 ✓ + 探针毕业 ✓）、矩阵 **156/156** ✓、reject 37/37 ✓ +
   `gaps=0` ✓ + audit `0 findings` ✓、bug **29→21** ✓（`pass 1→9` ✓，运行值实测 `branch-promote-both`
   打印 `10`/`20` ✓）；**probe 归零 ✓**（`cs-if-fallback` 按 README 预定的毕业条款升为 `tests/` ✓）。
   全量 census ✓：`flat cfg emit` **573→650** ✓、`child-type-mix` **52→0** ✓；余下 = `body-walk` 42、
   `station-arg` 34、`body-walk-tag tag=unreach` 34、`order-walk` 20、`body-walk-tag tag=z_task` 7、
   `body-walk-switch-range` 1 ✓（外加 1 例既存的 `emit-verify-*` 优雅 decline ✓）。

1. ~~**③ `yield-value`（resume head）**~~ ✓ **已完成 ✓（见上 ✓）**：`z_yield` 的 resume 值带运行时位时下降 ✓（现有 decline 已就位 ✓）。
   规律同 ⓢ：resume 值也是“值” ⇒ 帧槽 + 恢复后读回 ✓；注意 resume head 的 pc 重建 ✓。
2. **④ 单臂容器** ✓（`arm-count count=1` 类 ✓）：让单臂 `cond_br`/`switch` 退化为直筒 ✓（少一套臂标签 ✓）。
3. **产值的 loop + 站 `break`** ✓（NYI ✗，发射乱序 ⇒ `dangling operand ref` ✓）：需与准入同批 ✓。
4. **快路合流（清理 ✓）** ✓：把 `marker_target` 单一投递形状与站槽合为一个机制 ✓。
   方法：先跑“统一 + 守卫”对照（预期 `424 + 156` ✓），若同绿则删 `MarkerTarget`/`dropped_store`/`flatCfgStoreDeliveryOk` ✓；
   有回落就保留混合 ✓（快路本身有价值 ✓）。
5. **F②（decline 后 marker 残留 ⇒ 旧路救不回 ✗）** ✓：现在 decline 面已很小（矩阵 0 ✗）= 优先度下降 ✓；
   但 `tests-bug/` 里仍有 30 reject ✓，值得做一次“回退健康”测量 ✓。
6. 全覆盖后的收尾（不变 ✓）：删 `lowerLeaf` + 旧 comp 面 ⇒ 单一 `FrameLayout` ⇒ 关 `enable_flat_cfg_spike` 复跑全链路 ✓。
