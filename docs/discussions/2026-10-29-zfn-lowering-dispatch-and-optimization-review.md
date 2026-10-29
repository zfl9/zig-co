# zfn lowering 的派发形状与优化友好性审查

> **落档（2026-10-29）**：只读审查。读的是 review 时的 `zfn` lowering 实现与生成的
> LLVM IR/汇编，并在 `work/tmp/review/` 放了若干临时探针；**未改编译器源码**。
> 本文只作参考，不作判据；可执行项转正时按 `docs/README.md` 的层级更新
> `docs/open-issues.md`，语义契约以 `docs/z-spec.md` 为准。
>
> **基线**：review 时 HEAD 为 `7c6fa095`；落档时工作树已由另一任务推进到 `0706499d`
> 且带有未提交改动，源码路径/行号可能已移动。本文以**符号名**为主，行号只是落档时
> 工作树的近似定位。临时探针所在的 `work/tmp/review/` 不入库，探针形状和复现命令写在 §5，避免
> 依赖临时文件。
>
> **路径变更**：review 时该 pass 的文件名是 `z_lower.zig`；当前已改名
> `z_lowering.zig`，log scope 也改为 `.z_lowering`。本文统一按当前名引用；旧文档/旧提交里
> 看到 `z_lower.zig` 时，指的就是同一个 pass。行号按落档时工作树核对，后续源码移动时
> 以符号名为准。
>
> **编译器可用性**：审查中途编译器曾被另一个任务占用；恢复后补跑了
> `check-dispatch-shape.py`、循环多入口、switch 比较链、branch hint 和跨 module 的探针。
> 仍未跑全量矩阵 / Release* 对照。本文记录的是这些已完成的代码核对、既有用例的 IR/汇编
> 与 `opt` 结果。§6 明确列出未验证面。

---

## 0. 结论

1. **派发形状符合预期**：入口是 `load frame.pc` + 普通 `switch`，`pc` 是稠密序号
   （`0` = 入口，`rank + 1` = 第 `rank` 个挂起点）；宽度按站点数取 `u8/u16/u32`。
   actor 体内没有 computed goto、没有取 label 地址、没有 `blockaddress`/`indirectbr`。
2. **`zcall` 是直接调用**，callee 静态已知；`@spawn` 的**首驱也是直接调用**。
   只有 `@resume` / `@cancel` 通过 `task.entry` 做间接函数调用。
3. **同一 Zig module 内，内联通道是开的**：`zcall` 的 actor 是 `internal fastcc` 直接调用，
   LLVM 能把 `zcall` 链内联掉。既有测量里 4 层/16 层链能折叠成一个函数；本次在
   `tests/zcall-result-three-tier.zig` 的优化后 IR 里也看到 `multi_yield` 被完全内联。
   **跨 `-M` module 的 `zcall` 不在此列**：当前构建里它仍是真实 call（见 §2.4/§3.9）。
4. **新发现的结构性优化问题：循环内 resume 会让循环变成多入口。**
   条件 yield / 每 N 次 yield 的循环，resume 的 switch case 直接跳进循环体，
   loop header 不再支配 latch；`opt -passes='print<loops>'` 对这个 zfn 报不到
   natural loop，而同形普通函数能报出 loop。依赖 `LoopInfo` 的 LICM、unroll、
   vectorize、loop idiom 等优化因此不会作用在这个循环上。
   **不是所有 yield 循环都受影响**：每次迭代都 yield 的循环在单次 drive 内没有回边，
   本来就没有 intra-run loop，谈不上损失；受影响的是“循环多轮才挂起一次”的形状。
5. **用户 `switch` 的 lowering 是比较链而不是 master `switch_br`。**
   `z_lowering` 的 `emitSwitch` 对每个 item/range 发 `cmp` + `z_cond_br`。LLVM 在优化构建里
   经常能恢复成真正的 `switch` 或 range check（本次两个探针都验证了），但这是
   “把恢复工作交给 LLVM”，不是所有形状都有保证；Debug/优化前 IR 是 O(N) 链。
6. **branch hint 在 z lowering 中丢失。** `Air.CondBr` 有 `branch_hints`，但
   `Air.ZCondBr` 只有 then/else label；`emitCondBrArm` 和 `emitSwitch` 都没有把原
   `cond_br`/`switch_br` 的 hint 带过去。`@branchHint(.unlikely)` 一类冷热路径标记
   在 zfn 内不生效。
7. **hidden params 没有 `noalias`/TBAA，跨调用内存优化偏保守。**
   task/frame/result 是 `*anyopaque` / `?*anyopaque`（align 1），LLVM 不能证明
   zcall 子调用不会碰 caller frame 的其他槽；`task.entry` 的 load 也不能在 resume
   循环里 hoist（间接 callee 可能写 task 内存）。这是可评估的优化空间，但 `@spawn`
   的 result 指向 `task.state.done` 内部，不能简单对 task/result 都加 `noalias`。
8. **绝对运行期成本仍然低**：既有基线约 1.1–1.2 ns/resume（ReleaseFast）、
   `zcall` 每层约 +0.19 ns；生命周期成本主要在 allocator。本文没有推翻这些测量，
   新增的是**优化面**的观察，而不是说 resume 变慢了。
9. **跨 Zig module 的 `zcall` 没有内联**：同文件/同 module 的 `@import` 会内联；用
   `-Mdep` 分开模块时，优化后 IR 仍保留 `call fastcc i1 @dep.leaf`，`dep.leaf` 与
   调用者都在最终 module 里且是 `internal fastcc`，也没有 `noinline` 属性。
   这不是 `zcall` lowering 的语义问题，而是当前构建的 module 边界/内联时机问题；
   它把“静态 callee 一定折叠”的保证限制在同一 Zig module 内。

---

## 1. 派发形状

### 1.1 代码路径

当前 `work/zig-src/src/z_lowering.zig`（review 基线 `7c6fa095` 时名为 `z_lower.zig`）：

* `appendZSwitchBr`（当前约 `:5777`）：
  * case 值是连续的 `0 .. target_labels.len - 1`；
  * 每个 case 体是一条 `z_br` 到 continuation label；
  * 越界 default 是 `unreach`；
  * 注释明确“Nothing here takes a block address or an indirect branch”。
* `emitEntryDispatch`（约 `:1449`）：`load pc` + `appendZSwitchBr`。
* `pcSlotType`（约 `:1080`）：`site_count == 0` 到 `255` 用 `u8`，`256..65535` 用 `u16`，
  更大用 `u32`；单测钉了 `255 -> u8`、`256 -> u16`。
* 入口 dispatch 表 = `[entry label 0] + 每个 suspend site 的 cont_label`；
  第 `k` 个 case 跳到第 `k` 个 continuation。
* LLVM backend 的 `z_label` / `z_br` / `z_cond_br`（`work/zig-src/src/codegen/llvm.zig`
  当前约 `:6211/:6225/:6235`）分别发：
  * `z_label`：必要时 `br` 到新的 BB，然后移动 cursor；
  * `z_br`：直接 `br label`；
  * `z_cond_br`：直接 `brCond(cond, then, else)`。
  没有任何“取 label 地址再间接跳”的路径。

### 1.2 实际 IR

`tests/zcall-result-three-tier.zig` 的 actor 入口 IR（优化前）形如：

```llvm
%7 = load i8, ptr %pc
switch i8 %7, label %Default [
  i8 0, label %Case
  i8 1, label %Case1
]
Default:
  unreachable
```

`tests/loop-carried-local.zig` 的 `spinner` 等 actor 也是同样形状：`pc` 类型是 `i8`，
switch case 是连续常量，default 是 `unreachable`。actor 体内没有 `blockaddress` /
`indirectbr`。

### 1.3 模块级 grep 的误报

整个模块里仍可能出现 `indirectbr` / `blockaddress`，例如
`compress.flate.Decompress.streamInner` 的 `loop_switch_br` 跳表是**上游 std 的实现**，
与 z actor 无关。判断“z 派发是否用了计算 goto”必须按 actor body 过滤；
`work/tools/check-dispatch-shape.py` 就是按 actor body 做这个检查的。2026-10-29 在当前
编译器上复跑该 gate：`a` / `b` / `job` / `yield_leaf` 四个 actor 均为
`switch=1`、`indirectbr=0`、`blockaddress=0`。

另外，用户写的 `switch ... continue :label` 目前由 `emitSwitch` 降成比较链 + 帧槽，
不会留下上游 `loop_switch_br` 的 `switch_dispatch` / `__jmptab_*`；这一点与
`docs/open-issues.md` 的 `switch ... continue` 条目一致。

---

## 2. 调用与内联

### 2.1 `@spawn` 首驱是直接的

`expandSpawnOne`（当前约 `:5156`）使用的是 Sema 原来发的 `inner_call_inst`，
pass 只回填 hidden args（task/frame/result）。所以首驱路径是：

```text
alloc + 初始化 task head + 写 frame.params
  -> 直接 call root actor
  -> 读返回的 .yielded/.done
```

不是通过 `task.entry` 的间接调用。即使 `ZTaskContext` 声明了 `init`，`init` 只是另一条
普通 call；首驱 callee 仍然是直接的。`tests/spawn-ctx-init-noargs.zig` 的优化前 IR 里可以
看到 `store ptr @actor, ptr %entry`、`call @init`，随后是
`call fastcc i1 @actor(...)`。

### 2.2 `@resume` / `@cancel` 是间接的

`emitDriveCall`（当前约 `:4150`）：

```text
entry_ptr = &task.entry
entry = load entry_ptr
call entry(task, frame, result)
```

这是设计使然：驱动侧只有 `*@Task()`，没有静态 actor 类型。优化后 IR 的 resume 循环里
可以看到：

```llvm
%entry_ptr = getelementptr ... task, entry
%entry = load ptr, ptr %entry_ptr
%ret = call fastcc i1 %entry(...)
```

这也是根 actor 无法内联进 driver 的唯一一条边；首驱不受影响。

### 2.3 `zcall` 是直接的

`emitChildCall`（当前约 `:7892`）直接调用 `site.callee_ref`。首入时：

* 写 child frame 的 `pc = 0`；
* 写 child 的 params 槽；
* 然后建立 continuation label；
* call child actor（hidden args：task、child frame、result pointer）。

resume 时入口 switch 跳到 continuation label，child 自己的 `pc` 决定它从哪个恢复点继续，
不会重新写 `pc = 0` 或 params。

在 `tests/zcall-result-three-tier.zig` 的优化后 IR 里：

* `multi_yield` 被完全内联，函数本身消失；
* `two_reads` / `direct_return` / `crossing` 里没有对 `multi_yield` 的 call；
* `crossing` 里两次 `zcall` 的 child 逻辑都折进了父函数。

这与既有基线记录一致：`zcall` 链每层约 +0.19 ns，成本主要是每层一次 `pc` load/switch
和一次 `canceling` 检查，而不是 call 开销。

### 2.4 内联不是强制的，且跨 module 不内联

`zcall` 是直接调用，但 pass 没有给 actor 加 `alwaysinline`。LLVM 的成本模型决定是否内联；
大 actor / 大链可能保留真实 call。真要保证“静态 callee 一定折叠”，需要评估
`alwaysinline` 的代码膨胀与编译时间代价；当前设计把选择留给 LLVM 是合理的。

跨 Zig module 还有一层更硬的边界。用一个两模块探针验证（形状见 §5.3）：

* `dep.leaf` 是 `pub zfn`，`root.comp` 用 `zcall dep.leaf`；
* 用 `-Mroot=root.zig -Mdep=dep.zig` 分开模块时，优化后 IR 仍有
  `call fastcc i1 @dep.leaf(...)`，`dep.leaf` 函数也还在；
* 把 `dep` 改成同目录的 `@import("dep.zig")`（同一 Zig module）后，`dep.leaf` 被内联，
  优化后 IR 里既没有 leaf 函数也没有调用。

两个版本在优化前 `dep.leaf` 都是 `internal fastcc`，也没有 `noinline` 属性；因此差异来自
**module 边界 / 内联时机**，不是 `zcall` 的调用形状。跨 module 的 `zcall` 仍是直接调用，
不付间接调用开销，但失去了链折叠的机会。

---

## 3. 性能与优化友好性

### 3.1 有利因素

* **无计算 goto / label 地址**：入口是 dense switch，actor 体内是直接 `br`；
  这是相对旧 `blockaddress + indirectbr` 方案的关键改进，也是 zcall 能被内联的前提。
* **pc 稠密且窄**：`u8` 对大多数 actor 足够；帧里只占 1 B，store 是常量 store。
* **zcall 零动态分配**：子帧在父帧的 `child` union 内，顺序 zcall 只付最大子帧，不是求和。
* **首驱直接调用**：spawn 不付 `entry` 间接调用。
* **跨挂起值按需提升**：只在必须跨 suspend 时才进帧；同段内的值留栈/寄存器。
* **取消检查很薄**：每个 zcall done 路一次 `canceling` 字节 load + 分支，已在既有
  0.19 ns/层 的量级里。
* **实测绝对成本低**：既有基线 ReleaseFast 约 1.1–1.2 ns/resume，64 站点 dispatch
  可折成 jump table；生命周期成本主要在 allocator，不在协程驱动。

### 3.2 结构性成本

这些不是实现失误，换实现方式也要付：

* **frame 是外部内存**：跨 suspend 的局部量无法 SROA/mem2reg，必然是 load/store。
  按需提升只能减少“不必跨 suspend”的部分，不能消除语义上必须跨的部分。
* **根 resume 的间接调用**：erased `task.entry` ABI 的固有成本；多任务类型时目标集合大，
  分支预测更困难。首驱是直接的，已尽量减少影响。
* **`state` / `resume` payload 的内存往返**：driver 写 `.resuming` payload，actor 从
  task 内存读；跨间接调用无法 store-to-load forward。这是 ABI 选择的结果。

### 3.3 重点：循环内 resume 使循环多入口，LoopInfo 丢失

用一个临时探针验证（形状见 §5.1）：

```zig
zfn sparse_yield(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (i % 100 == 0) _ = @yield();
        sum +%= i *% 3;
    }
    return sum;
}
```

lowering 后的控制流：

```text
entry switch --pc=0--> loop.header
entry switch --pc=1--> continuation inside loop body -> latch -> loop.header
```

resume 的 case 直接进入循环体，于是 **loop header 不支配 latch**。`opt` 的
`print<loops>` 对这个 zfn 报：

```text
Loop info for function '...sparse_yield':
```

没有 `Loop at depth ...`；同形的普通函数 `plain` 则能报出：

```text
Loop at depth 1 containing: %Loop<header><exiting>,%Then,%Block1<latch>
```

优化后 IR 里循环仍然是一个 CFG cycle（有 phi、有回边），但 `LoopInfo` 不把它识别为
natural loop，因此依赖 `LoopInfo` 的 loop pass 不会作用在它上面。普通 SSA/GVN 类优化
仍然可以做一些，但不能指望 LICM、unroll、vectorize、loop idiom。

**边界**：

* 每次迭代都 `@yield` 的循环（如 `multi_yield`、`spinner`）在单次 drive 内没有回边，
  本来就没有 intra-run loop，所以没有“失去循环优化”的损失；
* 受影响的是“循环多轮才挂起一次”/条件 yield 的形状，例如每 100 次检查一次取消、
  每批处理让出一次；
* 这是 stackless coroutine + resume-inside-loop 的结构性代价，不是 z_lowering 的 bug。
  缓解方案（复制 loop head、把 dispatch 放进 loop header、按循环分段）都会引入
  每轮 dispatch 或代码膨胀，需按真实负载量后再决定。

### 3.4 用户 `switch` 被降成比较链

`emitSwitch`（当前约 `:8024`）对 `switch_br` / `loop_switch_br` 统一发：

* 每个 case item 一条 `cmp_eq` + `z_cond_br`；
* range 用两条比较 + `bool_and`；
* 最后 `z_br` 到 else。

这样做的好处是 `loop_switch_br` 的 operand 可以重新进入、可以放帧槽，但代价是：

* 未优化 IR / Debug 构建里，大 switch 是 O(N) 比较链；
* 依赖 LLVM 的 `SimplifyCFG`/`InstCombine` 把比较链恢复成 `switch` 或 range check。

本次临时探针结果：

* 31 个连续 case、返回值也连续：优化后折成 `icmp ult` + `add` + `select`；
* 16 个稀疏 case、返回值任意：优化后 LLVM 重新构造出真正的 `switch i32`，带 sparse
  case 列表；
* 16 个稀疏 case、每个 arm 调 `noinline effect(v)`：优化后仍然是 `switch i32` + phi，
  只有一个 `effect` 调用。

所以这不是“必然性能灾难”，但也不是“所有形状都保证恢复”。复杂 range、带副作用的多臂
switch 值得后续用真实代码量一下。另一个可行方向是：常规 `switch_br` 直接发 master
`switch_br`，case 体用 `z_br` 到标签（与入口 dispatch 的 `appendZSwitchBr` 同构），
只有 `loop_switch_br` 需要比较链 + 帧槽。是否值得改，需要对比 IR 大小、Debug 行为和
LLVM 的恢复率。

### 3.5 branch hint 丢失

`Air.CondBr` 带 `branch_hints`（`Air.zig` review 时约 `:1368`），但：

* `Air.ZCondBr` 只有 `then_label` / `else_label`，没有 hint 字段；
* `appendZCondBr`（当前约 `:5841`）不接收 hint；
* `emitCondBrArm` 和 `emitSwitch` 都没有把原 `cond_br` / `switch_br` 的 hint 带过去；
* 入口 dispatch 的 `switch_br` 也是零 hint。

结果是 zfn 内的 `@branchHint(.unlikely)` 一类冷热路径标记在 lowering 后丢失，可能影响
冷热布局和分支预测提示。这是明确的、可修的优化缺口，不是结构性代价。

`branch_hint.zig` 探针的直接证据：同形的普通函数 `if` 分支带
`!prof`（`!{!"branch_weights", i32 1, i32 2000}`）；zfn 里对应的 `br i1` 没有 `!prof`。
这不是“优化器后来把 hint 丢了”，而是 lowering 阶段就没有把它写进 `z_cond_br`。

### 3.6 没有 `noalias` / TBAA

hidden params：

```text
task:   *anyopaque
frame:  *anyopaque
result: ?*anyopaque
```

都是 align 1，且没有 `noalias`。因此：

* zcall 子调用拿到 child frame 指针后，LLVM 不能证明它不会碰 caller frame 的其他槽；
  caller 在 call 之后对自己帧槽的 load 不能被跨调用转发；
* `task.entry` 的 load 在 resume 循环里也不能 hoist，因为间接 callee 可能写 task 内存；
  虽然 `entry` 是保留字段、用户不能写，但 LLVM 不知道这个契约。

这里有机会，但要小心：

* `@spawn` 的 result 指针指向 `task.state.done` 内部，task 和 result 的访问是重叠的，
  不能简单对 task/result 都加 `noalias`；
* frame 和 task/result 的访问不重叠这一点需要逐条证明后再加；
* 更稳的方向是先把“entry 不可变”表达成 LLVM 能读到的属性/元数据，或在 pass 内把
  entry load 提到循环外，但后者需要保证 driver 不会看到 entry 变化。

跨 module、未被内联的 `zcall` 给了一个可见例子：`root2.comp` 把 `r` 存进 caller frame
槽 `%11`，`call @dep.leaf` 之后在 `ZLabel5` 又从 `%11` reload；如果 LLVM 知道 callee
不会碰 caller frame，这个 load 可以省掉。同 module 内联时这个往返自然消失，所以这项
成本只在“真实 call + 帧槽”组合里显形。

### 3.7 参数 load / zcall 的 dead arg load

* `emitParamLoad` 在 prologue 里对每个 user param 生成 load，而 prologue 在 dispatch 之前，
  所以**每次 resume 都会重新 load 所有参数**，即使这个参数只在 done 路径用。
* `emitChildCall` 在 resume 侧会重新从 child frame 的 param 槽 load 每个参数，填进 AIR
  call 的 user args；但 LLVM backend 对 zfn 只 lowering trailing hidden args，这些 user args
  是 dead 的。优化构建会 DCE；Debug/未优化构建会真实执行。
* 单个 `@yield` 在循环里每次 store 同一个常量 `pc`；如果循环是多入口、LLVM 不做循环优化，
  这次重复 store 也不容易被消掉。

这些量级都不大，但属于可以打磨的 lowering 质量点。

### 3.8 其他

* 帧版式 padding：既有测量约 3.4 B/帧；`perf-baseline.md` 已论证重排收益 ≤4%，
  不建议重开。
* 头部大小随 `Result` / `ResumeArg` 增长（`.done` / `.resuming` 载荷内联），
  大载荷任务会在 size-class 上翻倍；这是设计取舍，不是 lowering 问题。
* Debug 构建的 resume 约 7 ns，是未优化 + safety 的结果，不代表设计性能。

### 3.9 跨 module 的 `zcall` 不内联

这条单独列出来，因为它改变了“`zcall` 链可折叠”的适用范围：

* **同一 Zig module**（同一 root 下的 `@import` 文件）：`zcall` 的 actor 可以被内联，
  链可以折叠成单个函数；既有基线和本次 `zcall-result-three-tier` 都是这个形状。
* **不同 `-M` module**：`zcall` 仍是直接调用，但优化后 IR 保留 callee 函数和 call。
  本次两模块探针里 `dep.leaf` 和 `root.comp` 都还在，`dep.leaf` 是 `internal fastcc`、
  无 `noinline`，所以不是 z lowering 给它加了障碍。

对使用者的含义：如果热路径依赖 `zcall` 链折叠，跨 package/module 的边界需要实测；
不要仅凭“callee 静态已知”就假设它一定被内联。是否需要为 zcall 边提供更强的内联提示，
是一个需要和代码膨胀一起权衡的决策。

---

## 4. 与既有文档的关系

* `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md`：记录了从
  `blockaddress + indirectbr` 改到 dense switch 的决策；本文确认当前实现已经落到
  dense switch，且 actor 体内没有 `blockaddress`/`indirectbr`。
* `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`：
  运行期成本、inlining、jump table、帧/头大小的基线；本文没有推翻其读数。
* `docs/perf-baseline.md`：帧字节/指令数/编译时间基线；本文的“循环多入口”和
  “branch hint 丢失”不在其现有口径内。
* `docs/open-issues.md` 的 `switch ... continue` 条目：本文确认 `loop_switch_br`
  会被降成比较链 + 帧槽，不留下 `switch_dispatch` 的 `indirectbr`。

---

## 5. 临时探针与复现

> 以下探针在 review 时放在 `work/tmp/review/`，该目录不入库。为防会话丢失，形状写在
> 这里；需要复跑时按片段重建即可。

### 5.1 循环多入口探针

```zig
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn sparse_yield(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (i % 100 == 0) _ = @yield();
        sum +%= i *% 3;
    }
    return sum;
}

fn plain(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum +%= i *% 3;
    }
    return sum;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, sparse_yield, .{1000});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != plain(1000)) return error.ValueMismatch;
    std.debug.print("ok {d}\n", .{t.state.done});
}
```

复现命令形状：

```bash
./zig build-exe <probe>.zig -OReleaseFast \
  --cache-dir work/tmp/review/cache \
  --global-cache-dir work/tmp/review/gc \
  --verbose-llvm-ir=work/tmp/review/cond-pre.ll \
  -femit-llvm-ir=work/tmp/review/cond-opt.ll \
  -fno-emit-bin

opt-20 -passes='print<loops>' -disable-output \
  work/tmp/review/cond-pre.ll 2> work/tmp/review/cond-loops.txt
```

观察点：

* `cond-loops.txt` 里 `sparse_yield` 没有 `Loop at depth`；
* 同文件的 `plain` 有 `Loop at depth 1 ...`；
* 优化后 IR 里 resume edge 直接进入循环体内的 continuation（`Entry.ZLabel11_crit_edge`
  一类），header 不支配 latch，因此 `LoopInfo` 拒绝这个循环。

### 5.2 用户 switch 比较链探针

三个形状：

1. 31 个连续 case、每个 case 返回连续常量；
2. 16 个稀疏 case（`0, 7, 19, 31, ...`）、每个 case 返回任意常量；
3. 16 个稀疏 case、每个 arm 调用 `noinline effect(v)`，带真实副作用。

三者都在 `@yield` 之后做 `switch`。复现同上，另加：

```bash
-femit-asm=work/tmp/review/bs.s
```

观察点：

* 优化前 IR 是逐 item 的 `icmp eq` + 条件分支；
* 连续 case 形状在优化后变成 `icmp ult` + `add` + `select`；
* 稀疏 case 形状在优化后重新出现 `switch i32 %x, label %... [i32 0, ... i32 7, ...]`；
* 带副作用的稀疏 case 也恢复成 `switch i32` + phi + 单个 `effect` 调用；
* 结论是“比较链可被 LLVM 恢复，但依赖形状”，不是“所有 switch 都无损”。

### 5.3 跨 module 的 `zcall` 探针

`dep.zig`：

```zig
pub zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
```

`root.zig` 的 `comp`：

```zig
zfn comp(v: u32) u32 {
    const a = zcall dep.leaf(v);
    return a + 1;
}
```

复现（两模块）：

```bash
./zig build-exe --dep dep \
  -Mroot=work/tmp/review/cross/root.zig \
  -Mdep=work/tmp/review/cross/dep.zig \
  -OReleaseFast \
  --cache-dir work/tmp/review/cross-cache \
  --global-cache-dir work/tmp/review/current-gc \
  --verbose-llvm-ir=work/tmp/review/cross-pre.ll \
  -femit-llvm-ir=work/tmp/review/cross-opt.ll \
  -fno-emit-bin
```

观察点：

* `cross-opt.ll` 里仍有 `define internal fastcc i1 @dep.leaf(...)` 和
  `call fastcc i1 @dep.leaf(...)`；
* 把 `root.zig` 的 `@import("dep")` 改为同目录 `@import("dep.zig")`（同一 module）后，
  优化后 IR 里 `dep.leaf` 被内联，函数和调用都消失；
* 两个版本在优化前 `dep.leaf` 都是 `internal fastcc`，都没有 `noinline`；
* 因此差异来自 module 边界/内联时机，不是 `zcall` 的调用形状。

### 5.4 branch hint 探针

形状：

```zig
fn plain(x: u32) u32 {
    if (x == 0) {
        @branchHint(.unlikely);
        return 1;
    }
    return 2;
}

zfn hinted(x: u32) u32 {
    _ = @yield();
    if (x == 0) {
        @branchHint(.unlikely);
        return 1;
    }
    return 2;
}
```

复现同上，检查 `--verbose-llvm-ir`。观察点：

* `plain` 的条件分支带 `!prof !{!"branch_weights", i32 1, i32 2000}`；
* `hinted` 中对应的 `br i1` 没有 `!prof`；
* 说明 hint 在 z lowering 阶段丢失，而不是被后续优化移除。

---

## 6. 未验证面与后续建议

编译器恢复后已补跑：`check-dispatch-shape.py`（四个 actor 均 `switch=1`、
`indirectbr=0`、`blockaddress=0`）、循环多入口、switch 比较链、branch hint、跨 module
的 `zcall` 探针。仍未完成：

* 全量 `./work/run-tests.sh` / Release* 矩阵；
* 真实语料上的 `print<loops>` 统计：有多少 zfn 循环是“多轮才 yield”，损失多大；
* branch hint 补全后的代码布局/性能对照；
* 用户 `switch` 改为 master `switch_br` 后的 IR 大小、Debug 行为、LLVM 恢复率对照；
* `noalias`/TBAA 的可行性与收益，需先证明 task/frame/result 的别名契约；
* 跨 module 的 `zcall` 已确认在当前构建里不内联；为什么 LLVM 没有跨 module 内联的
  机制（module 边界/内联时机）尚未定案；exported zfn 的形状也未测。

建议优先级：

1. **先量循环多入口的真实影响**：如果主要负载是“每轮都 yield”的事件循环，收益可能接近零；
   如果是批处理中“每 N 轮 yield 一次”，值得设计 loop-aware lowering。
2. **低风险补 branch hint**：给 `Air.ZCondBr` 加 hint 字段，`emitCondBrArm`/`emitSwitch`
   从原 AIR 带过去；入口 dispatch 可保持 none。
3. **评估用户 switch 的 master `switch_br` 路线**：与入口 dispatch 的
   `appendZSwitchBr` 同构，case 体用 `z_br`；先做 IR/汇编对照，再决定是否替换比较链。
4. **谨慎评估 noalias/TBAA**：先处理 `task.entry` 的不可变契约和 frame 与 task/result
   的不重叠证明，不要直接给所有 hidden param 加 `noalias`。

---

## 7. 诚实边界

* 本文是**审查记录**，不是 spec，也不是“当前实现有 bug”的判决；循环多入口是设计取舍，
  不是正确性缺陷。
* 运行期数字引用的是既有基线文档，不是本轮重新测量；本轮只补了 IR/`opt` 观察。
* 临时探针是临时文件，未进 `tests-probe/`；复现形状已写在 §5，但正式转正应落到
  `tests-probe/` 并带断言。
* Review 基线之后源码已被另一任务推进，符号位置可能移动；引用代码时以符号名为准。
* `switch` 比较链的结论只覆盖本次三个形状；不能外推到所有 case/range/副作用组合。
* 跨 module 的 `zcall` 结论来自一次 `-Mdep` 探针；不同的 build/module 配置是否一致未测，
  不能外推成所有跨 module 形状。
* 模块级 `indirectbr`/`blockaddress` 的计数不能直接当作 z actor 的问题；必须按 actor
  body 过滤。
