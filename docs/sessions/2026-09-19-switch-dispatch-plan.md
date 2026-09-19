# 接力卡：把恢复点派发从 `indirectbr` 改成稠密 `switch`（2026-09-19 用户裁定 ✓）

> **用户裁定** ✓：这是一个**有价值的结论** ✓，**应该做** ✓ —— 目标 = **性能优势 + 内存优势都拿到手** ✓。
> 状态 ✓：**未动代码** ✗（本轮只定案 + 立卡 ✓）。证据基础 = `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1 ✓。

---

## 0. 为什么（LLVM 原话 ✓，别再重测 ✗）

派发今天 = `pc(= &label − &base) + base` → `inttoptr` → `indirectbr [labels…]` ✓（`z_lower.zig`：`appendZIndirectBr:3472` ✓、入口派发 `:820-847` ✓、yield pc 写 `:4741-4745` ✓、station setup `:4677` ✓、spawn 帧初始化 `:3174` ✓）。

LLVM inliner 的两条**硬性** `NeverInline`（极小真程序 + `-pass-remarks-missed=inline` 实测 ✓）：

| 被调方含 | LLVM 原话 | 结果 |
|---|---|---|
| `indirectbr` | `uninlinable pattern (indirect branch)` / `should never be inlined (cost=never): indirect branch` | 不内联 ✗ |
| 只有 `blockaddress` | `should never be inlined (cost=never): blockaddress used outside of callbr` | 不内联 ✗ |
| **两者皆无** | `inlined into … with (cost=-30, threshold=337)` | **内联成功** ✓ |

* ⇒ 我们的 actor **两条全占** ✓ ⇒ **z_call 链的 actor→actor 内联今天被 LLVM 禁掉** ✓（限制**只在被调方** ✓；调用方带 indirectbr 不影响 ✓ —— 已实测 ✓）。
* **"成熟编译器用 switch" 的准确版本** ✓：**部分成立** ✓ —— 不是"switch 更快" ✗，而是 **switch（稠密、且 N 小）不产生 `blockaddress`/`indirectbr`** ✓ ⇒ ① 可被内联 ✓、② CFG 变换（跳线/展开等）不再受限 ✓。
  ⚠️ **本工具链陷阱** ✓：Zig 自己的 `switch` 在稀疏/大 N 时会降成 `@__jmptab_* + indirectbr` ✗（我们 pre-opt IR 里见过 ✓）⇒ **我们必须用“从 0 连续”的稠密 case** ✓；N 小的时候 LLVM 走**比较链**（无表 ✓），N 大时生 rodata 跳表（8 B×N ✓）—— 这是**已知且接受**的代价 ✓（用户口径 ✓：**内存优势指的不是这个** ✗，见 §0.1 ✓）。

### 0.1 内存优势 = **z_fn 的 frame/task 内存** ✓（用户口径 ✓）

* ① **pc 位宽收缩** ✓（**直接、确定、必到手** ✓）：稠密序号 ⇒ 位宽 = ⌈log2 N⌉ ⇒ 可把 pc 从 `u32` 降到 `u8`/`u16` ✓ ⇒ **每帧净少 2–3 字节** ✓，且小槽更易与邻槽合并（今天 census 里 padding 0.9 槽/例 ✓）⇒ 这是本次**必须拿到手**的内存收益 ✓，落地后用 `work/tools/frame-bytes-census.py` 对账 ✓。
* ② **内联 ⇒ 帧槽提升进寄存器** ✓：跨 actor 边界的调用消失后，LLVM可把原先不得不落内存的槽提升 ⇒ **内存流量下降** ✓；⚠️ 但**布局字节是 pass 自己的决定** ✗ ⇒ 除非后续让 pass 相应减配 ✓，否则 census 的 `frame_bytes` 预期**不变** ✓ —— 这一点必须如实报 ✓，**不许当成已到手** ✗。
* ③ **整条生命周期可见时，任务内存 → 0** ✗（**未证实** ✓）：若 `spawn`+`drive` 在同一函数内被内联（dogfood 式 ✓）且逃逸分析看穿 `Allocator` 接口 ✓，分配/释放可能整体消失 ✓ ⇒ **仅作候选** ✓，先不当承诺 ✓，在步骤 0 预研里量 ✓。
* ⇒ **验收口径** ✓：① “**真的少字节**” ✓；② 报“流量↓ / 布局不变（附证据）” ✓；③ 报“能 / 不能 + 证据” ✓。

## 1. 设计（建议 ✓，施工时按代码现状微调 ✓）

1. **pc 语义变更** ✓：字节偏移 → **稠密序号** ✓（**0 = 入口/首段** ✓，1..N−1 = 各恢复点 ✓；延续今天"pc=0 即首段"的约定 ✓）。
   * 编号来源 ✓：`plan.cont_label` 已经给每个站/恢复点定了 label ✓ ⇒ 在同一处按**确定性顺序**分配序号 ✓ 并保留一张 `序号 ↔ label` 表 ✓（校验用 ✓）。
2. **pc 写点** ✓：`z_labeladdr + sub + trunc + store`（4 条 ✓）⇒ **常量 `store`（1 条 ✓）** ⇒ 每次 park 省 **3 条** ✓。
3. **入口派发** ✓：`load pc` → **`.switch_br`**（Air 已有 ✓，稠密常量 case ✓）⇒ **不取任何 blockaddress** ✓、**无 `indirectbr`** ✓。
   * 需要先确认 ✓：pass 能否直接发出带 **case 常量**的 `.switch_br`（`Air.SwitchBr` 的 payload 形状 ✓）；若不便 ✓，退路 = 自建比较链（`br`/`icmp` ✓，N 小时本来也是这个形态 ✓）。
4. **校验 ✓（不许丢 ✓）**：今天 `z_indirectbr` 带 `ids_len` + id 表 ✓（保证"每个恢复点都在表里"✓）。新方案要等价物 ✓：`switch` 的 case 集合 == 该函数全部恢复点集合 ✓（数量 + 序号连续 ✓），否则拒绝（decline ✓ 而不是静默 ✓）。
5. **可删/可留** ✓：
   * 应删 ✓：pc 的 `labeladdr` 算术 ✓、`indirectbr` 派发合成 ✓、`z_labeladdr` 若无他用（核对 `:771` ✓）⇒ 退役 ✓。
   * 建议**暂留** ✗：AIR tag `.z_indirectbr`（pass 合成专用 ✓，codegen 不见它 ✓）⇒ 退役是纯清理 ✓，**放到 switch 落地之后的独立提交** ✓（避免把两件事混在一个高风险提交里 ✓）。
6. **不动的东西 ✓**：三档阶梯（站/容器/yield ✓）、帧版式 ✓（`pc` 仍是 u32 ✓ ⇒ **帧字节预期不变 ✓**）、cancel/rewind 的**语义** ✓（只换 pc 的编码 ✓）。

## 2. 施工顺序 ✓

* **步骤 0(便宜预研 ✓,建议先做 ✓)**:不写 200 行 ✓ -- 在**真 IR** 上按调研档 V2 的方式**抹掉派发**(去掉 indirectbr + blockaddress ✓)⇒ 用 `-pass-remarks` 数**内联发生了多少** ✓、再比优化后的指令数/帧访问 ✓ ⇒ **先把“内联值多少”量化** ✓，再决定是否全量施工 ✓（用户要“都拿到手” ✓，那这个数字就是验收标准的一部分 ✓）。
  **同时量内存两题 ✓**：帧槽有多少被提升进寄存器（优化后 `load`/`store` 计数对比 ✓ = §0.1 ②）；分配/释放对是否整体消失（§0.1 ③ ✓）。
* **步骤 1** ✓：pc 稠密序号 + 序号表 + 写点改常量 store ✓（**先保持 indirectbr 派发** ✓ ⇒ 可单独验证 pc 语义 ✓：`declines=0` + 语料全绿 ✓）。
* **步骤 2** ✓：派发改 `.switch_br` ✓ + 校验 ✓（此刻 actor 应变为**可内联** ✓）。
* **步骤 3** ✓：清理（`z_labeladdr` ✓ / 派发合成 ✓ / 诊断行 ✓）。
* **步骤 4** ✓：门与钉子 ✓ —— 新增"派发形状"钉子 ⚠️：断言**生成 IR 里该 actor 无 `indirectbr`/`blockaddress`** ✓（这是本次的**核心不变量** ✓，必须能红能绿 ✓，按 tripwire 铁律**实测触发过** ✓）。既有三档钉子（`yield-slot-ladder` / `value-block-slot-ladder` / `zcall-result-three-tier` ✓）+ 第六关 census 必须全绿 ✓。
* **步骤 5** ✓：水线 —— Debug + **ReleaseFast** 语料 **492/492** ✓、reject **42/42 + 六关** ✓（两模式 ✓）、单测 57/57 ✓、`declines=0` ✓。
* **步骤 6** ✓：记档 —— `zpass-perf-baseline.md`（**`actor_insts` 应下降** ✓ = 3 条/次 park ✓；`frame_bytes` 预期不变 ✓；新增"内联计数"行 ✓）、术语表（新增"稠密序号派发" ✓ + 桥接 `z_indirectbr → 稠密 switch` ✓）、`zpass-roadmap.md` §17、本文升级为落地记录 ✓。

## 3. 风险与不变量 ✓（pc 是承重件 ✓）

* pc 被 **spawn 初始化 / yield park / station setup / cancel-rewind / 嵌套子各自 dispatch** 五处使用 ✓ ⇒ 改编码必须**同时**改齐 ✓；错的表现 = **卡住**或**静默错值** ✓（钉子/语料能抓 ✓）。
* `cancelrewind`（`tests/cancelrewind-comp-truncate.zig` ✓）：若它今天对 pc 做**算术/比较**（如截断/回退 ✓），必须逐一复核 ✓ —— **施工前先读它** ✓（本条是最大未知 ✗）。
* 恢复点数量多的大函数 ✓：N 大时 LLVM 生跳表 ⇒ 内存上可能**略增** ✗ ⇒ 实测记档 ✓（不回避 ✓）。

## 4. 起始姿势 ✓（压缩 context 后从这里接 ✓）

1. 读 `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1（证据 ✓）+ 本文 ✓。
2. 读码点 ✓：`z_lower.zig` 的 `:820-847` ✓、`appendZIndirectBr:3472` ✓、`:3174` ✓、`:4677` ✓、`:4741-4745` ✓、`plan.cont_label` ✓、以及 **cancel-rewind** 相关（`grep -n "rewind" z_lower.zig` ✓）。
3. 先做**步骤 0 预研** ✓（IR 抹派发 + remark 计数 ✓）⇒ 把内联收益量化后再开工 ✓。

---

## 5. 步骤 0 实测 ✓（2026-09-19 ✓，`tests/zcall-chain-result.zig` ✓，工具 = `work/tools/rewrite-dispatch-to-switch.py` ✓）

把真 IR 的派发按稠密 `switch` 重写（4 个 actor ✓）后跑 `opt -O3` ✓，与未改版本对比 ✓：

| 变体 | actor 存活 | 指令 | load | store | gep | 跨 actor 调用 |
|---|---|---|---|---|---|---|
| base（现状 ✓） | 4 | **86** | 10 | 13 | 12 | 4 |
| v1/v2（稠密 switch ✓） | **1** | **62**（−28% ✓） | 11 | 12 | 11 | **0** ✓ |

* **内联全链打通** ✓（`a`/`b`/`yield_leaf` 全被内联进 `job` ✓）；模块级 `blockaddress` **28 → 12** ✓、`indirectbr` **8 → 4** ✓（余下是 std 自己的 ✓）。
* **−24 条里 18 条是 pc 写点自己省的** ✓（每次 park 4 条 → 1 条 × 6 个 park 点 ✓）⇒ **即使没有内联，switch 本身就赚** ✓。
* ✗ **② 帧槽提升进寄存器：没发生** ✓（load+store 恒为 23 ✓）；✗ **③ 分配消除：没观察到** ✓ ⇒ 两项**只能记"未兜现"** ✓，不许写成收益 ✓。
* 两者默认档（`first` / `unreachable` ✓）结果**逐字相同** ✓。

## 6. 现状调研 ✓（改代码前 ✓，全部读码/实测 ✓）

* `pc` = 帧**字段 0** ✓（`z_frame_field_pc = 0` ✓ `:80`；帧版式注释 `:570`/`:697` ✓），类型 **u32** ✓；**帧类型由 pass 自己造** ✓（`zcu.z_frame_ty_of.put` `:6325-6326` ✓）⇒ ① pc 位宽**无需动 frontend** ✓。
* `pc` **写 3 处** ✓：spawn 写 0 ✓ `:3174-3176`（`zero_u32` ✓）、station 写 0 ✓ `:4676-4679` ✓、**唯一算地址偏移**的写点 `:4738-4745` ✓（`z_labeladdr` + `sub nuw` + `trunc` ✓）与 **yield 写点** `:4894-4898` ✓（同形状 ✓）。
* `pc` **读 1 处** ✓：`emitEntryDispatch:831`（唯一调用点 `:6259` ✓）→ AIR `z_indirectbr` ✓ `:3472-3481`（`ids_len` + ids = **结构校验** ✓）。
* **派发表装配** ✓ `:6255-6259`：`[0] ++ site 顺序的 cont_label` ✓ ⇒ **列表位置 = 稠密序号** ✓（与步骤 0 模拟的形状一致 ✓）。
* `cont_label` ✓ `:3551` / `:4208` = **AIR 标号**（全函数游标 ✓）✗ 不是稠密序号 ⇒ **另立 rank 表** ✓（不动它 ✓，它还要当 `z_br`/`z_condbr` 的目标 ✓）。
* **无 rewind** ✓（`z_lower.zig` 里 grep 不到 ✓）⇒ pc 不做回卷算术 ✓ —— 卡里最大未知 ✓ 解除 ✓。
* `switch_br` 支持途径 ✓：`.switch_br` 是标准 AIR tag ✓；payload = `SwitchBr{cases_len, else_body_len}` → **hint bags `⌈(N+1)/10⌉`** ✓ → 每 case `Case{items_len,ranges_len,body_len}` + items（`Inst.Ref` ✓）+ ranges + body（`Inst.Index` ✓）→ else body ✓（权威读者 = `Air.UnwrappedSwitch.iterateCases` ✓）。
* **RefWalker 无需改** ✓：`:1531-1536` 已覆盖 `.switch_br`/`.loop_switch_br` ✓（只换 operand ✓，extra 有意跳过 ✓ —— 与合成派发的形状一致 ✓）。
* `.unreach` 合成惯例已有先例 ✓ `:2392`（`.data = .{ .no_op = {} }` ✓）。
* ✗ **原子性更正** ✓：pc 序号 + 换 switch **必须同一提交** ✓（序号喂不了 `inttoptr` ✓；字节偏移当 `switch` case 是符号值 ✗）⇒ 原步骤 1/2 **合并** ✓。

---

## 7. 落地 ✓（2026-09-19 晚 ✓，一个提交 ✓）

* 步骤 0 预研（§5 ✓）⇒ 步骤 1+2 **原子落地** ✓：`FlatPlan.site_rank` ✓、`appendZSwitchBr`（hint bags + case 体一跳 + `unreachable` default ✓）、`resumePcRef`（常量 pc ✓）、pc 写点 **2 处 × 4 条 → 1 条** ✓、`appendZLabelAddr`/`appendZIndirectBr` 退役 ✓、`FrameAccess.base_idx` 整条 base 地址链删除 ✓、`flatCfgPlanAudit` 增 rank 稠密校验 ✓。
* ✗ **踩坑记录（往后要避 ✓）**：`appendZBr` 内部会 `addExtra` ✓ ⇒ 在拼 switch payload 期间调用它 = **payload 被插缝** ✗ ⇒ `CaseIterator` 越界（编译器崩 ✓）/ 27 例静默放弃 ✓ / 超时 ✓。**违反的是 `docs/conventions.md` §7.1 规范性写法第 4 步**（“全程 `Assume*`，不得再出现可增长的 `addExtra/append`” ✓）⇒ 已按规范重写（一次性 reserve + 全 `Assume*` ✓）并**新增连续性自检** ✓（`std.debug.assert(len == first_word + payload_words)` ✓）—— 现有两张网（`BodyBorrow` / `verifyLoweredAir`）查越界与容量 ✓，**查不出插缝** ✗。
* **水线** ✓：Debug **492/492** ✓、reject **42/42 + 七关** ✓、单测 **57/57** ✓、矩阵 **156/156** ✓、**ReleaseFast 492/492 + 42/42 + 七关** ✓、census 逐组与记档一致 ✓（帧字节 **Δ0** ✓）、新门双向实测 ✓。
* **仍需做的事（下一棒 ✓）**：① **pc 位宽自适应**（唯一确定省帧字节的一项 ✓，`pc` 占帧 24.3% ✓；帧类型已是 pass 自造 ✓）；② tag 清理（`z_labeladdr`/`z_indirectbr` ✓ 与 walker 里的覆盖条目 ✓，独立提交 ✓）；③ 调研档 §7 的待办①已由本次定案 ✓（无需再追内联拒绝机制 ✓）。

---

## 8. AIR z 指令复盘 + `z_labeladdr`/`z_indirectbr` 全链路退役 ✓（2026-09-19 深夜 ✓）

### 8.1 复盘表（AIR 里带 z 的 tag ✓ 逐个查发射者/消费者 ✓）

| tag | 发射者 | 消费者 | 结论 |
|---|---|---|---|
| `z_call`/`z_yield`/`z_spawn`/`z_resume`/`z_cancel`/`z_task`/`z_task_ty` | `Sema`（frontend 标记层 ✓） | `z_lower`（展开 ✓） | **LIVE** ✓ |
| `z_label` | `z_lower` `appendZLabel` ✓ `:3409` ✓ | `z_lower` 自身（块边界 ✓ `label_block` 表 `:5261`/`:5420` ✓）、`llvm.zig` `airZLabel` ✓ `:6158` + 契约检查 `:6140` ✓ | **LIVE** ✓ —— 它是 flat CFG 的 label 机制 ✓，`z_br`/`z_condbr` 的目标 ✓；**不产生** `blockaddress` ✓（LLVM 侧走 `getZLabelBlock` 惰性建 BB ✓） |
| `z_br`/`z_condbr` | `z_lower` `appendZBr`/`appendZCondBr` ✓ `:3481`/`:3495` ✓ | `z_lower` `successors` ✓ `:5207`/`:5212` ✓、`llvm.zig` `:5167`/`:5172` ✓ | **LIVE** ✓ —— 铁律“一切静态已知目标走 `z_br`/`z_condbr`，唯一动态形式是 `switch`” ✓ |
| `z_labeladdr` | ✗ **无**（旧 `appendZLabelAddr` 已随 switch 改造删除 ✓） | `z_lower` `verifyEmittedBody` `:5366` ✓、`llvm.zig` `airZLabelAddr` `:6174` ✓ | **DEAD** ✗ ⇒ 全链路退役 ✓ |
| `z_indirectbr` | ✗ **无**（旧 `appendZIndirectBr` 已删 ✓） | `z_lower` `successors` `:5218` ✓、`llvm.zig` `airZIndirectBr` `:6189` ✓ | **DEAD** ✗ ⇒ 全链路退役 ✓ |

结论：**死的只有 `z_labeladdr` + `z_indirectbr`** ✓；`z_label`/`z_br`/`z_condbr` 是跳转骨架必须留 ✓（它们的 LLVM 侧 = 真 `br` + 惰性 BB ✓ 构造。

### 8.2 退役清点（全链路 ✓ 一个提交 ✓）

仓库级 `grep`（`work/zig-src/src/**` ✓ + `docs/` ✓ + `tests*` ✓ + `work/tools` ✓）：

1. `Air.zig` ✓：tag 声明 ×2 ✓、payload `ZLabelAddr`/`ZIndirectBr` ✓、表 ×4（`typeOf` 的 ty_pl 组 ✓ / noreturn 组 ✓ / 纯值标记组 ✓ / `mustLower` 组 ✓）、注释若干 ✓。
2. `z_lower.zig` ✓：`RefWalker` 的 extra 形状表 ×3（`:1366`/`:1498`/`:1561` ✓）、`successors` 的 `.z_indirectbr` 臂 ✓、`verifyEmittedBody` 的 `z_labeladdr` 特判 ✓。
3. `codegen/llvm.zig` ✓：分派臂 ×2 ✓、`airZLabelAddr`/`airZIndirectBr` 函数 ×2 ✓、注释若干 ✓（`z_label_bbs` 保留 ✓ —— `z_label` 仍需惰性建 BB ✓）。
4. 后端哨兵列表 ×7 ✓（x86_64/wasm/riscv64/sparc64/`codegen/c.zig`/aarch64 `Select` ✓）、`Air/Liveness.zig` ×2 ✓、`Air/Liveness/Verify.zig` ✓。
5. 文档 ✓：`conventions.md`（命名清单 ✓）、`zpass-final.md` ✓、`zpass-glossary.md` ✓、`zpass-roadmap.md` ✓、`zpass-open-issues.md` ✓。

### 8.3 验收水线

`ast-check` ✓ → build ✓ → **抽样** ✓ → Debug 全量 492 ✓ → 七关 ✓ → 单测 57 ✓ → 矩阵 ✓ → `git diff` 自审 ✓ → 提交 ✓。

---

## 9. ① pc 位宽自适应 ✓（已实现 ✓ / **待裁定** ✗ —— 卡住两条测试的对齐假设 ✓）

### 9.1 已实现（工作区未提交 ✓ HEAD 仍绿 ✓）

* `pcSlotType(site_count)` ✓：pc 最大值 = 站点数本身（0 = 入口 ✓ rank+1 ✓）⇒ `≤255` 用 `u8` ✓ / `≤65535` 用 `u16` ✓ / 否则 `u32` ✓；`FlatPlan.pc_ty` ✓ 在装配时定下 ✓（`z_lower.zig` ✓）。
* 帧首槽类型跟着走 ✓（`FrameLayout.appendPc(gpa, pc_ty)` ✓）；`BaseRefs` 带 `pc_ty`/`pc_ptr_ref` ✓（旧的 `u32_ty/ref/zero_u32/u32_ptr_ref` 已收掉 ✗ 死码 ✓）；`emitFrameAccess`/`emitEntryDispatch`/`appendZSwitchBr`/`resumePcRef` 全参数化 ✓。
* **父子帧宽度一致靠帧类型取** ✓（父不能猜子的站点数 ✗）：spawn 写子帧 pc=0 用 `frame_ty.fieldType(pc)` ✓、station 写子帧 pc=0 用 `site.child_ty.fieldType(pc)` ✓。
* 新单测 `pc slot type narrows to the widest rank…` ✓（0/255⇒u8 ✓、256/65535⇒u16 ✓、65536⇒u32 ✓）。
* **实测收益 ✓**（矩阵 156 例 ✓）：`frame_bytes` **8604 → 8072（−532 / −6.2% ✓）**；`actor_insts`/`actor_blocks` **Δ0 ✓**（14709? ✗ 14109 ✓ 与 4201 不变 ✓）；矩阵 156/156 全绿 ✓。

### 9.2 ✗ 卡住点：两条测试钉住的“偶然对齐”消失了

`tests/aligncast-cross.zig` ✓ + `tests/aligncast-u8ptr-cross.zig` ✓ 在 Debug 下 **panic: incorrect alignment** ✓：

```zig
var arr: [8]u8 = [_]u8{0} ** 8;          // 类型对齐 = 1
const pa: *align(4) u8 = @alignCast(&arr[0]);   // 断言 4 对齐（以前恰好成立 ✓）
```

* **机制 ✓**：以前帧首槽是 `u32` ⇒ 局部组从 **4 对齐**基址开始 ✓（**偶然** ✓ —— 对齐来自 pc 那 4 字节 ✗，不是来自 `[8]u8` 的类型 ✓）；pc 变 1 字节后该槽落到 offset 1 ✗ ⇒ Debug 的 `@alignCast` 安全检查（正确地 ✓）报 “incorrect alignment” ✗。
* **这两条测试的意图不是对齐** ✓（注释自述：自引用指针跨挂起存活 ✓ + `has_align` 提升判据 ✓）—— 对齐只是它们的“载体” ✓，而那个载体过去是靠版式巧合 ✓。
* **为什么不能我自己改测试** ✗：`AGENTS.md` 明确——改测试钉住的东西需用户确认产品决定 ✓ 或先向用户陈述“测试已陈旧”的论证 ✓。

### 9.3 三个选项（等裁定 ✓）

| 选 | 做法 | 帧字节 | 代价 |
|---|---|---|---|
| **A（推荐 ✓）** | 接受对齐变化 ✓；把两条测试的局部声明成它们真正需要的对齐：`var arr: [8]u8 align(4) = …` ✓（意图/形状不变 ✓，从“偶然成立”变成“保证成立” ⇒ **测试更硬** ✓） | **−532 B** ✓ | 释出一条“偶然保证” ✗（用户已裁定不必顾虑兼容性 ✓） |
| **B** | 保持局部组 4 对齐（等于给 pc 补 3 字节） | Δ0 ✗ | 放弃收益 ✗ |
| **C** | 布局时逐个槽比对“窄化前后对齐不降”才用窄 pc | 部分 ✓ | 为保留偶然行为加机器 ✓，复杂度↑ |

裁定后待办（两步 ✓）：A ⇒ 改这两行 + 全量重跑（Debug/ReleaseFast ✓）+ 矩阵 + census 记档 ✓ + perf-baseline 新行 ✓ + 提交 ✓；B/C ⇒ 按选项改回/加门 ✓。

---

## 10. ① 执行中挖出的既有缺陷 ✗：**声明式对齐在提升进帧后丢失** ✓（待下一棒 ✓）

### 10.1 证据（实测 ✓）

* A 已落地一半 ✓：`tests/aligncast-cross.zig` 加 `align(4)` 后 **PASS** ✓（该例 `arr` 留在栈上 ✓）。
* `tests/aligncast-u8ptr-cross.zig` 加 `align(4)` 后 **仍 panic** ✗：`debug z_lower` 帧版式 = `pc=1 params=0 locals=8 spills=8 total=24` ✓ ⇒ `arr` **进了帧** ✓，panic 在**首次入口、yield 之前** ✗（`@alignCast` 那行 ✓）⇒ 帧槽偏移是 1 ✓。
* 探针 `tests-probe/frame-align-32-cross.zig` ✓（新 ✓）：`var arr: [8]u8 align(32)` 跨挂起 ✓ ⇒ 实测 **`MISALIGNED before=1 after=1`** ✗。

### 10.2 机制（回答用户提问 ✓）

* **按类型对齐是对的** ✓：params / spills / 局部槽在帧里都保持各自类型的 `abiAlignment` ✓（帧是 tuple ✓，Zig 布局照算 ✓）；带对齐的**类型**（向量、`align(N)` 结构体）也跟着类型走 ✓。
* ✗ **丢的是“绑定上的 `align(N)` 覆盖”**：`var x: T align(N)` 的 N 属于**指针类型**（AIR 里 `*align(N) T` ✓，`ptrAlignment` 可查 ✓），而帧 tuple 的字段对齐只取**字段类型** ✓（`TupleTypeInit` = types+values ✓，**没有** `field_aligns` ✗ —— struct 有 ✓，tuple 没有 ✗）⇒ 覆盖被无声丢弃 ✗。
* **与 ① 无关 ✓（既有缺陷 ✗）**：以前 locals 从 offset 4 起（被 u32 pc “借”出 4 字节 ✓）⇒ `align(4)` 侥幸成立 ✓，但 `align(32)` 一直是假的 ✗（offset 4 ⇒ `%32=4` ✗）。① 只是取消了“借来的 4 字节” ✓，把 `align(4)` 也拉进了同一个坑 ✓。

### 10.3 修法（推荐 ✓，未开工 ✗）

**Route 10 = padding + 帧需求对齐表 + 发射期 tripwire** ✓（保留 tuple ✓ 改动最小 ✓）：

1. `FrameLayout` 记 `offset: u64` + `required_align: u32` ✓；`appendSlot` 多收一份 `SlotShape{size,align}` ✓（由调用方用 pt 算 ✓，**单测仍传字面量** ✓ 保住现有 4 个布局单测 ✓）。
2. 新入口 `appendLocalAligned(ty, shape, declared_align)` ✓：当 `declared > align` 时先插 `[k]u8` padding 使偏移 ≡ 0 (mod declared) ✓；`required_align = max(…)` ✓。
3. **帧基址** ✓：`alloc_align`/`frame_off` 已由 pass 自算 ✓（`:2969-2978` ✓）⇒ 新增 `zcu.z_frame_align_of`（以**帧类型**为键 ✓，与 `z_frame_ty_of` 同点注册 ✓）供 **spawn 侧** `frame_align = max(type align, table)` ✓；**子帧**同理 ✓（station 侧按 `site.child_ty` 查 ✓）+ 子区 padding ✓ ⇒ 保证 `base + child_off ≡ 0 (mod C)` ✓（传递性靠每个 actor 自含其 callee 需求 ✓）。
4. **tripwire** ✓：帧类型建好后，对每个超额对齐局部断言 `frame_ty.structFieldOffset(idx,zcu) % declared == 0` ✓（`Type.structFieldOffset` ✓ 已有 ✓）⇒ 不符就 `flat cfg decline step=frame-align` ✓（宁拒不错 ✗）。
5. 备选 **Route 1**（frame 改匿名 struct 带 `field_aligns` ✓，语义更纯 ✓ 但类型身份 + 构造面全变 ✗，风险高 ✗）。

### 10.4 待办

* 落地 Route 10 ✓ ⇒ 探针转正入 `tests/`（`frame-align-32-cross` ✓）+ 两条 aligncast ✓ 全绿 ⇒ 全量两模式 + 七关 + 矩阵 + census + 记档 + 提交 ✓。
* ✗ **否则**：`aligncast-u8ptr-cross` 得再换断言形式 ✓（需再裁定 ✗）。

---

## 11. 裁定 ✗→✓：**Route 10（padding）作废** ✓，改走 **Route A = 对齐载体类型** ✓（用户裁定 ✓ 2026-09-19 ✓）

### 11.1 为什么 padding 不可用 ✗（实测代码证据 ✓）

* `InternPool.zig:4128`：`hasReorderedFields(s) = (s.layout == .auto)` ✓ ⇒ **tuple 也是 auto** ✓ ⇒ 命中重排 ✓。
* `target.zig:882`：`.field_reordering` ⇒ `.stage2_llvm` = **true** ✓。
* `Sema.resolveStructLayout`（`:35473-35505` ✓）：`if (hasReorderedFields())` ⇒ `mem.sortUnstable(runtime_order, AlignSortContext)` ✓ = **按字段对齐降序重排** ✗。
* ⇒ padding 字节（align 1 ✗）会被排到末尾 ✗ ⇒ 静默失效 ✗。`Sema.zig:35480` 附近的 TODO 还写着“将来可能连 tuple 一起重排” ⇒ **不得赌声明序** ✗。

### 11.2 为什么不能“直接造带 field_aligns 的 struct” ✗（表示法边界 ✓）

* struct/union 的 key = `NamespaceType` ✓（`:2169` ✓：`declared{zir_index, captures}` / `generated_tag{union}` / `reified{zir_index, …}` ✓）⇒ **声明寻址** ✗ ⇒ pass 无 ZIR inst ✗。
* tuple 的 key = `tuple_type: TupleType` ✓（`:2027` ✓），hash 直接混元素类型 + 值 ✓（`:2838-2841` ✓）⇒ **内容寻址** ✓ ⇒ pass 可造 ✓。
* 根本原因：容器可自引用 + 有 namespace/decl/Nav + `WipNamespaceType` 惰性填充 ⇒ 身份必须早于字段 ✓；tuple 不可命名 ⇒ 元素必然已解析 ✓。
* `WipNamespaceType.finish(ip, namespace)` **不收字段** ✗（`:8834` ✓）；`StructTypeInit` 只有 `any_aligned_fields: bool` ✗（`:8864` ✓）；`UnionTypeInit` 有 `field_aligns` ✓ 但 key 仍需 ZIR ✗（`:8652` ✓）。

### 11.3 Route A 机制 ✓（✗ 2026-09-19 被 §12 的 Route B 取代 ✓ —— 载体方案作废 ✗，保留作为备选记录 ✓）

**核心**：把对齐做进**字段的类型** ✓，而不是偏移 ✓。未对齐槽的字段类型改为**载体类型** ✓：

* `k = ceil(abiSize(T) / 8)` ✓；载体 = `k == 1` ⇒ `*align(N) T` ✓ / `k > 1` ⇒ `[k]*align(N) T` ✓（数组对齐 = 元素对齐 = N ✓，size = 8k ≥ size ✓）。
* 造载体 API ✓：`pt.ptrType(.{ .child = T.toIntern(), .flags = .{ .alignment = Alignment.fromByteUnits(N) } })` ✓（ZIR-free ✓，`PerThread.zig:3522` ✓）；`k > 1` 再包一层数组 ✓。
* **帧基址自动正确** ✓：`frame_ty.abiAlignment` = max 字段对齐 = N ✓ ⇒ spawn 的 `alloc_align`/`frame_off` ✓ 与 station 的 `step=child-type-align` ✓ **一律不改** ✓。无需 `z_frame_align_of` 表 ✗，无需 tripwire ✗。
* **访问指针类型** ✓：`appendFieldPtr(ptr_ty_ref, …)` 的 `ptr_ty_ref` 由 pass 给 ✓（现为 `naturalPtrType(intended_ty)` ✓）⇒ 载体槽改成 `*align(N) T`（T = 局部自己的类型 ✓）即可 ✓ - 版式真的到位 ✓，claim 为真 ✓，LLVM 侧体现为 `load/store align N` ✓。**不需要额外 bitcast** ✓（LLVM 不透明指针下 ptr→ptr bitcast 恒等 ✓；若某处不便推导对齐，可用 `appendBitcast` ✓，先例 `:4787`/`:4815` ✓）。
* **识别 declared align 的正解** ✓：alloc 的结果指针类型 ✓ `dataOf(sema, inst).ty.toPtrType().ptrAlignment(zcu)` ✓（`llvm.zig airAlloc:9875` 证明对齐就在该类型上 ✓）。
* **载体→T 的反推** ✓（访问点无需旁表 ✓）：帧字段类型 == intended ⇒ 非载体 ✓；否则:字段是指针 ⇒ `ptrAlignment` ✓ / 字段是数组 ⇒ `childType.ptrAlignment` ✓。

### 11.4 待办（✗ 已被 §12 取代 ✓）

1. 定位 alloc 晋升点（帧 locals 列表 ✓ ~`:5926+` 与 entry-zone alloca 点 `:5939` ✓）⇒ 加 `carrierTy(pt, T, N)` 助手 ✓ 并在 `N > T.abiAlignment` 时用载体 ✓（entry-zone alloca 处也要 ✓，否则栈 alloca 仍偏 ✗）。
2. 局部槽访问点 ✓（`:4638` `blockPtr` ✓、`:4650` `deliveryPtr` ✓、`:6169`/`:6252`/`:6298`/`:6313`/`:6345` 序言/参数/溢出/station/yield ✓）⇒ 指针类型按 §11.3 规则取 ✓（只有 alloc 类槽可成载体 ✓）。
3. 探针 `tests-probe/frame-align-32-cross.zig` ⇒ 转正 `tests/frame-align-32-cross.zig` ✓；两条 aligncast ✓ 转绿 ✓。
4. **验证 bitcast/对齐无性能损失** ✓：对探针 `-femit-llvm-ir` 看 O3 后 IR ✓（应有 `align 32` ✓ 无残留转换 ✓）。
5. 取消 padding 机制 ✗（`SlotShape`/`offsets`/`end`/`required_align`/`padTo`/`requireAlign`/`appendLocalAligned` + 14 处单测 shape 参数 ✓ 已回退 ✓）。
6. 水线：build → 抽样 → Debug/ReleaseFast 全量 → 七关 → 矩阵 + census 记档 → `perf-baseline` 新行（① −532 B ✓）→ 提交 ✓。

---

## 12. 最终裁定 ✓（用户 ✓ 2026-09-19）：**Route B = 让 tuple 支持逐字段声明对齐** ✓（改上游 `InternPool` + `Type.zig` ✓，默认关 ✓）

### 12.1 为什么 ✗ A ✓ B

* tuple ✓：`Zcu.typeToStruct` 对其返回 null ✓（`Zcu.zig:4011` ✓）⇒ **无 `resolveStructLayout`** ✗ ⇒ 偏移在 `Type.structFieldOffset` 的 `.tuple_type` 分支即时算 ✓（声明序 ✓、无 runtime order ✓、今日无重排 ✓）；那条重排 TODO 正是因为“tuple 没地方存 runtime order” ✗。
* A（载体）依赖两条**实现细节** ✗：“访问指针类型由 pass 给” ✓ 与载体反推规则 ✓；B 把对齐做进**类型语义** ✓ ⇒ 上游将来给 tuple 加重排也不怕 ✓。
* B 额外收益 ✓：子帧槽可直接声明对齐（见 §12.4 ✓）⇒ `step=child-type-align` decline 可退役 ✓。

### 12.2 改动清单

1. `InternPool.zig`：
   * `TupleTypeInit` ✓ 加 `field_aligns: []const Alignment = &.{}` ✓；
   * `Tag.TypeTuple` ✓ 加 `any_aligned_fields: bool = false` ✓；
   * `getTupleType`（`:9087` ✓）容量 + **extra 末尾**追加打包对齐 ✓（struct 同款 `(n+3)/4` 个 u32 ✓）；
   * `TupleType` 视图（`extraTypeTuple` ✓）加 `aligns` 切片 ✓（偏移由 `fields_len` 推 ✓ ⇒ **flag=false 时旧 extra 逐字节不变** ✓）；
   * ⇒ **hash（`:2838` ✓）与 eql（`:3194` ✓）必须纳入 aligns** ✗ 否则撞 key ✗；`indexToKey` tuple 分支（`:2607` ✓）构造视图时带上 aligns ✓。
2. `Type.zig`：`Type.zig` 共 19 处 `.tuple_type =>` ✓，逐一判性质 ✓；布局相关至少：`abiSize`（`:320`/`:585`/`:1110` 之一 ✓）、`abiAlignment`（`:1498`/`:1726` 之一 ✓）、`structFieldAlignmentInner`（`:3305` ✓）、`structFieldOffset`（`:3365` ✓）⇒ 统一 `max(类型对齐, 声明对齐)` ✓；复核 `:3182`/`:3608`/`:3781` ✓。
3. `z_lower.zig`：帧版式装配处填 aligns ✓（只给超额本地槽 ✓ 其余 `.none` ✓，同 struct 的 `fieldAlign` ✓）+ **child 槽声明对齐 = max 子帧对齐** ✓；访问点**零改动** ✓。
4. LLVM 后端免改 ✓（聚合 LLVM 结构体走 `structFieldOffset` ✓ 同一分支 ✓）。

### 12.3 钉子与验证

* 新单测 ✓：带 align 的 tuple 上 `structFieldOffset` / `abiSize` / `abiAlignment` 的期望值 ✓；既有 4 个 frame-layout 单测保持 ✓。
* 探针 `frame-align-32-cross` 转正 ✓ + 两条 aligncast ✓ + 全量两模式 ✓ + 七关 ✓ + 矩阵/census 记档 ✓。
* LLVM 实测 ✓：探针 `-femit-llvm-ir` 看 `align 32` ✓ 且无多余转换 ✓。

### 12.4 child 槽（答复用户 ✓）：不是 union 类型 ✓，是**逻辑 union** ✓

* `maxUnionTy`（`:1172` ✓）只按 `abiSize` 挑**某个子帧类型本身** ✓（同尺寸取先到者 ✓，确定性 ✓；注释原话：“sized for the largest child frame and every station re-derives its own frame pointer by bitcast” ✓）⇒ pass 不造新类型 ✓，只复用子帧 tuple ✓。
  * **清理 ✓**：原实现同尺寸时还会比 `abiAlignment` ✗ —— 那是“槽的对齐只能来自载体类型”时代的余措 ✗；声明对齐通道（`child_slot_align` ✓）到位后，该 tie-break 对版式**零影响** ✗ ⇒ 已删 ✓（纯储水池语义 ✓）。
* 对齐三层 ✓：① 槽字段偏移 ≡ 0 (mod 槽类型对齐 ✓ 由 tuple 布局 ✓)；② 帧基址 ≡ 0 (mod `frame_align` ✓：`alloc_align = max(task_align, frame_align)` ✓ + `frame_off = alignForward(task_size, frame_align)` ✓)；③ ⇒ 子帧地址的对齐 = `min(槽对齐, …)` ✓ ⇒ **需要槽对齐 ≥ 子帧自身对齐** ✓ ⇒ 这就是 `step=child-type-align` guard 的由来（不满足则 decline ✗）。
* ✗ 缺陷：最大子帧**尺寸**优先 ⇒ “尺寸小但对齐大”的子帧会被拒 ✗ ⇒ **B 修掉它** ✓：给 child 槽挂上 `max 子帧对齐` 的声明对齐 ✓ ⇒ guard 退役 ✓。

### 12.5 落地记录 ✓（代码已绿 ✓，仅剩发布水线 ✓）

**改动文件**: `InternPool.zig` ✓（`TypeTuple{fields_len, flags.any_aligned_fields}` ✓ + `TupleTypeInit.field_aligns` ✓ + `getTupleType` 末尾打包 align ✓ + `Key.TupleType.aligns` ✓ + `extraTypeTuple` ✓ + hash/eql ✓ + 反射表白名单 ✓）；`Type.zig` ✓（`abiAlignmentInner` / `fieldAlignmentInner` / `structFieldOffset` 三处 tuple 分支 ✓）；`codegen/llvm.zig` ✓（tuple 分支改用 `t.fieldAlignment` + `packed` 保底 ✓）；`z_lower.zig` ✓（`FrameLayout.aligns` + `requireSlotAlign` ✓、alloc 槽读 `ptrAlignment` ✓、child 槽掛最严对齐并退役 decline ✓）。

**踩到的两个真问题** ✓：① `fieldAlignmentInner` 漏空对齐保护 ✗（无 align 的 tuple 是绝大多数 ⇒ 编译器 panic ✓ 已修 ✓）；② **LLVM 后端 tuple 分支自己走了一遍版式** ✗（`llvm.zig:3356` 原用 `field_ty.abiAlignment` ✗ 不看声明对齐 ⇒ 不给 LLVM 结构体插 padding ✗ = “帧基址对齐但槽偏移仍为 1” ✓ 已修 ✓）。

**证据** ✓：build OK（`0.15.2+ztask.b38801b9…` ✓ 日志 `build-0919-220933.log` ✓）；探针 `frame-align-32-cross` ✓ PASS（修前 `MISALIGNED before=1 after=1` ✗ ⇒ 修后 PASS ✓）；`aligncast-cross` ✓ + `aligncast-u8ptr-cross` ✓ PASS；探针已**转正** `tests/frame-align-32-cross.zig` ✓（`tests-probe/` 已清空至只剩 `zpass/` ✓）；**Debug 全量 493/493** ✓（日志 `run-tests-0919-221347` ✓）。

**未做（下一棒 ✓）**：ReleaseFast 全量 ✓、reject 42 + 七关 ✓（注意 `step=child-type-align` decline 已退役 ⇒ guard-coverage/allowlist 可能需同步 ✓）、单测 ✓、矩阵 + census 记档 ✓、`perf-baseline` 新行 ✓（① −532 B ✓ + B 的帧字节变化 ✓）、docs 收口 ✓（`docs/zpass-final.md` 帧层描述 = tuple 可挂声明对齐 ✓）、提交 + push ✓。

**收口水线结果 ✓（全部完成 ✓）**：ReleaseFast 全量 **493/493** ✓（`run-tests-0919-223003` ✓）；reject **42/42** + annotation ✓ + guard coverage **29/24/5** ✓ + audit 0 ✓ + ZIR lockstep ✓ + glossary `anchors=77 stale=0` ✓ + 三 ladder pin ✓ + 派发形状门 ✓（`run-reject-0919-223703` ✓）；**退役的 decline 不在任何门/用例内** ✓（guard 门只扫 `AstGen.zig`+`Sema.zig` ✓ 与 `z_lower` 的 `decline step=` 无关 ✓，`tests-reject/`+`tests/` 也无引用 ✓ ⇒ **无需改门** ✓）；单测 **58/58** ✓；矩阵 **156/156** ✓ + metrics **Δ 全 0** ✓（`frame_bytes` 8072 ✓ / `actor_insts` 14109 ✓ / `actor_blocks` 4201 ✓，`alloc_align` ∈ {8,16} ✓ ⇒ B 对本语料**版式中性** ✓）；census ✓（`run-tests-0919-224746` ✓：489 例 / 880 帧 ✓、组和 11.4 ✓、均帧 14.5 ✓、**pc 1.0 B/帧 = 8.7%** ✓、params 26.1% ✓ locals 32.7% ✓ spills 9.8% ✓ child 22.8% ✓、padding 3.0 ✓）；`docs/zpass-perf-baseline.md` 新增两行 ✓（§2.1/§2.2 已挂“已被取代”指针 ✓）；`docs/zpass-final.md` §5 新增“槽对齐”条 ✓。

**提交 ✓**：`69948cd5` ✓（`feat(zpass): carry declared alignment on frame slots and narrow the pc slot` ✓，10 文件 ✓ +398/−62 ✓，已推送 ✓）；基线表 §2/§3 的哈希补记见后继提交 ✓。

**负面对照 ✓（已跑完 ✓ 2026-09-20 凌晨）**：
* ① **child 槽声明对齐** ✓：把 `requireSlotAlign(slot, child_slot_align)` 的中和版编入（`.@"1"` ✓）⇒ `tests/frame-align-child-mixed.zig` **FAIL** ✗（实测 `child align(64) saw 4112` = `(16 << 8) | 16` ⇒ 帧内局部 `≡ 16 (mod 64)` ✗ —— 真·静默错位 ✓），而 `frame-align-32-cross` 仍 PASS ✓（归因干净 ✓）。
  * 附带发现 ✓：只在 `structFieldOffset` 里中和声明对齐 **不生效** ✗（4/4 仍 PASS ✗）—— 因为真正兑现版式的是后端 LLVM 走的那条路（`fieldAlignment` ✓）；⇒ **两个消费者里 `fieldAlignment` 是承重者** ✓，也让“取 `max`”这条加固更有价值 ✓。
* ② **`alloc_align = @max(task_align, frame_align)`** ✓：改回 `task_align` 后，GPA 下 4/4 仍 PASS ✗（分配器实际给的对齐强于请求 ⇒ 掩盖了过弱请求 ✗）；改用**敌意分配器**（`FixedBufferAllocator` + 光标先推 8 字节 ✓）⇒ `tests/frame-align-hostile-alloc.zig` **FAIL** ✗（实测 `before=8 after=8` ✗）⇒ **`@max` 确为承重** ✓。
  * 且 ✓：`tests/spawn-align-request.zig` **早已钉住**这条契约 ✓（`last_align >= vec_align` ✓，向量 16 > head 8 ✓ ⇒ 改成 `task_align` 会当场打红 ✓）。
* **结论 ✓**：两条“恒定 alloc_align”想法均**被实测否掉** ✓（用户已自主否掉该动机 ✓）；新钉子 `frame-align-child-mixed` / `frame-align-hostile-alloc` 均经**反向**验证敏感 ✓（钉子非空 ✓）。

**新钉子 ✓**：`tests/frame-align-child-mixed.zig` ✓ —— 父 `align(16)` 局部 ✓ + 两个子帧（`child_align64`：帧小、要求 64 ✓；`child_align8`：帧大（`[192]u8` ✓）、只要求 8 ✓）⇒ `maxUnionTy` 必选中**后者** ✗ ⇒ 对齐**只能**走声明通道 ✓（形状按版式算术挑：去掉声明通道则槽落在 offset 24 ✗ ⇒ `24 % 64 = 24` ✗）。实测 **PASS** ✓；全量 **494/494** ✓（`run-tests-0919-234010` ✓）。

**负面对照原计划 ✓（已完成 ✓，结果见本节上方 ✓；此段保留供追溯 ✓）**：① 把 child 槽的 `requireSlotAlign(slot, child_slot_align)` 换成 `.@"1"` ⇒ 预期该用例 **FAIL** ✗；② 把 `alloc_align = @max(task_align, frame_align)` 改回 `task_align` ⇒ 预期同样 **FAIL** ✗（= `max` **承重**的证明 ✓：`frame_off` 只保证偏移是 `frame_align` 的倍数 ✗，基址仍须分配器兑现 ✓）。
**清理/加固轮 ✓**（用户确认后做 ✓）：① `maxUnionTy` 只比 `abiSize` ✓（同尺寸取**先到者** ✓ ⇒ 与访问顺序无关 ✓），删掉旧 `abiAlignment` tie-break ✗（声明对齐通道到位后它对版式**零影响** ✗，纯储水池语义 ✓）；② `Type.zig` 三处 tuple 版式改「**`max(声明值, 类型自然对齐)`**」✓ ⇒ “声明 ≥ 自然”由版式**自证** ✓，不再依赖调用点 ✓（旧实现是**替换** ✗）；③ `llvm.zig` tuple 分支的 `packed` 保底随之变**死码** ✗（声明只能抬高 ✓）⇒ 删 ✓、恢复 `.normal` ✓。

**证据 ✓**：build `0.15.2+ztask.c30aac30…` ✓（日志 `build-0919-231305.log` ✓）；抽样 **7/7** ✓（对齐三钉子 + 三 ladder pin + `stress-bigframe-manylocals` ✓）；Debug 全量 **493/493** ✓（`run-tests-0919-231642` ✓）；矩阵 metrics **Δ0** ✓（8072 / 14109 / 4201 ✓）；census **逐组一致** ✓（`run-tests-0919-232325` ✓：489 例 / 880 帧 / 组和 11.4 / 均帧 14.5 ✓）；reject **42/42** ✓ rc=0 ✓ + annotation ✓ + guard 29/24/5 ✓ + audit 0 ✓ + lockstep ✓ + `anchors=77 stale=0` ✓ + 三 ladder pin 不变 ✓ + 派发形状门 ✓。
