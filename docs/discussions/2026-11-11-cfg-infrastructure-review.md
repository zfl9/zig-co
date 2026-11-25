# 跨挂起 CFG 基础设施复核：判据、隐藏 use 与成熟编译器对照

> 记录日期 2026-11-11；对象是 `src/z_lowering/` 的 `EmissionOrder`、`SuspensionGraph`、
> `classifySuspendCrossing`、`driveRootSet`、`AllocStorage.Flow`，以及五个消费“跨挂起”判据的放置站点。
> 本文是复核记录与设计参考，**不作判据**；语义权威是 `docs/z-spec.md`，现行机制在源码注释，
> 纪律与命名在 `docs/conventions.md`，当前待办在 `docs/open-issues.md`。
>
> 本文记录的是“读代码 + 定向探针”的结论，不是全量水线。没有跑 `run-tests`／`run-reject`／
> `run-unit`／`gates`，不改变现有水线；第 9 节写明编译器指纹与复现命令。
>
> 术语沿用 `glossary.md`：**segment** 是发射序 CFG 上不穿挂起点的一段执行；**suspend point** 是
> 潜在挂起；`zcall` 即使子调用同步完成也切 segment，`@yield` 同时结束 segment 与 drive。
> 本文不使用无实名的“问题编号”；每一条都按症状与机制命名。
>
> **基线**：本文的代码引用、行号与探针读数以 stage3 指纹 `976ec878…` 那一版树为准；复核期间
> 工作树若出现未提交改动，本文不覆盖那些改动，行号与机制需按当前树重新核对。

## 1. 结论摘要

**核心判据本身是自洽的。** `classifySuspendCrossing` 回答的是 may-crossing（是否存在一条
从定义到读的路径穿过挂起点），不是“所有路径”问题；因此“取交集”是正确方向，不需要支配关系来
收紧。`availabilityPoint` 把 `zcall`／`@yield` 的值起点移到续点，`own_suspend_bit` 扣掉定义自己
那次挂起，`cut_rows` 剪掉绕回定义的路径，这三条是这条判据成立的关键，代码实现与单测都对得上。
在 SSA AIR、图与 emitter 同构这两个前提下，我没有找到这个判据会漏判的缺陷。

**但“def-use 基础设施”不完整。** 这套图只记录 `Air.Inst.Index` 之间的显式操作数关系；
一个值的**真实读取点**如果不在发出它的那条指令上，图与消费它的放置代码就可能对不上。
本次找到一个阻断级实例：`zcall` 结果直接投递到 `store` 时，store 的目标指针是在 zcall 的
continuation label 之后读取的，但 `UsersIndex` 把这个 use 记在 store 上，放置代码又把
`store_filled` 的 store 当成“不是 reader”跳过。结果是合法程序静默错值或 `emit-verify-dominance`
ICE。第 2 节给复现与机理。

**与成熟编译器相比**，本仓强在“判据单一来源 + 失败方向统一 + 语料/门/维护契约”，弱在
“通用 CFG 数据流”：没有基本块，没有发射前的支配树，没有全局 liveness，没有 worklist/SCC，
没有图与 emitter 的边集同构断言。它更像一个专用的、按定义重建的可达性查询器，而不是
GCC/Clang/LLVM 那种可复用的 CFG 基础设施。第 7 节逐项对照。

**最值得先做的三件事**：

1. 修 `.store` 直投的目标指针问题：只有目标在 continuation 之后仍然可用时才允许直投，否则退回
   caller-side result slot，并补 `p.*`／`arr[i]`／`s.x` 三类值断言用例。——**已落地**，
   判据是 `compileStoreDestination`（§2.4）；三类形状转正为
   `tests/zcall-store-delivery-{param-target,derived-index,derived-field}.zig`。
2. 给 `SuspensionGraph.build` 加一张 tag → 边规则的机械表/门，禁止新控制流 tag 落进默认
   `fallThrough`；条件允许时加发射后边集同构断言。——**门已落地**（`suspension-graph-arms`，§4.1）；
   同构断言没有做，理由见 §4.2。
3. 把挂起点从“一个节点”拆成 pre-suspend／post-resume 两个点，或至少把 use 侧按 post 侧算的
   保守规则写成明文契约；这是“操作数读多付槽”和“隐式 delivery use 落在哪一侧”的共同根因。

## 2. 阻断级问题：zcall 直投 store 的目标指针是隐藏 use

### 2.1 症状与复现

四个探针都已在树里。下表是**问题在场时**的读数（当时的 stage3 指纹见 §9.1），
四种形状今天都是正例：`tests/zcall-store-delivery-prologue-stable.zig` 保 `direct=1`，
其余三条转正为 `tests/zcall-store-delivery-param-target.zig`、
`...-derived-index.zig`、`...-derived-field.zig`，各自保 `direct=0 stack=1` 与值断言。

| 探针 | store 目标 | 问题在场时 |
|---|---|---|
| `tests/zcall-store-delivery-prologue-stable.zig` | 普通 `var a: u32`，prologue 重定向到 frame slot | `done=42`，**正确** |
| `tests/zcall-store-delivery-param-target.zig` | 参数 `p: *u32` | `done=0 x=0`，**静默错值** |
| `tests/zcall-store-delivery-derived-index.zig` | `arr[1] = zcall ...` | **ICE** `emit-verify-dominance` |
| `tests/zcall-store-delivery-derived-field.zig` | `s.x = zcall ...`（局部 struct 字段） | **ICE** `emit-verify-dominance` |

参数版本的运行输出是：

```text
done=0 x=0
```

它的未优化 LLVM IR 里，子调用的 hidden result pointer 是 `undef`：

```llvm
%13 = call fastcc i1 @...idx(..., ptr align 1 nonnull %12, ptr align 1 undef)
```

数组/字段版本的 `--debug-log z_lowering` 关键行：

```text
self-check: dangling-operand inst=%43
verify-operand: candidate_inst=43 candidate_tag=load use_tag=bitcast use_pos=44
verify-dominance: def_pos=55 use_pos=44 def_block=8 use_block=6
```

即：spill/参数 load 被放在 **store 的位置**（emitted pos 55），而 `callResultLocation` 在 zcall 的
continuation label 之后（pos 44）就读取了它。

### 2.2 机理

相关代码路径（函数名与路径是现名；行号是 2026-11-11 复核时 pass 仍是单文件的位置，只用于对照那次复核，不指向当前文件）：

- `PlanTables.build`（`src/z_lowering/PlanTables.zig:373`）在“就绪”判定里选择 `.store` 直投：
  `targetAcceptsCalleeResult` / `storeAcceptsCalleeResult`（`:9306-9330`）只检查结果类型和
  `volatile`，**不检查目标指针在 resume 之后是否可用**。
- `Emitter.callResultLocation`（`:9671`）对 `.store` 直接返回：

  ```zig
  .store => |store_inst| dataOf(self.sema, store_inst).bin_op.lhs,
  ```

  这个读取发生在 `emitChildCall`（`:9815`）的 `emitLabel(continuation_label)` **之后**。
  也就是说，目标指针的真实 use 点在 zcall 的 post-resume 侧，而不是在 store 指令处。
- `buildUsersIndex`（`:8090`）把这个 lhs 的 use 记在 **store** 上；`BodyPrologue.readerIsEmitted`
  （`:12813`）和 `BodyPrologue.placeReads`（`:13125`）又以 `store_filled` 为理由把整个 store
  当成“不是 reader”跳过。
- 对参数目标：`rewriteStorage`（`:12556`）只有在存在 prologue load 时才跑 all-uses sweep；
  `store_filled` 的 store 被 `readerIsEmitted` 跳过，于是没有 prologue load，store 的 lhs 仍是
  原始 `.arg`；`callResultLocation` 拿到 `.arg`，backend 把用户参数位置降低成 `undef`。
- 对派生指针（`arr[i]`、`s.x`）或参数目标：放置层为它们选出的 load（spill load、参数 load 或局部重定向 load）落在**syntactic user**（store，或 store 之后更晚的 reader）处，而 `callResultLocation` 在 zcall 内部、continuation label 之后就已经读取了 store 的 lhs。于是要么引用尚未定义的 load（`emit-verify-dominance`），要么拿到尚未重定向的 `.arg`/寄存器值（参数版本的 `undef`）。
- 普通 `var a` 恰好因为 `rewriteStorage` 把 alloc 的所有 use 都重定向到 prologue 的 frame slot
  pointer，所以能工作。这正好说明问题不是“zcall 结果直投”本身，而是**目标指针是否在
  continuation 之后仍然可用**。

### 2.3 为什么 verifier 没有拦住参数版本

`EmittedBody.check`（`:10897`）的 `DefinitionVisibility` 检查 emitted body 里可见的 operand def。
参数目标的 `undef` 不是可见 def，而是 hidden result pointer 的常量/`null` 形态，所以 dominance
检查看不到它；数组/字段版本的目标是真实 def，才会以 `emit-verify-dominance` 报出来。

这里还暴露出“可见”与“有值”的区别：用户参数的 `.arg` 指令仍然被发射进 emitted body（为了
backend 的参数序号），它在支配意义上“可见”，但它的值对 backend 来说是 `undef`。`EmittedBody.check`
检查的是“def 是否可见”，不是“def 是否携带值”。因此 `.arg` 直投能通过可见性检查，却在运行期
拿到 `undef`。

### 2.4 修法

**落地的是下面第一种（fail-closed 的最小修法）**，判据在 `compileStoreDestination`，
在 `SlotLayout` 决定完局部提升之后按站点判一次：目的地址必须在 resume 之后能取到。
当时满足它的是帧里那个 `alloc`（序言派生的 field pointer）和链接期固定的常量地址；
形参后来走的是本文“更激进的修法”里的第二条——投放点重读 param 槽（`DeliveryRoot.param`），
因为它的 `.arg` 无论落在哪个 drive 都不是一个地址。
`store_filled` 也移到这里填，因为它取决于这条判决而不是
`collectCallResults` 的猜测；`collectCallTails` 随之移到放置之后，否则它会给一个已经退回 slot 的站点
省掉 cancel guard。

**这两步现在由 `Delivery.settleStoreDeliveries` 承载**：判决与它的两个后果
（`call_result_target` 的保留／撤回、`store_filled` 的写入）在表的 owner 内一起出去，所以“问了判决却没
填标记”或“填了标记却没撤回条目”不再是两条可以分开写错的语句。顺序不是靠注释维系的：
`compileStoreDestination` 读的 `alloc_frame` 由局部循环填，而这个唯一公开入口先检查相位再构造
内部对象 `StoreDeliveryAdmission`；调用方已经不能绕开入口直接问步骤编译器。旧写法在循环之前
问它只会读到空表并给每个站点答 `false`——方向安全，但是一条没人能从下游发现的无损优化丢失。
`SlotLayout` 的文档注释把整条依赖链（容器／局部／准入／cancel tail／投递放置）逐条写明，
并解释了第 5 步为何可以晚于 `collectCallTails`：dispatch 站点从来不是 `call_result_target` 条目，
`callTailShape` 对它恒答 `null`，所以一个随后被投递放置撤回的 dispatch 站点只是“没被省 guard”。

**最小、符合本仓 fail-closed 纪律的修法：**

> 只有目标指针在 **continuation 之后仍指向同一个存储**时，才允许 `.store` direct delivery；
> 否则退回 `call_result_frame`（caller-side frame slot），保留 store，让 callee 写 frame slot，
> store 在 resume 之后读 frame slot。
>
> 落地时这句话变成了一个比“prologue-stable”更宽的判据（`compileStoreDestination`）：
> 要求的不是“由序言派生”，而是“目的地能在 continuation 上取到”。`.operand` 是帧提升的
> `alloc`（由序言派生的 field pointer 代表）；前端 interned 成常量的地址（全局存储、匿名声明存储，
> 以及从它们出发的 `field`／`eu_payload`／`opt_payload` 投影）走 `.rederived` 的 `held` 根，因为它们
> 根本不以指令形式落地，也就没有“上一个 drive 的值”可读。
> 形参靠 `param` 根：投放点重读 frame 的 param 槽，所以答案不赌 `rewriteStorage` 把那条 load 放在
> 哪里。`threadlocal` 目的地不能靠常量回答（地址按线程稳定、不按 task），它同样走 `.rederived`：
> 准入把 place 编成步骤（`compileDeliveryPlace`），emitter 在 label 之后逐条重发
> （`replayDeliveryPlace`），其中的 `runtime_nav_ptr` 得到的才是执行本 drive 那条线程的实例。

这不需要改 CFG。它只需要在 `targetAcceptsCalleeResult` / `storeAcceptsCalleeResult` 增加
“目标可用性”判据，并在 `callTailShape` 的 `.store_then_ret_load` 判定里同步撤掉不安全的 tail
shape。

**更激进的修法：**

- 给 zcall 加一条指向 store lhs 的隐式 use 边（`delivery use`），让 `UsersIndex` 知道目标指针在
  zcall 处被读；
- 在 continuation label 之后发一条 load，或让 `callResultLocation` 对 spilled 目标查 frame slot 并在
  post 侧重新 load；这条路线落地为 `.rederived`（重发 place 的每一步，而不是重读一个已经停车的值）；
- 更彻底的“挂起点 pre/post 分裂”模型（第 3.2 节），工程量更大，尚未做。

无论选哪种，都需要补三类回归：

- `p.* = zcall leaf();`
- `arr[i] = zcall leaf();`
- `s.x = zcall leaf();`

并且断言值，而不只是“能编译”。当前语料没有覆盖这个形状；`tests/zst-consumer-volatile-store.zig`
用 `volatile` 恰好把 direct store 关掉了，所以它不能替代这三类钉子。

## 3. 核心判据逐条复核

### 3.1 做对的部分

- **定义自己那次挂起不算**：`availabilityPoint`（`:7240`）把 `zcall`／`@yield` 的值起点移到
  continuation，`classifySuspendCrossing`（`:7167`）再用 `own_suspend_bit` 扣掉自己那一位。
  这符合“值是被那次挂起送来的，不需要再熬过它一次”。
- **绕回定义的路径必须剪掉**：`ensureScratch`（`:7247`）的 `cut_rows` 在传播时跳过
  `successor == def_node`，并且 `continuation == def_node` 时不播种。这是对的；否则
  `load; add_safe` 在循环里会被误判为跨挂起。
- **不可达读的 fallback 是保守的**：cleanup body 的读不在普通射程内，返回 `forward`／
  `back_edge`，两者都算跨挂起（`:7181-7189`；`.unknown` 的两个出口在旁边 `:7177-7179`）。
  这比“交集为空 ⇒ 同 segment”安全。
- **`.unknown` 一律算跨挂起**：`availabilityPoint` 返回 null 或 `pos_of` 查不到时，代价是多付
  帧字节，不会错值。
- **单测覆盖了几个真正难的边界**：不可达读、witness 在 read 之后、定义在续点、绕回定义剪枝、
  yield 切环/zcall 不切、drive root 集合（`:7400-7567`）。这些测试质量高于多数生产编译器 pass
  的单元测试。

### 3.2 挂起点只有一个节点：两侧由种子区分

挂起点在 `SuspensionGraph` 里是一个节点，但它的两侧不是同一套种子：

- def 侧：`availabilityPoint` 把 `zcall`/`@yield` 的结果移到 continuation；
  `classifySuspendCrossing` 再用 `own_suspend_bit` 扣掉交付该值的那次挂起。
- use 侧：`ensureScratch` 的 `cut_rows` 从 **continuation** 播种，不在挂起点播种。因此
  `v = ...; zcall f(v);` 中 `v` 在 zcall 操作数上的读（节点就是挂起点 S）在直线代码里得到
  `.none`，不进 frame；`tests/zcall-operand-read-direct.zig` 的 `register-value-placement`
  精确计数钉住这一判决。
- 循环里读同一个 zcall 的操作数时，回边把 continuation 带回 S，`cut_rows[S]` 含 S 的 bit，
  得到 `.back_edge`，这正是真实的 loop-carried crossing，进 frame 是对的。

所以“use 侧按 post-suspend 算”是误读：读仍在挂起之前，`cut_rows` 的播种点就是这件事的实现。
拆成 pre/post 两个节点是另一种结构表达（操作数读落 pre、结果定义落 post、pre→post 标跨挂起），
它不改变上述判决；当前没有第二个分析需要 per-side 节点，因此不拆。

实际存在的读/读缺陷是 `isSameSegment` 复用了定义侧分类器，把挂起点上的读移到 continuation
（§3.4）。那里的修复是独立的读/读查询，不是节点拆分。

### 3.3 `driveRootSet` / `cycleContainer` 是支配关系的代理，不是支配树

`driveRootSet`（`:7133`）用反向遍历找 drive 入口，`cycleContainer`（`:12895`）用 body-tree
属主链找最外层循环，再配上 `container_node < root_node` 的发射序比较（`rewriteStorage` 中
`:12630-12650`）。这套规则是**保守的支配代理**，不是一般意义上的 dominator：

- 多根、无根、root 在 container 之后，一律 fallback 到 prologue；
- root 在 container 之前则接受，因为路径必然经过 container；
- 这在结构化控制流下是 sound 的，但会产生不必要的 prologue load。

一个具体的保守形状：reader 在循环体头部之前，root 是循环体后段的 continuation；从 root 回到
reader 的路径会经过循环头，因此放在 container 的 load 其实会执行；当前规则因为
`container_node < root_node` 直接 fallback。这是精度损失，不是错值。

值得注意的是，代码里其实已经有一棵**发射后的真正支配树**：`dominatorIntervals`（`:10674`）和
`EmittedBody.check`（`:10897`）。问题在于它只在扁平体发射之后可用，而放置分析必须在发射之前完成。
这是一个真实的前后依赖约束，不是实现偷懒。建议把 `dominatorIntervals` 抽成共享设施，在“从
body tree + plan 标签构造的 block CFG”上复用；至少不要让两套“支配”判断长期分家。

### 3.4 `isSameSegment` 的两侧都是读

`isSameSegment` 的实现是：

```zig
return self.classifyReadToRead(pos_of, a, b).crossing == .none or
    self.classifyReadToRead(pos_of, b, a).crossing == .none;
```

The full answer also carries `reachable` (a read the anchor never reaches is placed
by emission order, and only the placement event needs that bit), so the state this
predicate asks about is the `crossing` field.

它是读/读查询的双向析取：只要求**某个方向**没有一条跨挂起的路径。两侧都是读，所以起点就是读
本身：不把挂起点上的读移到 continuation，不剪绕回该读的路径，也不扣它自己的 suspend bit。读
不产生新值；回边把它带到下一轮时，那次挂起仍然把两次执行分在两个 segment 里。返回 `true` 意味着
两条指令能落在同一个 segment，返回 `false` 意味着两个方向都存在跨挂起的路径。

定义侧的 `classifySuspendCrossing` 不能直接拿来问读/读：它把第一个参数当定义，`availabilityPoint`
会把挂起点上的读移到 continuation，`own_suspend_bit` 又会把该挂起从交集里扣掉。那两步对“值在
哪里产生”成立，对“两条读能否同段”不成立；复用会把 pre-suspend 的读和 post-resume 的读判成
同一段。

旧名 `crossesSuspendBothWays` 有两个毛病。一是 `BothWays` 读起来像“两个方向都跨”，而实现要求的
是“两个方向**里有一个**同段”，读者会把布尔极性读反。二是函数关于 `(a, b)` 对称（两个方向的
答案交换后不变，与求值顺序无关），`both ways` 描述的其实是**实现走了两趟**，不是函数问的东西
——对称关系不需要在名字里提两次方向。

改成 `isSameSegment` 是取对偶后的肯定式，不只是换词：否定式谓词在调用点产生双重否定
（`noSegmentHoldsBoth` 返回 `true` 是坏消息，`if (...) return false;` 要反一下才读得对），而
肯定式让调用点就是一条规则：`if (!isSameSegment(...)) return false;` —— 每个后续读必须与首个
读同段。谓词用 `is*`（§8.2 已在清单里），不用新增条目。

两个方向都不能省，但理由不是当前语料上的读数：一对读可能只在回边方向同段，另一个方向被挂起
分隔；只留 `a->b` 会拒绝这种反向布局（精度损失）。只留一个方向不会把分隔的读误判成同段——读/读
查询在方向内是保守的；代价是漏掉反向同段的读。在该水线的 678 个用例上给这个分支加计数后发现，
每一对读的判决都是 `false`，也就是说 `true` 路径**目前没有语料覆盖**；分别只留 `a->b`、只留
`b->a` 重建门，全语料 `alloc-storage-reach` 的 `total`／`stack`／`frame` 一字未动。所以这是
契约要求的方向，不是语料要求的方向。

这段“语料观测不到差别”要写在这里，因为它正是后来人删掉一半的理由：一个没有用例区分、也没
有注释说明为何必须双向的分支，看起来就是可以简化的冗余。

### 3.5 不可达读与 `.unknown` 的保守性是有意的

`classifySuspendCrossing` 在 `use` 不在 `reach` 里时，按发射序返回 `forward`／`back_edge`；在
`availabilityPoint` 返回 null 时返回 `.unknown`。两者都算跨挂起。这是正确的方向：

- cleanup body 由 cancel arm 进入，没有普通指令可达它；读到的是上一次 segment 留下的存储，
  不能用“交集为空”判成同 segment；
- 没有 continuation 的挂起点没有“之后”可言，任何用到它的读都应该保守进帧。

开放问题只在“代价”上：cleanup 读、无 continuation 的 zcall 结果都会多付 frame 字节，但没有
错值方向。

## 4. 图的保真度与机械校验

### 4.1 `SuspensionGraph.build` 的默认 `fallThrough`

`SuspensionGraph.build`（`:7737`）的 switch 是手写的：

- 容器、`cond_br`、`switch_br`、`br`、`repeat`、`switch_dispatch`、`try`、terminator 各有臂；
- 其余全部走 `else => fallThrough`。

风险在于：**新增一个控制流 tag，或上游新增一个 tag，默认会变成单后继 fallthrough**。
`check-body-container-lockstep.py` 只覆盖 container 集合；`check-tag-placement.py` 只覆盖
emitter 的 tag 放置；`check-terminator-arms.py` 管 no-return 臂。没有门检查
“`SuspensionGraph.build` 的边规则是否覆盖了所有控制流 tag”。

这会直接导致**漏判**：少一条边，`can_reach_suspend` 和 `cut_rows` 都会少走一条路径，
`classifySuspendCrossing` 可能回答 `.none`，值留在寄存器/栈上，resume 后读到旧存储。
`EmittedBody.check` 的 dominance 检查也救不了：如果根本没生成 load，它没有东西可检查。

**已落地**：`work/tools/gates/check-suspension-graph-arms.py`（门名 `suspension-graph-arms`）。
它不逐个枚举 `Air.Inst.Tag`：普通值指令本来就该 fallthrough，一一列出只会把“新 tag 要人看一眼”变成
一次无判断的补名单。它要求的是**控制流 tag 全部被分类**，而分类本身也从上游派生：
`Liveness.analyzeInst` 的臂已经写明哪条指令拥有子 body（`analyzeInstBlock`／`analyzeInstLoop`／
`analyzeInstCondBr`／`analyzeInstSwitchBr`）、哪条命名非子目标（`analyzeInstBr`／
`analyzeInstRepeat`／`analyzeInstSwitchDispatch`）、哪条不在本函数继续（`analyzeFuncEnd`）。门不认识的
`analyzeInst*` helper 直接红，所以新增一个控制流族必须先把“它要哪种边”回答了才能用。期望集 =
（container − 四个 lowered-try）+ branch + terminator + 两个挂起点，与 `switch (tag)` 的臂恰好相等；
四个 lowered-try 容器必须仍在 `TagSets.container` 里，且该表必须与上游的 container 集完全相同。
`analyzeInst` 顶层 `unreachable` 的臂只接受 `inferred_alloc*` 与 `z_*`（按前缀推导）；每个 tag 必须
正好被一条臂回答，`TagSets.count` 必须等于上游声明的 tag 数。挂起点两个是唯一无法从上游推出的部分。

设计稿里“比较派生边集与 emitted body 的 block successor 关系”那半条**没有做**：两者粒度不同
（指令节点 vs `z_label` 分出的基本块），见 §4.2。静态分类加语料钉子是目前能给出的机械保证。

牙（实测五条，均在 `sweep-gate-teeth.sh`）：图臂多一个没人分类的 tag（`.slice`）⇒
`edge arms for tags no derived set classifies: slice`；删掉 terminator 臂 ⇒
`control-flow tags with no edge arm: trap, unreach`；给 `analyzeInst` 的 `.br` 臂添 `.breakpoint` ⇒
`answered twice: breakpoint`；某臂调一个门不认识的 helper ⇒ `cannot classify: analyzeInstFence`；
从 `TagSets.container` 删一个成员 ⇒ `TagSets.container and upstream`。

### 4.2 设计记录声称的“边集同构断言”没有落地

`docs/discussions/2026-11-09-cfg-reachability-placement.md` 的 §3.5 写：

> 发射完成后把派生边集与实际发射出的 label/branch 序列做一次**同构断言**（Debug 期，
> `EmittedBody.check` 已经在走 emitted body）……

当前代码里的 `EmittedBody.check` 做的是 operand 可见性/dominance，不是边集同构；它没有把
`SuspensionGraph.build` 的 successor 集与 emitted body 的 block successor 集做比较。两者的图粒度
也不同：前者是指令节点，后者是 `z_label` 分出的基本块。因此当前没有“派生图 = 发射图”的机械
证明，只有“如果 load 放错位置，dominance 会报”的间接保险。

这条设计记录需要与代码同批更新：要么实现同构断言，要么把记录改成“计划中/未实现”，不能保留
一个读者会当成现有保险的说法。

### 4.3 `checkEmitOrder` 不是 dominance

`checkEmitOrder`（`:3611`）的注释说“true dominance violations go to the verifier”，它自己用的是
单调 `seen` 集合，是 **use-before-def 的线性检查**，不是支配。真正的支配检查是发射后的
`EmittedBody.check`（`:10897`）与 `dominatorIntervals`（`:10674`）。

`EmissionOrder` 的注释“the order in which the emitter lays its members down is the only order in
which a definition dominates its uses”（`:6791`）也把“发射序”说成了“支配”。对合法 SSA AIR 这个
结论成立，但成立的原因是 SSA + 结构化控制流，不是发射序本身。建议把注释改成“依赖 SSA 支配
不变量；发射序只用于定位和线性检查”，否则后来的人可能在非 SSA 的过渡形态上误用。

`docs/discussions/2026-11-09-cfg-reachability-placement.md` 的 §4.3 把“支配自检”归给
`checkEmitOrder`，同样需要改成 `EmittedBody.check`／`dominatorIntervals`。

### 4.4 隐藏 use 清单：不止 store 直投

本仓的维护契约（`docs/maintenance.md` §1.2.3）已经写明：

> pass 看到的 AIR 操作数必须覆盖该原语的全部真实操作数；`UsersIndex` 只走它认识的载荷。
> 新原语的隐藏操作数要么进入 `UsersIndex`，要么有专用扫描并在函数注释里写明为什么索引看不见它。

`.store` 直投的目标指针正是一个没有进入 `UsersIndex` 的隐藏操作数：它属于 store 的 payload，
但读取点在 zcall 的 continuation 之后。按这条契约，它应该有一条 delivery-use 记录或专用扫描；
当前没有。

同类风险（**代码审读，未逐一复现**）值得一并排查：

- `callResultLocation` 的 `.store` 分支是本次确认的漏点；
- `.container`、`.result` 的目标和 `dispatch_delivery` 的 loop-switch 槽是 prologue/entry-zone 材料，
  通常稳定，但改 `valueContainerPtr`／`loopSwitchSlot` 的发射位置时要重新核对；
- `z_spawn` 的 first-call user args 走普通 `.call` 的 users 边（首驱 call 是 body member）；
  `EmissionOrder.SpawnFirstCalls` 只把该 call 认成 borrow，`assertAllocPlacements` 在最终体上复验
  spawn 展开后的栈籍 use。任何“展开后不再重扫/不再复验”的改动都会重新打开这个口子；
- `dbg_arg_inline` 的 operand 仍然被 walker 读取，但 emitter 不落指令；这是“visible but not
  emitted”的另一类，当前由 `readsNothing`／`emitsNothing` 两问分开处理。

### 4.5 建议的机械校验

优先级从高到低：

1. **tag → 边规则表**：新增 `SuspensionGraph.build` 的显式分类门，禁止默认 fallthrough 吞掉新
   tag。
2. **delivery use 断言**：对每个 `.store` 直投，检查目标 ref 的定义点支配 zcall 的 continuation
   标签，或在交付点重新 load；把“prologue-stable”写成可判定的谓词。
3. **边集同构**：在 Debug 期比较派生 successor 与 emitted block successor；至少断言每个派生边
   在 emitted body 中存在一条对应路径。
4. **随机图差分**：对小图暴力枚举路径，对拍 `classifySuspendCrossing`。

## 5. 复杂度与算法

### 5.1 全数组固定点

`ensureScratch` 对每个定义重建 `reach` 和 `cut_rows`：

- `reach`：正向传播，按 `0..node_count` 扫描；
- `cut_rows`：从所有 continuation 播种，正向传播；
- `can_reach_suspend`：反向传播，按 `node_count..0` 扫描；
- 三处都是 `while (changed)` 全数组重复扫。

正确性没问题，但最坏情况是 O(n²·S/64)（长链 + 多个回边时每轮只前进一层）。注释里说
“the graph holds hundreds of nodes and a handful of suspend points, so repeated sweeps cost less
than the predecessor table a worklist would need”并不准确：`pred` 表已经为 `driveRootSet` 建好了
（`:7702-7736`），worklist 不需要额外表。更合适的说法是“当前图规模下全数组扫足够便宜”，而不是
“worklist 要额外表”。

**已落地（`can_reach_suspend` 这一处）**：`ensureScratch` 的 `reach` 与 `cut_rows` 本来就是
worklist；`SuspensionGraph.build` 末尾的反向固定点现在也走 worklist —— 复用 `buildReverseEdges`
已经建好的 `pred`，从各挂起点反向传播，`queued` 去重，队列容量就是一个节点的条数。那条“worklist
需要 predecessor 表”的注释随全数组 sweep 一起删除，因为 `pred` 就在同一个函数里、`driveRootSet`
一直在用。闭包抽成 `closeCanReachSuspend`，夹具与 builder 共用（§5.3）。

§5.2 的 `resume_reach` 复用是另一件事，仍在账。

### 5.2 每个定义重建 `cut_rows`

`ensureScratch` 只按 `def_node` 缓存，换定义就重建。直线代码里没有任何 continuation 能到达
定义，剪枝其实是空操作；这时重建 `cut_rows` 纯属浪费。可以先用一张节点级
`resume_reachable` 位集判断“这个定义是否可能被某个 continuation 到达”，不能到达就复用全局表；
只有可能到达（真正在环上）的定义才重建。

### 5.3 测试夹具复刻了生产算法

`SuspendCrossingFixture`（`:7308`）自己又写了一遍 `can_reach_suspend` 的反向闭包
（`:7364-7382`）。生产 builder 与 fixture 是两份同构代码；如果以后改播种规则或剪枝规则，很容易
只改一处。建议：

- 把闭包抽成 `closeCanReachSuspend` 之类的共享函数，fixture 只负责填种子和边；
- 加一个**随机小图**的差分测试：用暴力枚举路径/DFS 算“是否存在跨挂起路径”，与
  `classifySuspendCrossing` 对拍。随机图能覆盖手工 fixture 想不到的环、重边、孤立节点、自环。

### 5.4 现有单测的价值

现有单测已经钉住四个最容易写错的边界：

- 不可达读按发射序分 forward/back；
- witness 在 read 之后 ⇒ `back_edge`；
- 定义在续点 ⇒ 不继承那次挂起；
- 绕回定义的路径被剪掉；
- yield 切环、zcall 不切；drive root 集合。

这些测试应该保留；随机差分是补充，不是替代。

## 6. 命名、注释与代码异味

### 6.1 两个 `ordinal`

**已落地**：图侧改名为 `SuspensionGraph.suspend_bit`，plan 侧保留 `suspend_ordinal`，字段注释写明
两者的来源与去向（`suspend_bit` 是行内的位号、按发射序、不出这张图；`suspend_ordinal` 是 resume
`pc` 的 case 号、按 body 扫描序、写进帧）。

下面复述当日的形状，保留供取证。

一个具体例子：

```zig
zfn f() void {
    blk: {
        zcall a();
    }
    zcall b();
}
```

plan 的 body id 扫描先看 main body，得到 `[b, a]`；emission order 先下降进 `blk` 的 child body，
得到 `[a, b]`。两个顺序不同，当日却共用 `ordinal` 一词。

处置不是让两个域相等（它们本来就是两个问题），而是让词不同：`suspend_bit` 带上“这是行内位号”
的意思，两个域各自在字段注释里写明来源。这是命名规范 §8.1 “一个概念一个词”的落地。

### 6.2 `store_filled` 的不对称跳过

- `SpillAnalysis.analyze`（`:8130`）会跳过 `emitsNothing`，但**不**跳过 `store_filled`；
- `placeReads`（`:13125`）两者都跳过；
- `readerIsEmitted`（`:12813`）两者都跳过。

`PlanTables.build` 在 `buildEmissionAnalysis` 之前就已经填好了 `store_filled`（`:13507` 对
`:13533`），所以 `SpillAnalysis.analyze` 运行时表是存在的；它只是没有拿到 `PlanTables`。旧讨论档说
“`SpillAnalysis.analyze` 在计划表建好之前跑，看不到那张表”，这个说法对当前调用顺序不准确，需要同批
修正。

更重要的是：`store_filled` 是“这条 store 不落指令”的事实，不是“这条 store 不读任何值”的事实。
它的 **rhs**（call result）确实由 callee 直接写；它的 **lhs**（目标指针）仍然在 `callResultLocation`
里被读。把一个 per-instruction 的代码生成事实当成 per-operand 的读事实，就是 §2 那个阻断级问题
的直接原因。

现行形式：`store_filled` 只在投放点能取到目的地址（`compileStoreDestination`）时填，所以它覆盖
的 store 只可能是“目的地由序言派生（`.operand`），或由投放点按步骤重发（`.rederived`，含常量根、
`param` 根与它们的投影、cast）”那一类；目的地址退化的
形状保留 store，lhs 于是走普通 spill／参数重定向。三个站点对它的过滤因此不再有语义差：
`SpillAnalysis.analyze` 不跳它是对的——被填的 store 里 callee 的写已经发生，rhs 的读由 child 完成。

### 6.3 `emitsNothing` 过滤不一致

`SlotLayout.Placement.zInstResultStaysInSegment`（`:8794`）和 `SlotLayout.Placement.valueContainerStaysInSegment`（`:8887`）没有
跳过 `emitsNothing` 的 user；`SpillAnalysis.analyze`／`placeReads` 跳过了。一个被 emitter 丢掉的
`dbg_var_*` 记录，如果在挂起之后读了一个 zcall 结果/容器结果，会把它判成跨挂起并多要一个 frame
slot（然后 `placeReads` 又跳过它，load 也不会发）。这是浪费，不是错值；但它违反了“五个站点共用
同一判据”的设计叙述。建议统一过滤，或者在函数注释里明确“这个站点故意把 dropped record 算作
reader，因为……”。

### 6.4 `callResultLocation` 的注释是未检查的前置条件

`callResultLocation` 的 `.store` 分支注释写：

> Read now, not at plan time: the prologue has redirected this destination at a frame slot or the
> caller's result location, and the callee writes straight there.

这句话描述的是一个**前置条件**，但代码没有检查它。普通 `var a` 成立；参数、派生字段、数组元素
不成立。注释应该改成“要求目标在 continuation 之后仍然可用；否则必须在 plan 阶段退回 slot”，
并把检查放到 `targetAcceptsCalleeResult` 或 `PlanTables.build`。

### 6.5 `readerIsEmitted` 的“not a reader”说法

`readerIsEmitted` 的注释说：

> Debug records and stores a callee already filled are dropped by the emitter, so a load placed
> before them would run without being read.

对 `store_filled` 的 **结果值** 成立；对 **目标指针** 不成立。目标指针的 use 被 `callResultLocation`
移到了 zcall 的 post 侧，而 helper 只问“这条 user 指令是否发射”，没有问“这个 operand 的真实
读点在哪里”。建议把 helper 的名字/注释收窄为“这条指令本身不落代码”，并在调用点区分 operand。

### 6.6 `isSameSegment` 的命名

见 §3.4。旧名 `crossesSuspendBothWays` 把实现的两趟查询写进了名字，而函数关于 `(a, b)` 对称：
`BothWays` 不携带信息，还让人把布尔极性读反（名字读起来像“两个方向都跨”，`true` 却是“能同段”）。
现名用肯定式对称关系（`is*`，见 conventions §8.2），调用点也从“不是坏消息就继续”变成一条规则：
“必须同段”。

### 6.7 `can_reach_suspend` 的性能理由已过时

**已落地**：全数组 sweep 换成 `pred` 上的 worklist，注释随分支一起删除（§5.1）。

注释说 worklist 需要一张 predecessor 表；`pred` 表已经存在（`buildReverseEdges`，`:7702`）。
建议把理由改成“当前图规模下全数组扫更简单”，不要说“worklist 需要额外表”。否则后来的人会按
一个错误的前提保留二次方实现。

### 6.8 `checkEmitOrder` 与 `EmissionOrder` 的支配措辞

见 §4.3。`checkEmitOrder` 是 use-before-def 的线性检查；`EmissionOrder` 的“the only order in
which a definition dominates its uses”应改成“SSA 不变量 + 发射序定位”。这是文档精度问题，
但会直接影响后来人对“能不能依赖这张图做支配判断”的判断。

### 6.9 `SuspendCrossingFixture` 的重复闭包

**已落地**：两个调用点共用一个 `closeCanReachSuspend`（§5.3）。

见 §5.3。两份同构代码是测试漂移的温床；共享闭包或随机对拍都能解决。

## 7. 与 GCC / Clang / LLVM 的对照

| 维度 | 本仓 | LLVM / GCC / Clang |
|---|---|---|
| CFG 形态 | 指令级 emission-order 图，无基本块 | 基本块 CFG，entry/exit，结构化/非结构化都支持 |
| 支配关系 | 放置期用 root-set/container 位置代理；发射后有真 dominator tree | `DominatorTree` / `PostDominatorTree` 是基础设施，放置/liveness 共用 |
| 活跃性 | 按定义重建的 reach + cut 位集，5 个站点手工消费 | 全局 live-in/live-out、`LiveIntervals` 或等价数据流 |
| 挂起点建模 | 单节点，def 侧移到续点，use 侧保守 | call/intrinsic 的 before/after 点，跨 call 活跃性精确 |
| 迭代算法 | 全数组 `while changed` | worklist / SCC / RPO，通常接近线性 |
| 机械校验 | 有 operand/container/placement 门；图边集无门 | verifier、pass 单测、随机 CFG 测试、`-verify` 类工具 |
| 失败方向 | 明确偏保守（frame 字节换安全） | 同样偏保守，但通常有更精确的 liveness 减少代价 |

更具体地说：

- **LLVM**：`CoroSplit`／`CoroFrame` 建立在 `DominatorTree`、`LoopInfo`、
  `LivenessAnalysis`／`LiveIntervals` 之上；挂起点是 call/intrinsic，值的 live range 跨 call
  时会进入 coroutine frame。它的 frame 是一个 alloca 容器，布局由通用分析驱动，不需要为本 pass
  的固定版式做专用查询。
- **GCC**：`dominance_info`、`loop` 结构、`df`／live 分析是通用基础设施；coroutine 展开复用
  这些结构，不需要在 pass 内手写“哪条边算回边”。
- **Clang**：`CodeGenFunction` 的 `DominatorTree`、`CoroutineFrameBuilder` 与 Itanium C++ ABI 的
  `eh_state.stores`（live across landing pad）共享同一套 CFG/支配判断；`isPotentiallyReachable`
  这类查询也是现成的。

本仓的取舍有明确理由：帧版式必须在扁平化之前定稿，而扁平体需要帧；这是一个真实的前后依赖
约束（见 `2026-11-09-cfg-reachability-placement.md` §3.1）。所以不能简单地说“应该改成 LLVM
那样”。但可以借鉴的是：

- 把“支配/活跃性”做成共享分析，而不是每个站点手写；
- 把 call/suspend 建成 before/after 两个点；
- 用 worklist/SCC 代替全数组固定点；
- 给图与 emitter 加机械一致性检查。

**结论上的分寸**：作为“扁平化之前回答跨挂起 may-liveness”的专用分析，本仓的实现是合理的；
作为“CFG 基础设施”，它还没有达到成熟编译器的通用性、精度和鲁棒性。本次阻断级问题不是
`classifySuspendCrossing` 的集合运算错了，而是 def-use 图漏掉了 zcall 直投 store 时目标指针的
真实 use 点。这说明当前最大的风险不在“相交判据”，而在“图的节点和 use 位置是否覆盖了 emitter
真正读取的值”。

## 8. 改进顺序

1. **先修阻断级问题**：给 `.store` direct delivery 加“目标在 continuation 后可用”的前置条件；
   不可用就退回 caller-side frame slot 并保留 store。补 `p.*`／`arr[i]`／`s.x` 三个值断言用例；
   同步检查 `callTailShape.store_then_ret_load` 的 cancel guard 省略是否仍然成立。
2. **给 `SuspensionGraph.build` 加边集门**：每个控制流 tag 必须被显式分类为 fallthrough /
   terminator / 显式边；新增 tag 不能在默认臂里静默通过。若成本允许，加发射后边集同构断言。
   ——**门已落地**（`suspension-graph-arms`）；同构断言没有做（§4.2）。
3. **把挂起点拆成 pre/post 节点**（或至少把 use 侧的保守规则写成明文契约）：这能同时解决
   “zcall 操作数多付槽”和“隐式 delivery use 该落在 post 侧”的建模问题。
4. **把固定点换成 worklist/SCC**，并给“无 continuation 可达”的定义复用全局 `resume_reach`，
   避免每个直线函数重建 `cut_rows`。——**worklist 半条已落地**（`closeCanReachSuspend`，§5.1）；
   `resume_reach` 复用仍在账（§5.2）。
5. **加随机差分测试**：小图暴力对拍 `classifySuspendCrossing`，覆盖手工 fixture 之外的环/重边/
   孤立节点。——**已落地**（§5.3）：夹具与 builder 共用一个闭包，随机图对拍逐挂起点重算的参考实现。
6. **命名与文档**：区分 plan ordinal 与 graph ordinal；统一 `emitsNothing` 过滤；把
   `checkEmitOrder` 和 `EmissionOrder` 注释里的“dominance”改成“SSA 支配不变量 + 发射序检查”；
   修正 `callResultLocation`／`readerIsEmitted`／`store_filled` 的注释与旧讨论档。——**ordinal 半条已落地**
   （`suspend_bit`，§6.1）；`emitsNothing` 已统一（§6.3）；其余仍在账。

## 9. 复现材料

### 9.1 编译器与水线

本节记录的是**复核当时**的读数，只描述那一版 stage3；四类形状此后的修复与转正见 §2.4、§9.2。

本次使用的 stage3：

```text
build/stage3/bin/zig
build/stage3/.source-stamp = 976ec878946dc18600aa694d830b3a1255fb6f583670d042d8e0743702ce608d
```

用 `source work/tools/lib/source-stamp.sh; zig_co_source_fingerprint "$PWD"` 复核，指纹相同。
本次只跑定向探针，没有跑全量矩阵；不把探针结果当水线，也不声称 `run-tests`／`gates` 已通过。
复核结束后工作树若继续改动 `src/z_lowering/`，本文的行号与“当前代码”判断都需要按新树重读；
探针只能证明 `976ec878…` 那一版 stage3 的行为。

### 9.2 探针源码

四个探针已按 `docs/conventions.md` §3 的分拣纪律落进树里，不再放在 `work/tmp/scratch/`：scratch
是"脚本不读取也不清理"的手工区，消失即不可复现，而按账本该留在树里的形状必须落笔当时就进场。

| 形状 | 所在文件 | 判决 |
|---|---|---|
| 普通 `var a: u32`（对照，**正确**） | `tests/zcall-store-delivery-prologue-stable.zig` | PASS（`direct=1`） |
| 参数 `p: *u32` | `tests/zcall-store-delivery-param-target.zig` | PASS（`direct=0 stack=1`） |
| `arr[1] = zcall ...` | `tests/zcall-store-delivery-derived-index.zig` | PASS（`direct=0 stack=1`） |
| `s.x = zcall ...`（局部 struct 字段） | `tests/zcall-store-delivery-derived-field.zig` | PASS（`direct=0 stack=1`） |

其中 local 那条是正例而不是"碰巧通过的形状"：它的结果指针由 prologue 在 Entry 块里派生
（`%5 = getelementptr ... %2, i32 0, i32 2`），Entry 支配每个 continuation（每次 drive 都重新
进入函数），所以子调用拿到的地址在 resume 侧有定义。判别式就是"结果指针是否 prologue-stable"，
与 `open-issues.md` 里该条的选项 1 是同一句话；这条正例的作用正是防止修复时把 direct store
投递整体关掉。

下面贴的是这三个 bug 探针落到树里之前的原始形状（读数见 §2.1、§9.4）。

`store-filled-local.zig`（对照：普通 local；现为 `tests/zcall-store-delivery-prologue-stable.zig`）：

```zig
const std = @import("std");
pub const ZTaskContext = struct { pub const Result = u32; pub const ResumeArg = struct {}; };
zfn idx(v: u32) u32 { _ = @yield(); return v; }
zfn store_local() u32 {
    var a: u32 = 0;
    a = zcall idx(42);
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, store_local, .{});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("done={d}\n", .{t.state.done});
}
```

`store-filled-param2.zig`（静默错值：参数目标；现为 `tests/zcall-store-delivery-param-target.zig`）：

```zig
const std = @import("std");
pub const ZTaskContext = struct { pub const Result = u32; pub const ResumeArg = struct {}; };
zfn idx(v: u32) u32 { _ = @yield(); return v; }
zfn store_param(p: *u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var x: u32 = 0;
    const t = try @spawn(alloc, store_param, .{&x});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("done={d} x={d}\n", .{ t.state.done, x });
}
```

`store-filled-cross.zig`（ICE：数组元素目标；现为 `tests/zcall-store-delivery-derived-index.zig`）：

```zig
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through(arr: []u32) u32 {
    arr[1] = zcall idx(42);
    return arr[1];
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(alloc, store_through, .{storage[0..]});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 42) return error.BadResult;
    std.debug.print("ok: {d}\n", .{storage[1]});
}
```

`store-filled-field.zig`（ICE：局部 struct 字段目标；现为 `tests/zcall-store-delivery-derived-field.zig`）：

```zig
const std = @import("std");
pub const ZTaskContext = struct { pub const Result = u32; pub const ResumeArg = struct {}; };
zfn idx(v: u32) u32 { _ = @yield(); return v; }
const S = struct { x: u32, y: u32 };
zfn store_field() u32 {
    var s: S = .{ .x = 0, .y = 0 };
    s.x = zcall idx(42);
    return s.x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, store_field, .{});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("done={d}\n", .{t.state.done});
}
```

### 9.3 构建与运行命令

四类形状现在都是 `tests/` 里的正例，由矩阵驱动：`./work/run-tests.sh zcall-store-delivery`
编译并运行它们，任何非 PASS 的判决都说明判据被改动了。要看 lowering 日志或 IR 的手工调用只能走
§2.2 允许的那一类（产物与 cache 都落项目内，见 `docs/conventions.md` §1）：

```bash
# 判决：编译 + 运行，落 work/log/run-tests-<stamp>/
./work/run-tests.sh zcall-store-delivery

# 手工取证：cache 用默认对（§1.1），产物与日志落 work/tmp/scratch/
source work/tools/lib/dir.sh
zig_co_use_cache local >/dev/null
build/stage3/bin/zig build-exe \
  tests/zcall-store-delivery-param-target.zig \
  -femit-bin=work/tmp/scratch/sf-param \
  --debug-log z_lowering
./work/tmp/scratch/sf-param
# 读数：call-result-placement: total=1 direct=0 stack=1 frame=0
```

带未优化 LLVM IR：

```bash
build/stage3/bin/zig build-exe \
  tests/zcall-store-delivery-param-target.zig \
  -femit-bin=work/tmp/scratch/sf-param \
  --verbose-llvm-ir > work/tmp/scratch/sf-param.ll 2>&1
```

cache 变量由 `work/tools/lib/dir.sh` 的 `zig_co_use_cache` 导出（`docs/conventions.md` §1.1）；
只给 local 会把 global 落回 `~/.cache/zig`，脱离预算与整组清理。

### 9.4 关键日志与 IR

以下是**问题在场时**的读数，保留作症状记录；修复后的读数是 `direct=0 stack=1`。

参数版本的 IR：

```llvm
%13 = call fastcc i1 @...idx(..., ptr align 1 nonnull %12, ptr align 1 undef)
```

数组/字段版本的 lowering 日志：

```text
self-check: dangling-operand inst=%43
verify-operand: candidate_inst=43 candidate_tag=load use_tag=bitcast use_pos=44
verify-dominance: def_pos=55 use_pos=44 def_block=8 use_block=6
failure: emit-verify-dominance use_tag=bitcast block=6
```

## 10. 与既有记录的关系与待回写

以下三处与既有记录的关系：第 3 条已随修复回写（`maintenance.md` §1.2.3 与 §1.3）。

1. `docs/discussions/2026-11-09-cfg-reachability-placement.md` §3.5 的“发射后边集同构断言”
   目前没有落地；`EmittedBody.check` 做的是 dominance/可见性，不是边集同构。要么实现断言，要么
   把记录改成“计划中”。
2. 同一档 §4.3 把“支配自检”归给 `checkEmitOrder`；真正的支配检查是
   `EmittedBody.check`／`dominatorIntervals`，`checkEmitOrder` 只是线性 use-before-def 检查。
3. ~~`docs/open-issues.md` 的“`readerIsEmitted` 跳过 `store_filled`：它们不是会执行的 reader”
   需要按 operand 拆分~~——已回写：`docs/maintenance.md` §1.3 现在写着 `store_filled` 只说明那条
   store 不发射、不说明它不读操作数，§1.2.3 把“读取点晚于定义点的隐藏操作数”立成一条通用规则，
   并以 `compileStoreDestination` 为例。三处值断言钉子已转正进 `tests/`。
   （原先并列在这里的“某份讨论档说 `SpillAnalysis.analyze` 看不到 `store_filled`”随那份档一起删除：
   说法本身不成立——表在 `buildEmissionAnalysis` 之前就填好了，`SpillAnalysis.analyze` 只是没有拿到
   `PlanTables`，所以它只能看到 tag 集合，问不到 per-operand 的读点。）
