# `locals` 的五个组成部分与放置选择

> 记录日期 2026-11-04；对照 2026-11-04 的 `src/z_lowering.zig`。
> 本文是阅读记录，只作参考、**不作判据**；行为以 `docs/z-spec.md` 和实际编译器为准。
> 相关钉例：`tests/zcall-result-placement.zig`、`tests/value-container-placement.zig`、
> `tests/resume-value-placement.zig`、`tests/switch-continue-case-suspend.zig`、
> `tests/frame-addr-taken-cross-suspend.zig`。

## 1. `locals` 是存储组，不是源码变量集合

任务帧的组序是：

```text
pc → params → locals → spills → child
```

`locals` 是“需要跨挂起保持身份的局部存储”这一**存储角色**，不是“源码里声明的 local 变量”。
它既包括用户 `var`，也包括编译器生成的临时值：

```text
locals = alloc + call-result + value-container + resume-value + loop-switch
```

这个等式是**计数类别**的和。`locals-placement.total` 统计的是五类值的总数，其中只有
`frame` 那部分真正进入 `FrameLayout.locals`；`stack` 在 entry-zone，`direct` 根本没有独立存储。

## 2. 三种放置

统一判据是：**取能覆盖这个值 live range 的最小存储**。

| 放置 | 含义 | 能跨挂起 |
|---|---|---|
| `direct` | 生产者直接写进消费者自己的最终位置，不额外分配槽 | 不适用：不额外分配槽 |
| `stack` | 当前 run 的 entry-zone alloca，通常是原生栈上的临时存储 | 否 |
| `frame` | 任务帧里的槽，跟任务一起存活 | 是 |

这里一个 **run** 是一次 drive，也就是两个挂起点之间的一段执行。`@yield` 与 `zcall` 都可能开启
新的段；`@spawn` 立即返回，不算挂起点。

## 3. 总表

| 组成 | 代表什么 | 可用放置 |
|---|---|---|
| `alloc` | AIR `.alloc`，典型是函数内 `var`，也有编译器生成的局部 | `stack` / `frame` |
| `call-result` | `zcall` 的返回值 | `direct` / `stack` / `frame` |
| `value-container` | `block` / `loop` / `dbg_inline_block` 的结果容器 | `stack` / `frame` |
| `resume-value` | `@yield()` 的返回值 | `direct` / `frame` |
| `loop-switch` | `loop_switch_br` 的 switch 操作数 | 只有 `stack`（记录当时是 `frame`，现行见 §8 的 2026-11-05 补注） |

没有 direct 的类别不是“漏了优化”，而是它们的值没有“单一消费者最终位置”这种形状：`alloc`
需要可寻址存储；容器由 `br` 写入后再被读；loop-switch 操作数要跨 re-dispatch 保留。

## 4. `alloc`：用户 `var` 和编译器局部

`.alloc` 是带地址的存储。典型来源是源码里的 `var`，也有 lowering 生成的局部。它只可能是
`stack` 或 `frame`。

### 留在 stack

```zig
zfn f() u32 {
    var x: u32 = 1;
    return x;
}
```

`x` 的写和读都在同一个 run 里，下一次挂起之前就结束了，所以不需要进帧。

### 进 frame

```zig
zfn g() u32 {
    var x: u32 = 1;
    _ = @yield();
    return x;
}
```

`x` 跨过了 `@yield()`。原生栈上的临时存储不能保证下一次 resume 还在，因此只能进帧。

取地址也会让它进帧：

```zig
zfn h() u32 {
    var v: u32 = 5;
    const p = &v;
    _ = @yield();
    return p.* + 1;
}
```

地址逃出了当前 run，触发 `address_outlives_run`。`tests/frame-addr-taken-cross-suspend.zig`
覆盖了裸指针、全局 holder、普通调用参数和整数洗白四种发布地址的形状。

## 5. `call-result`：`zcall` 的返回值

结果有三种放置。direct 的条件很窄：

- 结果**只有一个读者**；
- 这个读者是 `ret`、`br`（写入某个 value container）或 `store`；
- 类型和目标位置兼容，且 store 不是 volatile。

这时子任务直接把结果写到最终目的地，不经过中间槽。源码里常见的 `const r = zcall foo();`
也可能 direct，但前提是 lowering 后它的唯一消费者确实是一个 `store`，不能只凭源码形状判断。

### direct

```zig
zfn direct_return(v: u32) u32 {
    return zcall multi_yield(v); // ret：直接写调用者的结果位置
}
```

### stack

没有 direct，但结果的所有读都还在产生它的那个 run 里：

```zig
zfn two_reads(v: u32) u32 {
    const r = zcall multi_yield(v);
    return r + r; // 两次读都在同一个 run
}
```

这时结果放进当前 run 的 entry-zone alloca，不必进帧。

### frame

结果的读跨过了下一次挂起：

```zig
zfn crossing(v: u32) u32 {
    const r = zcall multi_yield(v);
    const t = zcall multi_yield(1);
    return r + t; // r 跨过了第二次 zcall，进 frame
}
```

这里 `t` 的读还在自己的 run 里，可以是 stack；`r` 必须是 frame。
`tests/zcall-result-placement.zig` 把三种放置都放进了同一个程序。

### `if (zcall foo())` 不是 direct

```zig
if (zcall foo()) { ... }
```

消费者是 `cond_br` 的条件，不在 `ret` / `br` / `store` 这三种投递形状里，所以不会 direct。
如果结果只在这里用、且没有跨挂起，它通常是 stack；跨挂起才进 frame。

## 6. `value-container`：block/loop 的结果容器

它不是“zcall 的结果”，而是 **block/loop 这个结构自身的结果**。`break :blk value` 把值写进容器，
后面的读者再从容器读。

```zig
const res = b: {
    ...
    break :b zcall foo();
};
```

这里 `b:` 这个 block 有一个结果值，需要容器。注意这是两层：

- `zcall foo()` 自己的结果是一个 `call-result`；
- block 的结果是另一个 `value-container`。

`zcall` 的结果可能 direct 写进 block 的容器；容器本身再根据“读者是否跨挂起”决定 stack 还是
frame。`value-container` 没有 direct，只有 stack / frame。

### 留在 stack

```zig
const sum = (blk: {
    if (v > 2) break :blk v * 3;
    break :blk v * 4;
}) + 1;
```

容器的写和读都在同一个 run 里，放 entry-zone alloca。

### 进 frame

```zig
return (blk: {
    if (v > 2) break :blk v * 3;
    break :blk v * 4;
}) + (zcall suspend_once(0));
```

容器先产出值，然后 `zcall` 挂起；等它返回后再读容器，容器的读者跨了挂起，只能进 frame。
`tests/value-container-placement.zig` 的 `in_run` / `crossing` 就是这两个形状。

Sema 可能把只有一个 `break` 的 block 折掉，所以测试里常用两个 `break` 臂来强制容器真的出现。

## 7. `resume-value`：`@yield()` 的返回值

`@yield()` 的返回值由 driver 在 resume 前写进 task payload。它有两种放置：

### direct

所有读都发生在“这次 resume 之后的那个 run”里：

```zig
zfn yield_same_run() u32 {
    const got = @yield();
    return got + 1;
}
```

直接读 task payload，不额外分配槽。

### frame

读到这个值之前又发生了一次挂起：

```zig
zfn yield_crossing() u32 {
    const first = @yield();
    _ = @yield(); // 下一次 resume 会覆盖 payload
    return first + 1; // first 必须已经保存进 frame
}
```

所以准确说法是：**`@yield()` 的读者跨过了“下一次”挂起**才进 frame，不是跨过 `@yield()` 本身。
它没有 stack 放置。`tests/resume-value-placement.zig` 的 `yield_same_run` / `yield_crossing`
是钉例；同一文件还覆盖了循环里“本次迭代的第二次挂起”使值进帧的形状。

## 8. `loop-switch`：loop switch 的 switch 操作数

它不是所有 `switch`，而是 lowering 里的 `loop_switch_br`：通常出现在带 `continue :sw` 的 switch
中，switch 自己构成一个可重新进入的 dispatch 循环。

它的操作数是 **switch 正在判断的那个值**，不是“从跨挂起结果来的值”。任何值都可以是操作数；
如果这个操作数本身来自 `zcall` 或 `@yield()`，那只是它另外还有自己的放置类别。

```zig
sw: switch (@as(State, .start)) {
    .start => continue :sw .spin,
    .spin => {
        _ = @yield();
        continue :sw .done;
    },
    .done => {},
}
```

- 在 `.start` 分支的 `continue :sw .spin` 里，`switch_dispatch` 把 `.spin` 写进槽，然后跳回
  head；head 读这个槽，按 `.spin` 进入 `.spin` 分支。
- `.spin` 分支里的 `@yield()` 挂起。resume 的 entry dispatch 直接跳到 yield 后面的
  continuation，**不会回到 loop-switch 的 head**；恢复后执行 `continue :sw .done`，先把
  `.done` 写进同一个槽，再跳 head，head 读到的是 `.done`。
- 所以 `.spin` 在挂起之后没有再被读；它不需要为了这次 resume 保存。把这里说成“resume 后
  重新 dispatch 回 `.spin`”是错的。

loop-switch 槽服务的是 **`continue :sw` 的 back-edge dispatch**：head 每次读当前操作数，
`switch_dispatch` 每次写下一个操作数。它不是因为“操作数跨挂起”才存在。

> **2026-11-05 补注**：下面的“当前实现”是记录时的状态。现行 `SlotLayout.init` 把每个非零宽
> loop-switch 操作数放进 entry-zone stack alloca，不占 frame：head 的初始 store、每个
> `switch_dispatch` 的 store 与随后的 head load 都在同一个 drive 内，alloca 在每次 drive 的 entry
> dispatch 之前重发。`loop-switch-placement` 的 `frame` 由 `total - stack` 推导，今天恒 0；
> 只有零宽操作数没有槽。

记录当时（2026-11-04）的 `SlotLayout.init` 对每个非零宽 loop-switch 操作数统一 `appendLocalSlot`，
所以这个槽在 frame 里；那时这是实现选择的统一放置，不是这个例子中 `.spin` 跨挂起的必要性。
因此当时的 `loop-switch-placement frame` 只表示放置是 frame，不表示操作数跨挂起。

零宽操作数（比如 `switch (@as(void, {}))`）没有东西可保存，不给槽，也不计入
`loop-switch-placement`；它走零值路径，具体可接受的形状由现有 walk 决定。

`tests/switch-continue-case-suspend.zig` 是“挂起发生在 case body 里”的钉例；
`tests/loop-switch.zig` 是 while 里的 switch 形状。

## 9. 等式与 `FrameLayout`

计数等式：

```text
locals-placement.total
  = alloc
  + call-result
  + value-container
  + resume-value
  + loop-switch
```

帧布局等式：

```text
FrameLayout = pc + params + locals + spills + child
```

两者不是同一件事：

- `locals-placement.total` 覆盖五类值的全部放置（含 direct / stack / frame）；
- `FrameLayout.locals` 只包含其中落到 `frame` 的槽；
- `spills` 是独立的组，不属于 `locals`。

所以看到 `locals-placement` 的 `frame` 数，应该把它和 `frame-bytes: locals=` 对读，而不是把
`locals-placement.total` 当成 `FrameLayout.locals` 的大小。

## 10. 源码锚点

- `PlanTables.collectSites` / `PlanTables.collectStorage`：收集 call result、value container、
  alloc、yield resume value、loop-switch operand。
- `SlotLayout.init`：实际决定 `stack` / `frame`，并给 loop-switch 操作数先开 frame 槽。
- `CallResultTarget` / `directDeliveryOk`：direct 只接受 `ret`、`br`、`store` 三种目标。
- `localStaysOnStack`：alloc 的按需提升判据（六条 `LocalPromotionReason`）。
- `valueContainerStaysOnStack` / `zInstReadsStayInRun`：容器与 call result、resume value 的
  “读者是否留在同一个 run”判据。
- `reportPlacementCounts`：五类计数与 `locals-placement` 汇总的打印处。

## 11. 边界：零宽值

零宽值没有可写的位，通常不建容器、不建调用结果槽，也不建 spill 槽；读者直接取该类型的唯一值。
loop-switch 的零宽操作数没有东西可保存，不给槽；具体可接受形状由现有 walk 决定。
`alloc` 是例外：零宽 local 仍保留帧槽，因为地址本身是可观察的，`@intFromPtr(&x)` 必须跨挂起保持稳定。
