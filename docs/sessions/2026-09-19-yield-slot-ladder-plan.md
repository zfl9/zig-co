# 2026-09-19 深夜接力卡：`@yield` 结果槽走阶梯（查证已毕，施工待启）

> 状态 ✓：**已查证 ✓、未施工 ✗**。用户指示 ✓：“压缩后你先研究代码，然后开始实施” ✓。
> 触发 ✓：用户质疑我为文档写的断言「`yield_slot`（驱动投递）⇒ **必跨挂起** ⇒ 设计即应进帧 ✓」⸺ 结论：**用户是对的 ✓，我错了 ✗**。

---

## 1. 事实更正 ✓（三处代码为证 ✓）

| 步 | 谁做 | 代码位置 | 写进哪 |
|---|---|---|---|
| 1 | **驱动**（`@resume` / `@cancel` 合成） | `driveActorInner` ✓ `:2407-2421` ✓ | `state = .resuming` ✓ + 参数存进 **state union 的 `.resuming` 载荷** ✓（**不是** callee 帧槽 ✗） |
| 2 | **actor 自己的 resume head** ✓ | `emitYieldResumeHead` ✓ `:4614-4640` ✓（调用点 `:4893` ✓，紧跟 `cont_id` 标签 ✓） | 从 task 读载荷 ⇒ **`store` 进 `yield_slot`** ✓（`payload_load` → `slot_store` ✓） |
| 3 | 消费者 | `flatCfgPlaceReads` ✓（`:6174` ✓） | 从槽 `load` ✓ |

⇒ 槽的写者是 **actor 在续点上的一条 store** ✓（恢复后的同一次运行内 ✓）⇒ **跨挂起分析可用** ✓。
⇒ 原断言错在把“载荷带外投递” ✗ 误推广到“槽” ✗。
⇒ **待更正**：`docs/sessions/2026-09-19-delivery-ladder-landing.md:67` ✓（“后者必跨挂起 ⇒ 设计即应进帧 ✓，不动 ✓” ✗）＋ 检查 `hardening-round.md` / `roadmap §17` 是否有同源错述 ✗。

## 2. 为什么不能“直接读载荷”，而阶梯可行 ✓

* **不能省掉槽** ✗：载荷会被**下一次** `@resume` **覆盖** ✓ ⇒ 若消费者在下一次挂起之后读 ✓ 就会**静默拿到错值** ✗ ⇒ 续点上必须**复制一次** ✓（这正是 head 存在的理由 ✓）。
* **槽住哪可以判** ✓：写者（head store ✓）在 `seg_of(yield) + 1` ✓；读者 = 该 yield 标记的 **users** ✓ ⇒ **`flatCfgStationReadsStayInRun` 原样可用** ✓
  （`:4010` ✓，`run_seg = seg_of(marker) + 1` ✓、要求全部 user 同段 ✓、**与 marker 是站还是 yield 无关** ✓）＝ 用户说的“复用现有机制” ✓。
* 语义边界 ✓：同段 ⇒ **本机栈**（入口区 `alloc` ✓，重驱 = 新调用 ⇒ 每驱一份 ✓，且 head 必先 store ✓）；跨挂起 ⇒ **帧** ✓。
* 更高一档（**SSA 直投** ✓）仅在**读与 head 同体**时可能 ✓（跨 body 必落内存 ✓）⇒ 后续可选 ✗ 不贪 ✓。

## 3. 施工单 ✓（= 容器那轮的同一套 ✓，共 4 处 + 3 步）

**第 0 步（先量化 ✓）**：加普查行 ✓（`flat cfg yield slot: stack=… frame=… stack_bytes=… frame_bytes=…` ✓，用 `abiSizeSema` ✓ 与既有两行同款 ✓）⇒ 若同段比例 ≈0 ✗ 就停手 ✓ 不做无用功 ✓。
**第 1 步（落地 ✓）**：
1. **版式区** `:5903` ✓：`yield_slot_req` 循环 ⇒ 同段者 `writer.appendAlloc(naturalPtrType(pt, yield_ty))` ✓ + `z_main.append` ✓ + `yield_stack.put` ✓；否则 `frame.appendLocal` ✓（**保留现值** ✓）。
2. **发射区** `:6167` ✓：槽指针分两档 ✓ —— 栈档**直接复用 alloca ref** ✓（**不再 append** ✗ ⇒ 否则 `flat cfg decline step=emit-verify-duplicate` ✗ = 3 小时前刚踩过的同一个坑 ✓）。
3. **`emitYieldResumeHead`** ✓：参数由 **slot index** ⇒ **指针 ref** ✓（帧档现造 `field_ptr` ✓ / 栈档用 alloca ✓；store 仍留在 body ✓）。
4. 新 map `yield_stack` ✓ + `FlatCfgEmitter` 字段接线 ✓。
**第 2 步（证据 ✓）**：新钉子（同段 ⇒ 栈 ✓ / 跨挂起 ⇒ 帧 ✓）✓ + 门扩为**三用例** ✓（现有 `check-delivery-ladder.py` 的 `CASES` ✓ + `YIELD_CENSUS` ✓）；**实测必须响过** ✓（故意拆判据 ⇒ 红 ⇒ 还原 ✓）。

## 4. 实施前必须查清 ✓（用户点名：**循环** ✓）

* **`seg_of` 对回边的语义** ✓：段号是**静态**的 ✓ ⇒ 循环体只算一次 ✓ ⇒ 同一 marker **每次迭代**都执行 ✓ ⇒ “同段” = **同一迭代内**（要确认 ✓）。
* **最危险的一条 ✗**：读点若位于循环体内、marker **之前**（= 上一迭代的后继 ✓）⇒ `seg_of(reader) < seg_of(marker)+1` ✓ ⇒ 判据**会拒** ✓ ⇒ 保守**正确** ✓（要确认 ✓）。
* `@yield` 在循环里 ✓：同一 static marker 每迭代重进 head ✓ 重存 ✓（栈档每驱一份 ✓）；`value_free_yields` ✓、`yield_slot` 每 marker 一格 ✓。
* `z_call` 在循环里 ✓：`emitStation` 的 child 计数器 ✓（首次进入复位 ✓）；同一 body 多站 ✓。
* **head 是否支配读点** ✓：head 在 `cont_id` 之后 ✓、读点在分支/汇合体 ✓ ⇒ Zig 的 definite assignment ⇒ 读到即有值 ✓（要确认 ✓）。
* 零位宽 yield ✓（`value_free_yields` ✓ ⇒ 无槽 ✓，不受影响 ✓）；`@cancel` 不写 `.resuming` ✓（不进 head ✓）。

## 5. 水线要求 ✓（改 `work/zig-src/**` ⇒ 全量 ✓）

* 单测 ✓ `./work/run-unit.sh`（现有 4 个 + 新增 ✓）；tests **490/490** Debug **且** ReleaseFast ✓；reject **42/42 + 六关** ✓；矩阵 **156/156** ✓。
* 度量 ✓：`frame_bytes` **必须不劣** ✓（预期**下降** ✓）、`actor_insts` **不得升** ✓（栈档：`field_ptr` → `alloc` ✓ 一条换一条 ✓）；跑 `gen-shape-matrix.py metrics` ✓ 对比 `docs/zpass-perf-baseline.md` ✓ ⇒ **落地后追一行历史** ✓。

## 6. 当前坐标 ✓（压缩后从这里接 ✓）

* `HEAD = 65ecae9e` ✓（`docs: rewrite the project readme …` ✓），工作区 **CLEAN** ✓，`origin/master` 已同步 ✓。
* 本轮已完成并推送 ✓：`b6cca24a`（文档刷新 ✓）→ `aca40ca2`（性能基线记档 ✓）→ `4368ff6b`（单测首片 ✓）→ `88a9b56b`（ReleaseFast 最终树 ✓）→ `65ecae9e`（README 重写 ✓）。
* 未决（用户"暂不急" ✓）：发布口径 = tag `0.15.2` ✓ + 是否发产物 ✓。
* 关键位置 ✓：`yield_slot_req` `:5690` ✓ / `yield_slot` map `:5692` ✓ / 版式 `:5903` ✓ / 发射 `:6167` ✓ / head `:4614` ✓ / 判据 `:4010` ✓ / 容器档可抄的样板 = `block_stack` ✓（版式 `:5892-5898` ✓、发射 `:6168` ✓、`blockPtr` ✓）。
