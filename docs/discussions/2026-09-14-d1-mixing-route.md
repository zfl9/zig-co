# D1 决策材料：z_fn 混用 z_call 与 @yield 的放宽边界

日期：2026-09-14
状态：**已裁定 A：维持禁令（用户 2026-09-14）**；本文保留完整的原始理由复核与处置口径
裁定依据：用户判断"这是旧 master 旧 spec 资产与新 zpass spec 的冲突，测试资产是继承来的，应改测试"
影响面：`tests-bug/` **62 例**（inbox 的 ~83%，见该目录 README 的 G1 组）
决策对象：`docs/zpass-final.md:53`「混用 z_call 与 @yield → 编译错」这条 spec 边界

> 本文原先提出的推荐是 B′（仅允许 void `@yield` 混用）。裁定为 A ⇒ **B′ 不实施** ✗。
> 下文 §1–§4 作为"如果哪天真要放宽"的备查材料保留；§6 起是裁定后的复核与执行口径。

---

## 1. 现状：禁令在哪、混用为何必红

三道位置，缺一即红：

| 位置 | 内容 |
|---|---|
| spec | `docs/zpass-final.md:53`：混用 → 编译错（**设计边界**，非未做） |
| AstGen | `lib/std/zig/AstGen.zig:4621`：每个 z_fn 一次词法扫描，`z_fn_stack` 的 `has_yield` 与 `has_call` 同时为真即 `failNode("z_fn cannot mix z_call and @yield")` |
| z_lower 路由表 | `src/z_lower.zig:582/603`：`lowerLeaf` 要求 `yield>0 且 call==0`；`lowerCompositor` 要求 `call>0 且 yield==0`。混用时**两个 plant 都不认领** ⇒ pseudo-instruction 泄漏 ⇒ 后端 backstop `TODO (LLVM): z_call pseudo-instruction reached codegen` |

⇒ 放宽的第一处（AstGen 那个 `if`）只是**一行**；真正的工作量在"让 comp plant 也能承载 `@yield`"。

## 2. 实测：混用的形状远比预期统一（本轮普查，决定性）

用脚本按 **z_fn 体**（不是文件）统计（`work/tools/census-mixed-zfn.py`，可重跑取证：`python3 work/tools/census-mixed-zfn.py tests-bug`；
花括号配对提取每个 `z_fn name(...) {...}`，只在体内数 pseudo-instruction）：

| 统计项 | 起初发布 | **校正后（2026-09-14 修正工具后重算）** |
|---|---|---|
| G1 文件 | 62 | 62 |
| 混用 z_fn 体 | 77 | **80** |
| 其中 **只含 `z_call` + void `@yield`** | 76 | **80** |
| 其中另含其它原语 | 1（`promote-nested-depth:worker` 另含 `@spawn`） | **0**（那个 `@spawn` 其实在 driver `main` 里，是错切片的产物） |
| 捕获 `@yield` 值的（`const v = @yield()`） | 0 | **0** |

⚠️ 两次校准（都是工具缺陷，已修 + 已加自检）：

1. **文件级 grep 会误判**：`@spawn`/`@resume`/`@cancel` 在**每个测试的 driver（`pub fn main`）**里，
   那是普通 fn，不是混用体 ⇒ 必须按 **z_fn 体**统计。
2. **返回类型里的花括号会被误当函数体**：初版扫描器取“参数表后的第一个 `{`”，于是
   `error{OutOfMemory}!u32` 的 **error set 花括号**被当成体开始 ⇒ 3 个混用体
   （`arraylist-local-cross:worker`、`fmt-allocprint-cross:worker`、`string-slice-cross:worker`）**静默漏统计**（也因此漏改写）。
   修正 = 跳过类型关键字引入的平衡花括号组（`error{...}` 及匿名 `struct/union/enum/opaque`），
   扫描器抽为共享模块 `work/tools/zfn_bodies.py`（普查与改写必须切片一致）。
   另一同源修正：注释里的 `@yield` 不算代码（`strip_comments`）。

逐个 z_fn 体统计后，混用体里的原语集合**只有一种**：
**"驱动子任务（z_call）+ 自身挂起（void @yield）"** —— 80/80。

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

---

## 6. 裁定（用户 2026-09-14）：A 维持禁令

**裁定**：维持 `zpass-final.md:53`，**不改 spec、不改 AstGen**。62 例（继承资产）由**修复测试**消解。

**用户给出的依据**（原话要点）：master 旧架构（旧 spec）与新的 zpass spec 存在冲突；`tests/` 与
`tests-bug/` 实为**旧 spec 时代的资产**，是继承过来的，所以我们应改 `tests-bug/` 下的 case，避免
mix 混用。

**该依据实测成立** ✓：抽查 4 例的首次入库日期均在 zpass spec（2026-09-04）之前或左右：
`locals-mixed` 2026-08-15、`block-mixed-suspends` 2026-08-17、`stress-yield-zcall-mix-cross` 2026-08-31、
`mixed-yield-zcall-defer-cross` 2026-09-03。它们的形状是在更早的执行模型下写的，不是 zpass 形状。

## 7. 禁令的原始理由与今日复核（“回忆”，2026-09-14 考古）

### 7.1 原始决策链

| 时间 | 事件 | 位置 |
|---|---|---|
| 2026-09-01 | **定案**：`z_fn` 体裁二分 compositor vs leaf，**硬约束**，混用即 error | `5c2ae2db` → `docs/discussions/2026-09-02-zig-0101-async-deepdive.md` §13.4 |
| 2026-09-03 | AstGen 落地（z_fn 栈 + `has_yield`/`has_call`） | `254f4b7b` |
| 2026-09-04 | 蓝图 **R3 复述**，标注为“用户澄清”（z_fn = 普通 fn 超集；唯一约束 = 不混用） | `docs/sessions/2026-09-04-zpass-blueprint.md` §5.17 R3 |

§13.4 原文列的**三条理由**（逐字）：

> 收益：`leaf` 归属唯一，`§17` 的 `canceling` 禁新 `z_call` 无需判层级；帧合成极简
> `compositor→state+children / leaf→state+locals` 二路径，无 `locals+children` 交织的 `largest` 复用；
> 心智模型清晰，`defer` 分层与取消上卷天然对齐。

它还给了**等价改写配方**（后来修 case 就靠它）：把裸 `@yield()` 包成 leaf 再 `z_call` 该叶：

```zig
// 禁止的混合
z_fn mixed() void { const a = @yield(); z_call foo(a); }
// 合法拆分
z_fn yieldLeaf() ResumeArg { return @yield(); }
z_fn mixed() void { const a = z_call yieldLeaf(); z_call foo(a); }
```

配套 `§17.2`（canceling 期禁新 z_call）的理由：`canceling` 期再 `z_call newChild` 会**偷换 leaf 归属**，
newChild 返回后的强制回卷与叶原有清理（`async_cancel→CQE`）时序错位 → 二次截断 / `defer` 漏调。

### 7.2 三条理由的今日复核（以代码为准）

| 原始理由 | 今日状态 | 证据 |
|---|---|---|
| ② 帧合成二路径、**无 locals+children 交织** | **已失效** ✗ | 现行 spec §3 的 `Frame` 本身就是**统一布局** `{pc, params, locals, promotes, children}`；代码里 comp 帧 = `{pc, params, var 槽, child, carrier×3, spill 槽}`（`z_lower.zig:8557-8569`，var 槽在 child 之前、spill 在 carrier 之后），**早已交织**；leaf 帧 = `{pc, params, spill}`（`:2705`）|
| ① canceling 禁新 z_call **无需判层级** | **部分成立，非禁令的依赖** | 实现是每个 z_call 点**无条件** `if (task.canceling) unreachable`（§17.2），与 leaf/comp 无关。真正需要二分的是 §17.1 的**“leaf 归属”论证**（取消协议由叶持有）——混用会让“谁是叶”在同一函数内交替，这段时序论证需重做。**这是禁令目前唯一实质技术支柱** |
| ③ 心智模型清晰 / defer 分层与取消上卷对齐 | 成立 | 属**设计偏好**，非技术必然；也是本次裁定的依据之一 |

反面检查：`@resume` 的下潜（§5.4.2“沿 z_call 链递归下潜…最终到上次 @yield 的 leaf 恢复点”）看似要求叶唯一，
但入口 dispatch 是**每层同构**的（每级 actor 自己 `indirect_jump(base+pc)`）⇒ 混用节点机械上可表达。

### 7.3 结论

- **划分本身：合理且承重** ✓。两套机制真的不同（leaf = 自身挂起状态机 + resume 值物化；comp = 站/派发表/
  子帧 union/join-sink/carriers），分开让各自保持小而可验证。
- **“禁令”：是该划分下的保守边界，不是语义必然** ✗。三条理由里 ② 已被自身实现推翻、① 只关乎取消时序
  论证的简洁、③ 是偏好；且 spec 自带等价改写 ⇒ **不损失表达力**。
- 用户选 A 完全站得住（清晰 + 复用已验证机制 + 零风险）；B′ 属“最小惊讶”取向，不是技术必需。

## 8. A 之下的处置口径（62 例）

**C1｜顺带混用（多数）**：specimen 的主题是别的（值形状/控制流/defer/泛型/局部变量…），只是把
`@yield` 与 `z_call` 放进了同一个体。→ 按 §7.1 的**等价改写**修（裸 `@yield()` 包成 leaf 再 `z_call`）。
⚠️ 改写会**改变挂起时机**（多一个子任务/站）⇒ 数 resume 次数的断言需重新推导并逐例注明依据；
不得以“改期望使其实绿”代替推导。

**C2｜看似“混用就是主题”（初筛 5 例）**：`mixed-yield-zcall-defer-cross`、`locals-mixed`、
`stress-yield-zcall-mix-cross`、`arraylist-local-cross`、`locals-bind-yield`。

**结论：迁入 `tests-reject/` 作限制钉子没有边际测试价值** ✗，三条实证：

1. **覆盖工具按消息文本计，不按文件计**：`work/tools/check-guard-coverage.sh` 从守卫源抽字面量，
   再在 `// error:` 注解里找子串 ⇒ 同一消息的第二个文件**覆盖计数不增**；该守卫已由
   `rej-mix-yield-zcall.zig` 覆盖（全套件里该消息只有这一条注解）。
2. **守卫与形状无关**：`AstGen.zig:4619-4626` 在体扫描**之后**只查两个布尔量（`has_yield`/`has_call`）
   ⇒ “mix+defer”/“mix+locals”/“mix+stress”走的是**同一条路径、同一条消息**。
   对比本仓自己的变体 pin 先例（3 条 IES 注解**同一条消息**）：它们的价值在于**用户写法不同**
   （`anytype`+`!@TypeOf(x)` / `comptime T`+`!T` / 真 fs 的 `!void`）⇒ “你这种写法被禁、换成显式 err set”
   需要逐一告知用户；而混用的**结论与改法对每种形状完全相同** ⇒ 无“写法目录”可建。
3. **成本**：reject 套件每次全量验证都要编译并做注解对账；+5 文件买到 0 覆盖，且稀释“一文件 ≈ 一条
   守卫/一种写法”的可读性。

**它们的真实价值在两处**（都不在 reject 套件）：
- **设计证据**（被禁令挡住的使用意图）→ 记入本文（名字 + 各自意图 + 合法化改写）+ `census-mixed-zfn.py` 可
  随时重算。
- **specimen 本身**（验的代码）→ 实测这 5 例的**主题在等价改写后仍然成立** ✓（`arraylist-local-cross` =
  “栈上 ArrayList 跨挂起、指针稳定”；`locals-mixed`/`locals-bind-yield` = “局部变量跨挂起 + 绑定顺序”；
  `mixed-yield-zcall-defer-cross` = “defer/errdefer 与多段重载交错”；`stress-yield-zcall-mix-cross` =
  “`@yield`×5 与 `z_call`×5 交替 + 多子槽复用”，且其值增长来自 `leaf(s)=s+1`（与挂起类别无关））
  ⇒ **均可 C1 修复**（它们注释里的 “mix-reject by design” 是当时的**迁移注记**，不是“永久应拒”的设计意图）。

**定论**：C2 不迁 reject、不直接删；按 C1 统一修复（例外：若某例的主题已被别的绿例完全覆盖，则删并在
“Recently retired”记明理由）。

---

## 9. 落地结果（2026-09-14 当日完成）

§8 的处置口径已执行完毕，结果记录在 `docs/sessions/2026-09-14-d1-mix-migration.md`：

| 项 | 结果 |
|---|---|
| 改写工具 | `work/tools/rewrite-mixed-zfn.py`（幂等、`--dry-run`、断言 + 原子写） |
| 改写文件 | 62（全部混用体） |
| 直接转绿并迁入 `tests/` | **32**（断言全部未改——挂起次数不变，已实测） |
| 转为形状队列 | **30**（首错从"设计边界"变为真实形状：34 pseudo-instruction NYI 等） |
| `tests-bug/` 残留混用体 | **0** |
| 验收 | tests **407/407** 双模式 · reject 37/37（注解 `OK`／`gaps=0`）· bug **43**（crash=0） |

**自审纪律**：把工具作用在 HEAD 内容上与工作区逐字节比对 ⇒ 62 例中 58 例完全可复现、
4 例为有意手工编辑（3 处过时 NOTE + 1 处紧邻改写的行内注释），逐条核对通过。
编译器源码未改 ⇒ 按纪律不重建，直接用现有二进制验证。
