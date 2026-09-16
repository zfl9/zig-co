# 2026-09-16 傍晚交接：flat 发射器 decline 清零

> 本文是**接续用**的交接文档 ✓。上午那份是 `docs/sessions/2026-09-16-handoff-morning.md`（§1–§24 ✓，
> 内含 try 切片、诊断方法论、失败实验台账 ✓），本文只写**下午到晚上**这一段，并在末尾给出下一步。
> 语言：docs 允许中文 ✓；代码/注释/提交消息一律英文 ✓（AGENTS.md §1）。

---

## 0. 一句话状态

**flat CFG 发射器的 decline 普查（census）已归零 ✓** —— 这是本阶段的目标里程碑 ✓。
HEAD = `5050e011`（本文件提交前）✓，工作树干净 ✓，本地/远程只有 `master` ✓（另有三个**不可 rebase** 的
`origin/wip-drain-{bisect,crash,snapshot}` ✓）。

### 水线（全部本会话实测 ✓）

| 套件 | 结果 |
|---|---|
| `tests/` Debug | **451/451** ✓ |
| `tests/` ReleaseFast（里程碑 ✓） | **451/451** ✓ |
| shape matrix | **156/156** ✓ |
| `tests-reject/` | **37/37** ✓ + annotation `matches 38/38 mismatch 0` ✓ + guard `30/25 gaps=0 allowlisted=5` ✓ + `audit done: 0 findings (79 impure scopes)` ✓ |
| `tests-bug/` | **5** ✓（1 pass / 3 reject / 1 runfail ✓） |
| `tests-probe/` | **0 例** ✓ |

### flat 覆盖指标（同轮日志内取 ✓，日志目录会被下次运行清掉 ⇒ 必须同轮取数 ✓）

| 指标 | 会话开始 | 现在 |
|---|---|---|
| `flat cfg emit`（发射器进入次数 ✓） | 778 | **790** ✓ |
| verifier 回滚（`zassert: dangling operand` ✓） | 5 | **0** ✓ |
| `flat cfg decline`（**上界**口径 ✓，见 §3.1） | 8 处/7 类 | **0** ✓ |

---

## 1. 本会话落地的提交（12 个 ✓，逐个说明为什么 + 数字）

1. **`91a310f1`** docs：记录 `.dbg_inline_block` 第一次尝试与其**调试信息失败** ✗（负面结果 ✓）。
2. **`9e35ef0d`** docs：把当时 5 例回滚的**操作数**逐个指名 ✓ —— 4 例是同一段里直接读 `z_call`
   **标记本身** ✗、1 例是 `alloc` → `store` ✗；并纠正 `emit-verify-place` 那行是**诊断假阳性** ✗
   （`def_block=4294967295` = “未找到” ✗）。
3. **`bbead630`** fix ← **本会话最大的一刀** ✓：站点结果的消费者计数原来只统计**交付形状**
   （`br`/`ret`/`store` ✓，`else => continue` ✗），于是“恰好一个交付使用者”的**直写路**被选中 ✗，
   而其它形状的使用者（`mul_safe`/`cmp_neq`/`aggregate_init`/`call` ✓）永远不被重写 ✗ ⇒ 悬空 ✓。
   新增 `flatCfgCountReads` ✓（对 AIR **全量指令**用 `flatCfgWalkUser` 统计 ✓，跳过体行走会丢弃的
   `.dbg_var_val/.dbg_var_ptr` ✓），直写条件收紧为 **`uses == 1 and all_reads == 1`** ✓。
   多算只会把直写**降级**为帧槽路 ✓（同样正确 ✓），不会漏改 ✓ ⇒ 保守方向安全 ✓。
   **778 → 785 emits ✓、回滚 5 → 1 ✓。**
4. **`7c17221f`** docs：把上一轮未提交的 `docs/review-report.md`（`codegen/llvm.zig` 22-hunk 详审 ✓）
   存档为独立提交 ✓。
5. **`414f22f2`** docs：给四个 decline **点名到测试** ✓（`order-walk`→`call-mod-cross` ✓；
   `body-walk-no-join`→`bnd-nested-def-use`/`bnd-event-loop` ✓；`switch-range`→`control-if-else-chain` ✓；
   `emit-verify`→`bnd-addr-local` ✓），并记下**两个失败实验** ✓（见 §4.3/§4.4 ✓）。
   顺带纠正口径 ✓：外层 `step=body-walk` 是**重复行** ✗（具体拒绝后又记一条 ✓），它的“3”没有独立含义 ✓。
6. **`f3ca6f2c`** feat：主函数体的“自然落下” ✗ —— `emitBody` 尾巴从 `join orelse { decline }` ✓
   改成 **`join orelse return true`** ✓。子体必须回到 join ✓，主函数体没有 join ✓，其落下本来**就是**
   紧随其后的双尾（`z_label` + `ret done` ✓）✓。**→ 787 emits ✓、`body-walk-no-join` 2 → 0 ✓。**
7. **`879fe5ad`** docs：剩下两个 decline 的**入口**（供下次直接开工 ✓）。
8. **`39b1a9a9`** fix：**站点参数副本**必须一起重定向 ✓。`site_of` 里的 `site.args` 是**另一份副本** ✗，
   只改 AIR 指令改不到它 ✗ ⇒ 把**本地地址**当参数传给子任务时 ✗，那个 `alloc` 就漏在合成件里 ✗。
   同一个函数里**参数**（`.arg`）的重写**早就**同时补丁 `site.args` 了 ✓ ⇒ 这次只是把同一纪律补给
   `alloc`/`ret_ptr` ✓。**→ 788 emits ✓、回滚 1 → 0 ✓。**
9. **`85d8f8a2`** docs：里程碑记录 ✓。
10. **`ca218b4d`** feat：**范围 switch case** ✓（最后一个**特性**缺口 ✓）。区间是
    `ranges: []const [2]Inst.Ref` ✓（`Air.zig` `CaseIterator.next` ✓），端点是现成 ref ✓（不必
    `internedToRef` ✓）且必为 comptime-known ✓ ⇒ 无需重定向/spill ✓。实现：新增 `appendCmpGte`/
    `appendCmpLte`/`appendBoolAnd` ✓，收集阶段多拷 `case_range_counts` + 扁平 `case_ranges` ✓
    （延续“先把 borrow 的切片拷走 ✓”的纪律 ✓），发射阶段用 `x >= lo` ✓、`x <= hi` ✓、`bool_and` ✓
    三件套 + 与单项 case **完全同形的链** ✓（按源码顺序 ✓ ⇒ first-match-wins 保住 ✓）。
    **→ 789 emits ✓。**
11. **`f97dd0e8`** docs：范围 switch 落地 + 里程碑 ✓。
12. **`5050e011`** feat：**内联块** ✓（最后一个缺口 ✓）。`.dbg_inline_block` 按 `.block` 同形处理 ✓
    （walk 记录 + 下潜 `.inline_body` ✓、`value_blocks` 收 ✓、emitter 发 body + join ✓）；
    关键是**丢弃 `.dbg_arg_inline`** ✓ —— 它命名内联函数的形参 ✓，编号基于**后端在 body 周围开的
    内联作用域** ✓，而 flat 从不进那个入口 ✗ ⇒ 在外层作用域里铺它就会**抢占已有的形参号** ✗ ⇒
    LLVM 报 `conflicting debug info for argument` ✗、模块被拒 ✗。它与 `.dbg_var_val` 同一理由被丢弃 ✓
    （命名的值/作用域本 pass 不建立 ✓）。**→ 790 emits ✓、declines 0 ✓。**

---

## 2. 本会话新确立的机制与法则（下次别忘 ✓）

1. **诊断先行 ✓**：四例 `z_call` 悬空、`bnd-addr-local` 真因 ✓，都靠**先加诊断**当轮定位 ✓
   （`user=`/`user_pos=` ✓、`plan air_len=` ✓、`store-of-alloc site=` ✓）。比再猜一轮便宜得多 ✓。
2. **AIR 变更必须发生在所有 plan 构建之前** ✓（新律 ✓）。见 §4.3 ✗：发射前再跑一遍重定向会与
   `seg_of`/`site_of`/`slot_of`/`use_loads`/`def_store` 记下的旧形状不一致 ✗ ⇒ 138 例崩溃 ✗。
3. **“计划的副本”必须和 AIR 指令一起改** ✓（本会话第二次撞上 ✓）：`site.args`（站点参数 ✓）、
   `value_blocks` 的槽 ✓、spill 的 `def_store`/`use_loads` ✓ 都是**另一份副本** ✗。
4. **合成指令不是 body member** ⇒ 它的读要靠 `appendWithReads`/显式带出 ✓；且**必须被 `FlatOrderWalk`
   记录** ✓，否则 `seg_of` 过滤的重写机制看不到它 ✗。
5. **`flat cfg emit` 是先记后验的**：`assertLowered` 在后面 ✓ ⇒ 回滚的尝试也被计入 ✓ ⇒
   引用数字时要说“**上界**” ✓；诚实读法 = `emits − dangling` ✓（本会话末期二者相等 ✓ = 无回滚 ✓）。
6. **内联/调试**：`.dbg_inline_block` 的 body 可以自己铺 ✓，但 `dbg_inline_block` 专属的
   **形参记录**（`.dbg_arg_inline` ✓）必须丢 ✗，因为它属于 flat 不建立的内联作用域 ✓。
7. **范围 case 合成比较** ✓：与单项 case 同链 ✓，顺序即语义 ✓。
8. **主函数体没有 join** ✓：自然落下就是双尾 ✓，不要硬找 `z_br` ✓。
9. **计数口径**：外层 decline 行是**重复**的 ✓；`body-walk` 的计数不是独立病种 ✓。

---

## 3. 诊断工具箱（本会话常用 ✓）

### 3.1 取 census（**必须同轮取数** ✓）

```bash
cd /root/zig-co
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh > work/tmp/full.log 2>&1
d=$(ls -td work/log/run-tests-*/ | head -1)          # 旧目录会被清理 ⇒ 立刻取
grep -h 'flat cfg emit' $d/t_*.c.log | wc -l          # emits
grep -h 'zassert: dangling operand' $d/t_*.c.log | wc -l   # 回滚
grep -H 'flat cfg decline' $d/t_*.c.log | sed 's|.*/t_||;s|\.c\.log:debug(z_lower): flat cfg decline ||' | sort | uniq -c | sort -rn
```

### 3.2 迭代纪律（用户本轮明确要求 ✓）

* **只在必要时跑全量** ✓：研发期一律用**关键词单测** —— `./work/run-tests.sh bnd-addr-local` ✓（约 1 分钟 ✓，
  且会重建 `run-tests-*` 日志目录 ✓）；**落地**时才跑全量（约 12 分钟 ✓）+ 安全网 ✓。
* **一次 bash 只做一类事** ✓：不要在同一次调用里混 build 与 run ✓；不要加 `|tail` 过滤 **run** 的输出
  （会吞 exit status ✓，但重定向到文件后再读是可以的 ✓ —— 本轮全部用这个做法 ✓）。
* 不要手拼 zig 命令行 ✓（用 `work/*.sh` ✓）；不要用 `/tmp` ✓（用 `work/tmp` ✓）。
* 编译器源码改了才需要 build（约 3–4 分钟 ✓）；**只改测试文件不用重建** ✓（只跑受影响关键词 ✓）。
* `--verbose-air` 与 `--debug-log` **同用会互相吞输出** ✗，分开跑 ✓；
  `--verbose-air` 打的是 zpass **之后**的 AIR ✓（markers 已改写 ✓）。
* `--verbose-llvm-ir` 本轮**没用上** ✗（改用“三条诊断”路线 ✓，更快 ✓）。

### 3.3 本会话新增的永久诊断（破案关键 ✓，不要删 ✓）

* `flat cfg plan func={} air_len={}`（`flatCfgEmitPlan` 开头 ✓）——
  **把源指令与合成件分开** ✓：`air_len` 之后的 AIR 下标 = 本 pass 自己造的 ✓（本会话靠它一击定性 ✓）。
* `flat cfg verify-store air={} air_len={} ptr={s} value={s}`（verifier 内 ✓）——
  悬空操作数落在 store 上时，把**两个操作数**与**该指令的 AIR 下标**都打出来 ✓
  （`.store` 的载荷是 `bin_op{lhs,rhs}` ✓，**不是** `ptr/value` ✗，踩过一次编译错 ✓）。
* `flatCfgNoteAllocStore(...)` + `flat cfg note=store-of-alloc site={s}`（四个合成点 ✓：
  `block-value`/`ret-deliver`/`station-param`/`spill-def` ✓）—— 只要**合成件把本地地址当值存**就报警 ✓；
  正常状态下应为 **0** ✓（\<= 一个自检 ✓）。

---

## 4. 失败实验台账（负面结果也是资产 ✓，别重复走 ✗）

1. **`try` 原样保留** ✗（上午 ✓）：容器若被原样保留 ✓，其 body 由后端自己发 ✗ ⇒ 逃出 flat 的 verifier ✗。
   已归档 ✓。
2. **`try` 就地改 Data 变体** ✗（上午 ✓）：`surveyBodyMembers` 对 `.try_body` 按**槽**硬编码读
   `pl_op.payload` ✗ ⇒ 改 `ty_op` 会读非活跃字段 ✗（18 例崩溃 ✓）。
3. **发射前再跑一遍重定向** ✗（下午 ✓）：**138 例崩溃** ✗ —— 那一刻 AIR 已被 plan 消费 ✓ ⇒ 见 §2.2 ✓。
4. **alloc/ret_ptr 改为“整段 AIR”收集** ✗（下午 ✓）：**33 例崩溃** ✗，**且目标回滚未变** ✗ ⇒
   不是“漏收” ✓（真因见 §1.8 的 `site.args` 副本 ✓）。
5. **`.dbg_inline_block` 第一次尝试** ✗（上午 ✓）：语义对了 ✓、值流是好的 ✓，但 `arg: 1` 调试冲突 ✗
   ⇒ 真因是 `.dbg_arg_inline` ✓（§1.12 ✓）。

> 共同教训 ✓：**先问“这条指令属于谁、谁还会读它”** ✓，再动逻辑 ✓；flat 体系里几乎每个“集合/副本”
> 都是一处需要同步的地方 ✓。

---

## 5. 下一步（按优先级 ✓）

### 5.1 本阶段收尾（L2d）：退役旧路径 ✓ ← **建议先做这个**

declines 已 0 ✓ ⇒ 现在可以在**旧路径死了**这件事上收口 ✓：

1. `work/zig-src/src/z_lower.zig` 里 `enable_flat_cfg_spike`（约 `:13630` 区域 ✓）现为 `true` ✓；
   先把它当**唯一入口**固化 ✓（即删掉它 ✓，让 flat 成为**唯一**道路 ✓）。
2. 删除 `lowerLeaf` + 旧 leaf 的 lead-in/delivery ✓（`lowerLeaf` 约 `:2309` ✓ 及其调用点 ✓，
   `zLowerFnBody :803` 的 leaf 路由 ✓）。
3. 删除旧 comp plant 路径 ✓（`lowerCompPlant :11449` 区域 ✓）—— 注意**先确认没有残留调用者** ✓
   （`comp plant bail site=survey` 那条路 ✓）。
4. **FrameLayout 构造点收敛（S0′ ✓）**：`lowerLeaf`/`lowerCompLoopBodyFast`/`plantPrepare`/
   `flatCfgEmitPlan` 四处 ⇒ **一个**构造器 ✓（`FrameLayout` 的 group 顺序由 builder API + 阶段断言保证 ✓）。
5. 每删一层跑：关键词单测 ✓ → 全量 ✓ → matrix/reject/bug/probe ✓ → 一次 ReleaseFast ✓。
   注意 **reject 套件的 `guard coverage`** ✓：删旧路径可能让某些 guard 的**覆盖来源**消失 ✗ ⇒
   出现 `gaps` 时先看是不是守卫本身该删 ✓（`tests-reject/` 是**故意钉守卫**的 ✓）。

### 5.2 并行线程：item 18（namespace drain 扫描崩溃 ✓）

现场 = 三个 `origin/wip-drain-{bisect,crash,snapshot}` 分支 ✓（`b1a82582` / `c7286f3a` / `c7286f3a` ✓）
—— **绝不要 rebase 它们** ✗（其中两个曾被远端会话重新推过 ✓）。

### 5.3 可选的整洁项

* `flat cfg plan` 那条日志是**每函数一条** ✓（census 时是噪声 ✓，但正是它定性了合成件 ✓）
  —— 若要降噪 ✓，可改成“只有当该函数进入发射器时才打” ✓ 或只在 `--debug-log` 级别更高的 scope ✓。
* `flatCfgNoteAllocStore` 的四点若长期保持 0 ✓，可考虑升级为 `zassert` ✓（当前是注记 ✓，
  verifier 已能兜住 ✓）。

---

## 6. 关键锚点（接续定位用 ✓，行号会漂 ✓，以函数名为准 ✓）

* **引擎**：`flatCfgEmitPlan`（`~:15023` ✓，含 `flat cfg plan` 日志 ✓ / 收集面 ✓ / marker 扫描 ✓ /
  alloc+ret_ptr 重定向 + **`site.args` 补丁** ✓ / spill 材料 ✓ / 第二遍……**没有第二遍** ✗ 见 §2.2 ✓ /
  发射前 ✓）；`FlatCfgEmitter.emitBody`（`~:14495` ✓：`.dbg_*` 跳过 ✓、`.alloc/.ret_ptr` 跳过 ✓、
  `.block`/`.dbg_inline_block` ✓、`.cond_br` ✓、try ✓、`.switch_br` ✓ 含**范围比较三件套** ✓、
  `.store` ✓、`.trap/.unreach` ✓）；`FlatOrderWalk.walk`（`~:13770` ✓）；`flatCfgSpillAnalyze`
  （`~:13928` ✓）；`flatCfgRegisterValue`（✓ 排除 `.alloc/.ret_ptr/.arg/...` ✓）。
* **verifier**：`flatCfgVerifyBody`（`emit-verify-*` 日志 ✓、`verify-store` ✓）；`assertLowered`（`~:11977` ✓）。
* **survey**：`surveyBodyMembers`（`~:1008` ✓，按**槽**读 `pl_op.payload` ✓ ⇒ §4.2 的坑 ✓）；
  `CfgSurvey`/`flatCfgBodyRef`（`~:174`–`~:255` ✓）；`childBodyId(inst, .inline_body)` ✓。
* **AIR 事实**：`.store/.store_safe` = `bin_op{lhs,rhs}` ✓；`.dbg_inline_block` = `ty_pl` +
  `DbgInlineBlock{func, body_len}` ✓（**无 arg ref 列表** ✓，`arg_inline_index` 只关乎调试编号 ✓）；
  switch range = `[]const [2]Inst.Ref` ✓；`is_non_err` 真 = 非错误 ⇒ `z_condbr(flag, cont, body)` ✓。
* **后端参照**：`codegen/llvm.zig`：`airZLabel:6138` ✓、`lowerTry:6502` ✓、`airErrUnionPayload:8060` ✓、
  `airDbgInlineBlock:7351` ✓（**内联作用域/形参编号的源头** ✓）。
* **spec**：`docs/zpass-final.md`（最高优先 ✓）；`docs/unified-frame-and-lowering.md`（本阶段方针 ✓）；
  `docs/zpass-open-issues.md` §0.2（D9 进展 ✓）；`docs/conventions.md` §2（ReleaseFast 只在里程碑 ✓）。

---

## 7. 一句话给下一次的我

**declines 已 0 ✓ ⇒ 接下来不是“再补一个 case”，而是“把旧路径拆掉”** ✓。
拆的顺序见 §5.1 ✓；每一次删除都要跑齐 关键词单测 → 全量 → matrix/reject/bug/probe ✓，
只在整片落地时跑一次 ReleaseFast ✓。遇到新的悬空/崩溃，先加诊断再动逻辑 ✓（§2.1 ✓）。
