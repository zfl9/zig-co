# frame 隐藏参数不能标 noalias：别名承诺与帧地址的内存往返

> 记录日期 2026-11-28。对象是 `docs/z-spec.md` §4.1「不声明 `noalias`」这条裁定在 `frame` 上的
> 适用性：原文给出的理由（root 的 `result` 就是 `state.done` 的载荷，与 `task` 读写同一段字节）
> 只解释 `task`/`result`，没有解释 `frame`。本文补上 `frame` 那一半，并用可执行的最小例钉住它。
>
> 材料（LLVM 源码摘录与探针）在 `research/llvm/alias/`。**设计记录，不作判据**：规则以
> `z-spec.md` §4.1 与源码注释为准；读数取自 2026-11-28 工作树的 stage3 构建与 LLVM 20.1.8
> 宿主机工具链（x86_64-linux）。

## 1. 结论

- **`task`/`result` 不能标**，用户的判断成立：root 的 `result` 指向 `state.done` 载荷
  （`TaskSpawn.emitSpawnResultOperand` 取 `state.done` 字段指针），而 `task` 侧经
  `TaskHead.emitResumingPayloadPtr` 读同一个 union 的 `.resuming` 载荷——一次调用里两边落在同一段
  字节上。
- **`frame` 也不能单独标**，但理由不是"三块相交"。`frame` 与头、与 root 的 `result`、与 `zcall`
  的 caller 结果位置确实字节两两不相交；问题是 `noalias` 的承诺面比"三个区间不相交"大：
  它要求**这次调用期间帧区间只经基于 `frame` 的指针访问**。语言把取址局部与自引用局部放进帧，
  帧地址会进内存、再被读回；LangRef 的 based-on 派生规则是封闭列表（`getelementptr`／`bitcast`／
  `inttoptr`／传递），**`load` 不在其中**。读回的指针不算基于 `frame`，于是这些**受支持**的形状
  在 `noalias` 下成为 UB。实测：`self_link`（文档明确支持的自引用局部）加 `noalias` 后返回 505
  而不是 507；`escape_alias`（全局持有者）同样 505；控制组 507。
- "三块字节不相交"是必要条件，不是充分条件。今天的 ABI 属性只声明 `align` 与
  `dereferenceable`，它们描述**调用方给的这块内存**；`noalias` 描述**被调方自己的访问面**，
  后者的根据不在布局里，在语言允许哪些地址逃逸里。

## 2. `noalias` 承诺的是什么

LangRef（`research/llvm/alias/LangRef-noalias-and-based-on.rst`）：

> memory locations accessed via pointer values **based** on the argument ... are not also accessed,
> during the execution of the function, via pointer values **not based** on the argument ... If
> there are other accesses not based on the argument or return value, the behavior is undefined.

"based on" 的定义是封闭的（同一份摘录）：GEP、bitcast、inttoptr、传递。`load` 不在列表里，
所以**把帧地址存进内存再读回来，读回的指针不是基于 `frame` 的**，即使比特完全相同。这不是
吹毛求疵：C99 `restrict` 的 "based on" 是同一套措辞，实现也按同一套模型做。

实现（`research/llvm/alias/AliasAnalysis-noalias-args.cpp`）：`noalias` 实参在
`isIdentifiedObject`／`isIdentifiedFunctionLocal` 里算"已识别对象"；`BasicAAResult::aliasCheck`
对两类指针直接返回 NoAlias——已识别对象对，以及"逃逸源（load／inttoptr／call 结果）在访问点
之前未被捕获"的一对。`probe/t1..t3.ll` 是这三条路的最小验证：noalias 实参 vs 普通实参、vs
从内存读出的指针、vs 交给不透明调用后写回的指针，LLVM 20 都把 noalias 实参的 load 前推成常量。

## 3. 语言把地址放进帧

三条与 `frame` 有关的现状，都在文档与用例里：

1. **取址逃逸的局部进帧**。`AllocStorage.PromotionReason` 只有两档：`crosses_suspend` 与
   `address_escape`；后者不需要挂起——地址进普通调用、进不透明存储、经整数丢 provenance，
   都会让局部落进 `Frame.locals`（`src/z_lowering/AllocStorage.zig`）。
2. **自引用局部**。`docs/discussions/2026-10-26-self-referential-locals-across-suspend.md` §3.3：
   发射前把 `&node` 改写成帧槽地址，`node.next = &node` 实际写入的是帧地址；跨挂起读回它，
   再经它访问 `node`。§3.4 的"帧地址在 task 生命周期内不变"正是这种指针能活过挂起的根据。
3. **`zcall` 子帧**。子帧是父帧的 `child` 槽（`src/z_lowering/SlotLayout.zig`：**一个共享的 child 槽**，取候选帧的
   最大者，顺序调用至多一个活跃）；父帧在首驱前写它的 `pc` 与全部参数槽，之后从不读它
   （`Emitter.emitChildCall`）。但子帧在父帧内部，子帧的参数槽可以存父帧地址——`zcall child(&parent_local)`
   就是把父帧地址写进父帧的 child 槽，子帧之后读回它。

`tests/frame-addr-taken-cross-suspend.zig` 的四种形状（裸指针、全局持有者、普通调用返回、整数
往返）钉的正是第 1 条；自引用用例钉第 2 条。它们不是边缘写法，是这套协程模型"帧不移动、
地址跨挂起稳定"的直接推论。`noalias` 要求的是"帧地址永不经内存往返"，与这条推论正面冲突。

## 4. 实证：同一份 IR，只差一个属性

`probe/self_link.zig` 的 pre-optimization IR（`--verbose-llvm-ir`，`%1` = frame）在挂起后：

```llvm
%14 = load ptr, ptr %13, align 8     ; node.next，从帧槽读回的帧地址
%15 = getelementptr ..., ptr %14     ; node.val
store i32 7, ptr %15, align 4        ; 经读回的指针写帧
call void @llvm.memcpy...(..., ptr %6, ...)   ; 第二次按值拷贝 node
```

只在该函数的 `%1` 上加 `noalias`（其余字节不动），`clang -O2`（标准 O2 管线）：

| 构建 | 结果 |
|---|---|
| 控制组（不加属性） | `ok`，507 |
| 加 `noalias` | `got 505, want 507` |

优化后的函数把 `a * 100 + b` 折成 `a * 101`（第二个拷贝被消掉），因为经读回指针的写被假定
碰不到 `frame`。`escape_alias` 是更朴素的同一机制：同一段里两次直接读帧槽，中间夹一次经全局
读回指针的写；同样 505。两个探针与完整复现命令在 `research/llvm/alias/README.md`。

这条读数是"属性一旦存在，管线会用到它"的存在性证明。是否在所有形状上立刻可见不重要：
违反契约就是 UB，属性的存在把一条受支持的程序变成了优化器可以改写的程序。

## 5. 为什么"和普通 fn 的栈帧一样"不成立

语义上，帧确实是"当前 zfn 的局部存储、调用者不读"；但 `noalias` 要的不是这句话：

| 普通 fn 的栈帧 | zfn 的帧 |
|---|---|
| 没有指向自己栈帧的 `noalias` 参数；若硬塞一个，把栈地址存进全局再读回同样违反契约 | `frame` 就是这个参数，而帧恰恰是取址逃逸局部的存放处 |
| 栈帧地址逃逸后，函数返回即悬空；悬空指针不能合法访问 | 帧地址**故意**跨挂起稳定（`z-spec` §2：root 帧一次分配、resume 重算同一地址，不复制），逃逸指针在后续 drive 里仍然合法 |
| 每次调用是一块新的栈对象 | root 帧是 task 分配尾部、一次分配；`zcall` 子帧是所有站点共享的一段 `child` 存储。每次 drive 只重置 `pc` 与首驱参数，不是新对象 |
| 栈帧与其它活对象无关 | 帧在 task 分配内部（root）或父帧内部（child），地址可由 `task` 与 `alloc_align` 派生；`t.ctx` 的字段与全局都可以持有帧地址 |

`child` 槽的更正：caller **写**它（`pc = 0` 与全部参数槽，首驱前），只是**不读**它。这不妨碍
`noalias`（那些写发生在 callee 执行之前），但它说明子帧不是独立对象，而是父帧的子区间；
"caller 不读"是访问面的描述，不是对象级事实。

## 6. 什么条件下才可能成立

1. **帧地址不再跨内存往返**：不允许取址逃逸与自引用局部，不允许把父帧地址作为 `zcall` 实参
   存进子帧，不允许 yield/resume 带回帧地址。这是语言改动，和现有用例、文档、以及"帧地址稳定"
   这条核心不变式冲突。
2. **按 body 证明**没有帧地址进内存。`AllocStorage` 现在把"存进被建模的 cell、再读回"当作
   derivation（`State.cell_address`），自引用局部正是这个分类；它没有"帧地址被存进内存"这一
   判定，补一个就是新的 soundness 关键分析，只为一个未测到的收益。
3. **指令级 `!alias.scope`/`!noalias` 元数据**：唯一能保留逃逸合法性的声形，因为它只对两边都
   带静态标签的访问断言不相交；经读回指针的访问没有标签，回退到保守的 MayAlias。代价是给每条
   帧访问挂元数据，而它能买到的只是"编译器生成的帧访问 vs 编译器生成的头/结果访问"这一层，
   恰好不是当前缺的那一层（跨读回、跨调用）。没有可测损失指向它。

收益一侧：`z-spec.md` §4.1 已说明指针实参的 ModRef 区间无界，`byval`/`sret` 之外没有属性能把
它收窄；跨调用靠内联看见 callee 的 body。`noalias` 能省的只是同一函数内 frame 槽 load 被
task/result/未知 store 隔断的情况；而帧槽 load 的共享已经由 pass 侧的分组规则在做
（`docs/discussions/2026-11-28-load-sharing.md`），测量形状是
`tests/zcall-noinline-frame-local.zig`。没有读数表明这里存在只能靠别名承诺拿下的损失。

## 7. 落点

- `z-spec.md` §4.1 的"不声明 noalias"补一句 `frame` 的理由（承诺面 vs 区间不相交、帧地址的内存
  往返），重开判据加"帧地址不再跨内存往返"这一条。
- `tests/zcall-noinline-frame-local.zig` 的头注释仍指向 `docs/closed-issues.md` 的
  "hidden parameters' `noalias`"条目，该条目已随 `docs(issues)` 清理删除；改指 §4.1 与本文。
- 不新增门：`check-zfn-abi-attrs.py` 正向检查传入属性的形状（`align`／`dereferenceable`／
  `dereferenceable_or_null`／`readonly`），而"不声明 `noalias`"是缺省事实，加一条负向检查只会防住一次
  手滑，防不住"因为看起来成立而加"的推理；后者由本文挡。

## 8. 复现

见 `research/llvm/alias/README.md`（探针源码、`noalias` 的注入位置、控制组与坏组的完整命令）。
