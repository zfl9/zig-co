# `zcall` 的站点内联（当前形状判据：纯尾）：判定、等价性与边界

> 判定档，不作判据：落地时与实现同一批写进 `z-spec.md`；待办与验收口径在 `open-issues.md`；
> “在声明处标记内联”这条已否决方向的判词在 `closed-issues.md`。
> 本文保存的是**为什么判据是这几条**、等价性怎么成立、帧与参数副本的读数、实现清单，以及本次
> 明确不做的放宽方向。
>
> 读数水线：指纹 `1529ca78404894bb73cb52f8adc4063d5b0b03b62deb72eb31676fa36d49b9bd`（2026-12-08），
> 读法 `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh event-loop-task-contract`
> ＋ `python3 work/instruments/frame-bytes.py`。

## 术语

| 词 | 指什么 |
|---|---|
| 纯尾 `zcall` | 站点是所在 body 最终 `ret` 的操作数（站点与 `ret` 之间没有值操作、分支、容器） |
| 挂起类 z 元素 | `zcall`／`zfor`／`@yield`：只有它们产生挂起点（`zfor` 每次条件求值发一条隐式 `zcall` 驱动 `next`）。`@spawn`／`@resume`／`@cancel` 是驱动原语，`@task` 是 zfn 内的 task 指针占位：四者都不产生挂起点 |
| 纯尾体 | 唯一**挂起类** z 元素是纯尾 `zcall` 的 zfn body（同步前缀可以带驱动原语，见 §4） |
| 站点内联 | 把该站点的 callee body **拼接**到站点位置、**替换**掉那条 `z_call` AIR 指令 |
| `inline_candidate` | AstGen 的**站点级形状判决**：当前形状成立时，写进该站点 `ZCall`／`ZFieldCall` payload；Sema 再叠加 callee/类型条件。它不等于最终是否内联 |
| `z_inline_possible` | Sema 在 `analyzeCall` 内合成的站点可行性：`inline_candidate` ∧ callee/声明边界条件 ∧ caller 无活跃 IES；仍是局部量 |
| `z_inline` | Sema 的最终决定：`z_inline_possible` ∧ callee UserRet 与 caller 返回类型 `.eql`，并在错误联合时排除显式拼写指向的推断集；不写回 ZIR |

## 1. 代价在哪：每层 `zcall` 的参数副本

lowered zfn 的机器签名固定为 `(task, frame, result, params)`，用户实参按 `ZFnParamFact.PassingMode`
分两档传递（`z-spec.md` §3.1「参数的传递档位」与 §4.1）：`frame` 参数的每个占槽实参由 caller
store 进 `children.c{k}.params`，callee 的序言再按槽 load 回来（`CallSite.appendUserParamStores` 的 `.frame` 区段）；
`stack` 参数打包进 per-drive `StackParams` tuple，经第四参 `params` 传入。两档在 `zcall` 层都发生
一次单向拷贝，`frame` 那份是**跨 drive 恢复的持久状态**，首入后永不重写，lower 侧消不掉。本节
下面的读数是堆叠参数落地前的 measurement waterline，保留原数；`stack` 档的收益另见
`2026-12-15-stack-param-passing.md` 与 `perf-baseline.md`。

`tests/event-loop-task-contract.zig` 的分层读数（单位 B）：

| body | 形状 | pc | params | locals | child | total |
|---|---|---|---|---|---|---|
| `request` | leaf，1 个挂起点在循环体内（`bodies=6`） | 1 | 21 | 48 | 0 | **80** |
| `connect` / `sleep` | compositor，单站点 | 1 | 16 / 12 | 0 | 80 | **104** |
| `write` / `read` | compositor，单站点 | 1 | 20 | 0 | 80 | **112** |
| `session` | compositor，3 站点 | 1 | 8 | 0 | 112 | **128** |

一次请求经 `session → read → request` 的参数账：

| 层 | 参数 store | 参数 load | params 槽 |
|---|---|---|---|
| `session` → `read`（loop, conn, want, ticks） | 4 | 4 | 20 |
| `read` → `request`（op, loop, key, produced, ticks） | 5 | 5 | 21 |
| 合计 | **9** | **9** | **41 + 20 对齐** |

⇒ **成本的主项是每层一份参数副本与它占的帧**，少一层 dispatch 是附带项。所以内联的验收指标是
每层的参数 store/load 计数与 `frame-bytes` 的 `params`/`child` 组，不是墙钟（墙钟只在收口时校一次）。

`pc`/`locals`/`child` 三组已经有按需机制（`pc` 按挂起点数收窄、locals 的 promotion 与值级 spill、
child 的 union 取最大），**`params` 是唯一仍然“全量”的组**：每个占槽参数无条件 store 一次、load 至少
一次。降低它的开销需要两条杠杆，本档讲第一条（减少**层数**），第二条（减少每层走帧的**参数**）登在
`open-issues.md`：两者不重叠——内联后，被内联的 callee body的实参已经不跨帧边界；剩下的层再谈哪些参数仍需帧槽。

## 2. 为什么只能在 Sema 内联

1. `sema.air_instructions` 的生命周期是**一个 body**：`Sema.analyzeBody` 把表交给调用者后清空
   （`src/z_lowering/Pass.zig` 的 `lowerFnBody` 把这条写成前提）。pass 看不到别的 body 的 AIR。
2. callee 的未-lowering AIR 在 pass 里**不存在**：`CallSite.decode` 必须先 `ensureFuncBodyUpToDate(callee)`
   才能从 `zcu.zfn_frame_types` 取到 child 槽要嵌的帧类型，而这一步已经把 callee 的 body 交给它自己的
   `lowerFnBody` 就地重写成状态机。
3. 内联机制已有实现：实参映射、`ret` → `br`、错误双臂、peer type、`dbg_inline_block` 都在
   `Sema.resolveAnalyzedBlock`。单结果尾 `break` 时它把子 block 的指令**直接 append 进父 block**，
   连 AIR `block` 都不留。

所以内联点只有一个：`Sema.expandZCall` 里对 `analyzeCall` 的调用。内联后的 AIR 与手写 body 同形，
**pass 侧零改动**——这正是本仓对这类改动的口径（证明 AIR 满足 pass 既有不变量，而不是给 pass 加能力）。

## 3. 边界闭集：内联不能动的东西

| 边界 | 现行判据 | 内联为什么不动它 |
|---|---|---|
| z 指令只在 zfn body | `Air.isZFnOnlyTag`（`z_yield`/`z_call`/`z_task`）＋ pass 的 `alwaysAssert(is_zfn, ...)` | 内联只发生在 zfn body 内（`zcall` 的源码级前置条件），callee 也是 zfn；内联不改变谁的 body 是 zfn |
| 类不可混 | `z-spec.md` §1.1「分类约束」（zcall/zfor 与 `@yield` 混用＝编译错）、AstGen 的 fnDeclInner 尾部扫描、pass 的混用 abort | 判据下 caller 无 `@yield` 且唯一挂起类 z 元素是被**替换**掉的站点 ⇒ 内联体的挂起类 z 元素集合就是 callee 的全部挂起类 z 元素（前缀的驱动原语不是挂起元素），而 callee 已通过 §1.1 ⇒ 不混；caller 的类变成 callee 的类 |
| 取消切断是**站点级**契约 | `z-spec.md` §5.5「取消切断边界」：只切 `zcall` 站点 done 路之后的尾巴，`@yield` 上没有 guard | 被内联站点的 guard 本来就在 `CallSites.collectCallTails` 的 `cancel_guard_elided` 里（§5 论证），切断与不切断可观察等价 |
| cleanup body 是**站点处 scope 链**的快照 | AstGen `cloneZDefers` 的范围写进站点 payload（`len == 0` 写 `(0, 0)`）→ Sema `zCallCleanupBody` → `expandZCall`／`attachZCallCleanup`；`CallSites.collectCallTails` 对 cleanup body 含运行期指令的站点保留 guard（只含无运行期记录的 cleanup 不 veto） | 判据要求**站点处** live plain defer 与 live errdefer 都为空 ⇒ cleanup 无运行期成员（无 cleanup child 或只有空/无运行期记录）⇒ 该站点本来就在 `cancel_guard_elided` 里，不存在要 splice 的 cleanup |
| 结果位置是 last-write 值 | `z-spec.md` §5.5「取消路径上的结果位置语义」 | 判据下站点投递形状恒为 `.result`（或 zero-width），两侧写**同一位置同一值**（§5） |
| `@task()` 是同一个 task | 帧全部嵌在同一块分配里（`z-spec.md` §3.1、§5.1） | 内联后 `z_task` 读 caller 的 task 参数，同一个 task；这是内联成立的关键事实 |
| 每个 zfn 仍要有自己的 lowered body 与 published frame | `CallSite.decode` 的 `zfn_frame_types` 查找 | 内联是**站点级**决策：callee 自己的 body 照旧被分析、发布，可被 `@spawn` 与别的站点调用 |
| 挂起点集合与 pc 空间 | `TagSets.suspend_point = { z_yield, z_call }`，`LabelTables` 给两者编同一个稠密序号 | 内联只是把 `z_call` 从 caller 的 body 里换掉，序号重编；pc 空间本来就同时容纳两类 |
| comptime 面 | `@yield`/`zcall` 在 comptime block 被 `failIfComptime` 拒 | 内联只在 runtime body 发生 |

## 4. 判定规则（隐式、确定性）

标记位置的裁定（用户裁定，2026-12-08）：**不在调用点之外加任何标记**——注册处标记、关键字、
内置函数都不加；判据放在 `zcall` 站点，由编译器隐式执行。否决理由留在 `closed-issues.md` 的
「在声明处标记 zfn 内联」条。

```
inline_eligible(site) :=
    site.inline_candidate            // AstGen 的当前纯尾形状判决，回填到站点 payload
  ∧ callee 是直接调用（comptime 已知函数值）      // 形状不限，见下
  ∧ callee 不是 noinline、不是变参、UserRet 不含推断集
  ∧ caller 无活跃 IES
  ∧ callee 的 UserRet .eql caller 的返回类型      // 错误联合时再排除显式拼写的推断集，理由见下
```

`site.inline_candidate` 展开为四条**源码形状**事实，全部在 AstGen 就知道：

1. body 内**挂起类** z 元素恰好一个，且是一条源码 `zcall`（无 `zfor`、无 `@yield`）；`zfor` 的隐式
   `zcall` 站点也属挂起类：它的站点不是最终 `ret` 的操作数，且一个 `zfor` 会发多条站点；
2. 该站点是 body 最终 `ret` 的操作数；
3. **站点处**的 live plain defer 与 live errdefer 均为空（按作用域链判，不是整函数扫描，见 §4.2）；
4. 站点之前的同步代码不受限制——实参与上下文的预处理正是这类 body 的用途，也是它值得被内联的原因。
   前缀里可以有 `@spawn`／`@resume`／`@cancel`（驱动原语）与 `@task`（当前隐藏 task 指针参数的
   占位），它们都不产生挂起点，也不与 `zcall`／`zfor` 构成分类混用；红线只有一条：不能再有
   第二个挂起点。

第 ⑤ 条是 Sema 侧的类型同一性：**两侧返回类型必须 `.eql`**。理由在 §5 前提 1：只要 `return` 处会
被插一条 coercion（典型是错误集变宽，`error{OOM}!T` → `anyerror!T`），`ret` 的操作数就不再是站点，
`callTailShape` 落不到 `.delegated_direct_return`，今天是带 guard 的，内联后那条尾巴会执行。取 `.eql` 而不是
“coercion 是恒等”，是因为前者不靠对 coercion 纯度的判断就能拿下；代价是推断错误集与集合变宽形状不
内联（那两条本来也不在“每层参数副本”的收益面上）。

**callee 形状不限**（leaf、compositor，站点数也不限）。判据 ① 保证 caller 无 `@yield` 且唯一挂起类 z 元素
就是被内联的站点，而站点是被**替换**而不是与 callee 并存：内联体的挂起类 z 元素集合就是 callee 的全部
挂起类 z 元素，而 callee 自己早已通过 §1.1 的分类约束 ⇒ 不可能出现混用，**caller 的类变成 callee 的类**。
内联对 callee 完全透明：callee 的 body、帧类型与调用约定都不变，被改写的是 caller 的 body（把 callee 的
body 拼到站点位置）；callee 自己的 lowered body 照旧发布，仍可作 `@spawn` 目标或被别的站点调用。两类
callee 的帧收益不同：leaf 那一层（`pc`/`params`/`locals` + `child` 槽）整个消失；compositor 消失的是它
自己的 `pc`/`params`/`locals`，它的 children 并进 caller 的 child union（union 宽度不变）。

**拼接不变量：** 判据 ① 与 ③ 合起来说的是“caller 在站点处不提供任何挂起类 z 元素，也不提供任何 defer
逻辑”，所以内联是一个纯拼接：内联体的**挂起类** z 元素（`z_yield`／`z_call`）**种类与数量与 callee 完全
相同**（caller 贡献 0，被替换的站点也不留）；同步前缀里的 `z_spawn`／`z_resume`／`z_cancel`／`z_task`
不属于这条不变量，它们在内联体里照常各算一条。两者只在帧与结果落地上不同。这把“语义无变化”化简成
一句可检验的话：*callee 的 body 在 caller 的帧里跑、实参绑定为 caller 的 SSA 值、结果交回 caller 的
结果位置*；今天它只是跑在子帧里，结果由 callee 的 `ret` 直接写同一个位置。

### 4.1 等价刻画：只 prepend，不 append

“拼接”不区分前插与后接，而**后接那一半正是判据 ② 与 ③ 排除掉的东西**。内联后的形状是：

```
内联前：caller = [同步前缀] → store args→child.params → call callee → [caller 的后缀]
内联后：caller = [同步前缀] + [callee body 原样]
```

- **prepend 的只有 caller 的同步前缀**：它相对 callee body 的副作用顺序不变；消失的只有往
  `child.params` 的那次 store（帧内部写，不可观察）。
- **没有 append**：判据 ② 保证无后缀逻辑，判据 ③ 保证无 defer clone（AstGen 给站点的 cleanup range
  本来就是 `(0, 0)`）；callee 自己的 `ret` 变成“把值交给 caller 的 `ret`”，而那正是 `.result`
  投递今天已经在做的事。

由此三条可检验的不变量，比单纯的 z 普查更完整：

| 不变量 | 为什么成立 | 怎么测 |
|---|---|---|
| 挂起类 z 元素（`z_yield`／`z_call`）的种类与数量 = callee 的 | caller 贡献 0、站点被替换 | `z-inst-counts` 的 `z_yield`／`z_call` 逐 tag 对账；前缀的 `z_spawn`／`z_resume`／`z_cancel`／`z_task` 另算 |
| 挂起点顺序 = callee 的 | 前缀无挂起 ⇒ 不参与 `plan.label_tables.suspend_points` 编号 | `emit: … suspend_points=N` 与 pc 序 |
| 切断目标重合 | 无后缀 ⇒ “切到内联体出口” ≡ “切到 callee 出口” + 那次 trivial hand-back | compositor callee 的取消路径钉子 |

第三条是 §5 取消论证的干净版本：callee body 内部的切断点、顺序与 cleanup 集合一个没动，只是切断的出口从
callee 的 `ret` 变成 caller 的 `ret`（canceling 下那次 store 是 `z-spec.md` §5.5 已裁定为 dead 的写）。
收益也从这条刻画直接读出来：**实参不必跨帧边界**——今天前缀算出的值要 store 进子帧 params、再由 callee
序言 load 回来；内联后它们就是 callee body 直接用的 SSA 值（跨挂起时由 spill 分析停进 caller 的帧，与
原先占 params 槽等价，少一次拷贝）。

这不是“优化开关”，是**确定性的语义**：同一份源码在任何优化档、任何数据类型下判决相同，不依赖
类型布局、读者计数或数据流。与 Lua 的纯尾调用同构：那里是不涨栈，这里是**帧字节不随纯尾体层数增长**
（`@spawn` 的分配尺寸随帧走，所以它经分配失败这一条路径对用户可见）。

**不满足判据不是错误**：判据是授权的形状，不是拒绝的形状。站点写成别样子只是不内联、走普通 `zcall`
路径（与 Lua 的纯尾调用同一口径：不满足条件就是普通调用）。因此本特性**不新增任何诊断**，也没有
`tests-reject/` 新条目；想确认某形状到底内联不内联，看判据，不看报错。

### 4.2 为什么是“站点处的 live 集合”，不是“整函数无 defer”

两条 live 判据性质不同，不能合成一条整函数扫描：

- **plain `defer`**：要求站点处 live plain defer 为空，等价于要求“这个站点本来就在 `cancel_guard_elided`
  里”。`CallSites.collectCallTails` 的第一道 veto 是“cleanup body 含运行期指令就保留 guard”，而 cleanup child
  存在 ⇔ AstGen 的 `cloneZDefers` 在站点处取到非空范围（`len == 0` 就在 payload 里写 `(0, 0)`）；
  仅含调试/无运行期记录的 cleanup 即使存在也不会改变取消语义。
  于是 §5 的等价性引理可以直接引用 pass 的既有判定，不需要新论证。
- **`errdefer`**：要求站点处 live errdefer 为空同样是**语义必需**，不是保守。现在 `cloneZDefers` 把
  live errdefer 一起克隆进 cleanup：站点处有 live errdefer 时，cancel guard 的取消臂会运行它，
  `|err|` 捕获值为合成常量 `error.ZTaskCanceled`；若内联删掉站点与 cleanup 宿主，callee body 落到
  自己的正常返回/错误出口，同一个 errdefer 的展开会捕获 callee 的真实错误集（或根本不在同一退出点
  上运行），可观察行为与捕获类型都会改变。`inline_site_clean = cleanup.len == 0 and
  !defer_counts.have_err` 仍保留两个半边：后者的源码形状事实与前者对齐。

“整函数无 `defer`/`errdefer`”是这两条的**充分但过弱的近似**：站点是 body 最终 `ret` 的操作数，所以站点
之后不可能再有 `defer` 语句（不可达），“站点 live 为空”自动蕴含“站点之后为空”；而过弱的那一半是站点
之前**已退出块**里的 `defer`——它不在作用域链上，不该阻止内联：
`{ defer log(); use(x); } return zcall f(args);` 应当内联。两条事实都在站点处可读：plain 与 errdefer
都在 `cloneZDefers` 克隆的 live 集合里（`cleanup.len == 0` 即空集），`genDefers` 错误面那一族与
clone 的成员范围一致。

## 5. 等价性：为什么取消切断与不切断在这条形状上不可区分

三项前提，都从判据推出：

1. **站点投递形状是 `.result`（或 zero-width）**。先由第 ⑤ 条（类型同一）保证 `ret` 的操作数就是
   站点本身：`Sema.coerceExtra` 在 `dest_ty.eql(inst_ty)` 时原样返回操作数，不插指令。然后
   `CallSites.collectCallResults` 按站点的**唯一** 落代码读者定形状：读这条指令的是 `ret` ⇒ `.result`；
   `all_reader_count == 1` 由判据保证；`targetAcceptsCalleeResult` 比较的是 callee 的 UserRet 与 `ret`
   的类型，两者在判据下是同一个类型。于是 `CallSites.callTailShape` 得到 `.delegated_direct_return` /
   `.zero_width_direct_return`。
2. **continuation 是纯 return**。判据保证站点之后只有那条 `ret`，外加 `arg`/`ret_ptr`/`dbg_*` 这些
   不落代码的记录 ⇒ `CallSites.callContinuationIsPureReturn` 接受。
3. **没有 cleanup child**。判据要求站点处 live plain defer 与 live errdefer 都为空 ⇒ `collectCallTails` 那条
   “cleanup body 含运行期指令就保留 guard”的 veto 不触发；errdefer 的 live 为空则保证 continuation 里没有
   `is_non_err` 分支（前提 2）。

⇒ 满足判据的站点**必然**落进 `cancel_guard_elided`。这是由判据推出的**子集关系**，不是内联的合法性
定义（关系见 §5.1）：因此内联的等价性可以直接引用 `z-spec.md` §5.5 步骤 4 的既有授权，不必为取消
路径再立一条引理。更直接的说法是 §4 的拼接不变量：内联体就是 callee 的 body，所以“内联前后等价”只剩
两件事要核——body 跑在哪个帧、结果由哪条 `ret` 落地。逐事件对照如下：

| 事件 | 不内联（今天） | 内联后 |
|---|---|---|
| callee 完成 | callee 的 `ret` 写 caller 的 result location（`.result` 投递） | 内联体的 `ret` 写**同一位置、同一值** |
| canceling 时 | guard 已被省掉 ⇒ 直接走 done 路 | 无 guard ⇒ body 直接退 |
| caller 自己的 `ret` store | 跑，但 `Emitter.emitRet` 的 `needs_store` 为假（操作数是 call site，值已由 callee 直接写入结果位置）⇒ 不落 store | 跑，`needs_store` 为真（操作数不再是 call site）⇒ 把内联值 store 到同一结果位置 |
| 用户 defer | 站点无 live defer（判据） | 同一作用域退出时同样为空 |
| 终态 | drive tail 把 canceling 下的 `.done` 翻成 `.canceled` | 同一处 |
| pc / 序号 / 帧版式 | 实现细节 | 实现细节，见 `z-guide.md` §7 的「不承诺」 |

⇒ **可观察行为相同，唯一差异是帧字节**（少一层 `params` 槽与一层 child 槽的嵌套）。这就是它该写成
语义、而不是“优化可能做也可能不做”的理由：用户在源码层分辨不出两种写法，但任务分配多大、因此会不会
OOM 是可分辨的，而“可能做”的优化允许编译器给出两种内存占用。

取消路径上那次 `ret` store 不破坏等价：它写的是 `z-spec.md` §5.5「取消路径上的结果位置语义」
已裁定为 dead 的写入（leaf 在 canceling 下正常 return 也照写，值不可观察；root 侧再由终局 tag
`.canceled` 使其不可达）。

**残留风险**：前提 1 依赖两件事——`ret` 处不插 coercion（第 ⑤ 条已把这一条做成准入条件），以及
`CallSites.collectCallResults` 当前的目标选择（`.caller_result` 委托、共享 `.stack` 槽或 `.frame` 槽）。若将来为某类结果引入新的来源，使该站点不再落
`.caller_result`，pass 会给这条站点发 guard，而内联后没有站点可发——论证即失效。§9 的 UserRet 变体钉子钉住
这些前提；判据写进 spec 时把这两项依赖一并写明。

### 5.1 与 pass 的 guard 省列是什么关系

两条**独立的决定轴**，产物不同，代码路径也不相交：

| | 裁的是 | 收益 | 作用对象 | 判据 |
|---|---|---|---|---|
| pass 的 guard 省列（`collectCallTails` → `cancel_guard_elided`） | 一条**仍然存在**的站点上那条 `canceling` 检查要不要发 | 少一次 `canceling` load 与一条 `z_cond_br`（块频、代码尺寸） | 站点级、指令级 | AIR：`callTailShape` + `callContinuationIsPureReturn` + cleanup body 无运行期指令 |
| 站点内联 | 整层子帧与那条站点要不要存在 | 一层帧（params 槽与 child 槽嵌套）、一层参数 store/load、一层 dispatch | 帧／ABI 级 | 源码形状 `inline_candidate` + callee/type 条件 |

- **决定互不调用**：内联在 Sema 删掉 `z_call` 后，pass 根本没有这个站点可看；pass 的省列只对留下来的 `z_call` 生效。identity `@as`、`noinline` 等站点会被省 guard 但不会内联（六颗改形钉子就是这种样本）；一旦内联，站点消失，省列对这个站点没有输入。
- **内层站点不自动继承省列**：callee body 里若还有一个未内联的尾 `zcall`，外层内联会把 callee 的 `ret` 变成到 inline merge 的 `br`。inline block 被物化时（Debug 的 `.dbg_inline_block`，或多返回值），内层站点在它自己的 body 里的 continuation 是 `br`；`callContinuationIsPureReturn` 只接受 `ret`/`ret_safe`/`ret_load`，所以会保留内层 guard。只有 inline block 被摊平（单尾 break 且 `need_debug_scope` 为 false；实测 `-OReleaseFast -fstrip`）或内层站点也递归内联时，内层站点才可能省 guard。语义上这条取消切断仍是空的（`br` 到 merge + 外层纯返回），所以这是保守的漏省，不影响正确性；要消掉需要让 pass 看穿 inline block 的 join，是另一条优化。**这条漏省与候选实现登记在 `open-issues.md` 的「内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard」条。**
- **不是同一个集合**：只有零宽直返或 caller-result 委托的 pure tail 会省 guard；源 store/ret/br 复制结果的站点（包括 `r = zcall f(); return r;` 与 `return r`）都不在省列集合，guard 保留。反过来，不在省列集合里的站点（例如站点处有 live plain defer 或 errdefer）不能按当前“删除站点”的变换内联——删掉 `z_call` 会同时删掉 guard 和 cleanup 的宿主，cancel 时该跑的 cleanup 与应切断的尾巴都会失去。要让这种站点内联，必须保留/重建 cleanup 与切断，另立一条取消论证；本判据刻意不进去（见 §8）。
- **共享语义前提，不共享实现**：两件事都要求“该站点 done 路的取消切断在语义上是空的”。pass 在已有 AIR 上问它，只删一条检查；Sema 在 AIR 还不存在时用源码形状问它，删整层。inline 的等价性不是从 pass 的实现里“调用”出来的，而是这样陈述的：**若这个站点不内联，它会被 pass 省 guard；内联后的行为与省掉该 guard 的对照实现相同**。因此源码判据必须是省列判据的子集；这是证明义务，不是运行时依赖，由 §9 的探针/门钉住（⑤ ⇒ `callTailShape` 非空；③ 的 plain 半边 ⇒ 无 cleanup child；② ⇒ `callContinuationIsPureReturn` 接受；内联候选集合 ⊆ `cancel_guard_elided`）。
- **“完全正交”要加限定**：独立的是决定与产物；不能把“正交”读成“inline 不需要‘切断为空’这个前提”。没有这个前提，删除站点 guard 就不是等价变换；§5.2 展开这条论证。

临时 probe（指纹 `55c6184e`，`--verbose-air`）：`outer -> zcall mid -> zcall noinline leaf`，`mid` 是
纯尾体、`leaf` 是 `noinline zfn`。Debug 与 `-OReleaseFast`（未 strip）的 `outer` 都有内层站点的
`load(bool)` + `z_cond_br`；`-OReleaseFast -fstrip` 下这条 guard 消失，内层站点直接汇入外层 `ret`。
这正好对上前面的“inline block 物化/摊平”条件。

### 5.2 为什么必须是纯尾：被删掉的是站点自己的 cancel guard

先把“删掉了什么”说准。内联替换的是 **caller 的 `zcall` 站点**，不是 callee 的内部站点：

- caller 的 `z_call` AIR、它的 cancel guard、cleanup child 的宿主、child frame 与参数副本消失；
- callee body 里仍然存在的 `z_call`/`z_yield` 原样拼进来。`z_call` 带着自己的 guard 与 cleanup，按
  `Emitter.emitZCall` 的站点规则各自发射；`z_yield` 仍没有 guard（取消在 yield 上是协作式的）。
  所以“少了一次站点取消切断”少的是 **caller 在站点 done 路上的那次 `canceling` 检查**，不是
  callee 内部的取消。

本节把“站点之后”限定为站点 done 路上的 **call tail**（同一 caller body 中站点之后到函数出口的
caller 指令）；“caller-authored 指令”与“compiler-generated 指令”按 `glossary.md` 的定义区分。
按判据，源码形状是结构条件，不是效果分析：区间里只要出现 caller-authored 指令就拒绝，即使它
可能是死代码；这是比“运行时确实有语言可见效果”更强的充分条件。区间检查由 AstGen 的
`zTailIntervalIsBookkeeping` 回答（站点实参前缀之后到最终 `ret` 的全局指令位点之间只允许簿记），
所以常量别名（`const r = zcall f(); observed = r; return r;`）不会被当成纯尾：它的 `ret`
操作数与站点是同一个 ref，但区间里的 store 是 caller-authored 指令。
“指令”而不是“语句”是这条判据的关键：`defer`/`errdefer` 语句本身不向指令表发射任何东西（它
的 body 作为一个 range 进 `astgen.extra`），落在区间里的是 body 自己的指令。所以站点**之后**
声明的 defer 靠 body 里的 store/call 被拒（`tests/zfn-inline.zig` 的 `alias_defer_tail` /
`alias_errdefer_tail`，取消结果钉在 `zfn-inline-cancel` 的 `defer_tail`），而空 body 的 defer 可以
接受——它没有可观察效果。

**guard 在 cancel 时做什么。** 未内联时，callee 正常完成（函数返回 `.done`，不是 `.yielded`）后，
站点的 guard 读 `task.canceling`；若为真，走 cancel 分支：有 cleanup 就先执行 cleanup body，然后直接
到 `done_label`，不再回到站点的 continuation；没有 cleanup 就直接到 `done_label`。它切断的是
**站点之后到本函数出口之间的 caller 代码**（以及其后的站点），不是 callee 的返回路；已写入的字节
不动，frame 完好（`z-spec.md` §5.5 的“取消切断边界”）。每一层站点重复这个检查；最外层 drive tail 把
canceling 下的 `.done` 翻成 `.canceled`，不交付 `*result`。

**如果站点之后还有 caller 代码，删除 guard 就改变了 cancel 语义。** 非纯尾站点上，callee 可能在
canceling 置位时仍然完成：典型是协作式 leaf 观察到 canceling 后正常 return；也可能是没有在该次
drive 命中内部 guard 的 compositor，或把结果直通转发的 wrapper。此时：

- 不内联：站点 guard 看到 canceling，切断 continuation；后面的 caller-authored 指令不执行，站点 cleanup（若有）
  执行，最终 `.canceled`。
- 内联：没有站点 guard，inline body 完成后直接落到 caller 的 continuation；原本应被切断的代码在
  canceling 下继续执行，cleanup 也没有在站点 cancel arm 上执行的时机。

如果 continuation 读这个站点的结果位置（`.store`／`.container` 等），或把 inline block 的值当作交付，
观察结果取决于 callee 走到了哪一步：结果位置可能还是调用前的 last-write，也可能已被协作式 leaf 或
直通转发的 wrapper 写入；inline block 的值只在 inline body 完成时出现，如果 callee 的内部 guard 把
控制流切到 `done_label`，continuation 根本不会执行。这些都不是“无论 cancel 与否都交付同一个值”的
稳定结果；`z-spec.md` §5.5 的“结果位置是 last-write 值”只授权 cleanup body 在站点 cancel arm 上
读它，不授权任意 post-site caller-authored 指令在 canceling 下读它。

**纯尾把这次取消切断变成空的。** 站点是最终 `ret` 的操作数、站点处没有 live plain defer/errdefer 时，
站点之后只有那条 `ret`/`ret_safe`（zero-width 则没有 store）；当前判据下投递形状是 `.caller_result` 委托
或 zero-width，`CallSites.callTailShape` 得到 `.delegated_direct_return`/`.zero_width_direct_return`，
`callContinuationIsPureReturn` 接受。源 store/ret/br 复制结果的站点不再省列，guard 保留；这些 continuation
都不是 caller-authored 指令，也不读结果；因此这个站点会进
`cancel_guard_elided`。换句话说，**“纯尾”不是内联的审美条件，而是“站点 guard 的取消切断在语义上
是空的”的源码级充分条件**；删掉整条站点与让 pass 省掉 guard 在这个形状上可观察等价。反过来，只要
站点之后有 caller-authored 指令/结果读/cleanup，guard 的取消切断就不是空的，内联必须保留它；
当前变换没有保留，
所以拒绝。

几句容易说错的话：

- **“defer 在 return 前插入”**：Zig 的 `defer` 是作用域退出代码，不是字面插在 `return` 指令前；
  对本 lowering，live plain defer 与 live errdefer 都会被克隆成站点的 cancel cleanup body
  （`cloneZDefers`），正常退出时同一作用域再跑一遍。两种路径都意味着站点之后还有代码/cleanup，
  所以不是纯尾。ZIR/AIR 的精确形状见 `2026-10-28-defer-errdefer-lowering.md` §2。errdefer
  在取消 cleanup 里以合成错误常量 `error.ZTaskCanceled` 运行（单元素集 `error{ZTaskCanceled}`），
  内联则会把它移到 callee 的真实退出点并改变捕获集合；这正是 `inline_site_clean = cleanup.len == 0
  and !defer_counts.have_err` 的两个半边。
- **“callee 返回 .done，AIR 里是 br 跳出 inline block”**：Sema inline 的 `br` 是 callee 的
  **用户 `ret` 值**汇入 inline block 的 merge，不是 lowering 的 `DriveStatus.done`。callee 内部的
  `z_call` 仍是真实站点，cancel 时仍走自己的 guard 与 `done_label`；被删的只是 caller 在站点上的
  guard。真正需要担心的是 **callee body 在 canceling 置位时仍能完成**，此时 inline body 的完成会
  落到 caller 的 continuation。
- **“cleanup body 没有挂载点”**：这是表示层的后果（cleanup 是 `z_call` 的 child，站点没了就没有
  宿主），语义层的根因是站点不纯尾、guard 的 cancel arm 不能省。当前 `inline_candidate` 只在
  `cleanup_len == 0` 时写；`expandZCall` 对“内联站点却带 cleanup”panic 是兜底。live errdefer 现在会
  产生 cleanup child（body 有运行期成员时），但仍被 `inline_site_clean` 的 errdefer 半边拒绝——
  所以“没有 cleanup body”并不完全等价于“第一条满足”。
- **“只允许一个 z 元素只是为了类别”**：类别保持是必要条件，但不是全部。替换唯一的挂起类元素后，
  合并体的挂起类集合就是 callee 的；caller 若另有 `zcall`/`zfor`/`@yield`，合并体是 caller 的剩余
  元素与 callee 元素的并集：leaf callee + caller 的 compositor 元素会直接混用；同类的多站点则要
  升级成“所有站点同一全局决定”，帧局部量、cleanup 集合与取消证明都不再是单站点局部的。`zfor` 的
  隐式站点也计入这一类；`has_zfor`/`zcall_count != 1`/`has_yield` 三个条件分别在 AstGen 挡住了
  它们。这不是取消切断的理由，而是第二条独立条件（见 §10.9）。

一句话：**内联删掉的是站点自己的 cancel guard；guard 的职责是 cancel 时切断站点之后的 caller
代码并运行站点 cleanup。纯尾是“这条切断无事可做”的源码级充分条件；不是纯尾时删 guard 就会让本应
被切断的代码在 canceling 下继续执行，或丢掉 cleanup。**

## 6. 内联后的 body 与 pass 不变量

- **类变成 callee 的类**：pass 全部从 AIR tag 派生（`lowerFnBody` 的 tag 普查、`LabelTables` 的挂起点表、
  `FrameLayout` 的组），没有“源码类”这个输入 ⇒ 不需要新参数。`glossary.md` 已把两者定义为源码与 spec 的
  形状词、不再是 lowering 路由。
- **帧布局**：caller 不再为这个站点追加“被内联的 callee body的整层”，而是把它的内容直接拿上来——leaf 时是
  `pc`/`params`/`locals` 全部进 caller 的 `locals`（本例 `Req`，48 B）且 `child` 槽消失；compositor 时是它
  自己的 `pc`/`params`/`locals` 消失，它的 children 成为 caller 的 children（union 宽度不变）。
- **链式 wrapper 自然到不动点**：每个站点的 `inline_candidate` 随指令携带；inline 期间
  `sema.func_index`/`sema.code` 换成 callee 的，callee body 里的站点仍读自己的 payload。所以
  `F → C → D` 里若 C 自己也是纯尾体，内联会在同一次分析里继续走到 D（每一步都是同一个判据、同一条
  等价性引理）。判定的起点是 Sema 的分析根与引用
  传播链：`F` 作根时得到“F 的同步前缀 + C 的同步前缀 + D 的 body”；同一个 `C` 若自己成为分析根，会
  独立地做一次同样的判定。两次结论只由源码形状与类型同一性决定，互不共享状态。
- **pc 空间**：`TagSets.suspend_point` 已同时收录 `z_yield` 与 `z_call`，`LabelTables` 给它们编同一串稠密
  序号，`Emitter.resumePcRef` 也只有一套 ⇒ 内联只改变谁被编号，不改变编号机制。
- **帧布局**：caller 变 leaf ⇒ `FrameLayout` 只追加 `locals` 组，不再追加 child 组；被内联的 callee body的 `alloc`
  （本例 `Req`，48 B）提升进 caller 的 `locals`，净收益 = 省掉的 child 槽减去这份 locals。
- **`air_extra` 借用纪律**：内联让 body 变大；Sema 侧新增路径同样不得在增长后持有切片，pass 侧已由
  `BodyRef`/`BodyCursor` 处理。
- **失败面**：callee 的错误值经 `br` 交给 caller 的 `ret`，`errdefer` 在内联体里照常于其作用域退出时跑；
  callee 的 inferred error set 仍按实例解析（§7 第 4 条）。

## 7. 实现清单

1. **AstGen**：`ZFnScope` 加四项观察（站点计数 / 有无 `zfor` / 站点处 live plain defer 与 live errdefer
   是否为空 / 最终 `ret` 的操作数是不是该站点），`fnDeclInner` 收尾时若形状成立，把 `inline_candidate`
   写进该站点的 `ZCall`／`ZFieldCall` payload（`markZCallInlineCandidate`），不产生函数级标志。live 集合
   在站点处取：`cloneZDefers` 克隆的 cleanup range 已包含 live plain defer 与 errdefer（`cleanup.len == 0` 即空集），
   `!defer_counts.have_err` 保留为同一集合的显式形状事实。因 callee 形状不限，不需要发布 callee 的形状字段。
   站点计数只数源码 `zcall` 站点；`zfor` 的隐式 `zcall` 站点必须由“有无 `zfor`”这一项独立排除——只靠
   站点计数会把它漏掉。
2. **Sema `expandZCall`**：谓词命中时 `analyzeCall` 走既有 inline 路径，**不发射 `z_call`**，直接返回
   内联值。不能发射“没有 inner `.call` 的 `z_call`”：`CallSite.decode` 要求 payload 的 `inner_call`
   是一条 `.call`。
3. **inlined site 的 cleanup range 必为空**：当前纯尾形状判据已要求 `inline_site_clean`，所以站点 payload 里
   写的是 `(0, 0)`；`expandZCall` 在 inline 分支用 panic 钉住 `cleanup_body == null`。不再有 anchor
   需要清空，也没有“分析后丢弃”的副本。
4. **`sema.fn_ret_ty` 用 callee 实例的 UserRet**：zfn body 的返回类型是 UserRet（`Zcu/PerThread.zig` 的
   `z_body_ret_ty`），而 inline 路径写的是 `resolved_ret_ty`（zfn 的机器返回是 `DriveStatus`）。
   泛型与推断错误集实例走各自的登记（`zUserRetTypeOfCallee`）。
5. **站点值类型与 discard 检查用 UserRet**：`zUserRetTypeOfInnerCall` 的 `.call` 分支在内联路径上
   没有 inner 指令可读，靠 `zUserRetTypeOfCallee` 的 fallback。
6. **尾随 `z_hidden_param_count` 个 undef 照旧传**：inline 路径按 `param_body` 全量映射，且对每个
   `param_body` 项做 `inst_map.get(...)`（参数 debug 记录），漏映射即 panic。
7. **不设 `cc = .inline`**：那会让 callee 没有 runtime body，`@spawn(alloc, f, args)` 与不内联的站点
   一起失效；内联必须是站点级决策，callee 的 body 必须照旧存在。
8. **站点 payload 是唯一载体**：`inline_candidate` 随指令走，链式/嵌套内联时每个站点各自带自己的
   形状判决，Sema 不需要为它保存/恢复 body 状态。`zirZCall`/`zirZFieldCall` 把它读进
   `ZCallSite.inline_candidate` 并交给 `analyzeCall`；Sema 的最终 `z_inline` 不回写 ZIR（ZIR 共享，
   泛型实例的 UserRet 可以不同）。
9. **保留内联站点的 `recordZCallEdge`**：`expandZCall` 在决策之前就记过一条边，它使记录图成为帧嵌入图的
   超集（`F→C→…` 对应内联后的 `F→…`），环检测（含自递归尾 wrapper 的 “recursive zfn” 诊断）无需新逻辑。
10. **不需要“内联体不混用”自检**：不混由构造保证（caller 无 `@yield`、站点被替换、callee 自身已过 §1.1），
   在 Sema 再加一道只是重复 AstGen 的源码扫描。
11. **拼接不变量的可选自检**：内联时对 `child_block.instructions`（callee body 在这次 inline 分析里发出的
   指令）做一次 z tag 普查，再与内联后 caller 的新增指令对账——两者必须逐 tag 相等。它把 §4 的拼接
   不变量从“描述”变成“检查”，也抽得到 inline 路径将来多插或少插一条 z 指令的情况（O(body) 一次，与
   内联次数同阶）。

## 8. 本次不做（边界与后续放宽）

- **非纯尾站点（结果投影）**：`return zcall f(...).bytes` 的尾巴含一次读与一次结果板 store，取消切断会跳过
  它们、内联会让它们执行 ⇒ 不是等价变换。要支持，需要把站点边界**结构化保留**：Sema 在内联区之后发一条
  “无 callee 的站点”指令，pass 在它那里照旧发 `if (canceling) { cleanup; → done }`。代价是一个新 AIR
  tag 与它在 `Air.isZFnOnlyTag`、九处后端/`Liveness`/verifier 列表、`TagSets`（不得进 `suspend_point`）、
  `CallSites`、`Emitter`、`AirChecks`、`attachZCallCleanup` 里的分支。这条路线保住任意尾表达式与 live
  defer，本次不做。
- **站点处有含运行期指令的 live plain defer 或 errdefer**：今天就不在 `cancel_guard_elided` 里（cleanup child），所以不在 §5 引理的
  适用面。plain defer 的情形其实**仍然可能是等价的**（内联后内联体照常走到正常退出，同一组 plain defer 以同一顺序跑
  一次；被跳过的只有那条死 store），但那是一个新论证，而且会失去“cleanup 读站点结果位置”这条现行语义
  （§5.5 的「取消路径上的结果位置语义」）；errdefer 还会改变 `|err|` 捕获集合（cleanup 的
  `error.ZTaskCanceled` 对比 callee 正常错误出口的真实错误集）。要放开它们，先给出该形状的取消路径钉子与结果位置语义的裁定。
- **多站点 caller**：判据要求站点数为 1；否则内联体同时有 `@yield` 与 `z_call`，撞 §1.1 的分类约束。
- **多级内联的限制**：链式纯尾体会自然内联到不动点（§6），不做深度上限；若哪天需要，它是一条**新的资源边界**
  （编译期展开量），不属于本条判据。
- **no-crossing 参数经 `params` 指针走 stack 传参**（已由 `2026-12-15-stack-param-passing.md` 落地）：参数开销的第二个杠杆。把“每个 reader 与 `.arg` 定义之间没有挂起点跨越”（`SuspendCrossing.none`，与寄存器值放置同一个分析）的参数打包进统一 ABI 的第四参 `params`（`?*const anyopaque`，空 tuple 传 null），不再占 `frame.params` 槽。与本档的内联叠加时收益不重叠：内联消掉一层的传参路径，本条消掉剩下各层里那些参数的持久帧槽与 resume 形参开销。
- **声明处标记**：见 `closed-issues.md`。`tests-reject/rej-zfn-inline.zig` 继续有效——`inline zfn`
  仍然非法（`cc = .inline` 会拿走 runtime body，而内联恰恰要保留它）。

## 9. 验收

读数（同一份语料，内联前后各一次）：

- `frame-bytes` 的 `params` / `child` / `total` 组：本语料（leaf callee）期望 `read` 112 → 约 72（child
  槽消失、`Req` 的 48 B 进 caller 的 locals），`session` 128 → 约 88。compositor callee 的读数形状不同：
  消失的是 callee 自己的 `pc`/`params`/`locals`，`child` 组的宽度（union）不变——两种形态各取一份。
- `param-load`：`request` 的 5 个 def 消失（不再是独立 body 的参数），`read` 的 4 个不变。
- z 普查（§4 拼接不变量）：内联后的 `read` 与 `request` 的**挂起类** tag（`z_yield`／`z_call`）逐 tag
  相等；前缀自带的 `z_spawn`／`z_resume`／`z_cancel`／`z_task` 按自己的条数另计（内联体 = 前缀的这几项
  + callee 的挂起类 tag）。挂起类数量不同就是 inline 路径出了问题，而两个 body 的帧读数都会正常、看不出
  异常。
- 挂起点顺序（§4.1 第二条不变量）：内联后的 `suspend_points` 与 callee 自己的逐项同序（前缀无挂起，
  所以它不参与编号）。
- `call-result-placement`：`request` 站点的 `stack`/`frame` 档随站点消失；`read` 侧不变。
- `run-coroutine-cost.sh`：per-resume 少一层间接调用，作附带读数。
- 集合关系：内联候选集合 ⊆ `cancel_guard_elided`（§5.1 的子集关系）。这条不靠内联前后读数，而靠
  probe 在同一份体上分别取“源码判据命中的站点”与“`cancel_guard_elided` 的站点”后对账：两份清单
  只能前者含于后者，多一个少一个都是判据漂移。

钉子：

- `tests/zfn-inline.zig`：正例。业务值断言＋内联后被取消的路径仍产出同一终态。
- compositor callee 一例（callee 有两个站点）：内联后取消落在其中一个站点的挂起点上，必须从该站点切断整个
  内联体的尾巴（不是只切 callee 那半），终态与不内联时一致。
- 链式纯尾 wrapper（`F → C → D`，C 也是纯尾体）一例：内联到 D，且 D 的帧直接挂在 F 下。
- 站点之前**已退出块**里的 `defer` 不阻止内联（钉 §4.2 的精准度：它不在作用域链上）。
- 站点处 live `errdefer` 的形状**不得**内联；取消路径上该站点的 cancel cleanup 以 `error.ZTaskCanceled` 运行它，钉 §4.2 的语义必需项。
- `tests/zfn-inline-cancel.zig`：取消落在被内联 leaf 的挂起点上，业务读到 `.task_cancel`、请求被
  cancel、根终态 `.canceled`（钉住“协作不变、强制边界没被搬走”）。
- UserRet 形态变体：error union / 大结构体 / `void` 各一例，钉 §5 前提 1（`.result` 与 zero-width），
  防止将来的投递改动让等价性论证静默失效。返回类型不一致（如 `error{OOM}!T` → `anyerror!T`）的
  形状也留一例，钉第 ⑤ 条——它必须**不内联**而不是内联后改语义。
- `tests-reject/rej-zfn-inline.zig` 不变：本特性不新增诊断，非授权形状只走普通路径。

## 10. 落地形状：判据的最终边界与取舍

本节记录实现时补齐、但本文前面没有写死的边界。判据的权威表述在 `z-spec.md` §5.2；这里说明为什么
是这些边界，以及拒绝过的替代形状。

### 10.1 在文档判据之外额外拒绝的形状

| 形状 | 为什么拒绝 | 代价 / 重开判据 |
|---|---|---|
| callee 声明 `noinline` | `noinline zfn` 是 AstGen 允许的声明（zfn 只禁 `inline`/`export`）。Sema 的既有 inline 路径对 `noinline` 直接报错，而站点内联就是一次源码级 inline；绕过该检查会让用户的指令失效。 | 这类站点走普通 `zcall`，参数副本与子帧保留。若语料出现必须内联的 `noinline` 纯尾站点，先裁定“zfn 的 `noinline` 是否只约束 LLVM”，再决定是否在内联路径里豁免。 |
| callee 是变参 | 上游 inline 路径拒绝变参调用；zfn 变参没有语料，内联路径没有为此开新论证。 | 同上。 |
| callee UserRet 含推断错误集 | 内联路径把 `sema.fn_ret_ty_ies` 置空，callee body 的错误无法写进它自己的推断集；而推断集的身份是 per-function，两个函数的推断集不会 `.eql`。显式拼写指向另一个函数的推断集也在此列。 | 推断集的纯尾 wrapper 走普通路径。若某天要用，需要先让内联路径携带 callee 的 IES owner（ad-hoc 集或 shadow），那是新的错误集所有权论证。 |
| caller 自身有活跃的推断错误集 | 与上一条同一所有权问题：内联体在 caller 的 Sema 里分析，错误会落进 caller 的 set，但判据要求两侧类型完全同一，推断集永远不满足；显式拒绝让边界可读。 | 同上。 |

`noinline` 与变参是**声明面**的额外条件，不是“类型同一性”的一部分；它们放在
`z_inline_possible`（站点可行性）里，所以 `inline_candidate` 字段仍如实描述源码形状。

### 10.2 判据保持源码形状，不追 AIR 折后的形状

`@as(u32, zcall f())` 在 Sema 里是恒等 coercion（`zirAs` 返回操作数），AIR 的 `ret` 操作数就是
`z_call`；如果按 AIR 形状判，它应当内联。落地方案**不内联**：判据在 AstGen 看源码节点，站点与
`return` 之间出现任何节点（包括 identity `@as`）都不满足“站点是 `ret` 的操作数本身”。理由有三条：

1. 判据不依赖 coercion 是否恒等、类型布局或读者计数，任何优化档、任何数据类型下判决相同；
2. 现有 pass 侧的 `delegated_direct_return` guard 省列门需要继续看到这类站点（`tests/zcall-tail-cancel-pure`
   等用 identity `@as` 把站点留在普通路径），源码判据与 AIR 判据的重合面因此可测；
3. 恒等 coercion 的收益只是多合一层；当前选择是性能上的保守，不是语义上的不可能（见下段）。

**identity `@as` 本身内联是安全的**：Sema 折掉后 AIR 的 `ret` 操作数就是 `z_call`，
`callTailShape` 得到 `delegated_direct_return`，取消 guard 的省略与不内联时一致。拒绝它不是因为会改变语义，
而是判据层的保守：`inline_candidate` 在 AstGen 还没有类型；Sema 分析 call 时也还没轮到外层 `@as`，
`.eql` 只能比较 UserRet 与 caller 返回类型，不能证明 `@as` 会折成恒等。非恒等 `@as` 会在 call
与 `ret` 之间留下 coercion，站点就不再是 AIR 的 direct return，inline 的 cancel-guard 证明不成立。
要安全地收这一层，需要新增一条“`as` 目标类型等于 callee UserRet，并且该 `as` 确实折成恒等”的
信号，并处理嵌套 `@as` 与结果位置；现有钉子也要从 identity `@as` 换成 `noinline` callee 来保留
普通路径。重开判据：真实语料出现 `return @as(T, zcall f())` 的尾站点，且 frame/param 收益值得；
届时先补信号与钉子，再改判据。

这也是一个语言规则上的简化选择：在 `return` 位置，签名的 Ret 类型已经是表达式的期望类型，
`return f()` 本身就会执行同样的 coercion。`@as` 只做隐式 coercion，不能替代
`@intCast`/`@ptrCast`/`@bitCast`；所以 `return @as(T, f())` 要么是恒等，要么是 return 也会做的
coercion，要么就是编译错。真正需要显式 cast 的写法本来就把 cast 放在 call 与 return 之间，
不满足“站点是 ret 操作数”的形状，不属于这条判据。保留源码形状判据，规则可以只用一句话描述，
代价是罕见的冗余 `@as` 拼写不合。

**这正是 `callExpr` 需要一个“原始 call ref”输出的原因**：`callExpr` 返回的是 `rvalue` 处理后的
值，外层 `@as` 会让它变成 `as` 节点。`zCallExpr` 若拿返回值当站点，就会把 `as` 的 ref 当作站点，
`ret` 的操作数恰好也是这个 `as`，`inline_candidate` 被误置为真。`callExpr` 现在把 call 指令自身的 ref 与它在 body 指令表中的
位置写进 `ZCallSite`；`tests/zfn-inline.zig` 的 `coerced_site` 与门 `zcall-inline` 钉住
“identity `@as` 不内联”。

同一钉子组还用 `add_zero`（`zcall leaf(v) + 0`）、`field_site`（`(zcall big_leaf(v)).a`）、
`try_site`（`try zcall eu_leaf(v)`）、`catch_site`（`zcall eu_leaf(v) catch 0`）与
`orelse_site`（`zcall opt_leaf(v) orelse 0`）覆盖“结果被后处理”的形状：返回语句的操作数分别是
加法、字段值、`try` 块、`catch` 块和 `orelse` 块，都不是原始 call ref。`try` 还会在错误臂发射
一条 `ret` 并把 `final_ret_operand` 记成 null，因此即使外层 `ret` 的操作数碰巧是 call ref，站点
也不可能成为 body 的最终 ret 操作数。注意 `zcall f().field` 的 `zcall` 前缀会把字段访问吃进自己的
操作数（报 “zcall operand must be a function call”），源码必须写成 `(zcall f()).field`；带括号的
写法在 AST 上仍是字段访问，判据同样拒绝。

### 10.3 泛型与方法

- **泛型 callee**：`z_inline_possible` 必须在参数分析**之前**为真，才能把 comptime 实参写进
  `generic_inst_map`，供 `evalZFnUserRetType` 求实例的 UserRet。即使最终的 `.eql` 判定失败，这份
  map 也只影响泛型形参/返回类型的求值（运行路径仍按 `args` 建实例），不会改变合法程序的行为。
- **方法语法**：receiver 是 `args_info` 的 bound arg，`analyzeCall` 的 inline 路径照常把它映射到
  首个形参；站点内联不需要额外分支。`tests/zfn-inline.zig` 的 `method_wrapper` 钉住这一点。

### 10.4 状态信号与嵌套

- `inline_candidate` 是站点 payload 上的字段，不是 Sema 的 body 状态；链式内联时每个站点各自带自己的
  形状判决，Sema 在 `zirZCall`/`zirZFieldCall` 读出后交给 `analyzeCall`，不需要与 `code`/`func_index`/
  `fn_ret_ty` 同批保存/恢复。
- `z_site_inlined`/`z_inline_user_ret` 在 **body 分析之后**才置位，而不是在判定点。嵌套站点会保存并
  恢复 `z_site_inlined`；若在外层判定点置位，内层站点递归时会把外层的信号盖掉。
- `expandZCall` 的 inline 分支要求站点没有 cleanup body：当前纯尾形状判据保证 payload range 是 `(0, 0)`，
  非空即 panic；关联完全是结构性的，没有 anchor 可清空。
- **形状半由 AstGen 持有，Sema 不重新证明**：最终 `ret` 操作数、无 live defer/errdefer 都在 body
  退出时由 `fnDeclInner` 的 `inline_site`/`final_ret_operand`/`inline_site_clean` 比较一次定下，并把
  `inline_candidate` 写进站点 payload；Sema 的 `z_inline_possible` 只信任该字段，没有“站点是最后一条
  操作”的断言。Sema 的独立守卫是调用形状、`.eql` 类型同一性、`noinline`/变参/推断集，以及
  `expandZCall` 的 call 列表与 cleanup 断言。若 AstGen 错置该字段，`+ 0`/字段/`try` 这类同类型后处理
  不会被 `.eql` 发现；防线是拒绝形状钉子与 `zcall-inline` 的 call-edge 门。要在 Sema 兜底，仍需沿
  body tree 复算最终 `ret` 位置，那是第二套形状分析，当前不做。

### 10.5 没有实现的拼接自检

§7 第 11 条的可选自检（对 `child_block.instructions` 与内联后新增指令做逐 z tag 对账）没有落地。
原因不是成本，而是**对账对象不可靠**：`resolveAnalyzedBlock` 在需要运行时 block 时把子 body 放进
`air_extra` 的 `Air.Block`/`Air.DbgInlineBlock` 载荷，父 `block.instructions` 只多一条容器指令；只数
父列表会把“子体在载荷里”误报成“inline 丢了 z tag”。要做对，需要沿 body tree 走嵌套体，那是
`BodyTree`/`factors` 已有的能力，但会把这次改动扩到 pass 的审计面。当前证据链是：

- `tests/zfn-inline*.zig` 的值、错误、取消与 defer 断言；
- 门 `zcall-inline` 的 IR call-edge 对账；
- 门 `zcall-tail-cancel` 仍覆盖 pass 的 `delegated_direct_return` 省列（identity `@as` 留下的站点）；
- `frame-bytes` 读数显示内联体没有 child 槽、拒绝形状仍有 child 槽。

重开判据：出现一次 inline 路径多插/少插 z 指令而上述测试全部通过的形状；那时把自检做成沿 body tree
的普查，而不是数顶层列表。

### 10.6 旧钉子的调整

`zcall-param-frame-transfer`、`zcall-pc-store`、`zcall-tail-cancel-pure`、`zcall-result-placement`、
`zcall-threadlocal-frozen-arg`、`zcall-operand-read-direct` 原来直接写 `return zcall ...`，正是本特性
要内联的形状。内联后这些门看不到原来的 call/guard/参数传递，因此钉子改成 identity
`@as(T, zcall ...)`：Sema 仍把它折成直接 return，AIR 形状不变，但源码判据不满足，站点留在普通路径。
这是**测试形状**的调整，不是产品行为的变化；门要测的 lowering 形状没有变。

### 10.7 读数

`tests/zfn-inline.zig`（Debug，`--debug-log z_lowering`，`frame-bytes.py`）。下列读数在指纹
`d22e4eb5` 上测得；当前水线只把 `inline_candidate` 移到站点 payload，行为不变，但帧字节没有在
该水线重取（见 `open-issues.md` §2）：

- 内联后的 leaf wrapper：`pc=1 params=4 locals=0 child=0 total=8`；被拒绝的
  `live_errdefer`/`widening_wrapper`：`pc=1 params=4 locals=0 child=8 total=16`。差值是子帧槽；
  跨挂起的 callee 参数变成 caller 自己的 param 槽（同样的 4 B），参数副本与调用消失。
- `run` 自身不是纯尾体，它的 21 个站点全部保留；帧是 `pc=1 params=4 locals=100 child=24 total=136`。
  `child` 24 B 是这些未内联 callee 帧的最大者（`try`/`catch`/`orelse` 的站点也会留下子帧），
  `locals` 100 B 来自 `run` 自己与内联体带进来的局部量。
  内联后的 compositor body 的 locals 因此进 caller 的 `locals`，而不是一层新的 child 槽。
- 本语料没有事件循环 `read/session` 那种“每层参数副本”形状；本文 §1 的 `112 → 72` 是设计估算，
  不是本测试的读数。当前可复现读数按上面的 `frame-bytes` 命令取。

### 10.8 结果 store 的 safety 归属

内联把 callee 的 `ret` 变成 inline block 的值，真正写结果位置的是 **caller 的 `ret`**。因此 `undefined`
结果的 safety fill 取 caller 的 `block.wantSafety()`：callee 的 `@setRuntimeSafety` 只覆盖内联后的
body 内部，不再拥有那条 store。defined 值没有可观察差异；`undefined` 的读取本来就是 UB，fill 是
store 所在 return 的调试属性。

这是 §5 等价性表述需要补的一句：可观察行为相同的前提是 **defined 值**；`undefined` 的 fill 归属
随 store 的 return 走。非内联对照 `tests/zfn-ret-safe-fill.zig` 由 leaf 的 `ret` 填 `0xaa`。caller-result
槽化后源目的地不再由 callee 直写，内联前后 `undefined` 的填充差异不再能通过被覆盖的预填目的地做运行期
观察（结果先写 caller 槽再复制，两者都是 UB 值）；该形状不再有单独的运行期用例。

替代方案（把 callee 的 safety 判决 OR 进 caller 的 `ret`，或给 `br` 加 safety 位）没有采用：前者会把
caller 的 `@setRuntimeSafety(false)` 覆盖掉，后者需要给 inline 路径加新标记，而收益只是给 UB 值的
调试填充换一个 owner。重开判据：出现 defined 值上的 fill 差异，或用户裁定 fill 必须跟随 callee 的
source return。

### 10.9 判定位置：AstGen 的形状 vs Sema 的类型

形状判定放在 AstGen，不是把整个内联决定放在那里。它回答的是**源码 body 的形状**：挂起类 z
元素只有一条 `zcall`、没有 `@yield`/`zfor`、站点是最终 `ret` 的操作数、站点处没有 live defer。
这些事实在 `fnDeclInner` 收尾时已经全部可得：z 元素扫描（`has_yield`/`zfor`/`zcall_count`）、
每个 `ret` 的操作数 ref、以及 body 顶层最后一条指令是否为 noreturn。Sema 看不到这些源码事实：
它拿到的是 `if`/`try`/`defer`/`@as` 展开后的 AIR，在站点处也不知道后面还会不会出现另一条
`ret`；而且 identity `@as` 已被折成直接 return（§10.2），按 AIR 形状判会得到与判据不同的结论。

判定结果不挂在函数级：AstGen 在 `fnDeclInner` 收尾时把 `inline_candidate` **写进该站点的
`ZCall`／`ZFieldCall` payload**，因为消费者只有这个站点。这样 Sema 不需要 `FnInfo` 的 body 级标志，
也不需要 Sema 的 body 级镜像/保存恢复；站点把“形状允许 inline”这个事实随身携带。

内联决定仍在 Sema：`zirZCall`/`zirZFieldCall` 读出 payload 后，`analyzeCall` 的
`z_inline_possible` 检查 callee 的 `noinline`/变参/推断错误集，`UserRet` 与 caller 返回类型的
`.eql` 需要实例化后的类型（泛型 callee 的 UserRet 在 AstGen 时不存在）。所以分工是
**AstGen 记录站点形状，Sema 在站点做类型与可行性判定**；`inline_candidate` 只是形状候选，
不是“AstGen 已经决定内联”。

ZIR 是共享的：同一个站点在不同泛型实例下可以有不同 UserRet，所以 `z_inline` 的最终值只存在于
这次 `analyzeCall` 的局部，**Sema 不回写 payload**。

**现行判据比 Lua 的尾调用窄。** 它要求站点是 **body 最终 `ret` 的操作数**：`fnDeclInner` 在 body
顶层最后一条指令不是 noreturn 时会补一条隐式 `ret`，并把 `final_ret_operand` 清空。于是
`if (c) return 1; else return zcall leaf(10);` 这种“站点在自己的分支里已经是最后一条操作”的形状
不会被内联：`if` 在 body 顶层留下的是非 noreturn 的容器/分支标签，隐式 `ret` 清掉了站点。
用 `frame-bytes` 探针可以看到 wrapper 仍有 `child=8`（站点还在普通 `z_call` 路径上），而不是内联后
的 `child=0`。所以当前要求在实践中是“顶层最终 `return zcall`”，不是“任意控制流尾部的
`return zcall`”。

**为什么只允许一条站点。** z-dialect 的类约束是：compositor = 含 `zcall`/`zfor` 且无 `@yield`；
leaf = 含 `@yield` 且无 `zcall`/`zfor`；混用是编译错。内联把站点替换成 callee 的 body，因此
caller body 的挂起类集合只有在 caller 自己贡献 0 个挂起类元素时，才恰好等于 callee 的集合。
两个互斥分支各有一个尾站点时，内联后 body 的集合是**两个 callee body 的并集**：一个 callee 是
leaf、另一个是 compositor 时，内联体同时含 `@yield` 与 `zcall`，正好落进类约束的禁止区。
即使两个 callee 同类，当前 AstGen 也只在**唯一的**站点上置 `inline_candidate`；多站点需要 Sema 的
全局决定，帧局部量、清理集合与取消证明都要从“单站点替换”升级成“多站点联合决定”。

**若要放宽，两个层次要分开：**

1. **单站点、分支尾**：只把“最终 `ret`”放宽为“站点是它所在路径的最后一条操作”，仍保持
   一条 `zcall` 与类不变。安全，覆盖 `if`/`switch` 分支里的单个尾站点；需要 AstGen 记录每个路径的
   尾位置事实（或让 `endsWithNoReturn` 看穿全 noreturn 的 `if`/`switch`），并补值/错误/取消三类分支
   测试。
2. **多站点、Lua 式尾位置**：每个尾站点一个标记，Sema 做一个**全局决定**——所有尾站点的 callee
   都可行且属于同一类时全内联，否则一个都不内联（跨类部分内联会制造混用）。帧布局要容纳所有
   callee 局部量的并集，取消/清理按各自站点独立成立；读数要重新取。另一条路是放宽“混用”类约束，
   那是语言/规范变更，不是 lowering 的局部改动。

当前保留单站点、源码 body 级形状事实：它覆盖了主要的 `return zcall` 形状，类保持证明是局部的。重开判据是
真实语料出现“同一 body 的多个互斥分支都是尾 `zcall`、且 callee 同类、帧/参数收益值得”的形状，
或用户裁定放宽混用类约束；届时先把上面的全局决定写进判据，再动实现。

### 10.10 复用的是 Sema 既有的 inline fn 基础设施

站点内联没有另开一条 AIR 生成路径。`analyzeCall` 里的 `is_inline_call` 是
`block.isComptime() or inline_requested or z_inline`：`z_inline` 和 `inline fn` 的
`inline_requested` 走同一段 `Block.Inlining`、同一个 `child_block`、同一个
`resolveAnalyzedBlock`。所以调用点没有独立的 `call` AIR；callee body 作为 inline block 进入
caller 的 AIR。区别只在触发条件：`inline fn` 是声明级、语义上必须内联；`z_inline` 是站点级
策略，判据不满足时同一 callee 在别的站点仍可以是普通 `z_call`，callee 也可以继续有独立的
lowered body/帧。

Sema 侧会留下什么取决于 `need_debug_scope`（非 comptime、非 `@TypeOf`、非 strip）：需要调试
作用域时建 `.dbg_inline_block`，否则用 `.block`；若 block 没有需要 join 的结果或能直接摊进父块，
`resolveAnalyzedBlock` 也可能不建容器。站点内联通常有一个 `ret` 的 join 结果，所以 Debug
构建里会看到 `.dbg_inline_block`，和普通 `inline fn` 调用一样。

lowering pass 对它的处理分两层：

- **规划层**：`BodyTree`/`SuspensionGraph`/`InstLoc` 把 `.dbg_inline_block` 当作
  `.inline_body` 容器遍历，不是忽略。`CallSites.collectSites` 走 body tree，所以 callee 是
  compositor 时，其内部 `z_call` 仍然被收集、仍然有自己的 guard；内联掉的站点没有 `z_call`，
  因此不在 `call_site_of`，也不会进 `cancel_guard_elided`。
- **发射层**：`Emitter.emitChild(.inline_body)` 摊开 child body、再发 join；inline body 的入口
  和 join 都是普通 `z_label`。容器本身不发射，调试作用域不打开，`dbg_arg_inline` 参数记录被
  跳过（这是既有 inline 调用的扁平发射行为）。所以最终 AIR/IR 里没有 `dbg_inline_block`，
  只有它包着的普通 CFG 块。

帧与取消因此没有新的语义：inline block 不产生 child frame，callee 的 alloc/值落在 caller 的帧
里；block 若携值，按普通块参数 `z_label(T)` 定义块参数值（`BlockParams` 对 `.dbg_inline_block`
同样物化 join；跨挂起时由 `SpillAnalysis` 按普通值 spill），不再有容器槽。取消判定只看 `z_call`；内联站点没有 `z_call`，内部站点各自按
`callTailShape` 判定。代价是调试信息少一个 inline scope，行/变量记录仍在扁平体里；这对
`inline fn` 调用本来就是这样，不是站点内联新引入的。

### 10.11 递归检测没有被站点内联绕过

`expandZCall` 在决定是否内联**之前**调用 `recordZCallEdge`：外层站点先记下
`caller -> callee`，然后才进入 `analyzeCall`。内联期间 `sema.func_index` 被换成 callee，
所以 callee body 里的嵌套站点记的是 `callee -> nested`；`analyzeCall` 结束恢复外层
`func_index`。全局表 `zcu.zcall_edges` 只增不减，`recordZCallEdge` 对重复边去重，
`hasZCallPath` 在持锁的同一临界区里做可达性查询。内联掉的边不会从表里删除。

因此这张图是**源码调用图**，不是内联后的帧嵌入图：它保留了被内联的边，是对后者的可达性
过近似。内联后若仍存在一条帧嵌入边 `F -> ... -> X`，它在源码图里对应一条经过若干已内联边的
路径；后者的环必然对应源码图的环，所以不会漏报。代价是纯尾环也被拒：Lua 式
`return zcall self(...)` 的站点本来会把子帧消掉，但 `z-spec.md` §5.2 把“递归”列为窄拒绝，
当前语义是**不支持递归 zfn**，与帧大小无关；错误信息的“无限帧类型”说明是未内联边的通用理由，
纯尾环的拒绝是语言规则。

`tests-reject/rej-zfn-recursive-inline.zig` 钉一个间接纯尾环（`a -> b -> a`，两个站点都是
`return zcall`）：外层站点已经在内联 `b` 的 body，内层站点在 `b` 的 `func_index` 下记边，
环仍然闭合；诊断落在内层站点，并带 “called inline here” 的调用链。若以后要把纯尾递归也
放行，这张图必须改成内联后的图（或把边检查推迟到内联决定之后），那是新的语义设计，不是
当前实现的遗漏。

### 10.12 error return trace 的插入点

error tracing 不是当前纯尾形状判据的一部分，但 Sema 确实会为它插入 AIR，而且插入点不在站点：

- `analyzeCall` 的 inline 路径在 callee body 之前调用 `analyzeSaveErrRetIndex`；模块开启 error tracing
  时，这里发射 `save_err_return_trace_index`（内联体的前缀，不是站点之后的操作）。
- callee 的 `ret` 落入 `analyzeRet` 的 `block.inlining` 分支，只发射 `br` 到 inline block；callee 自己
  的 `ret` trace、`ret_safe` 与 `validateRuntimeValue` 都不执行。
- caller 的 `ret` 仍按 caller 的 `fn_ret_ty` 和 `any_error_tracing` 走 `analyzeIsNonErr` /
  `retWithErrTracing`，在 caller 的 `ret` 处插入 trace 代码。链式内联（`F -> C -> D`）时每个 callee
  的 `ret` 都只发 `br`，只有最外层 caller 的 `ret` 执行 trace。

所以 error tracing 不会把站点从“最终 `ret` 操作数”变成非尾：形状判定在 AstGen 已经完成，trace 代码在
`ret` 处，站点在源码上仍是 `ret` 的操作数。它不改变 defined 值与取消切断，也不引入子帧或参数副本；
inline 入口的 save 指令会进入内联体的 AIR，帧读数按 tracing 配置取。差异在 trace 的帧组成以及
`@errorReturnTrace()` 看到的入口索引，和普通 inline call 同层，是 debug/trace shading，不是形状判据。当前 `tests/zfn-inline.zig` 的 `eu_wrapper` 成功/error 路径在默认 tracing 下运行，
但没有对 trace 内容做断言；若 trace 内容成为契约，需要新增钉子，或把 error tracing 纳入判据（那会
把这条优化在 Debug 下整体关掉，代价很大）。

### 10.13 簿记表的边界：`.extended` 整块排除

簿记表（`AstGen.isZTailBookkeeping`）按 **tag** 列举，`.extended` 整块不在表内。理由是它不是
一条指令，而是一族带 opcode 的记录（`Zir.Inst.Extended` 的联合）：整块放行等于放行它以后新增的
每一个 opcode，而"新增 opcode 默认仍按 caller-authored 处理"这条闭合性质正是判据的一部分。

本树的发射点普查（2026-12-14；rebase 后重查这两处）：

| opcode | 发射点 | 能否出现在"其余全是簿记"的区间里 |
|---|---|---|
| `dbg_empty_stmt` | 只有 `if`/`while`/`for` 的 continuation 簿记（`parent_gz.add`，`ifExpr`、`whileExpr`/`forExpr` 收尾处），紧邻 `condbr`/`block`/`break` | 不能：带它的区间必然已有分支/容器指令，那些本来就不是簿记，形状已被拒 |
| 通用 `restore_err_ret_index` | 只有 `restoreErrRetIndex` 的 `.block` 目标：`orelse`、`catch`、`if` 的 error union 臂、带 `break` 的错误值块 | 不能：这些形状的操作数不是站点 ref（`catch`/`orelse` 是后处理），或区间里已有 `.block`/`condbr`，形状已被拒 |

所以放宽这两个 opcode 不会把任何真实形状从"拒"变成"内联"：表会变宽，而没有语料能证明它。窄表的
代价是"某个将来合法的纯尾被保守拒绝"，收益是"新增 opcode 默认不会被放行"。

要支持时形状如下（与 `isZTailBookkeeping` 现在的"未列出的 tag 即 caller-authored"是同一条纪律，
只多一级）：

```zig
.extended => switch (astgen.instructions.items(.data)[@intFromEnum(inst)].extended.opcode) {
    .dbg_empty_stmt, .restore_err_ret_index => true,
    else => false,
},
```

放宽必须与一个**需要它**的正例、以及门 `zcall-inline` 的 `EXPECT` 行同批落地：没有正例的放宽是
没人覆盖的判定。

### 10.14 为什么读全局指令表，而不是"每函数 ZIR 列表"或结构化路径

判据的两个位点取 `astgen.instructions`（只增不舍），区间是 `[tail_pos, ret_pos)`。三个替代方案都
不比它好，记在这里避免重复推导：

- **ZIR 收尾后扫"该 zfn 的列表"**：生成完之后函数体只是一个 body range，嵌套的 block/`if` 臂/循环体/
  defer body/`catch` 臂各自是**独立**的 range（在 `astgen.extra` 里）。站点和 `ret` 落在臂里时，它们
  **不在**函数体 range 内——要么只能看到顶层（旧设计，看不见嵌套 tail），要么必须按 tag 递归进容器体，
  那就是第二次结构化遍历，不是"扫一个列表"。
- **递归遍历并"跳过死代码"**：ZIR 是词法/DFS 结构，没有 CFG 与可达性；`return r; h();` 的 `h()`、
  `if (comptime 假)` 的两个臂照样被访问。要真正避开死代码就是效果分析/可达性分析，而 §5.2 的判据
  明确拒绝这条路线（结构条件，不是效果分析）。
- **"路径精确"**：一旦允许嵌套，"沿哪条路径"就是 CFG 问题（站点在臂内、`ret` 在顶层？两者同臂但中间
  夹 `switch`？）。AstGen 没有 CFG；有 CFG 的是 pass 侧（`EmissionOrder`/`SuspensionGraph`），而那
  已经是另一个决策（省 cancel guard），并且"inline 候选 ⊆ 省 guard 集合"是书面的证明义务。

全局区间是**任何从站点到该 ret 的执行路径上指令的超集**（发射是 DFS，`ret` 所在词法区域的所有发射
指令都落在窗口里），因此"区间里只有簿记 ⇒ 路径上只有簿记 ⇒ 取消切断为空"。超集只带来保守拒绝
（兄弟分支、`return` 之后的死代码），而这个方向与判据一致：多拒一次只是少一个优化，错放一次是静默的
行为变化。
