# D1 决策材料：z_fn 混用 z_call 与 @yield 的放宽边界

日期：2026-09-14
状态：**待用户拍板**（本文只做摸底与选项，不改任何现有行为）
决策对象：`docs/zpass-final.md` 第 53 行「混用 z_call 与 @yield → 编译错」这条 spec 边界
影响面：`tests-bug/` **62 例**（inbox 的 ~83%，见该目录 README 的 G1 组）

---

## 1. 现状：禁令在哪、混用为何必红

三道位置，缺一即红：

| 位置 | 内容 |
|---|---|
| spec | `docs/zpass-final.md:53`：混用 → 编译错（**设计边界**，非未做） |
| AstGen | `lib/std/zig/AstGen.zig:4621`：每个 z_fn 一次词法扫描，`z_fn_stack` 的 `has_yield` 与 `has_call` 同时为真即 `failNode("z_fn cannot mix z_call and @yield")` |
| z_lower 路由表 | `src/z_lower.zig:582/603`：`lowerLeaf` 要求 `yield>0 且 call==0`；`lowerCompositor` 要求 `call>0 且 yield==0`。混用时**两个 plant 都不认领** ⇒ marker 泄漏 ⇒ 后端 backstop `TODO (LLVM): z_call marker reached codegen` |

⇒ 放宽的第一处（AstGen 那个 `if`）只是**一行**；真正的工作量在"让 comp plant 也能承载 `@yield`"。

## 2. 实测：混用的形状远比预期统一（本轮普查，决定性）

用脚本按 **z_fn 体**（不是文件）统计（`work/tools/census-mixed-zfn.py`，可重跑取证：`python3 work/tools/census-mixed-zfn.py tests-bug`；
花括号配对提取每个 `z_fn name(...) {...}`，只在体内数 marker）：

| 统计项 | 结果 |
|---|---|
| G1 文件 | 62 |
| 混用 z_fn 体 | **77** |
| 其中 **只含 `z_call` + void `@yield`** | **76** |
| 其中另含其它原语 | **1**（`promote-nested-depth:worker` 另含 `@spawn`） |
| 捕获 `@yield` 值的（`const v = @yield()`） | **0** |
| 全部 `@yield` 出现次数（G1 全部文件） | 140，**全是 `_ = @yield()`** |

⚠️ 关键校准：文件级 grep 会误判——`@spawn`/`@resume`/`@cancel` 在**每个测试的 driver（`pub fn main`）**里，
那是普通 fn，不是混用体。逐个 z_fn 体统计后，混用体里的原语集合几乎只有一种：
**"驱动子任务（z_call）+ 自身挂起（void @yield）"**。

**结论**：D1 的放宽边界由语料决定 —— 需要的是"**comp plant 增加 void 的 yield 站**"，
而**不需要**非 void `@yield` 的 resume 值物化、也不需要混用体里的 `@spawn`/`@resume`/`@cancel`。

## 3. 三个选项

| 选项 | 内容 | 工作量 | 语义 |
|---|---|---|---|
| **A 维持禁令** | 62 例由用户拆函数消解 | 0 | 与现 spec 一致；违反项目口径"加一个 `@yield` 就能把普通 fn 变 z_fn、且最小惊讶"（spec 总纲 1.1 的立意） |
| **B 全放宽** | 删 AstGen 禁令 + comp plant 承载 `@yield` | M–L（本表结论）＋各例形状（与 D 家族重叠） | 终局最干净；但非 void `@yield` 的值物化确实**尚未有实现**，全放宽会让那类形状变成"静默错"风险 |
| **B′（推荐）** | 删禁令但**加一条更窄的守卫**：仅当 `@yield` 无值（void）时允许混用；非 void `@yield` 混用仍编译错（错误信息点明"non-void @yield mixing is not implemented yet"） | 同 B，但边界可辩护 | 覆盖语料 **100%**（76/76 void），并保留一条"未实现"的诚实边界；将来补上 resume 值物化再撤这条守卫 |
| C 局部放宽（按先后顺序等） | 只允许某些顺序 | 同 B | 普查显示顺序分布无意义：混用体的形状统一，C 相对 B′ 没有收益且规则更脆 |

**推荐 B′**：它把 D1 从"产品边界决策 XL"降级为"**一条 spec 表述的收窄 + 一个 M–L 机制**"，
且错误信息仍然可诊断（不是静默）。

## 4. 机制切片（B′ 的实施路径，供拍板后直接开工）

1. **S1 路由 + 最小机制**：AstGen 守卫改为"仅 void `@yield` 可混用"；`zLowerFnBody` 增第三分支：
   `yield>0 且 call>0` ⇒ 走 compositor（comp plant 作为基座，因为它已有站/帧/派发/停车全套）。
   comp 的 survey 增加 `z_yield` 站的识别与发射：**站 = `[store pc, z_br(EXIT)]` + resume 标签**，
   与 leaf 的挂起序列同形（`lowerLeaf` 已有该序列，可直接对照移植），void 值 ⇒ 无 resume 参数物化。
2. **S2 容器内的 yield**：`@yield` 落在 if/loop/switch 体内时，与 D 家族的容器准入面合流
   （`block-mixed-suspends`、`control-if-else-chain` 等）；S1 完成后这批是"缺形状"而非"缺路由"。
3. **S3 收尾**：`promote-nested-depth`（混用体含 `@spawn`）单独一例，归 D2 同一张路由表。

**S1 的验收**：至少 `zcall-void-result`、`zcall-seq-order`、`cast-coerce-cross`、`float-math-cross`
一类"直线 z_call + 直线 void @yield"的用例应转绿；全量矩阵（tests 375 / reject 37 / bug 75）不得回归。

## 5. 风险与不做什么

- **不做**非 void `@yield` 的混用（B′ 明确编译错）：那需要 resume 值物化进 comp 站，语料为零，不值得现在做。
- **不做**混用体里的 `@spawn`（1 例）：与 D2（drive 层 spawn-in-zfn）同源，合并处理。
- **不要**在 AstGen 里做"按形状"的判定（它只有词法信息，且泛型实例化不重跑）：守卫只用
  "`@yield` 是否带值"这一条词法可得的事实。
- 放宽是**语言面**变更 ⇒ 需同步 `docs/zpass-final.md` 的 spec 表述与 `tests-reject/` 的对应 pin
  （若有）；并在 tests/ 增补一条混用的正例钉子。
