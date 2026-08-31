# z 语义架构内省（层选择 / 重载机制先验化 / 结构化重构）

> 2026-08-18，与用户深度探讨（含 Q1/Q2/Q3 数据佐证）。
> 主题：z 扩展能不能在 AST/ZIR 层切入从而减小 bug 面？当前代码量/bug 大头在哪？
> 核心产出：**"重载机制先验化"** 是这轮最值钱的洞见（见 §F）。

---

## 结论先行

1. **降 bug 面的钥匙不是"换层"，是"结构化"**——z 逻辑现在嵌入式散落，耦合深才是 bug 面大的来源。
2. **AST 层切入不可行**（无类型/无实例化/无控制流扁平 = 重写半个编译器）。
3. **ZIR 层部分可行**：跨挂起的"检测"可线性前移（且有真实福利：推断类型 var 自动 spill，解除坑 47 限制）；但"替换为 field access / 计算 goto 指令化"有硬障碍（无帧类型 / 前向引用）。
4. **真正的攻点 = 重载机制先验化**：把"边分析边发现跨挂起 → 事后依赖重分析/inst_map 回填"（坑 38-42/49 的复杂树之根）换成"ZIR 层预先判定 → 直接建模为帧槽 load/store，一次成型"。

---

## A. Bug 分布（坑 19-50，按主题归类）

| 主题 | 坑 | 计数 |
|---|---|---|
| **提升/重载机制**（local→帧槽、const z_call→z_results、依赖重分析） | 36/37/38/39/40/41/42/43/47/48/49 | 11 |
| switch 分段调度（Liveness 连环坑） | 21-33 | 12（已随 goto 架构退役） |
| 构建环境 | 13-20/44/45 | 9 |
| 帧指针派生失效（CodeGen） | 42/50 | 2 |
| defer/取消、命名 | 46/44/45 | 3 |

**结论**：local 提升 + const 重载 = Sema 里 bug 最密、代码量最大的一簇
（scanZCallPromotions 120 行 + zReloadZCallResults + zInstSrc + z_call_dependents
+ z_results 槽派生 + 帧类型 result 字段 ≈ 600+ 行；CodeGen 派生链/入口 dispatch ≈
300 行 = 第二大头，坑 50 刚踩在这里）。

## B. 层选择分析（Q1）

### 为什么 switch→goto 已消掉一批坑，但提升坑一个没少

goto 消灭的是"body 重组"（switch 分段 = 空间切分导致 Liveness 连环坑 21-33）。
但提升/重载的 11 个坑**源于一个运行时本质，与所在层无关**：

> resume = 新栈帧上的**新函数调用**，跨 label 的寄存器/栈值全丢，**只有帧内存存活**。

整个 z 实现在为这个本质兜底：①值改存哪（帧槽）②槽指针跨恢复失效要重派生
（帧被 memcpy 移动——坑 42/50）③const z_call 结果没语法位置要依赖重分析
（坑 38-42/49）④跨分支 live 集（坑 43）。**换层只会换位置，不会消掉它们。**

### AST 层：不可行
无类型、无泛型实例化、无控制流扁平化；检测跨挂起要自己处理类型推导/comptime/
错误处理/defer/break 目标 = 重写半个编译器。参考：Rust 在 MIR 层、LLVM coroutine
在 IR 层，没有语言在 AST 层做状态机。

### ZIR 层：拆成"检测"和"替换"两件事
- **检测跨挂起**：ZIR 层线性可判（def 指令索引 < yield 索引 < use 索引，body 切片）
  ——比 Sema 边分析边判断更顺手、可测。✓ 有道理
- **替换为 field access / 计算 goto 指令化**：ZIR 无帧类型（帧类型是 Sema 按
  类型+布局 synthesizeZFnFrameType 合成）→ 只能新造指令让 Sema 映射 = 挪位置，
  不是消除。且前向引用（lyield/入口 targets 在 body 后面，AstGen 逐步生成不知
  未来 label）→ ZIR 无后填机制 → 要么双 pass 要么两段式，复杂度不小。

## C. Q2 数据：代码量最多 / bug 最多的部分

Sema z 扩展 ≈ 900 行 + CodeGen（airLabel/airLabelAddr/airIndirectJump/入口算术/
派生 ≈ 300 行）。绝对大头 = 提升/重载机制（见 §A 表）。第二大头 = CodeGen
入口 dispatch + 指针派生链（坑 42/50）。

## D. Q3 两个想法评估

### 想法 A：ZIR 层自动 spill local
- ✓ 检测前移合理（线性可判、可测）
- ✗ "替换为 field access"做不到（ZIR 无类型/帧类型）；只能做"检测+标记"，
  Sema 仍做类型/布局/派生
- ⚠️ 隐患：ZIR 在泛型实例化前，帧 per-函数合成——z_fn 内调内联泛型函数时槽号
  谁排？复杂度会从 Sema 一处扩散到 ZIR+AstGen+实例化三处

### 想法 B：计算 goto 暴露为 ZIR 指令
- ⚠️ 硬障碍 = 前向引用（见 §B ZIR 部分）
- ✅ 但想要的收益（AIR 精简/后端一次 gen/Sema 状态收敛）用**单条 AIR 指令**
  更划算 = backlog 3 号"挂起动作折叠"（z_suspend 替代 label_addr+store+indirect_jump
  四条），Sema 层封装，一半复杂度、同样收益

## E. 结论：结构化 > 换层

z 逻辑现在是**嵌入式**：zirAlloc 一段、resolveInst 一段、analyzeBodyInner 一段、
analyzeLoad 一段——判断散落、耦合深，这就是 bug 面大的来源。重构方向：
1. 把跨挂起**检测**收敛成独立模块（ZIR 前移在 Sema 内等价实现，代码可抄）
2. 把挂起动作**折叠**成单 AIR 指令（想法 B 的 Sema 版 = backlog 3 号）
3. 提升/重载逻辑从嵌入式改独立函数 + 单测

成本低 10 倍、风险低 100 倍，收益（bug 面）与换层相当。

## F. ★ 深层病灶：重载机制先验化（核心洞见）

### 病灶（why 复杂）
当前提升机制的深层病根：**"这个 const 是否跨挂起"是 Sema 分析中途才浮现的**
（边分析边发现"哦 z_call 结果被后面用了"）→ 只能事后补：
1. 结果存进 z_results 槽（scanZCallPromotions 决定提升集）
2. 每个段边界（label 后）zReloadZCallResults 重新 load 所有提升槽，**覆盖 inst_map**
3. 依赖登记（z_call_dependents + z_resolve_hit_count——坑 49）→ **依赖指令重分析**
   → inst_map 回填 (zReloadZCallResults 主循环)

坑 38-42/49 全部围绕这套"登记-重放-回填"。**这是整棵复杂度树的根。**

### 先验化（what if）
"是否跨挂起"在 ZIR 层线性可判（def/yield/use 位置）→ **预判成立**即可：
1. 扫描 ZIR 时把"跨挂起的 var/z_call 结果"**全部预先标记**
   （含推断类型 var——类型问题留 Sema 解决，这里只做 DETECTION）
2. Sema 合成帧时**直接**按清单建槽（一次成型，不边分析边加）
3. 被标记为跨挂起的值，**引用处直接建模为"帧槽 load"**（而非指向 call/alloc 指令
   + 事后重载）——需要依赖表/重分析/回填吗？**不要了**：值要么在寄存器
   （未逃逸到挂起点），要么在内存（逃逸了，生成时就放内存）——
   这正是状态机编译器（CPS/async lowering）的标准做法。

### 现状距离先验化的真实距离
**scanZCallPromotions 已经是"先验决策"的雏形**（预扫描决定提升集）——但只做到
"决定集合"，没做到"把引用处建模为槽 load"，所以还要顶着重载机制跑。
**先验化 = 把 scanZCallPromotions 从"决定集合"升级为"决定集合 + 生成形态"**：
提升的 z_call 结果 = 编译期就确定"它是帧槽"，调用完成 store 槽、引用处 load 槽，
无依赖重分析。

### 附带福利（解坑 47）
推断类型 var 跨挂起（现在必须显式类型 + 报错）：若 ZIR 预扫描标记"跨挂起"，
Sema 合成帧时给**推断出的类型**建槽 → 自动 spill，解除"必须加 :T"限制。

### 先验化的代价/限制（诚实）
1. **帧槽号清单必须在分析期就确定**：Sema 必须严格按"预扫描清单"建槽，分析过程
   若发现清单遗漏（复杂控制流没扫到）要 panic 或兜底——对预扫描的**完备性**要求高
2. **坑 43（分支内提升的 Liveness/状态）是独立问题**：先验解决"用什么形态",
   不解决"跨分支 live 怎么算"——不因先验化自动消失
3. 泛型实例化/内联泛型调用的槽号归属需提前敲定（§D 想法 A 的 ⚠️）

---

## G. 待逐个探讨清单

1. **重载机制先验化** 的具体设计（预扫描的 ZIR 表示/标记形态、清单完备性保障、
   Sema 严格按清单建槽的执行约束）
2. **挂起动作折叠**（backlog 3 号，z_suspend AIR 指令）——先验化后是否更顺/是否
   应该一起做
3. **跨挂起检测收敛**（独立模块 + 单测）——先验化的 Sema 内等价物
4. 推断类型 var 自动 spill（解坑 47）的边界（comptime/动态类型/大类型帧拷贝成本）
5. 泛型实例化下的帧槽分配策略

---

## P1 判定语义定稿（跨挂起判定，2026-08-18 探讨）

> 前提事实（实代码）：
> - zWalkBodyInsts（Sema.zig:1414）已有 depth/loop_block 上下文，**无"挂起点序号"**；
>   遍历序 = 语义分析序（condbr: then before else；switch: special before scalar）；
>   ZIR body 是分段的（主 body + extra 子体切片），**无全局线性指令号** → 判定
>   只能靠"遍历序事件计数"，不靠绝对位置。
> - scanZCallPromotions（Sema.zig:1800）现状 = **过保守"事件顺序"决策**：非最后
>   事件的 z_call **无条件提升**（不看是否真的跨 use）。→ 现提升集 = L1 事件顺序
>   判定；P1 要定的是更精确的 L2 use 判定。

### 判定模型（DFS 遍历 + 单调事件计数）
- `evt`：遍历到的挂起点（suspend_block / z_call）计数，单调递增
- `def_evt`：值来源处的事件号（var 的 alloc / z_call 结果的后续）
- 每条 use：`use_evt` = 遍历到该 use 时的计数
- **判定跨挂起 ⟺ 存在 use 使 use_evt > def_evt**

### 三个层次（v1 安全优先，逐步精确）
- **L1 事件顺序（现状已实现）**：只看"是否有 later event"，不看 use——所有 z_call
  无条件提升（过保守 → 帧略胀，语义正确）
- **L2 use 位置判定（P1 目标）**：收集值与 use，按遍历序事件计数比较——把"必然
  不跨"的值摘出（帧更小、性能更好）
- **L3 循环精确**（后续优化）：循环内 def+use 都在"同一迭代 yield 前"（回绕会
  重 def）→ 可摘出；v1 先保守兜底

### 规则
- **R1（无循环）**：use_evt > def_evt → 跨。DFS 遍历序继承"到该点的最少事件数"，
  use 在挂起点之后的判断 = 单调计数比较，正确。
- **R2（condbr/switch 分支）**：分支入口 save evt、出口 restore（then/else 共用
  父基准，互不泄漏）→ 分支内 use 的跨判定精确（只相对"父入口必经过的事件"）。
  - 已知安全误判例：`if(c){@yield}else{use(x)}`（x def 在 if 前）——else 内
    use 判"跨"，实际 else 路线不经过 yield —— **安全误判方向**（提升不必要值，
    语义仍对），接受。
- **R3（loop 兜底）**：use 或 def 位于**含挂起点的 loop body** 内 → **保守判跨**
  （除 comptime/常量）。原因：回绕使"label 后重放段"覆盖 body 开头——
  `while { use(x); @yield(); }`（x 外层 def）use 在 yield 前 DFS 判不跨，但
  第二次 resume 从 yield 的 label 跳入 → 回绕 body 开头 use(x) 读死值 → 必须跨。
- **R4**：comptime 常量/立即数永不跨。

### 对最小原型的影响（关键：分两步）
- **原型只用 L1（现有 scanZCallPromotions 保守集）**：不动扫描，只改
  "引用解析形态"（提升值 → 段级槽 load，替代重载机制）——先通架构、验 49 测试。
- **L2 精确化（use 判定）作为第二步**（原型绿后）：顺带解坑 47（推断类型 var
  精确判定后自动 spill，不再一刀切报错）+ 减少误提升（帧变小）。

### 已知边界（待后续）
- 泛型实例化/内联泛型的槽号归属（§D 想法 A ⚠️）
- loop 内 L3 精确化（性能 vs 帧尺寸的权衡）

## 最小原型方案（重分析 → 物化，2026-08-18 定）

### 依赖重分析在修什么（终于搞懂）
promote-const-chain（tests/）：`a=leaf(1); b=leaf(2); c=a+b; d=leaf(3); return c+d`
- a、b 提升（z_results 槽，进 z_call_result_reloads）；c=add 语法位于**段 2**（b 之后）
- 段 3（d 之后）use(c)：重放从 d 的 label 跳入 → **段 2 的 add AIR 不可达（死值）**
- 现状：c 的 add 分析时操作数命中提升值 → 登记依赖；边界 2 zReload **重分析 add**，
  在段 3 重新生成 add（用最新槽 load）→ inst_map[c]=新 add → use(c) 正确
- **本质**：ZIR 语法位置（段 2）≠ 值需要在的段（段 3）→ 事后在边界"搬运"

### 先验化替代 = "物化"（def 处存槽，替代边界重搬）
- 预测知道 c 跨（或保守：c 依赖提升值 → 一律物化）
- Sema 分析 add 时（段 2）**当场物化**：add 结果 store 进链式槽 → 登记进
  z_call_result_reloads → inst_map[c] = 槽 load
- 段 3 use(c) → 边界 2 已 load c 槽 + 覆盖 inst_map[c] → **直接解析，无重分析**
- 首次完整执行：段 2 执行 add → store 槽；段 3 load 槽 = 正确值 ✓
- 重放：从 d label 跳入，段 2 不执行 → 槽值 = 首次写 ✓

### 关键张力（"不动扫描"的边界）
帧类型先验合成（synthesizeZFnFrameType），**链式槽数必须预先知道** →
必须新增一个**轻量预扫描**（数"直接/间接依赖提升值的指令"数，作链式槽上界）——
这**不是 use 位置分析**（L2），只是"依赖指令计数"（L1.5），比 L2 简单得多。
→ 修正用户设想："不动扫描" = 不新增 use 分析（L2 不做），但必须加"依赖计数扫秒"。

### 改动清单（最小原型）
1. 新增轻量预扫描：数"依赖提升值的指令结果"上界 → 帧类型 z_results 槽数 =
   promoted_count + chain_upper_bound
2. 分析中：解析到提升值（命中 cur）的指令 → 结果物化到链式槽 + store + 登记进
   z_call_result_reloads（pj 递增）
3. zReloadZCallResults：**删除依赖重分析段**（坑 40/41 的登记与幂等重放）
4. 删/停用 z_call_dependents / z_resolve_hit_count / z_reanalyzing（保留结构暂注释，
   验证后再清理）
5. 验证：promote-const-chain 仍 t:0011 + 全矩阵 68/68
6. 后续：L2 use 分析缩小物化集（帧更小）→ 解坑 47

## 深水区修正（2026-08-18 实施前评估，重要）

### 实地核查后的修正结论
synthesizeZFnFrameType（Sema.zig:1343）**分析前一次性合成**帧类型：
- z_results / locals 槽 = 预扫描的**显式类型数组**固定字段（extern 布局）
- 推断类型 var、链式值（c=a+b）的**类型只有 Sema 分析到才知道** → 无法进帧先验合成

**→ "物化到帧槽替代重分析"撞上"帧先验 vs 运行期才知道的类型/槽数"这堵墙**：
- 隐式重分析（现在）的优势恰恰是**不占用先验帧**（每次边界重算 add，无持久槽）
- 物化（先验化）要求**持久槽 + 先验类型**——推断/链式类型不可预扫 → 要么字节池 spill
  （`z_extra: []u8` 动态对齐分配）要么动态帧字段 → 触碰帧布局/类型合成核心
- **工程量修正：1 天 → 3-5 天**，且风险面大（帧布局是@frame()/驱动/协议的基础）

### 调整后的实施路线（务实）
- **P0（本次，建议）：结构化重构**——把依赖重分析/重载/提升逻辑从嵌入式抽成独立
  函数模块 + 职责注释 + 接口边界（zReloadZCallResults 的重分析段、z_call_dependents、
  z_resolve_hit_count、事件顺序保守判定集中）。**语义零变化、风险极低、bug 面立刻
  降低**，并为先验化留出干净接口。
- **P1：挂起动作折叠（z_suspend AIR，backlog 3 号）**——独立收益。
- **P2（远期）：字节池 spill / 动态帧字段** —— 真正承载推断 var + 链式物化 →
  先验化落地（届时重载机制可整体退役）。

## P1 设计定稿：z_suspend 无 kind（2026-08-18 探讨结论）

### 论证：kind 参数非本质（用户洞见：cancel = 常规 resume 路径 + task cancel flag）
yield/cancel 机制**同构**（都是"存 frame.index + 跳出口"），差异仅 3 处，
且全部可编码进"目标 label"，无一需要独立语义名：

| 差异点 | yield（挂起） | cancel（取消） | 本质 |
|---|---|---|---|
| 存入 frame.index 的恢复地址 | &resume_label（下次 @resume 回来） | &ldone（再进来直接 done 尾） | 一次 store，label 不同 |
| 出口跳转目标 | lyield → ret 0 | ldone → ret 1 | 一次 jump，exit 信号不同 |
| 登记表 | z_yield_jumps | z_cancel_jumps | **纯 finalize 回填残留**，折叠后消亡 |

→ **cancel = "恢复地址指向 ldone 的挂起动作"** = 被外部 flag 强制的 return；
机制骨架与 yield 完全同构。

### 设计（修正版，替代"带 kind"草案）
```zig
z_suspend { resume: Air.Inst.Ref,   // label_addr(&resume_label) 或 label_addr(&ldone)
            exit: enum { ret_0_suspend, ret_1_done } }
```
- yield 实例：`{ resume=&resume_label, exit=ret_0 }`
- cancel 实例：`{ resume=&ldone, exit=ret_1 }`
- **Liveness**：像 indirect_jump 一样**不杀 live 集**（yield 形态值穿越挂点；
  cancel 形态多保几个死值，ldone 后只有 ret，无害）——不为 Liveness 引入 kind
- 副作用：顺带消掉"哲学冲突"风险的一半（通用语义指令，非专用变体对）

### 执行状态：设计定稿，**待执行**
顺序建议：先定 T-event 的 payload 契约（哪怕只定"空事件槽先 void"），或
**预留空 payload 先做浅折叠**（保留 label 指令，只折叠 save+exit 动作；
resume label 的 Liveness 语义是命根子，深折叠风险翻倍）。
