# 2026-09-19 投递三档阶梯落地（`z_call` 结果：直投 → 栈槽 → 帧槽）

> 性质：**落地记录** ✓。判据：spec `docs/zpass-final.md` ✓、`docs/unified-frame-and-lowering.md`（省略层判据 ✓）、
> 前一轮度量档 `docs/sessions/2026-09-19-overnight-delivery-census.md` ✓（三桶占比 + 三条健全性论证 + 草图 ✓）。
> 用户 2026-09-19 裁定：**实现中间档** ✓（"实现中间档，收益看起来很不错" ✓）。

---

## 1. 结论 ✓

第二档（**栈槽**）已落地并进主干 ✓。判据 = 站的**结果读是否全在同一次运行内** ✓：

* **是** ✓ ⇒ 投递槽 = **入口区的 `alloca`** ✓（`station_stack` ✓）：不进帧 ✓、值可被 LLVM 直接提升到寄存器 ✓；
  （**✗ 2026-09-19 实测更正**：**不会**被提升 ✓，见 `2026-09-19-hardening-round.md` §1-③ ⇒ 本档收益仅为帧字节 ✓。）
* **否**（读跨了站点 ✓）⇒ 仍进**帧 `locals`** ✓（跨挂起必须 ✓）；
* **连槽都不要**（唯一消费者且形状可直写 ✓）⇒ 第一档**直投** ✓照旧 ✓。

**为什么栈槽在这里是健全的** ✓（§2 是核心论证 ✓）：`alloca` 在**入口区** ✓ ⇒ 支配每一个 continuation ✓
（重驱 = 一次全新调用 ✓，必然先跑入口区 ✓）；写发生在子 actor 的 `.done` 路上 ✓、读在其后的同一段 ✓ ⇒
**写读必在同一次运行内** ✓✓ —— 而"跨运行存活"正是帧唯一多买的东西 ✓，这条路不需要它 ✓。

## 2. 机制与触点（`flatCfgEmitPlan` → `FlatCfgEmitter`，4 处 ✓）

| # | 位置 | 动作 |
|---|---|---|
| 1 | 版式区 ✓ | 对每个站结果跑 `flatCfgStationReadsStayInRun` ✓ ⇒ 是者造一条 `.alloc` ✓ 追加进 `z_main` ✓（入口区 ✓）、记入 `station_stack` ✓；**不再** `frame.appendLocal` ✓ |
| 2 | 指针环 ✓ | `slot_ptr` = 栈档取 `alloca` 的 index ✓ / 帧档取 `field_ptr(casted, slot)` ✓ ⇒ **两档共用**同一条 `flatCfgPlaceReads` ✓（读改写 ✓ + 站点实参重链接 ✓完全复用 ✓） |
| 3 | `deliveryPtr` ✓ | 栈档直接返回 `alloca` 的 ref ✓（**不再 append 进 body** ✗ —— 见 §3 踩坑 ① ✓）；帧档不变 ✓ |
| 4 | 诊断 ✓ | 普查行升级为**按档报数** ✓：`flat cfg station delivery: direct=… stack=… frame=… stack_bytes=… frame_bytes=…` ✓（永久保留 ✓） |

新增 `LowerWriter.appendAlloc` ✓（`{ .tag = .alloc, .data = .{ .ty = ptr_ty } }` ✓，与 Sema 的 `addTy` 同形 ✓
—— 见 §3 踩坑 ② ✓）。

## 3. 两个踩坑 ✗（都是我自己造的 ✓，记录下来省下一轮 ✓）

1. **重复定义** ✗：我最初让 `deliveryPtr` 把 `alloca` 的 index 再 **append 进 `self.body`** ✗ ——
   如果该 body 就是 `z_main` ✓（绝大多数站 ✓），那就是同一个 index 出现两次 ⇒ 发射端 verifier 报
   `decline step=emit-verify-duplicate` ✓（112 例当场红 ✓）。帧档之所以没这个问题 ✓：它每次在 `deliveryPtr`
   里**新造**一条 `field_ptr` ✓（与入口区那条**不同**的指令 ✓）⇒ 不撞 ✓。
   **修法 = 栈档不 append** ✓（`alloca` 本就在入口区 ✓，支配性由 z_main 的先后顺序保证 ✓）。
   * 连带现象 ✗：拒降后 pass 会被**重试** ✓ ⇒ 第二次 survey 报 `decline step=decode` ✓（**是连带 ✓ 不是根因 ✓**）——
     排查时先修根因再复看 ✓。
2. **AIR 数据字段选错** ✗：`.alloc` 用的是 **`Data.ty`（裸字段，类型 `Type`）** ✓，不是 `ty_pl` ✗ ——
   `Air.zig` 的枚举文档写着 "Uses the `ty` field" ✓、`typeOfIndex` 对 `.alloc` 取 `datas[inst].ty` ✓、
   `Sema.Block.addTy` 亦为 `.data = .{ .ty = ty }` ✓。我写成 `ty_pl` ⇒ 编译期 libc panic
   `access of union field 'ty' while field 'ty_pl' is active` ✓（教训 ✓：**合成 AIR 前先读该 tag 的文档 + 找造它的既有代码** ✓）。

## 4. 证据 ✓

| 项 | 结果 |
|---|---|
| `tests/` 全量 **Debug** ✓ | **488/488** ✓（含新钉子 ✓） |
| `tests/` 全量 **ReleaseFast** ✓ | **488/488** ✓（栈槽触及生命周期 ✓ ⇒ 必跑 ✓） |
| reject + 五关 ✓ | **42/42** ✓ + annotation ✓ / guard `gaps=0` ✓ / borrow 0 ✓ / ZIR lockstep ✓ / glossary `stale=0` ✓ |
| 形状矩阵 ✓ | **156/156** ✓ `no findings` ✓ |
| 度量 ✓（156 例 ✓） | `frame_bytes` 合计 **8932 → 8876** ✓、均 **57.3 → 56.9** ✓、最大 112 不变 ✓；`actor_insts` 均 **93.1 不变** ✓、`actor_blocks` 均 **20.8 不变** ✓ |
| 新钉子 ✓ `tests/zcall-result-three-tier.zig` | 同段**两读** ⇒ `stack=1` ✓；**跨第二个站点**的读 ⇒ `frame=1` ✓；子 actor **挂起三次**后返回 ✓ 值正确 ✓ |

> 口径 ✓：主收益在 `tests/` 侧（度量档估 725 B ✓）；生成矩阵（156 例）里站结果本就少 ✓，故只掉 56 B ✓。
> `actor_insts` **不升** ✓ 是本轮"指令数不劣于基线"的判据 ✓（`field_ptr` → `alloca` ✓，一条换一条 ✓）。

## 5. 残留 ✗（诚实标注 ✓，不阻塞 ✓）

* **三档没有测试级 tripwire** ✗：档位只体现在**诊断行**与 `frame_bytes` 上 ✓ —— 若将来有人把栈档删掉 ✓，
  用例**不会红** ✗（与直投快路同类风险 ✓）。现观察点 = `work/log/run-gen-*/metrics.tsv` 的 `frame_bytes` ✓；
  若要真钉子 ✓，建议做成"带 tracer 跑一个专用用例 + 断言 `stack>=1`"的小门 ✓（未做 ✗，属新一轮 ✓）。
* `value_blocks`（block 结果槽 ✓）与 `yield_slot`（yield 恢复值槽 ✓）**曾无条件进帧** ✓ —— **两者现均已走本档阶梯** ✓（`block_stack` / `yield_stack` ✓）。
  **✗ 响亮更正（2026-09-19 ✓）**：本条曾写“**后者**（yield_slot）由**驱动投递** ⇒ **必跨挂起** ⇒ 设计即应进帧” ✗ —— **该断言是错的** ✓。
  实测（三处代码 ✓）：驱动只把 `@resume` 的参数写进 **`task.state.resuming` 载荷** ✓（`driveActorInner` ✓ `z_lower.zig:2407-2421` ✓）；
  **写槽的是 actor 自己的 resume head** ✓（`emitYieldResumeHead` ✓ `z_lower.zig:4623` 起 ✓，在 `cont_id` 正后方 ✓：从载荷 `load` ⇒ `store` 进槽 ✓）
  ⇒ 槽的写者是一条普通的**同一次运行内**指令 ✓ ⇒ 同一判据（`flatCfgMarkerReadsStayInRun` ✓）适用 ✓ ⇒ 已按阶梯落地 ✓。
  **唯一不可省的是“复制”本身** ✗：载荷会被下一次 resume 覆盖 ✓ ⇒ 跨挂起直读载荷 = 静默错值 ✗。详见
  `docs/sessions/2026-09-19-yield-slot-ladder-plan.md` ✓（结论 ✓、依据 ✓、施工单 ✓、循环风险面 ✓）。
* "栈槽可被 LLVM 提升到寄存器" ✓（当初的主要收益假设 ✗）**已测证：不会** ✗（同档 §1-③ ✓）；档位依据改记为**帧字节** ✓。

## 6. 下一步（若继续）

1. 直投快路与三档的**回归钉子** ✓（§5 第一条 ✓，可与 C3 那条合并做 ✓）；
2. `value_blocks` 是否也走阶梯 ✓（同一判据 ✓，收益小但要闭掉不对称 ✓）；
3. 出厂动作口径 ✓（用户待定 ✓）。
