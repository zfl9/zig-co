# 2026-09-18 帧字节分解与 `no_segment` 结项（家里机器 ✓）

> 性质：**测量与查证记录** ✓ + **留给用户的方案选择题** ✓。判据：spec `docs/zpass-final.md` ✓、
> 台账 `docs/zpass-open-issues.md` ✓、路线图 `docs/zpass-roadmap.md` ✓。
> 接续自公司机交接 `docs/sessions/2026-09-18-handoff-evening.md` ✓。

## 0. 本机水线复验 ✓（编译器源码有变 ⇒ 必须重建 ✓）

构建（`./work/build.sh` 无参数 = 增量 auto ✓，指纹 `d6a502bb…` ✓，最后一版 ✓）：

| 套件 | 结果 |
|---|---|
| `tests/` Debug | **483/483** ✓ |
| `tests/` ReleaseFast | **483/483** ✓（公司机点名的补跑 ✓）|
| `tests-reject/` | **42/42** ✓ + `annotations=43 matched=43 mismatch=0 noann=0 nofile=0` ✓ |
| 守卫覆盖 / 审计 / 锁步 | `guards=29 covered=24 gaps=0 allowlisted=5` ✓ / `audit 0 findings (56 impure scopes)` ✓ / Data-FieldEnum 锁步 ✓ |
| 形状矩阵 | **156/156** ✓ |

⇒ 与公司机交接的数字**逐项一致** ✓。

---

## 1. 帧字节分解（新增诊断 ✓ + 新工具 ✓，行为中立 ✓）

**动机** ✓：C1 的下一步要靠"**帧里到底哪一组吃掉了字节**"来定 ✓，而不是靠印象 ✓（"先量再优化" ✓）。

**落地** ✓：

* `z_lower.zig` `flatCfgEmitPlan` 在帧版式收口后打印一行 ✓（`FrameLayout` 的组序号已知 ✓：
  `pc=0, params=1, vars=2, child=3, carriers=4, spill-like=5` ✓）：
  （注：用词与顺序均为**当时快照** ✓ —— 组名 `vars`/`spill-like` ✗ 现统一为 `locals`/`spills` ✓，
  顺序已按用户裁定改为 `{pc, params, locals, spills, child}` ✓；占比不受影响 ✓。）
  `flat cfg frame bytes: pc=… params=… vars=… child=… carriers=… spill=… total=…` ✓
  —— 用 `abiSizeSema` 逐字段求和 ✓（`abiSize` 会对未解析布局断言 ✗）；`total` 用 `frame_ty.abiSizeSema` ✓
  ⇒ "组和"与"真实帧尺寸"的差 = **ABI padding** ✓（分开报 ✓）。
* 新工具 ✓ `work/tools/frame-bytes-census.py` ✓（解析一轮 run 的 `t_*.c.log` ✓ ⇒ 组总量 / 每帧均值 / 占比 / 最大帧 ✓）：
  ```bash
  ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
  python3 work/tools/frame-bytes-census.py            # 默认取最新 run-tests 日志目录
  ```

**实测** ✓（全量 483 例 ⇒ **480** 例有帧 ✓、**859** 个帧 ✓）：

| 组 | 字节 | 每帧 | 占比 |
|---|---|---|---|
| vars（局部槽 ✓）| 4256 | 5.0 | **30.1%** |
| pc | 3436 | 4.0 | 24.3% |
| child（子帧联合区 ✓）| 2916 | 3.4 | 20.6% |
| params（用户形参槽 ✓）| 2559 | 3.0 | 18.1% |
| spill（跨挂起值槽 ✓）| 957 | 1.1 | 6.8% |
| carriers | 0 | 0.0 | 0.0% |
| **组和** | 14124 | **16.4** | — |
| padding | 768 | 0.9 | — |
| **真实帧** | — | **17.3** | — |

最大者 ✓：`bigstruct-param-cross` 152（params=144 ✓）、`stress-big-frame-3yields` 136（params=64+vars=64 ✓）、
`methodchain-arena-cross` 136（vars=96 ✓）、`stress-deep-chain` 92（child=84 ✓）。

### 读数（结论 ✓）

1. **语料小函数居多** ✓：每帧平均只 **17.3 字节** ✓、padding 0.9 ✓ ⇒ 帧内可动的绝对量很小 ✓。
2. **`pc` 是固定 4 字节** ✓ 却占 24.3% ✓ —— 因为分母小 ✓。**但它不可省** ✗：紧跟其后的 params 多为 8 字节对齐 ✓
   ⇒ 缩成 `u16`/`u8` 也仍占同一 8 字节字 ✓（只有"帧里除了 pc 什么都没有"时才真省 ✓）。
3. **`child` = 20.6%** ✓ 且**本就只有一个共享槽** ✓（`appendChild` 断言 `!has_child` ✓ ⇒ 所有站点共用 ✓ = 各被调者帧的 max ✓）
   ⇒ 无"跨站点复用"空间 ✗；其大小由被调者帧决定 ✓（`stress-deep-chain` = 84 ✓）。
4. **`locals` = 30.1%（最大项 ✓）** ✓ —— 其中约 **194** 个局部是被**保险 B 的误判**卡进帧的 ✗（台账已量化 ✓：
   194/368 ✓ = 全部降级的 55% ✓）⇒ 是**唯一还剩的局部性杠杆** ✓，但绝对量级约 1500 字节/859 帧 ≈ **11%** ✓。
5. **`spill` 只有 6.8%** ✓ ⇒ "按需 spill"这一侧**已近地板** ✓（跨段值本来就少 ✓）。
6. **`carriers` = 0** ✓ ⇒ 三尾指针**不占帧** ✓（它们走 ABI ✓）。

---

## 2. ❗设计选择（**待你拍板** ✗）："参数按需"这条待办**站不住** ✗

公司机交接把"参数按需"列为**收益预期最大**的下一步 ✓ —— 本轮**读码反证** ✗（三处硬证据 ✓，均为**构造性**证据 ✓）：

1. **参槽是唯一的传递通道** ✓：`emitStation` 把每个实参 `store` 进**调用者帧内的子帧区**（`self.child_slot` ✓）
   的**字段 `1 + arg_pos`** ✓ —— 偏移是**位置算术硬编码** ✗，**不查** `FrameLayout` ✓
   （`:72` 原话"param/spill slots **always** derive as 1+idx" ✓）。
2. **callee 侧读同址** ✓：站点续点重新派生子帧指针后，**从同一批槽 load 回来** ✓ 当实参传下去 ✓。
3. **ABI 不承载 user params** ✓（`llvm.zig:12942-12950` 窄化 ✓ + `:9801-9818` 发 `undef` ✓；
   `:2389` 原话"**the spawn/z_call first entry stores them there**" ✓）。

⇒ 若删某参槽 ✗：调用者**仍按 `1+arg_pos` 写** ✗ ⇒ 写进**下一个字段**（spill 槽 ✓）⇒ **静默错值** ✗
—— 正是 C1 最怕的失败类 ✗。且在不改 ABI（你已裁定 3 尾指针 ✓、不动 `FuncType.param_types` ✓）的前提下**无替代通道** ✗；
"callee 入口拷到栈"版 ✗ 省得了拷贝 ✓ 省不了帧字节 ✗（槽仍须存在 ✓）⇒ **收益 = 0** ✗。

**建议** ✓：把该项从"待实现"改为**关闭/重述** ✓，替换为上面那套**按组记账**的优化顺序 ✓：
① 先决定保险 B（唯一局部杠杆 ✓）；② `pc`/`child`/`spill` 三组**无可动** ✗（原因见 §1 读数 ✓）；
③ 若还要追求每任务占用 ✓，杠杆其实在**任务头**（24 字节 ✓ > 平均帧 17.3 ✓）与 **params**（由 ABI 形状决定 ✓）。

---

## 3. `no_segment` 25 个局部：**结项** ✓（非覆盖缺口 ✓）

台账原记"`no_segment` 25 个待查 ✗（隐缺口 or 冗余保守）" ✓。本轮**当场点名** ✓（判据两处各加一行 log ✓，行为中立 ✓）：

* 实测（全量 483 例 ✓）：**25 例全部** `side=user tag=store member=0` ✓
  ⇒ 触发者是**某个 `.store`** ✓，且它**不属于任何受查体** ✓。
* ⇒ **不是走查漏覆盖** ✓ —— 走查记录所有受访成员 ✓；这些 store 是**pass 自己合成的替身** ✓
  （`appendWithReads` 契约原话："a stand-in the lowering created is **not a member**, so its reads have to
  travel with it" ✓）；替身会被追加进 AIR ✓ 却不属于任何体 ✓ ⇒ 没有 segment ✓ ⇒ 保守提升 ✓。
* **语义上本来就该提升** ✓：这类 store 正是**跨挂起停放**（`def_store` / 站点实参）一类 ✓ ⇒ 局部留在帧里**是对的** ✓
  （不是"错失优化" ✗，而是"必须如此" ✓）。
* 残余可能（若真要回收这 25 个 ✗）：给"替身"登记段号 ✓（可做，但收益极小 ✓、且有把停放 store 误判进栈的风险 ✗）
  ⇒ **建议不动** ✓，仅保留这条诊断 ✓（一旦数量显著增长 ✓ 说明出现了新的替身形状 ✓ 值得回看 ✓）。

---

## 4. 本轮留给你的**方案选择清单** ✗（其余均已自主推进 ✓）

1. **保险 B 三选一** ✓（台账/交接已列 ✓）：① 保留宽版（**我建议取此** ✓，安全第一 ✓，代价 194 个局部 ✓、约 11% 帧字节 ✓）；
   ② 收窄到"仅更晚段" ✗（同段逃逸失去兜底 ✗，收益未测 ✗）；③ 把 visitor 覆盖做成可证 ✓（未见廉价做法 ✗）。
2. **C3 投递唯一化** ✓：**我建议排到 C1 最后** ✗ —— 直投快路**省的是帧槽** ✓，删它 = 帧字节变差 ✗（与 C1 反向 ✗）；
   只有判"百行复杂度 > 帧字节"时才做 ✓，且**先用 metrics 测** ✓。
3. **"参数按需"** ✓：建议**关闭并重述** ✓（§2 有构造性反证 ✓）。
4. **是否继续帧最小化** ✓：本语料上剩余空间 ≈ 11%（保险 B ✓）+ 0（其余组 ✓）
   ⇒ 若目标只是"无栈方案的**框架正确性**" ✓，我建议**收尾** ✓；若要压**每任务占用** ✓，则应转向**任务头布局** ✓（24 字节 ✓）。

---

## 5. 本轮代码/工具改动 ✓（全部行为中立 ✓，水线已复验 ✓）

| 位置 | 改动 | 性质 |
|---|---|---|
| `z_lower.zig` `flatCfgEmitPlan` | 帧字节分解 log ✓ | 诊断 ✓ |
| `z_lower.zig` `FlatOrderWalk.isBodyMember` | 新增成员性判定 ✓ | 诊断辅助 ✓ |
| `z_lower.zig` `flatCfgAllocStaysOnStack` 两处 | `no_segment` 当场点名（side/tag/member ✓）| 诊断 ✓ |
| `work/tools/frame-bytes-census.py` | 新增 ✓ | 量尺 ✓ |

> 锚点会随版本漂移 ✗；行号以提交时的 `--debug-log z_lower` 输出与 `grep -n` 为准 ✓。
