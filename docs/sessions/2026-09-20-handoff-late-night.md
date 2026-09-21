# 交接：环回携带判据弧线收官（2026-09-20 夜 → 公司机接续）

> 面向公司机（`/root/zig-co`）的接续档 ✓。**只读本档即可开工** ✓；细节落档位置见 §9。
> 起始点 = 公司机当时的 HEAD `f0cb6b36` ✓；本档所记工作全部在本机（`/home/zfl9/zig-co`）完成并已推送 ✓。

---

## 1. 现状一句话 ✓

* **代码树 = `694dafc4`** ✓（其后各提交**只动 `docs/`** ✗ ⇒ **指纹不受影响** ✓）；开工时以 `git log -1 --oneline` 为实际 HEAD ✓。工作区 **CLEAN** ✓，`origin/master` 已同步 ✓（本弧线 18 提交 / 11 文件 / +539 −134 ✓）。
* 编译期指纹 = **`0.15.2+ztask.7ea366bf6a5d06c40071403e4c8adaa46d2e8d11129769ecd4f99493ead6aa84`** ✓（`work/log/build-0920-233816.log` ✓）。
* 水线（本机 HEAD 实测 ✓）：Debug **501/501** ✓、ReleaseFast **501/501** ✓、单测 **58/58** ✓、`tests-probe/*.zig` = **0** ✓、语料 `tests/` = **501** 文件 ✓。
* 开工第一步：`git pull --ff-only` ✓（应快进到 `694dafc4` ✓）；然后 `./work/build.sh` **一次** ✓（公司机的 stage3 与本机同为 `7ea366bf…` ✓ 即证明树一致 ✓）。

---

## 2. 这 18 个提交做了什么 ✓（弧线）

起因 = **master 上的一处静默错值缺陷** ✗：flat-CFG pass 用**线性段号**近似判断"跨挂起存活" ✓ ⇒ 环体**第 2 次进入**（挂起之后）与第 1 次**线性同段** ✗ ⇒ 对**环回携带**的读失明 ✗（`net-poll-multi` 的 `stage` 竟靠 `dbg_stmt` 行号**巧合**托住 ✗）。

修法 = **方案 B**（用户裁定 ✓）：判据 = **线性段 ∨ 环回携带** ✓（**增补**，不取代 ✓ ⇒ 严格更强 ✓ 且对线性场景不丢精度 ✓）。

| 提交 | 内容 |
|---|---|
| `7e07d079` | 判据落地：`FlatOrderWalk.pos_of` ✓ / `flatCfgCommonLoopBody` ✓ / `flatCfgSubjectRedefinedBefore`（**同体更早写 = 屏障** ✓）/ `flatCfgUseIsLoopCarried` ✓ / `flatCfgStationRunsAfterUse`（纯站测试 ✓）/ `flatCfgSpillAnalyze` 删不健全早退 ✓ / `AllocDemote.loop_carried` ✓ / ④ debug 交叉断言 ✓ |
| `12d7ad90` + `3b230786` | **raw-word 兜底退役** ✗：针是**裸下标** ⇒ 真引用（bit31）**永不匹配** ⇒ 其全部命中皆**巧合** ✓；删后全量仍绿 ✓ = 巧合从未承重 ✓；**且帧字节反而变小** ✓（组和 12.0 → 11.8 ✓、`locals` 4.0 → 3.8 ✓） |
| `f20f813b` | **三处同类盲区收口** ✓：标记槽 ✓ / 值容器槽 ✓ / **溢出改写循环** ✓（后者与决定集**必须同步** ✓） |
| `bb05776f` | 判据**火线常驻** ✓：`flat cfg carried: kind=marker|container|spill user=… anchor=…` ✓ |
| `c331e827` | **标记槽注入见证** ✓（`tests/marker-slot-loop-carried.zig` ✓） |
| `794861d9` / `ab229a87` | 条件嵌套写形状 ✓；**屏障不变量入代码** ✓（`std.debug.assert(body_of(member) == body_id)` ✓） |
| `a522b200` | census 工具新增 `carrier decisions` + `allocation demotion reasons` ✓（**行数 / 例数分开** ✓） |
| `e1345ec6` | **alloc 判据的正向见证** ✓（同形双任务交替 ✓ ⇒ 注入后 `error: Want7` ✗） |
| `694dafc4` | 溢出判据：**三注入全绿** ✗ ⇒ 如实记为「**已达但无见证**」✗ |
| 其余 | 台账/落档/旧引用修正/退役工具（`e9f14923` ✓ 删 `work/tools/census-demote-behind.py` ✗ + `65027958` 修两处活文档引用 ✓） |

---

## 3. 规则层现态 ✓（`work/zig-src/src/z_lower.zig`）

**判据语义** ✓：
* `flatCfgStationRunsAfterUse(order_walk, use)` = 存在站 S 使 `pos(S) ≥ pos(use)` 且 use 与 S **共享某个 loop body** ✓（**纯站测试** ✓，无屏障 ✓）。
* `flatCfgCommonLoopBody(survey, a, b)` = 沿 `flatCfgParentBody` 走**祖先链** ✓ 找同一个 `.loop_body` ✓。
* `flatCfgSubjectRedefinedBefore(...)` = **use 所在体内、位置早于 use** 的重写 ✓（`.value` ⇒ `member == def` ✓；`.local` ⇒ `store`/`store_safe` 且 `bin_op.lhs == alloc` ✓）；**子体内的写不算** ✗（可能被跳过 ✓）。
* `flatCfgUseIsLoopCarried(sema, order_walk, use, subject)` = **非屏障** ∧ `flatCfgStationRunsAfterUse` ✓。

**五个承重站点** ✓（**同一子句** ✓ ⇒ 必须同口径 ✓）：
1. alloc 局部 ✓ `flatCfgAllocStaysOnStack` ✓ → `AllocDemote.loop_carried` ✓（+ `later_segment` / `use_shape` / `no_segment` / `station_arg` / `visitor`）
2. 值溢出**决定集** ✓ `flatCfgSpillAnalyze` ✓
3. 溢出**改写站** ✓（发射器里 `Cross-suspend values` 段 ✓：为环携带的读插 `appendLoad` ✓）
4. 标记槽 ✓ `flatCfgMarkerReadsStayInRun` ✓
5. 块/容器槽 ✓ `flatCfgBlockStaysOnStack` ✓

**两条不变量（已入代码 ✓）**：
* 屏障扫描**必须只枚举本体成员** ✓ ⇒ `std.debug.assert(order_walk.survey.body_of.get(member) == body_id)` ✓（Debug 响亮 ✗、release 空 ✓）；语料 **501** 全过 ⇒ 该性质成立 ✓。
* 溢出**决定集与改写站必须同步** ✓（否则该值仍以原 SSA 形式跨挂起存活 ✗）。

**④ 交叉断言** ✓：`flatCfgDataHoldsRef`（**精确** `Air.Inst.Ref.toRef` 编码针 ✓）命中 ⇒ Debug `std.debug.panic` ✓ / release 记 log ✓；语料 **0 误报** ✓（`builtin` 未 import ⇒ 用**内联 import** ✓）。

---

## 4. 判据账 ✓（四条判据的**证据状态**，本轮结论）

| 判据 | 状态 |
|---|---|
| alloc `loop_carried` ✓ | **正向见证** ✓ **新** —— `tests/loop-carried-local.zig` 第四形状（**同形双任务交替** ✓）：两任务跑**同一个** `fn` ⇒ **原生帧同址** ✓ ⇒ B 的种子**确定性覆写** A 的局部槽 ✓ ⇒ 禁用该子句后 A **`error: Want7`** ✗，启用则 7 ✓/1112 ✓。另有**反证** ✓（删 raw-word 兜底后仍 499/499 ✓ ⇒ 兜底从未承重 ✓） |
| 标记槽 ✓ | **正向见证** ✓ —— 禁用后 yield 例**想要 3 得 6** ✗（= 陈旧载荷读 ✓）；火线 `kind=marker` ✓ |
| 容器槽 ✓ | **可达** ✓（词表 6 例 ✓ `kind=container` ✓）；**两次注入皆绿** ✗ ⇒ 真承重者 = alloc 判据 ✓（容器是**第二票** ✓）⇒ 名字与头注已**如实修正** ✓ |
| **溢出 / 环携带** ✗ | **已达但无见证** ✗ —— **三轮独立注入全绿** ✗（只关改写站 ✓ / 只关分析站 ✓ / **两站同关** ✓）；探针真值 ✓：环携带对 **356** ✓（`back=0` **201** ✓ / **`back=1` 155** ✓ = 读在发射序上**早于**定义 ✓）；`back=1` 的 def tag 头部 ✓ `load` 79 ✓、`optional_payload` 20 ✓、`cmp_eq` 20 ✓、`call` 13 ✓、`array_elem_val` 10 ✓、`rem` 8 ✓ |

**教训（已落档 ✓）**：
* **值不敏感 ≠ 判据不必要** ✗ —— 同一份代码里，形状 2/3 的注入把 `stack_resident` 从 0 变成 2 ✗ **而结果依然正确** ✗（原生槽残留恰好还是旧值 ✓）⇒ 要**看见**陈旧读，必须让那个槽**被确定性地覆写** ✓。
* 探针要装在**确认引用之后** ✓ —— 装在判据内部会把"不引用该 def 的同段配对"数进去 ✗（曾报 9185 ✗，真值 356 ✓）。
* 「火线频繁」**只是频率** ✓，不是承重证明 ✗ ⇒ 台账措辞已改正 ✓。

---

## 5. 钉子与仪器 ✓

**钉子** ✓（`tests/` ✓ —— 语料 **501** 文件不变 ✓）：
* `tests/loop-carried-local.zig` ✓ **四形状** ✓：`spinner` 209 ✓ / `guarded` 95 ✓ / `nested` 25 ✓ / `twin` **7 与 1112** ✓（第四形状 = alloc 判据的见证 ✓）。
* `tests/marker-slot-loop-carried.zig` ✓（3 与 36 ✓）。
* `tests/loop-carried-value-read.zig` ✓（154 ✓；双臂 ✓ —— 单臂 `blk` 会被 Sema 折叠 ⇒ 无槽 ✗）。

**仪器** ✓：
* 常驻火线 ✓：`grep -o "kind=[a-z_]*" work/log/run-tests-<stamp>/*.c.log | sort | uniq -c` ✓（需 `--debug-log z_lower` ✓）。
* `work/tools/frame-bytes-census.py` ✓ 现打四节 ✓：帧字节分解 ✓ + `carrier decisions` ✓ + `allocation demotion reasons` ✓（**行/例分开** ✓）。
* `z_lower` 的 `reason=` / `also=` 行 ✓ = 决策与理由（`also=` 表"同一局部还有别的规则也在火" ✓）。

**读数（`run-tests-0920-223756` ✓ 全量带日志 ✓）**：497 例 / **895 帧** ✓、组和 **11.9** ✓、均帧 15.2 ✓（`locals` 3.9 ✓ / `spills` 1.2 ✓ / padding 3.3 ✓）；carriers ✓ `spill` **356/19** ✓、`container` **6/6** ✓、`marker` **2/1** ✓；理由 ✓ `later_segment` 163/94 ✓、`loop_carried` **97/59** ✓、`use_shape` 73/60 ✓、`no_segment` 26/24 ✓、`station_arg` 2/2 ✓。

**矩阵 metrics（`run-gen-0920-215813` ✓ 及后续同值 ✓）**：`frame_bytes` **8072** ✓、`actor_insts` **14105**（−4 ✓ = 删兜底的真实 ROI ✓）、`actor_blocks` 4201 ✓、`alloc_align ∈ {8,16}` ✓、actor 全 `switch=1 indirectbr=0 blockaddress=0` ✓。

---

## 6. 注入手册 ✓（取证的标准动作 ✓）

1. 改 `work/zig-src/src/z_lower.zig` ✓（**只改一处** ✓）。
2. `./work/build.sh` ✓ —— **记住输出的指纹** ✓（= 注入版指纹 ✓）。
3. `./work/run-tests.sh [kw]` ✓（或 `ZIG_CO_ZFLAGS="--debug-log z_lower"` ✓）⇒ 记**红/绿** ✓。
4. `git checkout -- work/zig-src/src/z_lower.zig` ✓ + `./work/build.sh` ✓ ⇒ **指纹必须回到 `7ea366bf…`** ✓ = **复原的机器证明** ✓（比目测 diff 更强 ✓）。

**本轮用过的注入手法** ✓（Zig **拒绝 `return` 之后的代码** ✗ ⇒ 不要用"提前 return"注入 ✓）：
* **砍祖先走链** ✓：把 `flatCfgCommonLoopBody` 里两处 `x_chain = flatCfgParentBody(...)` 改成 `= null;` ✓。
* **关 alloc 环携带子句** ✓：`if (false and flatCfgUseIsLoopCarried(...))` ✓。
* **关溢出分析站** ✓：`if (use_seg <= def_seg) continue;` ✓（去掉子句 ✓）。
* **关溢出改写站** ✓：改写循环里同上 ✓。
* **顺序屏障**（把屏障变成"只看发射顺序" ✓）：把成员枚举换成 `for (order_walk.order.items) |member|` ✓（**需加 `_ = body_id;`** ✓ 否则 unused param 报错 ✗）。

**临时探针纪律** ✓：用完**必须撤** ✓（本轮已撤净 ✓ 指纹为证 ✓）；探针要装在**事实确认之后** ✓。

---

## 7. 下一棒候选 ✓（按价值序，带确切动作）

1. **溢出判据的见证** ✓（唯一无见证的判据 ✗）：
   * 目标形状 = **环携带读是那个值的唯一用途** ✓（无线性用途 ⇒ 关掉子句后它**掉出溢出集** ⇒ 无槽 ⇒ 读原始 SSA ✗）。
   * 起点 ✓：`back=1` 的 def tag 头部（`load` 79 ✓ / `optional_payload` 20 ✓ / `cmp_eq` 20 ✓ / `call` 13 ✓ / `array_elem_val` 10 ✓ / `rem` 8 ✓）⇒ 从这些 tag 反查语料用例 ✓。
   * 判据 ✓：注入（**两站同关** ✓）下该用例**必须红** ✓；若仍绿 ✗ ⇒ 说明**发射器对已溢出值一律经槽取值** ✓（该假设**尚未证实** ✗）⇒ 那就要查注入版该用例的 IR ✗ 才能定论 ✓。
2. **可达性进门** ✓：让门带 `--debug-log z_lower` 跑一小段 ✓ 并断言 `spill/container/marker` 与 `loop_carried` 计数**非零** ✓（防某条判据悄悄变成不可达 ✗）。注意 ✓：现有阶梯门读的是**测试自印 stdout** ✗，不是 pass 日志 ✗ ⇒ 需新机制（例如 `work/tools/check-carrier-reach.py` ✓ + 在 `work/run-reject.sh` 里调用 ✓）。
3. （可选）矩阵的 debug 日志路径 ✓；`docs/zpass-port-checklist.md` 补本轮上游改动面（`InternPool.zig` / `Type.zig` / `codegen/llvm.zig` / `z_lower.zig` ✓）。
4. **待用户拍板（用户"暂不急" ✓）**：发布口径 ① tag 名 `0.15.2` ② 是否发布构建产物（`build/stage3/bin/zig` ≈75 MB）③ 版本串说明口径。

---

## 8. 纪律速查 ✓（本轮踩过或重申的 ✓）

* **一次 bash 一件事** ✓（`build` / `run-*` / `ast-check` / `git` / 文件操作**不得串联或并联** ✓；git 家族内部可合 ✓）。
* **`ast-check` 正确判法** ✓：`./zig ast-check <单文件> && echo "AST OK"` ✓（**禁** `| tail; echo rc=$?` ✗）。
* 改 `work/zig-src/**` 后**必跑单测** ✓；**日常只 Debug** ✓、ReleaseFast 只在里程碑 ✓；**报数必须写模式** ✓。
* `--debug-log z_lower` 与 `--verbose-air` **不可同用** ✗（互相吞输出 ✓）。
* **测试即规约** ✓：不得改 case 变相通过 ✗；改钉子所钉之物必须**用户确认产品决定** ✓ 或**先陈述"测试已陈旧"的论证** ✓，且呈于用户前 ✓。
* **新钉子必须实测敏感** ✓：禁用判据 ⇒ **必须变红** ✓；**靠巧合通过 = 假 tripwire** ✗ ⇒ 那时要么改注释如实 ✓（本轮三次 ✓），要么换形状 ✓。
* 提交消息：**单引号** ✓、**禁 ASCII 撇号** ✗（会截断 shell ✓）；**文档不得写自身提交哈希** ✓（要写就拆后继提交 ✓）。
* `git mv` 的**删除半边**要单独确认已提交 ✗（本轮踩过一次 ✓）；未推送可 `--amend` ✓。
* 禁 `/tmp` ✓（用 `work/tmp` / `work/log` ✓）；行宽 ≤110 ✓；多行一参一行 ✓；禁 `@constCast` ✓。
* **不猜 / 先实测 / 响亮更正** ✓；**无见证 ⇒ 加仪器或找形状** ✓，**不是直接删** ✗。

---

## 9. 落档索引 ✓

| 位置 | 内容 |
|---|---|
| `docs/sessions/2026-09-20-loop-carried-liveness-landing.md` | **本弧线主记录** ✓：§1 缺陷 / §2 修法 / §3 证据 / §4 残余 / §5 步骤②删兜底 / §6 同类收口 + **见证状态表** ✓（含本轮新增的**正向见证**行 ✓ 与**溢出判据三注入全绿**整节 ✓） |
| `docs/zpass-perf-baseline.md` §3 末行 | 基线行 ✓（指纹 ✓ / 判据 = 线性 ∨ 环携带 ✓ / 兜底退役 ✓ / carriers 读数 ✓ / 断言 ✓ / 新形状与见证 ✓） |
| `docs/zpass-roadmap.md` §17.1 | 水线 **501/501 两模式** ✓ + 本轮条目 ✓ |
| `docs/sessions/2026-09-20-backstop-retirement-handoff.md` | 公司机先前的兜底退役交接 ✓ |
| `docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` | RefWalker 槽位推导施工图 ✓（§4-③ 命令已注明工具**退役** ✓） |
| `docs/zpass-final.md` | 规约（§5「槽对齐」条 ✓）；**spec 优先级最高** ✓ > 钉子测试 > 实现 ✓ |
| `work/log/` | `run-tests-0920-223756` ✓（全量带日志 ✓）、`build-0920-233816.log` ✓（**指纹复原** ✓）、`run-tests-0920-224333` ✓（ReleaseFast ✓）、`run-unit-0920-221827` ✓（58/58 ✓） |

---

## 10. 开工三条命令 ✓

```sh
git pull --ff-only            # 快进到本次推送的最新（见 git log -1）
./work/build.sh               # 指纹应为 0.15.2+ztask.7ea366bf…（= 代码树 694dafc4 的指纹）
./work/run-tests.sh           # 应为 pass=501 reject=0 runfail=0 crash=0
```

若指纹与 §1 不一致 ✗ ⇒ **先停在原地报告** ✓，不要继续（说明公司机的树/工具链与本机不同 ✓）。
