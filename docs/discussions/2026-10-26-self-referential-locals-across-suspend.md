# 自引用局部对象跨挂起：帧驻留、spill 与生命周期

> **问题**：`const node: Node = .{ .prev = &node, .next = &node };` 在 Zig 里无法初始化，因为
> `node` 在自身初始化表达式里还不可见。把等价形状写成两阶段初始化后，`node` 在 `@yield` /
> `zcall` 之后继续使用；如果它被提升进帧、或它的副本被 spill，自引用指针是否仍然有效？
>
> **结论**：**能，前提是自引用对象本身有稳定地址（`zfn` 的帧驻留局部、任务头 `ctx`、或堆对象），
> 而不是按值复制出来的副本。** 对帧驻留局部，编译器在发射前把 `&node` 的使用处改写成帧槽地址；
> 对 spill 的值，它只做 store / load，不会遍历值内部的指针并改写它们。真正进入帧 `locals` 组里
> `register_value` 来源槽的是普通寄存器值；对象按值复制后，内部指针仍指原对象。

## 1. 判据表

| 形状 | 实际存储 | 跨挂起是否安全 | 说明 |
|---|---|---|---|
| `zfn` 内 `var node: Node`，执行 `node.next = &node`，跨挂起使用 | `Frame.locals` 槽 | 安全 | `&node` 被改写成帧槽地址；帧地址在 task 生命周期内不变 |
| 指向上述帧内节点的指针被 spill | 帧 `locals` 组里 `register_value` 来源槽的指针值 | 安全 | 指针目标仍在帧内；task 存活期间地址稳定 |
| `const copy = node` / 按值传参 / 返回 / 入数组后跨挂起 | 值拷贝（局部槽 / spill 槽 / 参数槽 / 结果位置） | **原对象存活时才安全** | 浅拷贝：内部指针仍指原对象，不指副本 |
| `ZContext` 里的节点，经 `init` 自链接 | `Task` 头部的 `ctx` 字段 | 安全 | `init` 在分配后、首次驱动前拿到 `&task.ctx` |
| `zcall` 子帧内的局部自引用，子调用尚未返回期间 | 父帧 `child` 槽里的子帧 | 安全 | 子帧同样按 `Frame.locals` 规则驻留；子调用返回后槽可复用，指针不再受支持 |
| 普通 `fn` 的栈局部，取地址后传给任务 | 原生栈 | **任务晚于 `fn` 返回则不安全** | 不在 `zfn` 帧提升范围内；`fn` 返回后指针悬空 |

## 2. Zig 语法：自引用局部只能两阶段构造

这是 Zig 局部声明的语义限制：局部名字在自身初始化表达式的右侧还不可见，而且 `const` 局部不能在
之后逐字段填写。可表达的等价构造是两阶段初始化：

```zig
var node: Node = undefined;
node.prev = &node;
node.next = &node;
node.val = 5;
```

也可以把链接动作放进普通方法：

```zig
const Node = struct {
    prev: *Node,
    next: *Node,

    fn init(self: *@This()) void {
        self.prev = self;
        self.next = self;
    }
};

var node: Node = undefined;
node.init();
```

对于任务头 `ctx` 里的自引用，唯一正确的构造点是 `ZContext.init`：`@spawn` 在分配 task
之后、首次驱动之前调用它（`emitSpawnCtx`），首参就是 `&task.ctx`。此时地址已经是最终地址，
`ctx` 在 task 生命周期内不移动，所以 `init` 里可以把 `prev` / `next` 直接指向该字段自身。

## 3. 对象本身不会进入 spill 组

局部进帧属于帧内提升（promotion，`locals` 组里 `alloc` 来源的槽），不是 spill（`locals` 组里
`register_value` 来源的槽）：前者保持对象的存储与地址，后者只停放不可寻址的值。“对象本身不会
进入 spill 组”说的是这个分工。

### 3.1 局部是否进帧由使用形状决定

`ValueRequests.classifyAllocs` 返回一个 `zfn` 局部存放位置的判定（`.stack` = 留在原生栈，
`.frame(reason)` = 进帧并携带理由）。判定是 `PointerFlow.Flow` 的地址派生闭包：从 `alloc` 出发
沿可追踪派生传播地址，每个派生的存储访问都过 `SuspensionGraph.liveAcrossSuspend`，读不懂的
派生、追不到的持有者与任何存储发布一律收敛为 `address_escape`。两条理由就是这两个问题：
`crosses_suspend` 与 `address_escape`。

因此，跨挂起的自引用局部对象一定在 `Frame.locals`，不会先放栈上、跨挂起时再拷贝值。保守方向是
明确的：多提升只浪费帧字节，漏提升才会留下静默悬空指针。完整判据见 `z-spec.md` §3.1 与
`docs/discussions/2026-11-07-alloc-storage-escape-analysis.md`；这里只保留与自引用有关的结论。

### 3.2 `.alloc` 不是寄存器值，不参与 spill 选槽

`SpillAnalysis.analyze` 只把 `isRegisterValue(tag)` 为真的定义纳入 spill 候选；
`TagSets.non_register` 把 `.alloc`、`.inferred_alloc`、`.ret_ptr` 等列为不可 spill 的定义。因此局部
`var node: Node` 对应的存储指令不会成为 `spill.defs`，也不会拿到 `register_value` 来源的帧槽。它
只有两种去向：留在原生栈，或进入帧的 `locals` 组。

局部组的槽只有一个入口：`appendLocalSlot` 建槽，`FrameSlotSource` 记录它为谁而建
（`alloc` / `call_result` / `resume_value` / `block_param` / `register_value` / `ret_slot`）；
`register_value` 那一档只给 `plan.spill_record.defs`。

### 3.3 发射前把 `&node` 重写成帧槽地址

`rewriteStorage` 在发射 body 之前，把每个帧驻留 `alloc` 的使用替换成 `frame` 的字段指针
（`redirectUses`）。它改写普通指令和 `z_call` inner `.call` 实参表的操作数，并用 `findRefPayloadOffset` fallback 检查操作数
遍历没有枚举到的 ref；发现漏掉的 ref 时会拒绝该形状，而不是继续发射一个旧地址。帧驻留的 `.alloc`
本身不再发射；只有留在栈上的 `alloc` 由发射器在原位放下。

因此 `node.next = &node` 中写入的 `&node` 实际是帧槽地址；后续 `@yield` / `zcall` 之后读
`node.next`，读到的仍是同一个帧槽地址，不会指向已经消失的栈槽。

### 3.4 帧地址在 task 生命周期内不变

`@spawn` 的帧是 `Task` 分配尾部的一段内存，只分配一次（`emitSpawnFrame`）。`@resume` 从 task
头的尺寸和 `alloc_align` 重新算出同一个帧指针，不复制帧（`emitDriveCalleeOperands`）。`zcall` 子帧
是父帧的 `child` 槽，直接 `bitcast` 使用，不复制（`emitChildCall`）。所以“帧不移动”是自引用指针
能跨挂起成立的关键；当前实现没有 Rust 协程状态机被整体搬移后需要修正自引用的问题，也没有在
resume 时重建帧。

这条结论的边界是帧地址固定。若以后引入帧复制、压缩、交换或把帧作为值移动的优化，自引用指针
必须做重定位修正，或禁止这类对象跨挂起。

## 4. spill 是值拷贝，不是地址重定位

这里的 spill 指跨挂起的值停放，不是寄存器分配溢出。对有运行时位的 spill 定义，`emitSpills`
做三件事：取帧槽指针、在定义处 `store` 值、在后续 segment（以及被循环带回到挂起点之后的同一 segment 使用者）
处插入 `load`。它复制的是值，不会遍历值内部的指针并改写它们。因此：

- **指针指向 `node`**：spill 的是指针值，目标仍是帧槽，安全（task 存活期间）。
- **`node` 本身被按值复制**：spill 的是整个结构体，内部 `next` / `prev` 仍指向原 `node`；
  副本不是自引用副本。原对象死亡后，副本里的指针悬空。
- **`@spawn` / `zcall` 参数**：参数按值写入接收方帧槽（`emitSpawnFrame` 的参数槽写入；
  `emitChildCall` 的子帧参数槽写入）。指针实参只复制指针本身；结构体实参连内部指针一起复制，
  所以接收方副本里的指针指向调用方的对象。调用方对象先死，副本里的指针就悬空。
- **`@yield` 的 resume 参数**：同样通过 `task.state.resuming` 载荷按值传递；如果参数里带指向
  驱动者栈的指针，只有调用期间有效。
- **返回一个自引用结构体**：值写到调用方提供的结果位置；如果内部指针指向已结束的帧，返回值里的
  指针同样悬空。

需要“副本自己指向自己”时，必须在副本的最终地址上重新构造，例如在接收方 `zfn` 内做两阶段
初始化，或者把任务头 `ctx` 交给 `init`；不能指望 spill 或参数拷贝替你重定位。

## 5. 生命周期边界

### 5.1 地址逃逸出 task

帧内提升变量的地址如果逃逸到全局、返回给调用者、传给另一个任务，并在 task 结束后继续使用，就是
释放后使用（use-after-free）。`@spawn` 返回的是堆任务指针；任务释放后帧内存随之消失。编译器
不为这种逃逸设 gate，这是用户责任，与普通 Zig 的栈地址逃逸同类。

### 5.2 普通 `fn` 的栈局部

帧提升只处理 `zfn` 的局部存储。普通 `fn` 里 `var x` 的地址是原生栈地址；把它传给 `@spawn`
参数或存进任务，如果任务在 `fn` 返回后仍继续运行，这个指针就悬空。普通 `fn` 可以 `@spawn`，
但这不意味着它的栈局部会跟着任务走。

### 5.3 `zcall` 子帧

子帧内存在父帧的 `child` 槽里。子调用尚未返回期间，子帧内的局部自引用与根帧同一套
`Frame.locals` 规则；子调用返回后，槽还在父帧内，但下一次 `zcall` 可能复用同一槽。把
`&child_local` 返回给父级、或在子调用结束后继续使用，不是受支持的生命周期；它可能暂时能读，
但会被后续子调用覆盖。

### 5.4 提升分析的保守性

提升结论来自 AIR 操作数遍历，不是语言层面的形式化证明。遍历无法判定时保守进帧；
`scanMissedRefs` 给含未枚举引用的指令打标，`findRefPayloadOffset` 在提升判定里 fallback，命中就拒绝。新增
AIR tag 必须同步登记到操作数遍历，否则这个保守 fallback 是维护者要守的不变量。

## 6. 见证用例

| 用例 | 覆盖的形状 |
|---|---|
| `tests/self-reference-ptr-cross-suspend.zig` | 局部节点 `n.next = &n`，跨 `@yield` 后写 `n.val = 9`，通过 `n.next.?.val` 读回 9 |
| `tests/self-reference-pair-cross-suspend.zig` | 两个局部结构体互相指向，跨挂起后双向链仍正确 |
| `tests/self-reference-array-slice-cross.zig` | 数组元素互相指向，slice 基址与元素指针跨挂起保持一致 |
| `tests/frame-address-taken-cross-suspend.zig` | 裸指针、全局变量、普通调用实参、整数洗白四种发布地址的形状都进帧 |
| `tests/spawn-ctx-init-self-reference.zig` | `ZContext.init` 构造头内自引用节点，挂起前后及任务外部读回都保持 `prev == self && next == self` |
| `tests/address-local.zig` | 调用方局部地址经 `zcall` 参数进入子帧，写入跨挂起可见 |

## 7. 源码锚点

按函数名检索 `src/z_lowering/`，不依赖行号：

| 函数 | 作用 |
|---|---|
| `ValueRequests.classifyAllocs` / `PointerFlow.Flow.classify` | 给出局部被提升进帧的理由（`null` = 留在原生栈）；`classify` 区分存储访问、派生与 escape（地址发布判据已取代旧的 `localUseIsPlainAccess`） |
| `SpillAnalysis.analyze` | 推导跨挂起的 spill 集合 |
| `isRegisterValue` / `TagSets.non_register` | 哪些定义可进入 spill 集合 |
| `rewriteStorage` / `redirectUses` | 把帧驻留 `alloc` 的用途改写到帧槽 |
| `emitSpills` | 值停放：定义处 store、使用者处 load |
| `emitSpawnCtx` | spawn 前导里构造 `ctx`（有 `init` 时调用它） |
| `emitSpawnFrame` | 把帧放在 task 分配尾部（只此一次） |
| `emitDriveCalleeOperands` | `@resume` 重新算出同一帧指针 |
| `emitChildCall` | `zcall` 子帧复用父帧 `child` 槽 |
| `scanMissedRefs` / `findRefPayloadOffset` | 未枚举引用的 fallback 检查 |
