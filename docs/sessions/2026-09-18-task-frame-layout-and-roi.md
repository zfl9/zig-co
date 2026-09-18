# 2026-09-18 Task 与 Frame 的成本账（逐字段 / 逐组）与 ROI

> 性质：**成本基线 + ROI 结论** ✓（回答"还剩多少优化空间" ✗）。判据：spec `docs/zpass-final.md` ✓、
> `work/zig-src/lib/std/ztask.zig` ✓、`z_lower.zig` 的 `FrameLayout` ✓、本机实测（`tests/` 483 例 ✓、
> `work/tools/frame-bytes-census.py` ✓）。

---

## 1. Task 头：**24 字节（常见情形）+ state 载荷** ✓

字段顺序即 spec 固定的索引 ✓（`z_task_field_*` 常量 ✓）：

| # | 字段 | 大小 | 用途 / 谁写谁读 |
|---|---|---|---|
| 0 | `meta: Meta` | 用户类型（测试语料里 = 空结构 = **0** ✓）| 用户 TCB ✓（`ztask_meta` ✓）|
| 1 | `canceling: bool` | **1** | 取消请求位 ✓；`@cancel` 写 ✓，leaf 读 ✓ |
| 2 | `state: union(enum){ running, yielded, resuming: ResumeArg, done: ResultType, canceled }` | **1 + 载荷**（`max(ResumeArg, ResultType)` 含自身对齐 ✓）| tag + 载荷 ✓；drive 读 ✓、`@yield` 写 ✓ |
| 3 | `entry` | **8** | 擦除的 actor 入口 ✓；`@spawn` 写 ✓、`@resume`/`@cancel` 读 ✓ |
| 4 | `frame_off: usize` | **8** | 帧起始偏移（已按帧对齐上取整 ✓）；**仅 `@spawn` 写** ✓、drive 只读 ✓ |

**实测** ✓（`tests/spawn-align-request.zig` ✓）：`head=24 task_align=8` ✓，载荷小时布局为
`canceling@0, state@1, 填充 0..8, entry@8, frame_off@16` ✓ ⇒ **24 字节里有 6 字节是填充** ✗。

**ROI** ✓：
* 重排/打包字段 ⇒ **省不到** ✗：结构自身对齐是 8（两个指针 ✓）⇒ 16 + 2 字节仍向上取整回 **24** ✓。
* 去掉 `frame_off`（−8 ✓）⇒ 需要"帧对齐有上界" ✗ —— 任意 `align(N)` 合法 ✓（`@Vector(4,u64)` = 32 ✓）
  ⇒ 不健全 ✗（这正是当初否决"drive 侧现算 `alignUp(task_size, 16)`"的同型论据 ✓）。
* `meta` 大小与 `state` 载荷大小由**用户类型**决定 ✓（不是实现可动项 ✓）。
⇒ **头已不可压缩** ✓（24 B + 载荷 ✓）。

---

## 2. Frame：均值 **17.3 字节** ✓（859 帧 / 480 例 ✓）

版式 = `{ pc, params, locals, spills, child }` ✓（`FrameLayout` 的组序号 `0..4` ✓，只追加不后退 ✓；
用词：曾用 `vars` / `spill-like` ✗，2026-09-18 夜统一为 `locals` / `spills` ✓，与 spec 帧字段名一致 ✓）。

| 组 | 每帧均值 | 占比 | 可动性 |
|---|---|---|---|
| `locals`（必须入帧的局部 ✓）| 5.0 | **30.1%** | **唯一局部杠杆** ✓ —— 其中 **194** 个是**保险 B 的误判** ✗（≈ 全部帧字节的 **11%** ✓）|
| `pc`（u32 ✓）| 4.0 | 24.3% | **不可动** ✗ —— 固定 4 B ✓，缩宽也仍占同一 8 字节字 ✓（分母小才显大 ✓）|
| `child`（子帧联合区 ✓）| 3.4 | 20.6% | **不可动** ✗ —— 本就只有一个共享槽 ✓（`appendChild` 断言 `!has_child` ✓）= 各被调者帧的 max ✓ |
| `params`（用户形参槽 ✓）| 3.0 | 18.1% | **不可动** ✗（见 §3 ✓）|
| `spill`（跨挂起值槽 ✓）| 1.1 | 6.8% | **已近地板** ✓（跨段值本来就少 ✓）|
| `carriers`（frame/task/result 三指针 ✓）| **0** | 0.0% | **死码** ✗（见 §4 ✓）|
| *padding* | 0.9 | — | ✗ |
| **合计** | **17.3** | 100% | — |

**每任务总占用** ✓ ≈ `24（头）+ 17.3（帧）+ 对齐填充` ⇒ 矩阵语料实测 `spawn_alloc` 均值 **57.3 B** ✓
（矩阵形状更重 ✓；`frame_off` 的 padding 也在其中 ✓）。

**ROI** ✓：剩余可动 ≈ **11% × 17.3 ≈ 1.9 字节/任务** ✗ ⇒ 在绝对量上**可忽略** ✓
（头 24 B 才是每任务的主项 ✓，而它不可压缩 ✓）⇒ **建议帧最小化到此收尾** ✓：
机制（同段留栈 ✓ + 保险 ✓ + 自然对齐 ✓ + tripwire ✓）已就位 ✓，余地 < 2 B/任务 ✓。

---

## 3. 参数槽：**结构性不可省** ✓（用户 2026-09-18 确认 ✓，附其论据 ✓）

* 实现侧构造性证据 ✓：站点按**硬编码位置算术** `1 + arg_pos` 把实参 store 进**调用者帧内的子帧区** ✓
  （`z_lower.zig:72`"param/spill slots always derive as 1+idx" ✓）；callee 从同址 load 回来 ✓；
  ABI 刻意丢弃 user args ✓（`llvm.zig:12942-12950` ✓ + `:9801-9818` 发 `undef` ✓）。
* 用户论据 ✓（已并入裁定 ✓）：**参数由 caller 提供，而 caller 无法知道 callee 内部如何使用它们**
  （是否跨越挂起 ✓）⇒ caller 必须把**全部**参数交出去 ✓，否则函数语义就不完整 ✗ ——
  "只有 1 个参数真正跨挂起" 也不例外 ✓ ⇒ **不给槽就没有传递通道** ✗ ⇒ 死结 ✓。
* 推论 ✓：除非改 ABI（你已裁定 3 尾指针 ✓、不动 `FuncType.param_types` ✓）⇒ **该项关闭** ✓。

---

## 4. 顺带发现：`carriers` 组是**死码** ✓（未实施清理 ✗，仅记账 ✓）

`FrameLayout.appendCarriers`（定义 ✓）与 `carrierBase`/`carrierFrame`/`carrierTask`/`carrierResult` ✓
**全都没有调用点** ✓（`grep -n appendCarriers carrierBase carrierFrame carrierTask carrierResult` ⇒ 只有定义 ✓）
⇒ 该组**从不被追加** ✓（这正是普查里 `carriers=0` 的原因 ✓）。
连带影响：`has_carriers` ✓、`spillBase()` 里“无 spills 时回退到 carriers”那支 ✓、
`advance(4)` 的 rank 5→4 顺序 ✓、以及 `z_lower.zig:1151` 的布局注释"carriersx3" ✓（已陈旧 ✗）。

**建议** ✓：按"删前必回溯使用者链 + 以编译器判决"的既有纪律清理 ✓（净减若干行 ✓、零行为变化 ✓）；
排期 = 与下一次触碰 `z_lower.zig` 的会话合并 ✓（本轮未动 ✗，见下文预算纪律 ✓）。

---

## 5. A3 `@shuffle`/`@splat`：**已支持（特定形状 ✓）+ 边界明确 ✓**，且**不再**被对齐阻塞 ✓

* **当前状态** ✓：`tests/vector-shuffle-splat.zig` ✓ **已在 `tests/` 且双模式全绿** ✓
  （本机 483/483 ✓）⇒ `@shuffle`/`@splat`/`@Vector` **跨挂起可用** ✓。
* **当初的阻塞原因（已结 ✓）**：item 23 的真因 = **帧槽指针声称的对齐超过运行期保证** ✗
  （帧当时出自 `spawn_alloc` 的 `[]u8` ✓）⇒ `82a3943a` 修（`frameSlotPtrType` align 1 ✓ + `RefWalker`
  的 `shuffle_one`/`shuffle_two` 两臂 ✓）✓；随后整类清查 ✓（`60e10144` ✓：全部改**自然对齐** ✓ + tripwire 反向钉住 ✓），
  根部修法也已落地 ✓（b1 分配基址对齐 ✓ + `frame_off` ✓）。
  ⇒ **对齐这条路已经走到头 ✓**：现在帧派生指针的声明**都是真的** ✓（谁少声称 ⇒ tripwire 当场 decline ✓）。
* **另有一因（历史 ✓，与对齐无关 ✗）**：更早一次尝试放行了**改名前的 `shuffle` tag** ✗ ⇒ **静默错码** ✗
  （错在 shuffle 首次执行处 ✓、与挂起无关 ✓；`z_lower.zig:1579-1582` 有记录 ✓）⇒ 纪律：**walker 分支与下行
  必须同时落地** ✗（D7 ✓）。
* **“const 绑定 ⇒ 优雅拒绝”已作废** ✗⇒✓（2026-09-18 夜**实测** ✓）：先前那句来自 `tests/vector-shuffle-splat.zig`
  的头注释 ✓，而它写于 `shuffle_one`/`shuffle_two` 两臂落地**之前**的过渡态 ✗。探针 ✓
  `tests-probe/shuffle-const-bound.zig`（去掉 `_ = &w;` 的纯 const 绑定形状 ✓）**PASS（40 ✓）**
  ⇒ 该形状**本就支持** ✓ —— `Air.typeOfIndex` 对两 tag 直接回答 `ty_pl.ty` ✓（`Air.zig:1700-1701` ✓），
  `RefWalker` 两臂也已在位 ✓ ⇒ **`@shuffle`/`@splat` 跨挂起没有剩余边界** ✓。
* **路线图 A3 行两次更正** ✓：原文“NYI” ✗（陈旧 ✓）⇒ 先改为“已支持 + 剩余边界” ✗ ⇒ **本轮实测后再更正为
  “已支持，无剩余边界”** ✓。

---

## 6. 小结（一句话）✓

**头 24 B 不可压缩 ✓、帧均值 17.3 B 中只剩 <2 B 可动 ✓** ⇒ 帧最小化的 ROI 已趋零 ✓；
剩下的只有**语言形状的覆盖面**（由探针逐例敲门 ✓ —— 本轮又关掉一格 ✓）与**清洁项**（carriers 死码 ✓）✓。

---

## 7. 探针转正与纪律自警 ✓

* **新钉** ✓ `tests/shuffle-const-bound.zig` ✓（探针 → 转正 ✓；`tests-probe/` 回到只剩 README ✓）：
  const 绑定的 `@shuffle` 结果跨挂起、**不**显式落槽 ⇒ 值照样进帧槽 ✓、挂起后读回正确 lane ✓（期望 40 ✓）；
  `tests/vector-shuffle-splat.zig` 头注释同步更正 ✓。
* **水线** ✓：`tests/` **484/484** Debug ✓（含新钉 ✓）；ReleaseFast 上一次全量 **483/483** ✓（`b726dcee` ✓）
  + 新钉单跑 **3/3** ✓（`shuffle` 子集 ✓）。
* ⚠️ **纪律自警（本轮我违反 ✗）**：新增用例后**不该**跑全量 ✗ —— `docs/conventions.md:82` 明写
  “纯注释/单用例改动用 keyword 过滤子集即可 ✓，全量只留给机制改动收口 ✓”；`docs/zpass-roadmap.md:76` 同口径 ✓。
  正确姿势 = `./work/run-tests.sh <kw>` ✓；**报数口径 = 上一轮全量 + 本轮 keyword 子集** ✓，
  而不是“为了拿一个新总数跑全量” ✗。已在 `docs/conventions.md` 就地补严 ✓。
