# placement 家族：五类局部值放置与寄存器值 spill

> **判据已更新（2026-11-09）**：`loop-carried`／`useIsLoopCarried` 与段号比较已退役；
> 跨挂起问题由 `SuspensionGraph.classifySuspendCrossing` 回答。设计记录见
> `docs/discussions/2026-11-09-cfg-reachability-placement.md` §4，扩展步骤见
> `docs/maintenance.md` §1。本文其余关于 placement 家族、计数与零宽边界的描述仍是现行口径。
>
> 记录日期 2026-11-04；对照当前 `src/z_lowering/`。
> 本文是阅读记录，只作参考、**不作判据**；行为以 `docs/z-spec.md` 和实际编译器为准。
> 按需进帧的判据（跨挂起与 `alloc` 地址闭包）见
> `docs/discussions/2026-11-09-cfg-reachability-placement.md` §4–§6；本文只描述放置家族与计数。
> 相关钉例：`tests/zcall-result-placement.zig`、`tests/value-container-placement.zig`、
> `tests/resume-value-placement.zig`、`tests/loop-switch-stack-placement.zig`、
> `tests/loop-carried-value-read.zig`、`tests/frame-addr-taken-cross-suspend.zig`。

## 1. 家族全图

`placement` 回答的是“一个值在生产者与消费者之间放在哪”，判据是**取能覆盖这个值 live range
的最小存储**。lowering 用六个日志事件报告 placement，外加一条比率行：

- 五类值由 `locals-placement` 聚合：`alloc`、`call-result`、`value-container`、`resume-value`、
  `loop-switch`。
- `register-value-placement` 是家族成员，形状与 `resume-value-placement` 一致（`direct` / `frame`，
  没有 `stack`）：一个寄存器值要么被读者直接读产生它的那条指令（`direct`，不额外分配存储），要么
  跨挂起时停车在帧槽（`frame`）。后者的槽**就在** `FrameLayout` 的 `locals` 组里，与提升进来的
  `alloc` 同组同秩（`FrameSlotSource.register_value`）；帧里没有独立的 `spills` 组。
- `FrameLayout` 的 `locals` 组装所有落到 `frame` 的槽 —— 五类的 `frame` 加上
  `register-value-placement.frame`。`loop-switch` 的 `stack` 在 entry zone，不在该组。因此
  `locals-placement.frame` **就是**帧组大小，没有第二个字段去说同一件事。

| 事件 | `total` 覆盖 | 计数取值 | 实际存储 |
|---|---|---|---|
| `alloc-placement` | 所有 `.alloc` 局部（用户 `var` 与编译器局部） | `stack` / `frame` | `stack`：局部留在当前 segment 的原生栈；`frame`：`locals` 槽 |
| `call-result-placement` | 所有有运行期位的 `zcall` 结果 | `direct` / `stack` / `frame` | `direct`：消费者的最终位置（dispatch 时是 loop-switch 的 entry-zone 槽）；`stack`：entry-zone alloca；`frame`：`locals` 槽 |
| `value-container-placement` | 所有有运行期位的 `block` / `loop` / `inline_block` 结果容器 | `stack` / `frame` | `stack`：entry-zone alloca；`frame`：`locals` 槽 |
| `resume-value-placement` | 所有有运行期位的 `@yield` 返回值 | `direct` / `frame` | `direct`：直接读 `.resuming` payload；`frame`：`locals` 槽 |
| `loop-switch-placement` | 非零宽 `loop_switch_br` 操作数 | `stack` / `frame`（派生） | `stack`：entry-zone alloca（无条件发，所以 `frame` 恒 0）；`frame` 是从 `total - stack` 推导的防回退读数，不是硬编码值，也不对应任何帧槽来源 |
| `locals-placement` | 上述五类值之和，加上被 spill 的寄存器值 | `direct` / `stack` / `frame` | 聚合计数；`frame` 就是 `locals` 组的全部字段 |
| `register-value-placement` | 有运行期位的寄存器值定义 | `direct` / `frame` | `direct`：读者直接读产生它的指令；`frame`：`locals` 组的槽 |

所有 `*_bytes` 都是**承载值的类型字节和**，不是槽的内存开销（对齐、padding、帧头都不在内）。
帧分组自己的字节与 padding 由 `frame-bytes` / `frame-padding` 报告。

## 2. 判据：segment、最小存储与跨挂起

一个 **segment** 是 drive 内**不穿挂起点**的一段执行；一个 drive 可以执行多个 segment（`zcall` callee 同步完成时），
同一个 segment 也可以被循环执行多次。只有 `@yield` 与 `zcall` 是挂起点（潜在挂起：`zcall` 即使 callee 同步完成也切
segment）；`@spawn` 创建并启动新 task，`@resume`/`@cancel` 驱动目标 task，三者都在调用者的同一次
segment 内完成这次创建/驱动，不切 segment。

| 放置 | 含义 | 能跨挂起 |
|---|---|---|
| `direct` | 生产者直接写进消费者自己的最终位置，不额外分配槽 | 不适用：不额外分配槽 |
| `stack` | 原生栈上的存储，只在当前 segment 有效 | 否 |
| `frame` | 任务帧里的槽，跟任务一起存活 | 是 |
| （无） | 寄存器值没有 `stack` 档：它没有 entry-zone alloca 这个终点 | 不适用 |

`stack` 不一定是同一种 alloca：

- `alloc` 的 `stack` 是它本来的 alloca，位置就在声明它的 body 里；
- 投递槽与 `loop-switch` 槽是 **entry-zone alloca**，在每次 drive 的 entry dispatch 之前重发。

两者共同点是只保证当前 segment 有效；下一次 resume 读到的会是另一次 drive 的栈，而不是原来的值。

**回边不是另一条判据**。`SuspensionGraph.classifySuspendCrossing` 已经用发射边回答“读是否与定义在同一个 segment”：
`@yield` 与 `zcall` 都是挂起点，回边把读带到挂起点之后时判 `back_edge`。local promotion、spills 和
投递判据都消费同一个 `classifySuspendCrossing`，不再各自维护 `loop_carried` 条款。

## 3. `alloc`：用户 `var` 和编译器局部

`.alloc` 是带地址的存储。典型来源是源码里的 `var`，也有 lowering 生成的局部。它只可能是
`stack` 或 `frame`。

### 留在 stack

```zig
zfn f() u32 {
    var x: u32 = 1;
    return x;
}
```

`x` 的写和读都在同一个 segment 里，下一次挂起之前就结束了，所以不需要进帧。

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

地址逃出了当前 segment，触发 `address_escape`。`tests/frame-addr-taken-cross-suspend.zig`
覆盖了裸指针、全局 holder、普通调用参数和整数洗白四种发布地址的形状。

完整判据是 `AllocStorage.decidePlacement` 的两条反向条件（`AllocStorage.PromotionReason`），以 `z-spec.md` §3.1
为准；本节只描述放置结果，不复制规则表。判定偏保守：看不懂或漏看一个引用时一律进帧。

## 4. `call-result`：`zcall` 的返回值

结果有三种放置。direct 的条件很窄：

- 交付形状只有一个，且（dispatch 之外）它是全函数唯一的 laid-down read；
- 这个交付形状是 `ret`、写进某个 value container 的 `br`、`store`，或 `switch_dispatch`；
- 类型和目标位置完全兼容，且 store 不是 volatile。

### direct

```zig
zfn direct_return(v: u32) u32 {
    return zcall multi_yield(v); // ret：直接写调用者的结果位置
}
```

`switch_dispatch` 是特例：子调用的写可以就是 dispatch 的 store，结果落在 loop switch 自己的
entry-zone 槽里。即使还有普通读者，也可以 direct，因为它们读的是同一个槽；所以 direct 不等于
“完全不占存储”。

### stack

没有 direct，但结果的所有读都还在产生它的那个 segment 里：

```zig
zfn two_reads(v: u32) u32 {
    const r = zcall multi_yield(v);
    return r + r; // 两次读都在同一个 segment
}
```

这时结果放进当前 segment 的 entry-zone alloca，不必进帧。callee 在每次 resume 时从 result 参数重新
取得该 drive 的指针，所以栈槽被重发不会让它读到旧地址。

### frame

结果的读跨过了下一次挂起：

```zig
zfn crossing(v: u32) u32 {
    const r = zcall multi_yield(v);
    const t = zcall multi_yield(1);
    return r + t; // r 跨过了第二次 zcall，进 frame
}
```

这里 `t` 的读还在自己的 segment 里，可以是 stack；`r` 必须是 frame。
`tests/zcall-result-placement.zig` 把三种放置都放进了同一个程序。

### `if (zcall foo())` 不是 direct

```zig
if (zcall foo()) { ... }
```

消费者是 `cond_br` 的条件，不在 `ret` / `br` / `store` / `switch_dispatch` 这几种投递形状里，
所以不会 direct。如果结果只在这里用、且没有跨挂起，它通常是 stack；跨挂起才进 frame。

## 5. `value-container`：block/loop 的结果容器

它不是“`zcall` 的结果”，而是 **block/loop 这个结构自身的结果**。`break :blk value` 把值写进
容器，后面的读者再从容器读。

```zig
const res = b: {
    ...
    break :b zcall foo();
};
```

这里有两层：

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

容器的写和读都在同一个 segment 里，放 entry-zone alloca。投递进容器的 `br` 与投递进该容器的
调用结果（`call_result_target`）也算写者；它们与读者必须同一个 segment。

### 进 frame

```zig
return (blk: {
    if (v > 2) break :blk v * 3;
    break :blk v * 4;
}) + (zcall suspend_once(0));
```

容器先产出值，然后 `zcall` 挂起；等它返回后再读容器，容器的读者跨了挂起，只能进 frame。
`tests/value-container-placement.zig` 的 `in_segment` / `crossing` 就是这两个形状。

Sema 可能把只有一个 `break` 的 block 折掉，所以测试里常用两个 `break` 臂来强制容器真的出现。

## 6. `resume-value`：`@yield()` 的返回值

`@yield()` 的返回值由 driver 在 resume 前写进 `.resuming` payload。它有两种放置：

### direct

所有读都发生在“这次 resume 之后的那个 segment”里：

```zig
zfn yield_same_segment() u32 {
    const got = @yield();
    return got + 1;
}
```

直接读 `.resuming` payload，不额外分配槽。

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
它没有 stack 放置。`tests/resume-value-placement.zig` 的 `yield_same_segment` / `yield_crossing`
是钉例；同一文件还覆盖了循环里“本次迭代的第二次挂起”使值进帧的形状。

## 7. `loop-switch`：loop switch 的 switch 操作数

它不是所有 `switch`，而是 lowering 里的 `loop_switch_br`：通常出现在带 `continue :sw` 的 switch
中，switch 自己构成一个可重新进入的 dispatch 循环。

它的操作数是 **switch 正在判断的那个值**，不是“从跨挂起结果来的值”。任何值都可以是操作数；
如果这个操作数本身来自 `zcall` 或 `@yield()`，那只是它另外还有自己的放置类别。

```zig
sw: switch (operand) {
    0 => {
        operand = 1;
        continue :sw operand;
    },
    1 => {
        _ = @yield();
        operand = 2;
        continue :sw operand;
    },
    2 => {},
    else => unreachable,
}
```

head 把初始操作数写进槽；每次 `continue :sw` 的 `switch_dispatch` 把下一个操作数写进同一个槽，
再跳回 head；head 读槽后进入对应 case。这三个动作都在同一个 drive 内。

`1` 分支里的 `@yield()` 挂起后，resume 的 entry dispatch 直接跳到 yield 后面的 continuation，
**不会回到 loop-switch 的 head**；恢复后执行 `operand = 2; continue :sw operand`，先写入新操作数，
再跳 head。所以 loop-switch 槽服务的是 **`continue :sw` 的 back-edge dispatch**，不是因为“操作数跨挂起”才存在。
它只需要在一次 drive 内活着，entry-zone alloca 就够。

`loop-switch-placement` 的 `total` 是申请槽的非零宽操作数，`stack` 是拿到 alloca 的，
`frame = total - stack`、`frame_bytes` 是未拿到 alloca 的操作数字节和。`frame` 是**派生防回退字段**，
不是另一条实际放置路径：当前实现不会为没拿到 alloca 的操作数补帧槽，所以它一旦非零，计数和门会
先报红。零宽操作数（比如 `switch (@as(void, {}))`）没有东西可保存，不给槽，也不计入
`loop-switch-placement`。

`tests/switch-continue-case-suspend.zig` 是“挂起发生在 case body 里”的钉例；
`tests/loop-switch-stack-placement.zig` 覆盖挂起后 re-dispatch 的形状。

## 8. `spills`：跨挂起的寄存器值

`spills` 处理的是**纯值**，不是带地址的存储：一个寄存器值定义如果与读不在同一个 segment（挂起点
站在两者之间），或被循环回边带到挂起点之后，resume 边上的读者就找不到仍然有效的定义。lowering
在定义处把值存进 `spills` 帧槽，在每个读者处重新 load。标量和聚合走同一条路径。

```zig
zfn spill_example(v: u32) u32 {
    const doubled = v * 2;
    _ = @yield();
    return doubled;
}
```

`doubled` 是普通值（不是 `var`，也不是 `zcall` 结果），读跨过了 `@yield`，所以在 `locals` 组里
拿一个槽。如果读还在产生它的 segment 里，它留在寄存器里，不分配任何槽。

### `register-value-placement` 的读法

```text
register-value-placement: total=<值定义> direct=<就地读> frame=<槽位> direct_bytes=<字节> frame_bytes=<字节>
```

- `total` 是发射顺序提供的**有运行期位的寄存器值定义**数（`isRegisterValue` 且
  `hasRuntimeBits`）。它包含没有读者的定义；零宽定义不在分母里，因为它永远拿不到槽。
- `direct` 是读者直接读产生它的那条指令的那些 —— 不额外分配任何存储，与 `call-result` /
  `resume-value` 的 `direct` 同一个意思。
- `frame` 是跨挂起时停车在 `locals` 槽的定义数（`FrameSlotSource.register_value`）。
- `total = direct + frame`，两个 `*_bytes` 是各自承载的类型的字节和。

这行记在**落槽**的地方，不记在 `SpillAnalysis.analyze` 里：计划重建会用同样的集合重跑分析，记在那里会
把同一个体数两次。

### 为什么没有 `stack`

寄存器值只有两个可能的终点：它自己的指令（`direct`），或帧槽（`frame`）。`entry-zone alloca`
是投递与 loop-switch 操作数的存储，不是寄存器值的去向，所以这个事件没有 `stack` 档 —— 与
`resume-value-placement` 的形状相同。它也没有地址，`address_escape` 那类判据不适用；规则集比
local promotion 小，只看更晚的挂起点。

### 与 promotion / 投递放置的分工

三者不要互相解释：

| 形状 | 机制 | 去处 |
|---|---|---|
| `var` 局部跨挂起或地址被发布 | promotion | `locals` 组的槽 |
| `zcall` 结果跨挂起 | call-result placement | `locals` 组的槽 |
| 普通寄存器值跨挂起 | spill | `locals` 组的槽 |

三者在帧里是**同一组**：一个槽有没有、装什么类型，与“哪个分析把它放进来”无关，而后者是放置
的属性不是版式的属性。区分它们的唯一载体是 `FrameLayout.local_sources`（一个槽一条
`FrameSlotSource`），计数事件从这张表而不是各自再数一遍，所以组内不可能藏一个没有名字的槽。

这张词汇表**只有真正会产帧槽的判决**：`alloc` / `call_result` / `resume_value` /
`value_container` / `register_value`。loop-switch 操作数不在其中 —— 它的槽是 entry-zone alloca，
按定义就是 `stack` 放置，永不进帧；给它留一个成员只会让“组内字段数 = 各来源之和”多一个恒为 0 的
项，而那正是 `off_frame` 的错误形状。同理，`direct` 与 `stack` 也不是来源：它们不产帧字段。

**两侧默认值相反不是风格差异。** local 的引用集是**开放**的：存储的后续读者可以完全不以这条
`alloc` 为操作数（`p = &x; yield; p.*` 里 `p.*` 只提到 `p`），所以判据只能在地址离开分析视野的
那一刻拦下它（`address_escape`），而且拦不住时只能进帧——漏提升是静默的悬空读，多提升只是帧字节。
值的引用集是**封闭**的：每个读者都必须在操作数表里，`buildUsersIndex` 建不起表就拒绝整个函数，
所以“没找到跨段读者”是可证的，没找到就留在寄存器。因此 local 默认进帧、值默认留寄存器。

## 9. 计数等式与对账

```text
locals-placement.total
  = alloc-placement.total
  + call-result-placement.total
  + resume-value-placement.total
  + value-container-placement.total
  + loop-switch-placement.total
  + register-value-placement.total
```

按放置拆开，每一项都是对应成员的加和，没有“其余”档：

```text
locals-placement.direct = call-result.direct
                        + resume-value.direct
                        + register-value.direct
locals-placement.stack  = alloc.stack + call-result.stack
                        + value-container.stack + loop-switch.stack
locals-placement.frame  = alloc.frame + call-result.frame
                        + resume-value.frame + value-container.frame
                        + loop-switch.frame + register-value.frame
```

每个类别只拥有其子集：`alloc` 没有 direct，`resume-value` 与 `register-value` 没有 stack，
`value-container` 没有 direct，`loop-switch` 只有 stack。

`register-value` 让 `locals-placement.direct` 从 124 涨到 6,937：语料里绝大多数临时量从来不跨挂起，
它们一直是 direct 放置，只是过去不在表里。这个变化不是判据变化，而是把既有答案记全 —— 一个聚合
如果只统计部分成员，它就不是聚合。

`locals-placement` 与帧布局的关系：

- `frame` 等于组内字段数是**构造上的事实**，不是两处对齐的巧合：`frame` 数的是
  `FrameLayout.local_sources`，而那张表一个槽一条，`assertLayout` 钉死它等于组内字段数。源码里的
  `alwaysAssert` 和仪器里的外部对账都只是把这条等式再说一遍。
  `loop-switch.frame` 仍是为回退可见而保留的派生字段，今天恒 0；它一旦非零，说明操作数拿不到
  entry-zone alloca，`placement-reach` 会钉住。
- `frame_bytes` 是 `frame-bytes: locals=` 的字段字节和，不是整个帧的大小；`max_slot_bytes` 是其中
  最大的槽，`frame_bytes - max_slot_bytes` 是槽位复用的上界。
- 被 spill 的寄存器值就在这个 `frame_bytes` 里：`register-value-placement.frame_bytes` 是它的一个
  子集，单独报是为了保住“跨挂起停车花了多少字节”这个成本读数（合并进 `locals` 之后，`frame-bytes`
  的分组不再能把它分出来）。

读数时还要注意事件发射条件：六个逐类 placement 事件只在该事件至少覆盖一个值时发，行缺席按零读；
聚合工具的分母因此是“带该事件的体”而不是“所有体”。逐例日志归属与字段顺序见
`docs/failure-handling.md`。

## 10. 零宽值边界

零宽值没有可写的位，通常不建容器、不建调用结果槽，也不建 spill 槽；读者直接取该类型的唯一值。

- 零宽 `zcall` 结果不进入 `call-result-placement`；零宽 `@yield` 不进入 `resume-value-placement`；
  零宽容器不建槽；零宽 `loop-switch` 操作数不计数。
- 零宽寄存器值定义不进 `register-value-placement.total`：它永远拿不到槽，总是 direct，算进分母
  只会让这一档虚高。
- `alloc` 是例外：零宽 local 仍保留帧槽，因为地址本身是可观察的，`@intFromPtr(&x)` 必须跨挂起
  保持稳定。

## 11. 源码锚点

- `PlanTables.collectSites` / `PlanTables.collectStorage` / `PlanTables.collectCallResults`：收集
  call site、value container、alloc、yield resume value、loop-switch operand，并在发射序的 users
  index 就绪后定下 call result 的交付策略。
- `SlotLayout.init`：实际决定 `stack` / `frame`；append 每个类别的槽（每个都带
  `FrameSlotSource`）。
- `FrameLayout.appendLocalSlot` / `FrameSlotSource` / `FrameSourceTallies`：`locals` 组的槽分配，
  以及每个槽由哪个判决产出。
- `CallResultTarget` / `targetAcceptsCalleeResult` / `storeAcceptsCalleeResult`：direct 的三种目标与类型/volatile
  检查；dispatch 另记在 `PlanTables.dispatch_delivery`。
- `AllocStorage.decidePlacement` / `AllocStorage.PromotionReason`：alloc 的按需提升判据（两条反向条件）。
- `SlotLayout.Placement.valueContainerStaysInSegment` / `SlotLayout.Placement.zInstResultStaysInSegment`：容器、call result、resume value 的
  “读者是否留在同一个 segment”判据。
- `SpillAnalysis.analyze` / `SpillRecord`：spill 集合与 `total_count` 分母。
- `PlacementAudit.report` / `PlacementAudit.reportFrameBytes`：六个逐类计数、`locals-placement` 聚合与帧字节分解的
  打印处。
