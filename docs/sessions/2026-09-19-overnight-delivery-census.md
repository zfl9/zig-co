# 2026-09-19 通宵：投递三档阶梯的度量（含 phase-2 指令数基线）

> 性质：**度量记录 + 下一步草图** ✓（不是会话流水 ✓）。判据：spec `docs/zpass-final.md` ✓、
> `docs/unified-frame-and-lowering.md`（省略层判据 ✓）、`docs/zpass-roadmap.md` §17 ✓。
> 起因 ✓：用户 2026-09-19 裁定目标形态 = **直投（0 槽）→ 栈槽 → 帧槽** 三档阶梯 ✓，
> 并批准先测再定 ✓。**本轮只测，未改投递行为** ✓。

---

## 1. 本轮落地（**行为中立** ✓，且按诊断政策**永久保留** ✓）

`work/zig-src/src/z_lower.zig`：

* 新增 `flatCfgStationReadsStayInRun` ✓ —— 判据 = **站结果的所有读是否都与它在同一次运行内** ✓
  （`!refs.ok` ⇒ 一律返回 false ✓，保守侧 ✓）。
* 新增普查行 ✓（`flatCfgEmitPlan` 的帧版式收口后 ✓，每个 z_fn 一行 ✓）：
  `flat cfg station delivery: direct={d} slot_same_run={d} slot_crossing={d} same_run_bytes={d} crossing_bytes={d}`
* 口径 ✓：`direct` 取自 `marker_target.count()` ✓（= 已走**直投快路**的站 ✓）；
  `slot_*` 取自 `station_slot_req` ✓（= 走**槽路**的站 ✓）；`*_bytes` = 对应槽类型的 `abiSizeSema` 之和 ✓。
  `void` 结果、无消费者且无 bit 的结果**不在三个桶内** ✓（它们本就无需投递位置 ✓）。

复现 ✓（全量 485 例 ✓）：

```bash
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
grep -ho "slot_same_run=[0-9]*" work/log/run-tests-*/t_*.c.log | cut -d= -f2 | awk '{s+=$1} END{print s}'
# 四个键同法替换；帧字节分解仍用 python3 work/tools/frame-bytes-census.py
```

## 2. 结果 ✓（语料 485 例 / 481 个含站点的函数 ✓，站点结果合计 **262**）

| 桶 | 数量 | 占比 | 帧字节当量 |
|---|---|---|---|
| **direct**（连槽都不建 ✓） | 37 | 14.1% | — |
| **slot_same_run**（**阶梯第二档候选** ✓） | **153** | **58.4%** | **725 B** |
| **slot_crossing**（必须进帧 ✓） | 72 | 27.5% | 383 B |

⇒ 若第二档落地 ✓：可动 **725 B / 859 帧 ≈ 0.84 B/帧** ✓（帧均 17.3 B 的 ≈ **5%** ✓）。
**真收益大概率不在这几个字节** ✗ 而在：栈槽是普通 `alloca` ✓ ⇒ LLVM 的 SROA/mem2reg **有机会把值留在寄存器** ✓；
  **✗ 实测更正（2026-09-19 ✓，见 `sessions/2026-09-19-hardening-round.md` §1-③）：此假设已证伪** ✓ ——
  优化后 IR 里 `alloca` 与 store/load **依然存在** ✗；根因 = 每个 z_fn 必有标记 ⇒ 必有恢复点 ⇒ `indirectbr` ✓
  ⇒ **LLVM 不可能内联它** ✓ ⇒ 子 actor 里那次 store 永远看不见 ✓ ⇒ 中间档的真实收益**只有帧字节** ✓。
堆帧槽必须经指针真存真读 ✗（帧是堆上的 tuple ✓，LLVM 证不出它不逃逸 ✓ —— 因为子 actor 会写它 ✗）。**该假设未测** ✗（语料测不出 ✓）。

## 3. ⚠️ 踩坑记录 ✗（第一版谓词错了**整整一格** ✓，务必记住）

`FlatOrderWalk.seg_of` 的语义 = **“严格排在该指令之前的站点数”** ✓（`record` 先拍照、`stations.append` 后自增 ✓
⇒ **站点自身**落在第 k 段 ✓，而**紧跟其后的代码**落在第 k+1 段 ✓）。
第一版谓词写成“读的段 == 站点的段” ✗ ⇒ 把所有“调用之后马上使用”的正确形状全判成**跨挂起** ✗
⇒ 错报成 `direct=37 / slot_same_run=18 / slot_crossing=207` ✗。
**正确判据 = 读的段 == 站点段 + 1** ✓（即：同一次运行内 ✓、且中间没有第二个站点 ✓）。

## 4. 边缘口径（诚实标注 ✓）

* **语料带选择偏差** ✗：`tests/` 是“跨挂起专项” ✓ ⇒ 真程序里“结果只在本段用”的比例**应高于** 58% ✓（未测 ✓）；
* **`same_run` 不等于“永远是栈”** ✓：它只保证“写与读在同一次运行内” ✓ —— 子 actor 内部挂起**不影响** ✓
  （详见下节健全性论证 ✓）；
* 本普查是 O(指令数 × 站点数) ✓（与既有 `flatCfgAllocStaysOnStack` 同量级 ✓）；落地后它会成为**功能性判据** ✓ 而非纯诊断 ✓。

## 5. 第二档的健全性论证 ✓（落地前请复核这三条 ✓）

1. **写点** ✓：子 actor 只在它的 `.done` 返回路上经 user `return` 写结果指针 ✓（取消路不写 ✓，也无人读 ✓）；
2. **读点** ✓：判据要求所有读都在 `站段+1` ✓ ⇒ **写与读必然落在同一次运行内** ✓
   —— 即使子 actor 中途挂起多次 ✓：每次重驱都会在 `resume_k` **重新派生**该指针并重调子 actor ✓，
   而子 actor 的写发生在**最后一次**回到它之后 ✓，随后调用者立即在自己的下一段里读 ✓；
3. **前提** ✓：那个栈槽的 `alloca` 必须**支配** resume 入口 ✓（放在 z_main 的**入口区** ✓ —— 每次重驱都是
   一次全新函数调用 ✓ ⇒ 入口区的 alloca 必然先执行 ✓，然后 dispatch 跳 resume ✓ 才谈得上重调 ✓）。
   ⇒ 若把 alloca 放在站点所在的段内（dispatch 之后 ✓）就会**不支配** resume ✓ ⇒ 发射端 verifier 应当**响亮拒绝** ✓。

## 6. 落地草图 ✓（**已实施 ✓，2026-09-19 ✓；见 `docs/sessions/2026-09-19-delivery-ladder-landing.md` ✓**）

触点（都在 `flatCfgEmitPlan` 一条链上 ✓）：

1. **版式** ✓：`station_slot_req` 里 `same_run` 的站 **不再** `frame.appendLocal` ✓（另记一个集合 ✓）；
2. **合成槽** ✓：给每个这样的人造一条 AIR：`{ .tag = .alloc, .data = .{ .ty_pl = .{ .ty = (naturalPtrType(pt, slot_ty)).toIntern(), .payload = 0 } } }`
   ✓（`airAlloc` 只读 `typeOfIndex` 的指针类型取对齐 ✓ —— 见 `llvm.zig:9912` ✓；`Sema` 造 `.alloc` 亦为 `addTy(.alloc, ptr_ty)` ✓）
   ⇒ 用 `LowerWriter.append` ✓ 追加 ✓，**必须**落在 z_main 的**入口区** ✓（见 §5.3 ✓）；
3. **指针** ✓：把 `:5894` 一带的 `slot_ptr = appendFieldPtr(casted, slot)` ✓ 改成“帧槽用 field_ptr ✓ / 栈槽直接用该 alloca 的 ref ✓”，其余不变 ✓
   （`flatCfgPlaceReads` 与站点实参重链接**都只依赖指针值** ✓ ⇒ 两档共用一条代码路径 ✓）；
4. **排序** ✓：栈槽的 alloca 必须排在它的所有读之前 ✓（读是被**改写**成从该指针 load ✓ ⇒ 顺序由发射器按 AIR 序排 ✓）。

验收 ✓：`tests/` 全量 Debug ✓ + **ReleaseFast**（触及生命周期 ✓）+ 矩阵 `metrics` **前后对比**（`frame_bytes` 应↓ ✓、
`actor_insts` 不应升 ✓）+ reject 五关 ✓ + 至少一个新钉子 ✓（形状 = “结果同段多消费者” × “结果跨段” ✓
+ “子 actor 内部挂起多次后返回” ✓ —— 后者是 §5.2 的唯一非常规面 ✓）。

## 7. 本轮水线 ✓

| 项 | 结果 |
|---|---|
| tests 全量 Debug（含普查 ✓） | **485/485** ✓ |
| 形状矩阵 | **156/156** ✓（`no findings` ✓） |
| **phase-2 指令数基线** ✓（补齐台账欠账 ✓） | 156 例：`frame_bytes` 合计 **8932** / 均 **57.3** / 最大 **112**；`actor_insts` 均 **93.1**；`actor_blocks` 均 **20.8**（`work/log/run-gen-*/metrics.tsv` ✓，口径见 `gen-shape-matrix.py metrics` ✓） |
| 行为中立核验 ✓ | 帧字节三数与普查前**逐项相同** ✓（8932 / 57.3 / 112 ✓） |

> 指纹随源码变化 ✓；权威判据仍是 stale 守卫与上表 ✓。
