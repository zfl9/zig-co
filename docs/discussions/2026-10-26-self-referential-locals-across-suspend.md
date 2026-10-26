# 自引用局部对象跨挂起：alloc 提升、spill 与生命周期

> 问题（用户提出）：`const node: Node = .{ .prev = &node, .next = &node };` 在 Zig 里无法初始化，因为
> `node` 在自身初始化表达式里还不可见。把等价形状写成两阶段初始化后，`node` 在 `@yield` / `z_call`
> 之后继续使用；如果它被 spill 或提升进帧，当前设计能否保持自引用指针有效？
>
> 结论：**能，前提是自引用对象本身是 `z_fn` 的 `alloc`（或任务头 `ctx`、堆对象），而不是按值复制出来的副本。**
> 当前实现不会把自引用对象当作普通值 spill；它把对象所在的 `alloc` 整体放进 `Frame.locals`，并在发射前
> 把 `&node` 重写成帧槽地址。真正进入 `Frame.spills` 的是普通 SSA 值；把对象按值拷贝后再 spill，内部指针
> 不会重定位。
>
> 口径：以下行号是 2026-10-26 本仓 `work/zig-src` 的读数；函数名是重定位锚点，上游同步后行号会漂移。

## 1. 结论表

| 形状 | 实际存储 | 跨挂起是否安全 | 说明 |
|---|---|---|---|
| `z_fn` 内 `var node: Node`，执行 `node.next = &node` | `Frame.locals` 槽（地址被取，不能留栈） | 安全 | `&node` 被改写成帧槽指针；帧不移动 |
| 指向该节点的指针被 spill | `Frame.spills` 里是一个指针值 | 安全 | 指针目标仍在帧内；task 存活期间地址稳定 |
| `const copy = node` / 按值传参 / 返回 / 入数组后跨挂起 | 值拷贝进入 `spills` / `params` 等 | **原对象存活时才安全** | 浅拷贝：内部指针仍指原对象，不指副本 |
| `ZTaskContext` 里的节点，经 `init` 自链接 | `Task` 头部的 `ctx` 字段 | 安全 | `init` 在分配后、首次 actor 调用前拿到 `&task.ctx` |
| 普通 `fn` 的栈局部，取地址后传给任务 | 原生栈 | **任务晚于 `fn` 返回则不安全** | 不在 z_fn 帧提升范围内；`fn` 返回后指针悬空 |

## 2. 为什么 `const node = .{ .prev = &node }` 本身不可写

这是 Zig 局部声明的语义限制：局部名字在自身初始化表达式的右侧还不可见，而且 `const` 局部不能在之后
逐字段填写。可表达的等价构造是两阶段初始化：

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

对于任务头 `ctx`，唯一正确的构造点是 `ZTaskContext.init`：它在分配之后、首次 actor 调用之前收到
`&task.ctx`，此时地址已经是最终地址。`emitSpawnCtx` 在 spawn 前导里调用它（`z_lower.zig:5259-5295`）。

## 3. 代码路径：对象本身不会进 spill 组

### 3.1 `alloc` 不是普通寄存器值，不参与 spill 选槽

`spillAnalyze` 只给 `registerValue(tag)` 为真的定义建槽：

- `z_lower.zig:6443-6465` `spillAnalyze`
- `z_lower.zig:5963-5965` `registerValue`
- `z_lower.zig:5826-5831` `non_register_tags` 包含 `.alloc`

因此局部变量 `var node: Node` 对应的 `alloc` 不会成为 `spill.defs`，也不会进入 `Frame.spills`。
它只有两种去向：留在原生栈，或进入 `Frame.locals`：

- `FrameLayout.appendLocal`：`z_lower.zig:1116`
- `FrameLayout.appendSpill`：`z_lower.zig:1133`
- 只有 `run.spill.defs` 才会分配 spill 槽：`z_lower.zig:9816-9819`

### 3.2 取地址本身就是进帧条件，而且与段无关

`allocStaysOnStack` 会扫描该 `alloc` 的所有使用。只有普通 load、写到自身、debug 记录算“plain access”：

- `z_lower.zig:6538-6640` `allocStaysOnStack`
- `z_lower.zig:6823-6842` `allocUseIsPlainAccess`

`&node`、`node.next = &node` 里的字段指针派生、把 `&node` 传给普通函数或 `z_call`、`@intFromPtr(&node)`、
`@ptrCast(&node)` 等都会返回 `false`，记录 `use_shape`，从而拒绝栈驻留。也就是说：

```zig
var node: Node = undefined;
node.prev = &node;
node.next = &node;
```

不会变成“先放栈上、跨挂起时再拷贝值”；`node` 从一开始就被分类为帧内对象。保守方向是明确的：
多提升只浪费帧字节，漏提升才会留下静默悬空指针。

### 3.3 所有旧 `alloc` 使用都会被改写成帧槽指针

`rewriteStorage` 在发射 body 之前，把每个帧驻留 `alloc` 的使用替换成 `frame` 的 `struct_field_ptr`：

- `z_lower.zig:10002-10030` `rewriteStorage`
- `z_lower.zig:10048-10079` `redirectUses`
- 帧驻留的 `.alloc` 本身不再发射：`z_lower.zig:8058-8060`

因此 `node.next = &node` 中写入的 `&node` 实际是帧槽地址；后续 `@yield` / `z_call` 之后读 `node.next`，
读到的仍是同一个帧槽地址，不会指向已经消失的栈槽。

`redirectUses` 同时改写普通指令里的操作数与 station 参数表，并用 `dataHoldsRef` 兜底检查操作数遍历
没有枚举到的引用；发现漏参考时会拒绝该形状，而不是继续发射一个旧地址。

### 3.4 帧地址不会在驱动之间变化

- `@spawn` 的帧是 `Task` 分配尾部的一段内存，只分配一次：`emitSpawnFrame`，`z_lower.zig:5313-5368`
- `@resume` 从 task 头和 `alloc_align` 重新算出同一个帧指针，不复制帧：`emitDriveCalleeOperands`，
  `z_lower.zig:3975-4060`
- `z_call` 子帧是父帧的 `child` union 字段，直接 bitcast 使用，不复制：`emitStation`，
  `z_lower.zig:7730-7781`

所以“帧不移动”是自引用指针能跨挂起成立的关键。当前实现没有 Rust generator 那种状态机被 move 的问题，
也没有在 resume 时重建帧。

## 4. spill 的语义是值拷贝，不是地址重定位

`emitSpills` 对每个 spill 定义做的是：

1. 取帧槽指针；
2. 在定义处 `store` 值；
3. 在后续段的每个使用者处插入 `load`。

见 `z_lower.zig:10118-10152`。它复制的是值，不会遍历值内部的指针并改写它们。因此：

- **指针指向 `node`**：spill 的是指针值，目标仍是帧槽，安全（task 存活期间）。
- **`node` 本身被按值复制**：spill 的是整个结构体，内部 `next` / `prev` 仍指向原 `node`。副本不是
  自引用副本；原对象死亡后副本里的指针悬空。
- **`@spawn` / `z_call` 参数**：参数按值写入接收方帧槽（`emitSpawnFrame` 的 param store，
  `z_lower.zig:5358-5366`；`emitStation` 的 child param store，`z_lower.zig:7760-7769`）。接收方拿到的是
  副本，内部指针指向调用方的对象。调用方对象先死，接收方副本里的指针就悬空。
- **`@yield` 的 resume 参数**：同样通过 task 载荷按值传递；如果参数里带指向 driver 栈的指针，只有
  调用期间有效。

需要“副本自己指向自己”时，必须在副本的最终地址上重新构造，例如在接收方 `z_fn` 内做两阶段初始化，
或者把任务头 `ctx` 交给 `init`；不能指望 spill 或参数拷贝替你重定位。

## 5. 生命周期边界

### 5.1 地址逃逸出 task

帧内提升变量的地址如果逃逸到全局、返回给调用者、传给另一个任务，并在 task 结束后继续使用，就是
use-after-free。`@spawn` 返回的是堆任务指针；任务释放后帧内存随之消失。编译器不为这种逃逸做门禁，
这是用户责任，与普通 Zig 的栈地址逃逸同类。

### 5.2 普通 `fn` 的栈局部不在提升范围

帧提升只处理 `z_fn` 的 `alloc`。普通 `fn` 里 `var x` 的地址是原生栈地址；把它传给 `@spawn` 参数或
存进任务，如果任务在 `fn` 返回后仍继续运行，这个指针就悬空。普通 `fn` 可以 `@spawn`，但这不意味着它的
栈局部会跟着任务走。

### 5.3 `z_call` 子帧指针的存活期

子帧内存在父帧的 `child` union 槽里。子调用返回后，这个槽还在父帧内，但下一次 `z_call` 可能复用同一
槽。把 `&child_local` 返回给父级、或在子调用结束后继续使用，不是受支持的生命周期；它可能暂时“能读”，
但会被后续子调用覆盖。

### 5.4 未来若引入帧复制/搬移

当前安全性依赖“帧地址固定”。如果以后加入帧复制、压缩、swap 或把帧作为值移动的优化，自引用指针就
必须做重定位修正，或者禁止这类对象跨挂起。当前代码没有这个问题：`@spawn` 只分配一次，`@resume` 和
`z_call` 都复用原地址。

### 5.5 提升分析不是形式化证明

提升结论来自 AIR 操作数遍历。遍历 abstain 时保守进帧；`dataHoldsRef` 还会检查操作数遍历没有枚举到的
引用，命中就拒绝。新增 AIR tag 必须同步登记到操作数遍历，否则这个保守兜底是维护者要守的不变量，
而不是语言层面的形式化保证。

## 6. 现有钉子与复跑

正例：

- `tests/selfref-ptr-cross-suspend.zig`：局部节点 `n.next = &n`，跨 `@yield` 后写 `n.val = 9`，通过
  `n.next.?.val` 读回 9。
- `tests/selfref-pair-cross-suspend.zig`：两个局部结构体互相指向，跨挂起后双向链仍正确。
- `tests/selfref-array-slice-cross.zig`：数组元素互相指向，slice 基址与元素指针跨挂起保持一致。
- `tests/frame-addr-taken-cross-suspend.zig`：裸指针、全局 holder、普通调用实参、整数洗白四种发布地址
  的形状都进帧。
- `tests/spawn-ctx-init-selfref.zig`：`ZTaskContext.init` 构造头内自引用节点，挂起前后及任务外部读回
  都保持 `prev == self && next == self`。

复跑：

```sh
./work/run-tests.sh selfref
./work/run-tests.sh frame-addr-taken
./work/run-tests.sh spawn-ctx-init-selfref
```

未单独钉住：`z_call` 被调者局部自引用跨挂起。现有 `tests/addr-local.zig` 钉的是调用方局部地址经
`z_call` 参数进入子帧，子帧地址本身按同一套 `Frame.locals` 规则处理；如果要更强的见证，可增加一个
子帧内 `var node; node.next = &node; @yield(); return node.next.?.val` 的用例。

## 7. 复核锚点

上游同步后若结论有疑，按函数名重定位，不依赖本文行号：

```sh
grep -n 'fn allocStaysOnStack' work/zig-src/src/z_lower.zig
grep -n 'fn allocUseIsPlainAccess' work/zig-src/src/z_lower.zig
grep -n 'fn rewriteStorage' work/zig-src/src/z_lower.zig
grep -n 'fn emitSpills' work/zig-src/src/z_lower.zig
grep -n 'fn emitSpawnFrame' work/zig-src/src/z_lower.zig
grep -n 'fn emitDriveCalleeOperands' work/zig-src/src/z_lower.zig
grep -n 'fn emitStation' work/zig-src/src/z_lower.zig
```

若 `non_register_tags` 不再包含 `.alloc`，或 `spillAnalyze` 开始给 `alloc` 建 spill 槽，本文的
“对象本身不进入 spills”结论需要重判。

## 8. 一句话总结

**局部自引用对象可以安全跨 `@yield` / `z_call`，因为当前实现把它的 `alloc` 提升进 `Frame.locals` 并重写了
`&node`，不是把它当值 spill。**

**如果把对象按值复制后 spill / 传参，内部指针仍是浅拷贝，不会自动重定位；这时是否安全只取决于原对象
是否还活着。**
