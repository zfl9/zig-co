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
