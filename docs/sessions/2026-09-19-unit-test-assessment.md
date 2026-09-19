# 2026-09-19：`z_lower` 识别器单测 —— 评估与首片落地

> 触发 ✓：用户 2026-09-19 问“单测和 test suite 层级/粒度不同，各有用途 ✓；代码里的边界用 suite 可能根本覆盖不到 ✗” —— **这个判断是对的 ✓**，
> 而且本仓**已经**被它咬过一次 ✗（见 §1 ✓）。本轮先评估、再落首片 ✓。

---

## 1. 为什么需要 ✓（不是理论担忧 ✗，是**已发生**的盲区 ✓）

* **2026-09-19 下午的真事 ✓**：值容器槽判据漏看“投递写者” ✗ ⇒ 本该判帧的槽被判成**栈** ✓ ⇒ 用例**照样通过** ✓
  （跨挂起的旧栈内存**侥幸**还留着那个值 ✓）= **静默 UB** ✗ ⇒ 是**人肉 review** 抓的 ✗，**不是语料抓的** ✓。
  ⇒ 语料的判定能力 = “**运行结果对不对**” ✓；它看不见“**决定对不对**” ✗（此处两者恰好解耦 ✓）。
* 语料还有一类结构性覆盖不到 ✗：**边界形状**（空组 ✓ / rank 重复与不回退 ✓ / 同一判据的 5 种指令形态 ✓）——
  它们要么需要**负样本**（语料只收正例 ✓），要么需要**编造 AIR**（`tests-gen/` 是**源级**形状 ✓，造不出任意 AIR ✓）。

## 2. 机制可行性 ✓（实测 ✓，不是推演 ✓）

| 问题 | 实测结论 |
|---|---|
| `zig test work/zig-src/src/z_lower.zig` 能直跑吗 ✗ | **不能** ✗ —— `dev.zig:355` 要 `@import("build_options")` ✓，那是构建系统给的模块 ✓ |
| 构建系统里有现成的单测步吗 ✓ | **有** ✓ —— `work/zig-src/build.zig:603` `b.step("test-unit", "Run the compiler source unit tests")` ✓（上游自带 ✓），
`addTest` 已接 `build_options` ✓（`:606-620` ✓） |
| 怎么只跑关心的用例 ✓ | `-Dtest-filter=<substring>` ✓（`build.zig:429` ✓ ⇒ `.filters = test_filters` ✓） |
| 成本 ✓ | 过滤跑 **≈47 s**（编译 12 s ✓ + 跑测 471 µs ✓）；**全量 57 个用例 ≈87 s** ✓ |
| 上游自带单测在这个 fork 上绿吗 ✓ | **绿** ✓ —— 全量 **57/57 passed** ✓（发布前的额外证据 ✓） |
| 入口 ✓ | **`./work/run-unit.sh [filter]`** ✓（新 ✓，复用 `build/stage3/bin/zig` ✓；缓存丢 `work/log/zig-cache-unit` ✓ 不污染源码树 ✓） |

## 3. 可测面分级 ✓（结论：**只有 A 类值得做** ✓）

* **A 类 —— 纯 / 近纯 ✓（已落 ✓）**：
  * **`FrameLayout` 索引记账** ✓（`:585` ✓）：只需 `gpa` + `InternPool.Index` ⇒ **测试里可直接构造** ✓。它管的是
    “字段索引怎么编” ✓ —— 错了就是**帧字段错位** ✗（静默错值 ✓，且 suite 只能靠形状多样性撞 ✓）。
  * **`brNamesContainer`** ✓（值容器判据的**比较核** ✓）：把 `*Sema` 访问器与纯核**拆开** ✓（`flatCfgBrNamesContainer` = 薄包装 ✓），
    纯核收 `(Air.Inst.Tag, Air.Inst.Data, Index)` ✓ ⇒ 可在**无 Sema** 下钉住那条**健全性规则** ✓。
* **B 类 —— 需要 `*Sema` / `*Zcu` ✗（本轮**不做** ✓，不是漏 ✗）**：9 个 `*Of` 助手 ✓（`tagOf`/`dataOf`/`bodyRefOf`/`condArmOf`/… ✓）、
  两个投递判据本体 ✓。理由 ✓：`Sema` 要 `*Zcu` ✓，`Zcu` 要 `*Compilation` ✗ ⇒ 单元测试里等价于**造一次编译** ✗（不是单测 ✓ 是集成测 ✓）。
  这类逻辑的**正确入口**就是语料 ✓（也正是 `tests-gen/` 生成器与形状矩阵在做的事 ✓）。
* **C 类 —— 不划算 ✗**：`bodyOf` ✓（一行 `@ptrCast(extra[end..][0..len])` ✓，没有分支 ✓）、枚举成员穷尽性 ✓（编译器 comptime 已管 ✓）、
  `z_task_field_*` 常量 ✗（真栅栏在 `TaskHead.resolve` 的**按名解析** ✓，单测复制不了它 ✓）。

## 4. 首片落地 ✓（4 个新用例 ✓，全在 `work/zig-src/src/z_lower.zig` ✓）

1. `frame layout numbers the slots in group order and reaches all five ranks` ✓ —— 钉 `z_frame_field_pc == 0` ✓、
   `pc_end`/`param_count` ✓、`localBase()` ✓、`childSlot()` ✓、**返回的索引 = 它占的字段号** ✓、`values` 与 `types` 等长且全 `.none` ✓（“没有 comptime 字段” ✓）。
2. `frame layout keeps the locals base total when no local was appended` ✓ —— 钉注释里的那条不变量 ✓：
   **空组占零宽** ✓ ⇒ 无 local 时 `localBase() = pc_end + param_count` ✓（不能读未设的 `local_start` ✗），且**允许 rank 1 → 4 跳跃** ✓。
3. `frame layout accepts a repeated rank and refuses to move backwards` ✓ —— 同组重复追加不改变组起始 ✓。
4. `a br names a container through its target or its operand, and nothing else does` ✓ —— 5 种形态 ✓：
   `br` 以容器为**目标** ✓（= 写者 ✓）、以容器为**操作数** ✓（= 读者 ✓）、**无关 `br`** ✓（不算 ✓，否则白白降帧 ✓）、
   **comptime 操作数** ✓（无索引可比较 ✓）、**非 `br`** ✓（一律不算 ✓）。

**两次实测红 ✓（钉子必须响过 ✓）**：
* **我自己算错** ✗：以为 `spill_start` 是 2 ✓ —— 实测 **3** ✓（pc 也占槽位 ✓）⇒ 用例**当场红** ✓ ⇒ 改成 3 ✓；
* **故意拆掉**操作数判定 ✗ ⇒ `a br names a container …` 立刻红 ✓（`run-unit-0919-132905.log` ✓）⇒ 还原后 9/9 绿 ✓。

## 5. 单测**替不了**什么 ✗（诚实边界 ✓）

* AIR 遍历 ✓、发射 ✓、**运行期语义** ✓（挂起/恢复/取消的终态 ✓）⇒ 仍由 490 语料 + 156 形状 + 发射端 verifier 管 ✓。
* B 类识别器 ✗（见 §3 ✓）：它们的输入只能由 Sema 产出 ✓ ⇒ 硬造夹具 = 造一个假编译器 ✗，收益低于成本 ✓。

## 6. 水线 ✓（`z_lower.zig` 改动 ⇒ 全量 ✓）

* **单测** ✓：过滤 **9/9** ✓、全量 **57/57** ✓（87 s ✓）；
* **语料** ✓：tests **490/490** ✓、reject **42/42 + 六关** ✓、形状矩阵 **156/156** ✓；
* **行为中性** ✓：重跑 `gen-shape-matrix.py metrics` ⇒ `frame_bytes` 8604 / 均 55.15 / `actor_insts` 均 92.62 / `actor_blocks` 均 20.75 ✓
  ⇒ 与基线 `docs/zpass-perf-baseline.md` **逐项完全相同** ✓（改动只是**拆函数 + 加测试** ✓）。

## 7. 未做 ✓（明确 ✗，非遗漏 ✓）

* **不给 `run-reject.sh` 加“第七关”** ✗：单测全量 87 s ✓ 且**只**在改 `work/zig-src/**` 时才有意义 ✓ ⇒
  与“全量语料只在源码改动时跑”同策 ✓（`docs/conventions.md` 的 kw-filter 纪律 ✓）；入口已单列 ✓（`work/run-unit.sh` ✓）。
* B 类夹具 ✗（§3 ✓）；`FrameLayout.tupleType` ✓（要 `Zcu.PerThread` ✗ ⇒ 不测 ✓，它只做一次 `getTupleType` 转发 ✓）。
