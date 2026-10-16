# 容器准入面：z_call 家族的真正瓶颈 = "void 结果 + 单一常量尾返回"

日期：2026-09-13（**修订**：原稿把四例记为"四道独立的门"，经 AIR 实测后作废）
状态：**已批准施工（用户 2026-09-13：按 B → D → C → A 全开；接受以 `assertLowered` 为安全网的增量放宽）**
证据：`--verbose-air` 单例 AIR 实测 + `--debug-log z_lower` 逐指令轨迹 + 门位代码定位

---

## 0. 修订要点（先读这里）

原稿假设：`taggedunion-local-cross` 的死因是"顶层裸 `switch_br` 没走 `switch_site` 预定位"（即"B 步"）。
**实测推翻**：它的 `switch_br` 是**尾容器**，臂里没有站（站在容器之前），两臂各自 `ret_safe` 不同的值。
⇒ 它不是"预定位遗漏"，而是与其余三例同源：**comp 模型只支持 void 结果 + 单一常量尾返回**。

四例（全部 `z_lower.zig` 门位实测）：

| 例 | Zig 形状 | AIR 关键形状 | 死点门 |
|---|---|---|---|
| `zcall-in-if-return` | `if (flag) { const a = z_call leaf(1); return a; } return 0;` | `block{cond_br{ then:[z_call(u32), ret_safe(pseudo-instruction)], else:[br out] }}` + 尾 `ret_safe(<u32,0>)` | **6708** `Arms without sites -> other shapes`（else 臂无站） |
| `branch-promote-if-else` | `if (f) r = z_call leaf(1) else r = z_call leaf(2); return r;` | 两臂各一站、**非 void**、结果汇入局部 `r` | **6763** `Pure shape: void children`（两臂都有站，但子结果 `u32` ✗） |
| `cancel-in-loop` | 环体内 `acc += z_call leaf()` + 环内 cancel 早退 + 环后 `return acc` | 环容器 + **非 void** 子结果 | **6859** loop 分支同款 void 支柱 ✗ |
| `taggedunion-local-cross` | 站之后尾部 `switch (s)` 各臂 `return` 各自的值 | 站**在容器之前**（顶层）；尾 `switch_br` 两臂各 `ret_safe`（`%28` 与常量 0） | 主扫描：顶层裸 `switch_br` 无准入（6451+ 区段），且顶层**无** `ret_safe`（7113 `z_ret == null`）|

## 1. 真因（一个，不是四个）

`plantSurveyShape` 的全部形状模型建立在一个支柱上：**站的子结果必须是 void**，且**函数体内只能有一个顶层
`ret_safe`、且必须位于体尾**（`z_ret` 单点、其操作数必须是常量 —— `7113`/`7116`/`7117-7124`）。

对应代码：

- `6763` arm 纯形状：`if (child_r_ty.toIntern() != .void_type) return .rejected;`（注释自述 "non-void -> sink/join"）
- `6859` loop 同款：`if (loop_site.child_r_ty.toIntern() != .void_type) return .rejected;`
- `7034` switch 同款：`if (arm.child_r_ty.toIntern() != .void_type) return .rejected;`
- `7113`/`7116`：`survey.z_ret = ret_inst orelse return .rejected;` + "tail ret must sit at the tail"
- `7117-7124`：arm 形状非 void 时，"ret operands must be constant" ⇒ `z_ret_value` 是**常量**槽

⇒ 四例全部撞在这同一根柱子上：**非 void 站的"每路径各投递各自结果"（以及两臂结果的 join）没有实现**。
所以原稿的"B 步（switch 预定位）"不成立 —— 该形状即便预定位成功，也仍然缺"臂内返回各自值"的投递。
（`switchSiteOf` 支持的 switch 容器是"**臂内各一个站、子结果 void、臂尾 `br` 出容器**"的形状，与此例无关。）

## 2. 因此 D 才是瓶颈（且它同时是 A 家族大半的前置）

D = **非 void 站结果的投递**，需要三件事：

1. **survey 侧**：允许 arm/loop/switch 站的子结果非 void，并记录"该结果去哪里"（臂尾 `ret_safe(pseudo-instruction)` 直返 /
   臂尾 `br(value)` 汇入 join / 容器后顶层继续用）。
2. **装配侧**：段的边界不变（station 仍切段），但**返回值不再是单点常量** —— 每个出口各自 `ret_safe` 自己的
   操作数（`z_ret_value` 从"单常量槽"变成"各出口的实参"）。
3. **dispatch 侧**：resume 回到臂体时，pseudo-instruction 的实参（ResumeArg → 结果值）进入该臂的后续使用（同段 spill/remat
   机制已能覆盖同段使用；跨容器边界的使用走帧槽，T2 的聚合准入已就位）。

**收益**：直接解锁 4 例（`zcall-in-if-return`、`branch-promote-if-else`、`cancel-in-loop`、
`taggedunion-local-cross`），并且是 A 家族里所有"站结果非 void"用例的前置（`zcall-switch-enum-payload`、
`opt-if-capture-orelse` 等）—— **一次施工覆盖远多于 4 例**。

## 3. 现有容器识别器（A 家族的"邻居"清单，仍然有效）

`z_lower.zig:6345-6450` 顶层 `block` 依次尝试，命中即跳过容器、不进入站点集合：

1. `guardOf`（安全断言块） 2. `loopSiteOf`（单 block 包单 loop） 3. 预定位 `switch_site.wrap`
4. 单 cond 包裹块（`body_len==1` 且唯一成员 `cond_br`） 5. `earlyExitOf` 6. `earlyRetOf`
7. `catchOf` 8. `pureFlowContainerOk`（**明确排除 ret/pseudo-instruction**："pure data, stores and calls, no pseudo-instructions or returns"）

⇒ A 家族的 8 例是"形状落在识别器之外"；其中带非 void 结果的会**先撞 D 的柱子**，所以施工顺序应为
**D 先行 → 再 A 逐个补识别器**。

## 4. 安全网与验证手法（不变）

- `assertLowered`（`zassert`）硬兜底：放宽准入若让下行产出违反不变量，会**回滚并保留 pseudo-instruction** ⇒ 编译失败（= 现状），
  **不会错码**。唯一例外：item 23（`@shuffle`/`@splat`）是已知错码路径，**不得**据此放开 ✗。
- 每步用 `ZIG_CO_ZFLAGS="--debug-log z_lower"` 看死点是否前移；`--verbose-air` 单例看精确形状（注意：全量 dump
  很大，务必按 `# Begin Function AIR: <func>:` 行号定点抽取）。
- 逐指令轨迹日志格式：`comp survey scan|tail func=… inst=… tag=…`；阶段日志：`comp plant func=…` / `comp plant bail … site=…`。

## 5. 修订后的推进顺序

| 步 | 内容 | 覆盖 | 量级 |
|---|---|---|---|
| **D** | 非 void 站结果投递（survey 准入 + 每出口返回 + resume 实参） | 4 例 + A 家族前置 | **L** |
| **C** | `try` 错误臂按 `catch` 同法处理（`errdefer-cancel-cross`，臂内含站） | 1 例 | M |
| **A** | 8 例逐个比对最近识别器（`labeled-block-break-zcall` 带值 break、`control-*-label` 环内标签/continue、`zcall-switch-enum-payload` switch 臂、`net-retry`/`shadowed-const-cross` 嵌套保险容器…） | 8 例 | 各自 S–M |
| ~~B~~ | ~~顶层裸 `switch_br` 预定位~~ **作废**（该例真因是 D） | — | — |

### 5.1 D 的施工锚点（下一手直接接手）

survey 侧（`plantSurveyShape`）：字段 `survey.z_ret` / `survey.z_ret_value`；单点门 `7113`（`z_ret == null` 拒）、
`7116`（非体尾拒）、`7117-7124`（arm 形状非 void 要求 ret 操作数为常量）；三处 void 支柱 `6763`（arm）、
`6859`（loop）、`7034`（switch）。待侦察（下一步先做）：`grep -n "z_ret_value\|z_ret\b" z_lower.zig` 找装配侧消费点，
以及 resume 时 pseudo-instruction 实参进入臂内后续使用的通路（同段 spill/remat 已有，跨容器走帧槽）。

### 5.2 已完成的一步（switch 流容器，2026-09-13）

D 的完整机制（非 void 结果的多出口投递）尚未开工，但 A 家族里**不需要非 void 投递**的一类已先落地：

- `pureFlowContainerOk` 从“只认 `cond_br` 容器”扩到“**也认 `switch_br` 容器**”（臂以 `br(%容器, 值)` 汇合、无 ret/pseudo-instruction/嵌套、
  值不逃逸），并抽出共享纯度扫描 `pureFlowBodyOk`；switch 的臂体 = 逐 case + elseBody。
- tail 循环里的“pure container 豁免”**从 `body_len != 1` 分支提到前面**：单成员纯容器（两臂均纯常量）过去会被误认为臂形状而拒。
- 局限（已写入探针注释）：容器**不得读取更早区段定义的值**（4178-4194 的读方向逃逸规则）—— 所以 `switch (跨挂起值)` 仍拒，
  `switch (arg/容器内定义/常量)` 通。
- 验收：新钉子 `tests/switch-flow-container-cross.zig`（Debug + ReleaseFast 均 pass）；全量 tests **369/369 ×2**、
  bug **79**（78 reject + 1 runfail）**无回归**。在账用例尚未因此转绿 ✗（该形状的在账例 `zcall-switch-enum-payload`
  属于“臂内站”一类，仍等 D）。

### 5.3 D 的臂形状判据与可用素材（本轮实测，供下一手直接开工）

**「非 void 臂站」为何是 L**（`z_lower.zig:6805-6845` 三道判据）：

1. `6806`：`if (child_r_ty.toIntern() != .void_type) return .rejected;`（void 支柱）
2. `6811-6822`：臂内**不得有 pseudo-instruction 后段** —— 循环里 `if (k > pos) return .rejected;`，即 pseudo-instruction 之后只允许紧跟一条 `br`
   （注释自述 “R_sel routing arms run once on first entry… pseudo-instructions sit right before the terminating br”）。
3. `6828-6845`：站实参必须是 `.arg` / 常量（段值 / pseudo-instruction / 臂内定义均拒）。

⇒ 非 void 臂站 = 臂内**后段**（arm continuation：pseudo-instruction 之后还有 `store`/算术并汇合）⇒ 需要把臂内后段纳入段/恢复流，
这是**新特性**（L），不是放宽一个门。四例映射：`zcall-in-if-return`（臂内站 + 直返 pseudo-instruction）、
`branch-promote-if-else`（两臂非 void + 汇入 `r`）、`cancel-in-loop`（环内站 + 非 void）均属此类；
`taggedunion-local-cross` 是另一类（站**在容器之前**、尾容器各臂 `ret_safe` 各自的值 ⇒ 需多出口投递）。

**可直接使用的实现素材**：

- 新建指令：`LowerWriter`（`11793+`）只是 `sema.air_instructions.ensureUnusedCapacity(gpa, 1)` +
  `appendAssumeCapacity(inst)`；字段构件 `appendBr` / `appendCondBr` / `appendFieldPtr` / `appendSetUnionTag` 已有先例。
- AIR 改写范式：`sema.addExtra(X{...})` + `air_extra.ensureUnusedCapacity` + `appendSliceAssumeCapacity` +
  `setPayload(sema, owner, extra)` / `dataPtrOf(sema, owner)`（见 `switchRewriteAll` @1778、`condRewrite` @1739、
  合成 guard block @11043）。
- pass 直接改 `sema.air_instructions`（`zLowerFnBody` 运行在 Sema 内），带 `ZSnapshot.capture/rollback` 快照兜底。
- 臂/环/switch 站的“**块内拆分点**”概念已存在（`ZSwitchArmSite.marker_pos` 注释即 “splice split point”）——
  臂内后段可沿这条思路做，而不是从零设计。

**另一个更便宜的候选（本轮定性，尚未施工）**：`shadowed-const-cross` 的形状是

```
%8 = block(void, { …; %14 = z_call(...); …; %25 = br(%8, void) })   ← 纯作用域块包着站
```

即**纯作用域块（void、单出口、无值传递）**包着站，块本身只是前端为 `const` 作用域生成的骨架。
⇒ **扁平化**（把块体拼进顶层体、去掉块与其 `br`）即可解锁，安全性高（void + 唯一出口 + 无内部定义外泄，
用现有 walker 即可核）。`net-retry`（也死在顶层 `block`）**疑似同形，待验证** ✓。

### 5.4 守卫前导归一化 + 作用域块嵌套准入（已落地，`z_lower.zig`）

**改了什么**（均在 survey 的容器规范化缓冲内，主扫描看到的已是归一化后的体）：

1. 作用域块成员准入允许**嵌套容器**（`if (tag == .block) continue;`）：拼接后嵌套容器落在顶层，
   交给现有容器识别器（守卫等）处理；识别不了的仍会在下游被拒，准入依旧保守。
2. `guardOf` 重构为 `guardShapeOf(sema, block, allow_lead_in)`：
   - `allow_lead_in = false`（扫描侧，`guardOf` 包装）：只认“体 = 单分支”的窄守卫。
   - `allow_lead_in = true`（规范化侧）：认“纯前导 + 末尾分支”的宽守卫。
   规范化把宽守卫的**前导拼进普通流**（`spliceGuardLeadIn`）、守卫**缩回窄形**（`shrinkGuardToCond`，
   复用现成 AIR 改写惯用法 `addExtra(Air.Block{body_len=1}) + air_extra.appendSliceAssumeCapacity + setPayload`）。

**为何必须这样归一化而不能只放宽识别**：守卫内部引用被 `inGuard`（`3812`）豁免 spill 登记
（该豁免的正确性建立在“守卫是单分支、其操作数就在本段”上）。只放宽识别会让“前导里引用跨段值”的
守卫被接受，而它读的值仍在上一段 ⇒ `LLVM ERROR: Instruction does not dominate all uses`
（实测捕获点：探针 `guard_between`，即“守卫夹在两站之间且比较 `v_in` 来自首站之前”）。
归一化后，前导变成普通流成员，spill 登记自然看得到它的跨段读 ✓。

**二分探针结论（诊断已删，结论在此）**：

| 形状 | 结果 | 说明 |
|---|---|---|
| 计算型站实参（`const t = n + 1; leaf(t)`，含 `add_safe`） | ✓ | 与安全算术无关 |
| 两站 / 计算实参后接第二站 | ✓ | 站数、实参计算均无辜 |
| 守卫夹在两站之间 | ✓（归一化后） | 归一化前 = 上述崩溃 |
| 作用域块包着站（±守卫） | ✓ | 拼接路径 + 守卫归一化 |
| 站间计算值被后站消费 | ✓ | 跨段值的 spill 登记 |
| **尾 `z_ret` 操作数 = 跨段计算值**（`_ = leaf(n); const w = n+10; return w;`） | **✗（唯一失败）** | 见下 |

**残余（`shadowed-const-cross` 的最后一根刺，坐标已定）**：非 void 尾返回的**操作数是跨段值**时被拒
（`_ = leaf(n); const w = n + 10; return w;` 最小复现）。直筒发射侧目前把尾返回当作
“操作数在本段可见/常量/.arg”（见 `z_ret` 消费点 `8879`、`9455`、`9828` 的 `appendStore(result_ptr, ret_operand)`，
以及 `7176` 只断言 `main_body` 尾 = `z_ret`）。修法方向：把该操作数纳入 val-spill 登记
（`user == survey.z_ret` 现在是豁免项，需按“是否跨段”改判），发射侧改用该槽的 load 作为存入值。

### 5.5 P1 与 dbg 发射次序（均已解决；`shadowed-const-cross` 已转正）

**P1 是什么**（探针二分锁定的唯一失败形状）：非 void 任务的尾 `z_ret` 操作数是**跨段计算值**
（`_ = z_call leaf(n); const w = n + 10; _ = z_call leaf(w); return w;`）。

**门位**（`z_lower.zig` 7577 附近，即站点实参的“即时前驱用户集限制”）：`const w` 位于
`segments[0]`，它既是第二站实参（同段/即时前驱，天然允许），又被尾 `z_ret` 使用 ⇒ 旧的用户集

```zig
else => {
    var inside = false;
    for (survey.segments.items[site_idx - 1].items) |segment_member| ...
    if (!inside) return .rejected;      // 尾返回在这里被误杀
},
```

而下游（7695 附近）**本就有**完整设计：`user == survey.z_ret` 且非 post 段时登记 val-spill，注释自述
“loads sit at last-station else heads, dominating result_store”。所以修复 = 在用户集里放行尾返回
（`if (!inside and user != survey.z_ret) return .rejected;`），spill 登记与发射侧 load 由现有机制接管。
实测：最小形状通过且**运行期断言正确**（`done == 15`），已升格为 `tests/cross-segment-tail-value.zig`；
双模式全量无回归。

**SCC 的残余（新坐标）**：`shadowed-const-cross` 现在 survey 四个阶段全过（stage tracer 实测：
`spill-registration` → `pseudo-instruction-gate` → `child-ty` → `task-ty`），并且已经进入 `plant-flat`：

```
comp @enumFromInt(23033) lowered: plant-flat
zassert: dangling operand ref %42
zassert: dangling/out-of-order use at dbg_var_val %6
zassert comp rollback func=23033
```

即发射出的体不满足 emission order：`%6 = dbg_var_val(%0, "v")`（pre 区，`const v = n`）的操作数被
重映射到新指令 `%42`，而 `%42` 在它之后（或根本未）发射。`%42` 必然是本轮新生成的“参数派生/槽 load”
类指令（原 AIR 只到 `%33`）。下一步：看 rewrite/发射里“参数逐段派生 + dbg 操作数 remap”的次序
（线索：`zassert` 的两条日志、`RefWalker.visit(..., .verify)`），以及 `%6` 为何会被 remap（它读的是
`.arg`，本该原地不动）。

**最小复现（已验证，比 SCC 小得多）**：

```zig
z_fn worker(n: u32) u32 {
    const v = n;              // pre 区得到 dbg_var_val(%0, "v")
    _ = z_call leaf(v);
    const w = v + 10;         // segments[0]
    _ = z_call leaf(w);
    return w;                 // 跨段尾值（P1）
}
```

实测：`plant-flat` 已跑，`zassert: dangling operand ref %26` at `dbg_var_val %6` ⇒ 回滚。无 `const` 绑定
参数的同类形状（`tests/cross-segment-tail-value.zig`）则正常通过 ⇒ 触发条件 = **pre 区的 `.arg` 命名绑定
（dbg_var_val）+ 该参数在挂起后被使用**。该形状在 P1 放行前一直被拒，故属**被门遮住的潜在次序 bug**。

**修法（已实施）**：`plantPrepare` 里 dbg family 的发射点从 "Keep passthrough" 前缀（序言之前）
**延后到序言 + 全部重写块之后、dispatch 之前**；`attached` 判定（挂到 segment / `pre_code` / z_task 源）
原样保留，故只有“非挂载”的 dbg（常量源、`.arg` 源）位置改变，`.arg` 源 dbg 的新操作数（`param_load`）
此时已在序言发射，次序成立。零新增指令、零下游改动。`tests-bug/shadowed-const-cross.zig` 随之转正为
`tests/shadowed-const-cross.zig`（tests 371→372、tests-bug 79→78、G3 14→13）。

### 5.5b D-1 侦察（臂内直返）：两个目标例其实**不是同一道门**（2026-09-13）

按 §5.7 结论开工 D-1（“臂内后段 arm continuation”）。精读臂机器（`cond_owner` 区段 `6988-7100`）后发现：
`zcall-in-if-return` 与 `branch-promote-if-else` 撞的是**不同**的门 ✗，只有前者属“臂内直返” ✓。

**臂站（arm site）现状的四条硬约束（`6988-7098`）**：

1. `7000`：**每条臂都必须有且仅有一个 pseudo-instruction**（`const pos = found orelse return .rejected; // Arms without sites` ✗）；
2. `7055`：**子结果必须 void**（`// Pure shape: void children (non-void -> sink/join…)` ✗）；
3. `7062-7071`：臂体纪律 —— pseudo-instruction 前只准 dbg ✓，pseudo-instruction 后**只准紧邻一条 `br`**
   （`if (tag == .br) { if (k != pos + 1) return .rejected; }` 与 `if (k > pos) return .rejected;` ✗）；
4. `7098`：**必须恰好 2 条臂站**（`arm_sites.items.len != 2` ✗）。

**`zcall-in-if-return`**（本轮实测 ✓）：`if (flag) { const a = z_call leaf(1); return a; } return 0;`
AIR：顶层 = `[…, block(6) = cond_br(flag, then={pseudo-instruction; ret_safe(a)}, else={}), dbg_stmt(15), ret_safe(16)]` ✓
（尾走查确实以 `ret_safe(16)` 收尾 ✓ ⇒ **不是** `7405` 那道门 ✗）。
它撞两道门 ✗：else 臂无 pseudo-instruction（`7000` ✗）+ then 臂 pseudo-instruction 之后跟 `ret_safe`（`7069` ✗）。
⇒ 需要 **(a) 允许“无站臂”** ✓（单臂条件站 ✓）+ **(b) 允许臂内 `ret`/`ret_safe` 作为投递** ✓。

**`branch-promote-if-else`**（tests-bug 版 ✓）：`var r: u32 = 0; if (flag) { r = z_call leaf(1); } else { r = z_call leaf(2); } return r;`
两条臂**都有** pseudo-instruction ✓，但 `leaf` 返回 `u32` ⇒ **子结果非 void** ✗（`7055` ✗）且臂体为 `[pseudo-instruction, store(r,·), br]` ✗（`7069` ✗）。
⇒ 它需要的是 **“臂内非 void 站 + 臂内 store”** ✗ —— 与 `zcall-in-if-return` **不是同一能力** ✗
（现有 sink/join 路径只服务“顶层 sink 站”✓：`7398` 要求 `arm_sites==2 && pre_station_count==1 && sites==1` ✓）。

**切片重排（D-1a / D-1b）**：

- **D-1a（= 原 D-1）** ✓：放 `7000`（允许一臂无站 ✓）+ `7069`（允许 pseudo-instruction 后跟“仅 dbg 的尾 + 单条 `ret`”✓）；
  发射侧把臂内 `ret` 重写成 `[store(result_ptr, 操作数), z_br(done_id)]` ✓（与切片 ① 的 `rewriteNestedExit` @`4520` 同构 ✓；
  其中被切片 ② 回退掉的那半（臂重建 `rewrittenNestedArm` ✗）可重新引入 ✓）。收益 = `zcall-in-if-return` **1 例** ✓；
  它**有顶层 ret** ✓ ⇒ 不依赖已搁置的“尾 ret 决策” ✗✓。
- **D-1b（新切出）** ✓：臂内**非 void 站**（子结果非 void ✓ + 臂内 `store` 消费 ✓）。需要“臂内子结果 → 臂内值流”的
  存活性/投递处理 ✗（`7055` 注释已说明它被归到 sink/join ✗，而那条路只覆盖顶层 sink ✓）。收益 = `branch-promote-if-else` ✓
  （tests-bug 版 ✓）+ 为 `net-retry` / `zcall-switch-enum-payload` 打底 ✓。

**D-1a 发射侧可用素材** ✓：`ZArmSite.marker_pos`（`1074` ✓；赋值点 `1356`/`1472`/`1597` ✓）= 臂内 pseudo-instruction 位置 = 重写拆分点 ✓；
`rewriteNestedExit`（`4520` ✓，含 `sema.addExtra`/`setPayload` 与 body 重建惯用法 ✓）；`emitSegFlow` 的臂 placeholder 展开 ✓；
`assertLowered` 安全网（`~10485` ✓）。

**修正（2026-09-13 复核，读发射侧后 ✓）：D-1a 与 D-1b 不可分离** ✗ —— 上面把 D-1a 写成“单臂站 + 臂内 ret”是不完整的 ✗。
读 `plantFrontAssemble` 的臂段发射（`8745-8894` ✓）后确认：**现有臂路的“结果投递”用的是单常量** `survey.z_ret_value` ✓
（`8897` 附近 `if (survey.z_ret_value) |ret_value| store(dup_result, ret_value)` ✓，且注释明写 “the gate guarantees constant
`z_ret`” ✓，对应门 `7412` ✓），且**臂的 pseudo-instruction 之后代码全部丢弃** ✓（`// arm-tail br dropped too` ✓）。
⇒ 现有臂路只支持“容器选**哪条站**跑、结果是个**常量**”的形状 ✗。

而 `zcall-in-if-return` 的臂尾是 `ret_safe(a)` ✓，其中 **`a` = 站的子结果**（`leaf` 返回 `u32` ✗）⇒ 它天然要求
**非 void 子结果 + 每路径各自的结果值投递** ✗ —— 正是账本 `1007` 写的“**每路径各一个结果值**”投递 ✓
（账本原本就写明了“同上两道门（单臂 site + **非 void 子值**）”，是我上面的切分漏了这点 ✗）。

⇒ **正确的切片是一个（不是两个）：“臂路的每路径结果投递”** ✓：
1. **准入**：单臂站 ✓、非 void 子结果 ✓、臂尾 `[dbg*, store?, ret]` ✓；
2. **prepare**：臂站的子结果槽（非 void ✓，与直路 `site_res` 同法 ✓）与结果槽 ✓；
3. **发射**：臂段给子调用传**真结果指针**（现在固定传 `ctx.refs.null_opt` ✗，因为门保证 void ✓），臂段尾部改成
   `store(result_ptr, 臂 ret 操作数) + z_br(DONE)` ✓（替换现在的常量投递 ✓）；
4. **无站臂**：其臂段落到容器的**后续尾码**（即顶层 `ret_safe(0)` 那条路 ✓）—— 注意臂路当前没有“join 尾”概念
   （`has_join_station` 只属双臂站形状 ✓），**这是本切片最大的未知** ✗。

⇒ 代价从 S–M 上调为 **L** ✗（单文件但多区域 ✓：survey/prepare/front-assemble 三处 ✓）。

**已实施（2026-09-13 夜 ✓）**：上面的“臂路每路径结果投递”已落地 ✓（`z_lower.zig` 12 处改动 ✓）：
`isAnyDbgDecoration`（dbg 家族宽口径谓词 ✓）、无站臂准入（仅 dbg + 一条 `br` 出容器 ✓）、
`ZArmSite.delivers` ✓、臂尾 `ret(操作数 = pseudo-instruction)` 准入 + `child_r_ty == result_ty` ✓、`arm_sites` 计数门改 `== 0` ✓、
常量门改 `> 0` ✓、交付臂传结果指针且跳过常量投递 ✓、无站臂合成段 ✓。`zcall-in-if-return` **转正** ✓
（tests **373→374**、tests-bug **77→76** ✓）；双模式 **374/374** ✓ + reject 37/37 ✓ + 注解对账 ✓ + 守卫覆盖 `gaps=0` ✓ + crash=0 ✓。

**两个实现踩坑（避免重复）**：
1. Zig **不允许** `if (opt) |v| if (cond) { … }` ✗（外层 `if` 的 body 不能是无 `else` 的 if 语句 ✓）
   ⇒ 用带标签块 `if (… ) |v| blk: { if (…) break :blk; … }` ✓；
2. `LowerWriter.appendWrapOptional` 返回 **`Air.Inst.Index`** ✗（不是 `Air.Inst.Ref` ✓）
   ⇒ 入 `segment.append` 用原值 ✓、传给 `compChildCall` 用 `.toRef()` ✓。

### 5.5c D-1b（load-tail 交付）WIP 状态（2026-09-13 夜；**未入库** ✗，保存在本地分支 ✓）

**形状（实测 AIR ✓ `tests-bug/branch-promote-if-else.zig`）**：两臂各一站 ✓，臂尾 `[dbg_stmt, z_call, store_safe(L, pseudo-instruction), br]` ✓，
容器尾 `[dbg_stmt, load(L), dbg_stmt, ret_safe(load)]` ✓（`L` = 提升局部 `r` 的 alloc ✓）——
尾 ret 是**指令操作数**（非常量 ✗）⇒ 旧门“臂形状尾 ret 必须常量”直接拒 ✓。

**方案 A（已批准 ✓）实现进展**：
1. ✓ 臂纪律放行 `store(L, pseudo-instruction)` 交付（`ZArmSite.delivers` + 新 `delivery_slot` ✓，两臂必须同一个 `L` ✓）；
2. ✓ 尾门遇非常量转 `admitLoadTailDelivery` ✓：要求两臂、同一 alloc 槽 ✓、尾区间仅 dbg + 该 load ✓，
   并做**白名单不变量**（`loadTailRefOk` ✓：可达体内对 `L` 的引用只允许尾 load / dbg / 写（`bin_op.lhs`）✓；
   且**尾 load 的唯一读者必须是尾 ret** ✓）；
3. ✓ **straight-alloc 排除门 deferred 化** ✗（原 `straight_allocs × cond_owner` 互斥门在臂收集**之前** ⇒ 直接杀 ✓）：
   改为臂收集后再判 ✓，只豁免 load-tail 交付槽 ✓；
4. ✓ post-segment **纯形状分区门**放行被准入的那一条 `load`（新 `survey.load_tail` ✓）。

**已验证（tracer 证据 ✓）**：`cond-owner found owner=21` ✓ → 两臂 `arm-site delivers=1 slot=6` ✓ →
`arm-voidcheck delivers=1 child_r=8 result=8` ✓（子结果类型 == 结果类型 ✓）；`admitLoadTailDelivery` 无 decline 日志 ⇒ 已通过 ✓。

**未解阻塞 ✗**：仍 `comp plant bail site=survey` ✓，且**发生在 `gate=post-partition` 之前** ✗。
区间 `7655–7748` 内的 `return .rejected` 只有 loop fast-path 三处（`loop_site == null` ✓ 不适用 ✓）
⇒ **按排除法头号嫌疑 = `main_body[main_body.len - 1] != survey.z_ret`**（~7641 ✓）：即 live `main_body` 的**最后一条不是用户尾 ret** ✗
（dump 显示 `%25 = ret_safe(%23)` 最后 ✓，但 dump 与 Sema live body 可能不同 ✗；疑似与 §3 Task.entry / 尾部追加机制有关 ✓）。

**下一步（一次构建即可定案 ✓）**：在 7637–7655 加一对包起来的 tracer ✓（打印 `main_body.len` / `main_body[last]` /
`survey.z_ret` / `ret_inst` 的 `@intFromEnum` ✓）；定案后修正 ✓，然后 `branch-promote-if-else` 转正
（tests **374→375** ✓、tests-bug **76→75** ✓）+ 双模式全量 + reject/守卫工具 + bug 套件 ✓。

**清账提醒 ✓**：WIP 里为诊断加了多组 tracer（`gate=` 进度类 6 处 ✗ / `arm-*` 类 8 处 ✓ / `load-tail decline` 类 7 处 ✓）——
入库前只保留有诊断价值的 decline / arm-site 两类 ✓，删掉 `gate=` 进度类 ✓；磁盘二进制 = WIP 版本 ✗（下次先决定继续/回退再构建 ✓）。

**已实施（2026-09-14 ✓，分支 `wip-load-tail-arm`，本节即验收记录 ✓）**：
一次构建定案 —— 嫌疑门（`main_body[last] != z_ret`）的 tracer **无打印** ⇒ 证否 ✓（live body 尾就是用户尾 ret，
Task.entry 追加机制的怀疑不成立 ✓）；同一构建里分区门的 member+tag tracer 直接报出真凶：
`decline step=pre-seg member=7 tag=store_safe` ✓（交付槽 `L` 的常量初值写入：路由时以 vstore 进 `pre_code`、
分区后落 `pre_segment_code`，撞“只准行号”门 ✓）。
修法 = 在该门放行“常量 rhs 且 dest == 已准入交付槽（由 `survey.load_tail` 的 load 操作数推导，tag 先验防 union 误读）”
的 `store`/`store_safe` ✓：白名单已证该槽只写不读（初值在每条路上都被臂覆盖，死但无害 ✓），var-framing 改写换其 dest
（交付槽仍在 `straight_allocs` 里，deferred 门只检查不移除 ✓），pre-segment 原文发射、首入运行一次 ✓；
路由层不动（该处尚无臂知识，门是第一个信息完备点 ✓）。
验收：`branch-promote-if-else` 单例 PASS ✓ → 转正（tests **374→375** ✓）；双模式全量 **375/375** ✓；
reject 37/37 ✓ + 注解对账 `OK` ✓ + 守卫覆盖 `gaps=0` ✓；bug **75**（74 reject + 1 runfail ✓，crash=0 ✓）。
新增的 `decline step=` 日志是拒绝点标识（与既有 `decline step=straight-alloc` 同种），永久保留 ✓；
`tail-not-ret`/`no-ret` 同理（此前该段是静默拒绝，诊断全靠它们免猜测 ✓）。

### 5.6 两个 T3 残余的形状（2026-09-13 侦察，尚未施工）

**`labeled-block-break-zcall`**（tracer：`comp survey scan … inst=6 tag=block` 后 `plant bail site=survey`）——
带值标签块的 join：

```zig
const r: u32 = blk: {
    if (n == 0) break :blk 99;
    break :blk z_call leaf(n);
};
return r + 1;
```

AIR：`%6 = block(u32, { %8 = block(void, {cmp_eq, cond_br(then{br(%6,99)}, else{br(%8,void)})}); %15 = z_call; %16 = br(%6, %15) })`，
随后 `%17 dbg_var_val(%6)` / `%19 = add_safe(%6, 1)` / `%21 = ret_safe(%19)`。
要点：站是块的最后成员，结果经 `br(%6, %15)` **投递出块**，块值 `%6` 由块外尾代码消费，另一臂用常量 99 走同一出口 ⇒
需要"跨挂起的块值物化"（每臂存入同一 slot，续段 load），属 arm-continuation / join 家族（D 邻域）。
`scope_ok` 的直筒扁平化在此不适用（块有值两个出口）。

**`errdefer-cancel-cross`**（tracer：`inst=14 tag=try` 后 bail）——`try` 错误臂：

```zig
errdefer cleaned = true;
const v = try z_call faily();
return v;
```

AIR：`%6 = z_call(anyerror!u32)` … `%14 = try(%6)`（体 = 错误臂：unwrap_err + err trace + errdefer 调用 + ret_safe(err)）。
要点：需要与 `catchOf` 同构的 `tryOf` 识别器（`try` 的体只含错误臂，成功路继续）；错误臂内含 errdefer 调用 +
提前返回，还会撞 `zEarlyRetOf` 的“臂内 pseudo-instruction 硬禁”同类约束。

### 5.7 A 清单刷新：剩余全部是 D 家族；C 与 taggedunion 共享“臂内早返回容器”

2026-09-13 用 tracer 逐个重测 7 例（容器准入四轮后的最新坐标），**全部仍旧 `plant bail site=survey`**：

| 例 | 末条扫描 | 形状要点 |
|---|---|---|
| `taggedunion-local-cross` | `inst=40 tag=switch_br` | 顶层**裸** `switch_br`（无包块）+ 各臂 `ret_safe` |
| `net-retry` | `inst=7 tag=block` | `catch` 容器内含站（T4）|
| `opt-if-capture-orelse` | `inst=10 tag=block` | 见下 |
| `multi-task-loop-zcall` | `inst=14 tag=block` | 环内含站（多任务）|
| `control-while-opt-iter` | `inst=12 tag=block` | 见下 |
| `zcall-switch-enum-payload` | `inst=11 tag=block` | switch 臂内无站变体 |
| `control-loop-continue-label` | `inst=12 tag=block` | 环内 continue/label |

两个实测 AIR（证明它们不是“准入没做对”，而是缺 D 的能力）：

```zig
// opt-if-capture-orelse: 站本身在 if 的某一条臂里，if 又被 void 块包住、两臂 br 回该块
%10 = block(void, { %11 = is_non_null(%0); %22 = cond_br(%11, poi {
        ... %16 = z_call(u32); %17 = store_safe(%6, %16); %18 = br(%10) },
      poi { ... %20 = store_safe(%6, 9); %21 = br(%10) }) })
// control-while-opt-iter: while 环内含站，环体又嵌一层 block，外层再包 block
%12 = block(void, { %13 = loop(noreturn, { %14 = block(void, { load; is_non_null;
        cond_br(... %33 = z_call(u32) ... %41 = br(%14) , ... %42 = br(%12) ) }) ; %44 = repeat(%13) }) })
```

⇒ 两例都需要 **arm/loop continuation**（D 本体），不是容器准入；**四轮容器准入已把可触达的小口子清完**
（switch 流容器 / 直筒作用域块 / 守卫前导归一化 / P1 尾值 / dbg 延后发射，共转绿 4 例 + 2 钉子）。

**新的归并结论（C 不是独立小活）**：`errdefer-cancel-cross` 与 `taggedunion-local-cross` 是**同一形状** ——
“**臂内早返回的容器**”：

| 例 | 容器 | 返回点 |
|---|---|---|
| `errdefer-cancel-cross` | `%14 = try(%6, { unwrap_errunion_err; store_safe(cleaned); wrap_errunion_err; call(returnError); `**`ret_safe(%11)`**` })` | 1 个 |
| `taggedunion-local-cross` | `%40 = switch_br(%17, [.pair]=>{…`**`ret_safe(%28)`**`}, else=>{…`**`ret_safe(<u32,0>)`**`})` | N 个 |

现有 `earlyRetOf`（`3922`）只认**一种**形状：`block` + 末条 `cond_br` + then 臂内单 `ret` + else 臂 `br` 回自己，且
`ZEarlyRet` 只带**单个** `ret_payload`。因此可行切片 = **把 `earlyRetOf` 泛化为“早返回容器族”**：
① 容器类型扩到 `switch_br`（N 臂各自返回）与 `try`（体返回）；② `ZEarlyRet` 的单个 payload 扩为
“每返回站点一个 payload”列表；③ 发射侧（`emitSegFlow` 的 placeholder 展开：chain-head 派生 → 存 result →
跳 DONE）按臂分支开。收益 = 2 例（C + `taggedunion-local-cross`），且为 `net-retry`（容器含站）打底。

### 5.8 早返回容器族：设计结论与切片（2026-09-13，尚未施工）

§5.7 把 `errdefer-cancel-cross`（`try` 体返回）与 `taggedunion-local-cross`（`switch_br` 各臂返回）归为一族。
读完 `earlyRetOf` 的发射展开（`emitSegFlow`，4429 起）后的**设计结论：不要泛化 `earlyRetOf`**。

- 它的展开把容器**重写成** `cond_br(then=[…真码, result_store(ret_payload), z_br(DONE)], else=[z_br(cont_id)])`
  + `z_label(cont_id)`。成立前提有二：**容器无值**（else 臂只发 `z_br`，**丢弃原 br 的操作数**）且
  `result_ptr` 只在**发射期**存在（故必须是 placeholder 展开）。
- 本族两例容器**有值**：`errdefer-cancel-cross` 的 `try` 值 `%14` 被后续 `dbg_var_val` /
  `wrap_errunion_payload` 消费；`taggedunion-local-cross` 的 switch 臂全返回（`noreturn` 尾）。重写容器就必须
  给这个值另找 SSA 身份（= spill ⇒ D 领域）。

⇒ **选定机制 = “嵌套早返回就地重写 + 容器照原样发射”**：

1. **识别器**：容器（`try` / `switch_br`）体内**无 pseudo-instruction**、有一个或多个 `ret`/`ret_safe`，且其操作数类型 ==
   `result_ty`；body 允许集合同 `earlyRetPure` + `store`/`store_safe` + call 族。命中即登记（比如 `late_exits`）
   并 `routeTopInst` 进流（悬挂点：`z_lower.zig` 容器识别链，`6472` 起；`inst_tag == .block` 分支之后需另开
   `try`/`switch_br` 的入口）。
2. **发射**（`emitSegFlow` 成员循环）：把该容器的**每条嵌套 `ret`/`ret_safe` 换成
   `[store(result_ptr, 操作数), z_br(done_id)]`**，用 `sema.addExtra` + `ensureUnusedCapacity` +
   `appendSliceAssumeCapacity` + `setPayload` 重建体表（布局已知：`try` = `[body_len, items…]`，见
   `assertChildren` 10592；`switch_br` 走 `Air.SwitchBr`/`unwrapSwitch`），随后把容器指令本身 append 进 `z_main`。
3. **不新增 label、不需 join、不需 spill**：发散路直接 `z_br(DONE)`（`done_id` 在 dispatch 表内，`z_br` 是计算
   跳转，**跨嵌套层合法** —— 同文件里现有 `earlyRetOf` 展开已在臂内这么发 ✓）；非发散路自然继续。

**切片顺序**：① 先 `try`（`errdefer-cancel-cross`：1 个识别器 + 一处发射改写）② 再做**裸顶层** `switch_br`
（`taggedunion-local-cross`：`switchSiteOf`（`1529`）只认“顶层 block 包单个 switch_br”，裸尾 switch 需另开准入）。

**切片 ①（`try`）已实施（2026-09-13）** —— `errdefer-cancel-cross` 转正为 `tests/errdefer-cancel-cross.zig`
（双模式全量 373/373，bug 78→77）。落地构成：`NestedExit` + `nestedExitOf`（识别器）+ `nestedExitDataOk`（准入
扩展）+ 扫描入口（在 `.block` 链**之外**，带“prologue 不预合成结果槽”的跳过谓词，与 prologue 同判据）+
`rewriteNestedExit`（发射期重写，复用 `sema.addExtra(Air.Try{...})` + `appendSliceAssumeCapacity` + `setPayload` 惯用法）
+ `segFlowHolds` 的体成员规则；两个 `--debug-log z_lower` tracer（`nested-exit candidate` / `nested-exit decline`）。

**三条踩坑记录（避免重复研究）**：

1. **`borrowBody(sema, end, len)` 的 `end` 是「体起始」偏移** ✗——`Block.end` 的语义是“头部结束”（即体开始）
   而非体结束。误当结束传 `data + 1 + body_len` ⇒ 读到保留区的 `0xAA`（Debug 下 `undefined`）并崩在
   `tags[@intFromEnum(member)]` ✗（后续已加 extent 守卫 + 成员范围守卫，降为干净拒绝 ✓）。正确写法 = `data + 1`。
2. **`segFlowHolds` 原本只认“段成员本身 + early-ret 谓词链”** ✗：容器体成员（如 `%7 = unwrap_errunion_err(%6)`，
   即站位 pseudo-instruction 的使用者）会被 **pseudo-instruction 使用点门**拒 ✗ ⇒ 必须显式承认“**体成员随容器所在段**”。dominance 仍
   成立 ✓：体内操作数的跨段引用会拿到与容器相同的 frame-load remap ✓。
3. **体内 `unwrap_errunion_err` 等不在 `compPureData`** ✗（既不属纯数据枚举也不属 `earlyRetPure`）⇒ 走**专用谓词
   扩展** `nestedExitDataOk`（连同 unwrap/wrap err-union、`is_err`/`is_non_err`、`save_err_return_trace_index`），
   沿用 `loopArmDataOk`/`compScalarDataOk` 的“不动 `compPureData`”拆分风格 ✓。

**切片 ②（裸顶层 `switch_br`）尝试后已回退（2026-09-13）** —— 机制按切片 ① 同构实现完毕（识别器扩到
"各臂都交付的 `switch_br`"、准入入口、基于 `switchRewriteAll` 的臂重建），编译与单例探针侦察均通过 ✓，
但**两个已知形状都到不了发射期** ✗ ⇒ 代码无任何可达用例 ⇒ 按纪律回退（`z_lower.zig` 回到 `674e4c09`
的已验证状态 ✓，已确认磁盘编译器与已验证二进制一致 ✓）。两项阻碍：

1. **`taggedunion-local-cross` 的 `.pair` 臂内含嵌套 `block`** ✗：识别器走到臂体成员序列
   `… struct_field_val → dbg_var_val → block …` 时在 `block` 处弃权 ✗。臂内块 = §5.6 的“跨挂起块值物化 /
   标签块 join”家族 ✗（与 `labeled-block-break-zcall` 同源 ✗），不是“准入放宽”能解的 ✗。
2. **纯臂尾 switch 探针**（站位后 `switch (v) { 1 => return 10, 2 => return 20, else => return 30 }`）：
   识别**通过** ✓（`nested-exit candidate inst=16 cases=2`，无 decline ✓），但随后被**更早的后扫描门**拒 ✗
   —— 日志里连 `spill-registration`（`7770`）都未出现 ⇒ 拒绝点落在 `[扫描结束, 7770)` 窗口 ✗（候选：
   `arm_sites` 相关臂门 `7180`/`7223`、`survey.switch_site == null` 门 `7500` 等；该窗口**仍非逐点 tracer** ✗）。
   结论：要让切片 ② 有收益，须先给该窗口补 tracer 定位、再放宽对应门 ✗。

**顺带确认的准入面事实（避免重复研究）**：

- 臂体实际成员会包含 `struct_field_val`、`is_named_enum_value`、`tag_name`/`error_name`、`dbg_var_val` ✗；
  其中 **`dbg_var_val` 不在 `isDbgDecoration`** ✗（后者只有 `dbg_stmt`/`dbg_empty_stmt` ✓）⇒ 需要另一个更宽口径的
  谓词；**不建议改动 `isDbgDecoration` 本身** ✗（它被 dbg 重排逻辑（`plantPrepare`）复用）。`isAnyDbgDecoration`
  式的“语句标记 + 变量绑定”分组是安全边界 ✓。
- 纯谓词/转换（`is_named_enum_value` / `tag_name` / `error_name` / `is_err_ptr` / `sqrt` 族…）**未被 pass 任何
  谓词收录** ✗（`compPureData`/`compRematOk`/`loopArmDataOk`/`compScalarDataOk` 都没有 ✗）；且
  `enum_from_int`/`int_from_enum`/`error_from_int`/`int_from_error` 是 **ZIR** 标签而非 AIR ✗（AIR 层由
  `intcast`/`trunc`/`bitcast` 承担 ✓，已在 `compPureData` 中 ✓）—— 照抄 ZIR 名会编译失败 ✗。
- 臂准入的合适基座是 **`compRematOk` ∪ `earlyRetPure`** ✓（臂 = 逐段发射同类成员 ✓），再在它上面补
  err-union 管道、call 族变体、聚合投影与纯谓词 ✓；`compRematOk` 已含 `store`/`store_safe`/`call`/`get_union_tag`
  ⇒ 臂校验器不必重复列举这两族 ✓。

**切片 ② 根因（2026-09-13，零构建查明；本轮裁定 = 搁置 ✗）** —— 上一轮按“准入放宽”做的切片 ② **方向是错的** ✗：
真正的拒绝发生在**尾走查之后**，与识别器／准入**无关** ✗。证据链：

1. `comp survey tail` 最后一行 = 顶层 `switch_br`（`inst=16` ✓），紧随 `comp plant bail func=… site=survey` ✗；
2. `ret_inst` **只在顶层** `ret`／`ret_safe` 处赋值（`6606` ✗）；“各臂皆返”的形状顶层**没有** ret ✗ ⇒ `ret_inst == null` ✓；
3. `[6940,7412)` 区间内**无任何顶层（4 空格缩进）拒绝点** ✓（全被条件包住，而该形状的每个条件均为假 ✓）
   ⇒ 实际命中的是顶层语句 `7405`：`survey.z_ret = ret_inst orelse return .rejected;` ✓。

⇒ 真实缺口 = **“survey 必须有一个顶层 ret”** ✗：`z_ret` 是**非可空** `Air.Inst.Index` ✓，发射期 ~30 处依赖
（`4720`／`9127`／`9703`／`10068` … ✓）。`taggedunion-local-cross` 同受此门 ✗（它的臂内 `block` 只是*更早*的识别器弃权 ✗，
即使解除也仍然撞 `7405` ✗）。

**三条路（待拍）**：

- **A（当时推荐）**：survey 期**合成一个不可达的尾 ret** ✓（操作数取某一臂 ret 的操作数 ⇒ 类型天然正确 ✓；
  `ret_inst` 指向它 ✓；`norm_body`／`main_body` 同步延长 ✓），配合切片 ② 的臂重写（每臂 `store`+`z_br(done)`
  ⇒ 该 ret **永不可达** ✓）。代价 S–M ✓；代价点 = 引入“survey 期合成 AIR 指令”这一**新能力** ✗（现有工具只做 extra 改写 ✓）；
  待定细节 = 合成用 `.ret` 还是 `.ret_safe`（倾向 `.ret` ✓ —— 反正不可达 ✓）。
- **B**：让 `z_ret` 可空、发射期支持“末段无尾 ret” ✗ —— 触碰 ~30 处使用点 ✗，L ✗。
- **C**：臂 continuation 重设计（= D 本体 ✓）✗ XL ✗。

**素材已在位** ✓：`survey.result_arg` 在**扫描期**即已赋值（`6529` ✓）⇒ 方案 A 所需的全部元素在 `7405` 之前就已存在 ✓。
若要重启切片 ②，先做**最小验证** ✓：只加“合成 dead 尾 ret”而不加识别器 ✓，用探针确认发射不再拒且结果正确 ✓，再接回重写 ✓。

### 5.9 D-1c 侦察与重切（2026-09-14，零构建定案；**未施工** ✗）

D-1b 入库后按交接顺序做 D-1c（switch 臂版）。侦察结论：**它是 L，且只值 1 例** ✗，与交接
"switch 臂版两例同批"的表述不符。逐条证据：

1. **两例不同族** ✓：`net-retry` **根本不是 switch** ✗ —— catch 值块 join（`%7 = block(u32){z_call catch}`
   + 臂内再一个同样的块），属账本 T4「内层容器含站」（item 1027）轨道 ✓；`zcall-switch-enum-payload`
   才是 switch 臂交付 join ✓。⇒ 按用户批准口径：D-1c = **仅 switch 例**，net-retry 归其 T4 轨道 ✓。
2. **switch 例的形状比 D-1b 多两层** ✗（新鲜 `--verbose-air` dump ✓）：`.inc` 臂 = 站 + `store_safe(L, pseudo-instruction)`；
   `.nop` 臂 = 仅常量 `store_safe(L, 7)`（**无站** ✗）；`else .cold` 臂 = `call(corruptSwitch); unreach`（**noreturn** ✗）；
   容器之后**还有一个站**（`%30 = z_call leaf(load(L))`）✗。
3. **值路与 D-1b 不同** ✗：D-1b 的臂把子结果**直投函数结果槽**（故尾 load 可判死 ✓）；本例臂投的是**局部槽 `L`**，
   而尾站要读它 ✗ ⇒ 交付槽白名单不适用 ✗。可行的走法是：臂尾把 `call` 结果 `store` 进槽（var-framing 已把
   `L` 的用途全换成 prologue 的 `field_ptr` ✓，故只需把臂尾 `store` 的 pseudo-instruction 操作数改指发射出的 `call` ✓），
   resume 路的垃圾写无人读（与 D-1b 的 result_store 同构 ✓）。
4. **发射侧是硬点** ✗：arm 形状的发射是**二臂 cond 专用** ✗ —— `segment_buffers: [2]`、
   `z_then_section_id`/`z_else_section_id`、`rs_jump = appendZCondBr(cond_use, then, else)`、
   `then_owned`/`else_owned`（`8999-9440` ✓）；且 **writer 没有 `appendZSwitchBr`** ✗（只有 `appendZCondBr`/`appendZLabel` ✓）。
   可借的现成件是 `lowerCompSwitch`（**保留原生 `switch_br`、把站段就地拼进各臂** ✓）—— 若沿用该模型，
   多站/noreturn 臂则需另加”臂内旧 pseudo-instruction 使用点重映射“与”容器之后的尾站走段流“两块 ✗。两条路都是 **L** ✓。
5. **收益只有 1 例** ✗（实测 ✓）：switch 家族其余在账例首错全是 **G1**（`zcall-switch-promote`、
   `control-if-else-chain`、`block-mixed-suspends`、`catch-errswitch-cross`、`cancel-nested`、三个 `net-epoll-*` ✓），
   即受 D1 拍板门控，与本机制**无关** ✗。

**另一个可用的判断依据（本轮实测普查 ✓）**：`tests-bug` 75 例首错分布 = **G1 mix 62 ／ G3 pseudo-instruction 11 ／
G5 1 ／ runfail 1** ✓。即**在账体的 ~83% 由”一体一原语“门控** ❗，剩余 lowering 形状全部做完也只 ~11 例 ✓。
⇒ 就 ROI 而言，D-1c(switch) 应排在 **D1（62 例）决策**与低价项（item 23 `vector-shuffle-splat` ✓、
T2.5 `z_call` 方法语法 ✓）之后；已向用户提出重排建议（待定）。

**顺带**：三个 `net-epoll-{basic,errors,fanout}` 在 reorg 迁入 inbox 时**未随迁 `lib/` 目录** ✗，现以
`unable to load 'epoll.zig'` 告终；探针补上该 import 后实测均为 G1 ✓（已记入 `tests-bug/README.md` 与账本 §0.3）。

## 6. 与其它待办的关系

- **G1 mix（62 例，XL）** 不在本范围（"z_fn 一体一原语"的另一堵墙，D1）。
- **G5（2 例）/ G6（1 例）** 不在本范围（D2/D3）。
- 做完 D + C + A 预计 `tests-bug` **79 → 66**（62 + 2 + 1 剩余全部等 D1/D2/D3）。
