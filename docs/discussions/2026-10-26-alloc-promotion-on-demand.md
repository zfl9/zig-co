# z_lower 的按需提升：`AllocDemote` 七条规则

> 记录日期 2026-10-26，对应水线 `333ce50f7461`；§6.4–§6.6 的比率与上界读数是 2026-10-27 的
> 测量口径。
> 本文回答一个问题：**locals 和 spills 是"无脑全量"提到 frame，还是按需？** 答案是按需，
> 且三个层面各有自己的判据。本文以 locals 侧为主线，因为它的判据最细（七条规则）。

## 1. 结论

**默认进 frame，证明得了才降到栈上。** 允许的方向只有一条：

```zig
for (tables.alloc_insts.items) |inst| {
    if (!try allocStaysOnStack(...)) { log.debug("alloc demote: reason={s}", ...); continue; }
    try layout.alloc_stack.put(gpa, inst, {});   // 证明得了 ⇒ 栈
}
for (tables.alloc_insts.items) |inst| {
    if (layout.alloc_stack.contains(inst)) continue;
    const slot = try frame.appendLocal(...);      // 其余一律进 frame
}
```

**没有"没证明 → 栈"这个分支**，这不是风格问题：少给槽位会让 suspend 之后的读读到已被销毁的
存储（错误输出），多给只是浪费帧字节。所以每条规则都朝同一侧倒。

三层按需各有一个入口：

| 层 | 函数 | 判据 |
|---|---|---|
| spill（值槽位） | `spillAnalyze` | 任一 use 满足 `use_seg > def_seg` 或 `useIsLoopCarried` |
| locals | `allocStaysOnStack` | 七条 `AllocDemote` 规则**全不触发** |
| value block / station result | `blockStaysOnStack` / `pseudoReadsStayInRun` | 所有读都在产出它的那一 run 内 |

## 2. 先定义"段"（segment）

一切判据都建立在段上。

**station（挂起点）= `z_yield` 或 `z_call`**（`OrderWalk.walk`）。`@spawn` **不是** station ——
它立即返回，父任务继续跑，所以不开新段：

```zig
.z_yield => { try self.record(inst); try self.stations.append(self.gpa, inst); },
.@"z_call" => {
    try self.record(inst);
    if (!self.spawn_calls.contains(inst)) try self.stations.append(self.gpa, inst);
},
```

段号的定义（`OrderWalk.record`）：

```zig
self.seg_of.set(inst, @intCast(self.stations.items.len));  // 严格在它之前的 station 数
```

```
段 0            段 1              段 2
────┬─────────────┬──────────────────┬─────
    @yield()      z_call(child)      ...
  x 定义/使用      x 定义/使用
```

**核心不变量**：`seg_of(a) == seg_of(b)` ⟺ a 和 b 之间没有挂起点 ⟺ 运行时从 a 到 b 的执行不会
被打断 ⟺ 栈上的地址在这期间一直有效。

七条规则里有五条是在给这个不变量打补丁 —— 补它**看不见**的情形。

## 3. 七条规则

### ① `no_segment` —— 指令不属于任何被 survey 的 body

```zig
const alloc_seg = order_walk.seg_of.get(alloc_inst) orelse { demote.* = .no_segment; return false; };
const user_seg = order_walk.seg_of.get(user) orelse { fired.insert(.no_segment); continue; };
```

`seg_of` 是稀疏表，只有 `OrderWalk` 走过的指令才有段号。分段分析跑在发射之前，而发射器自己
会 append 一些 AIR 指令（装载/存放、入口区 alloca）—— 那些执行时不属于任何 body。

```zig
// 伪代码：发射器自己造的指令
const tmp = writer.appendLoad(ptr_to_x);   // 不属于任何被 survey 的 body ⇒ 无段号
```

⇒ 无法证明 ⇒ 回 frame。

### ② `station_arg` —— 地址进了 spawn 的参数表

在段扫描**之前**执行，且立即返回：

```zig
var site_it = site_of.valueIterator();
while (site_it.next()) |site| {
    for (site.args.items) |arg_slot| {
        const arg_idx = arg_slot.toIndexAllowNone() orelse continue;
        if (arg_idx == alloc_inst) { demote.* = .station_arg; return false; }
    }
}
```

**为什么必须独立**：station 的参数表从 `air_extra` 拷贝，通用操作数扫描**看不见**。

```zig
z_fn root() u32 {
    var x: u32 = 0;
    x += 1;                              // 段 0
    _ = @spawn(alloc, child, .{&x});     // 地址出境（spawn 不开段）
    return 0;                            // 仍是段 0
}
```

`x` 的所有 use 都在段 0，段比较会说安全。但 `child` 拿着 `&x`，它一挂起，`root` 的栈就没有
保证 —— 而 `root` 被 re-drive 时可能拿到**不同的栈**。

**为什么罕见**（语料里只有 2 次）：在 AIR 里 `alloc` 指令的结果本身就是 `*T`，所以 `&x` 正常
就是 `alloc` 那条指令；但只要中间多一层 `ref`/cast，`site.args` 里存的就不再等于 `alloc`，那时
先被 `use_shape` 命中。

### ③ `visitor` —— 操作数枚举不出来

```zig
const refs = try walkUser(walker, user, .{ .find = alloc_inst });
if (!refs.ok) { if (first == null) first = .visitor; fired.insert(.visitor); continue; }
```

`walkUser` 回答 `ok = false` 当它解不出这个 tag 的布局。"我读不懂它的操作数" ≠ "它没引用 x"。

### ④ `missed_ref` —— 有引用被写下来了，但扫描没报

`scanUnreportedRefs` 在 plan audit 时逐指令打标：这条指令的 payload 里含某个 AIR ref，而通用
walk 不会报告它。

```zig
if (!refs.found) {
    if (user_idx < unreported_ref.len and unreported_ref[user_idx]) {
        if (dataHoldsRef(sema, user, alloc_inst)) |word| {
            reportMissedRef(sema, user, alloc_inst, word);   // 报告
            fired.insert(.missed_ref);
        }
    }
}
```

这一条的措辞值得抄下来：**"the local still keeps its frame slot and the miss is reported instead
of being believed"** —— 报告归报告，槽位照给。③ 是"看不懂"，④ 是"看懂了而且确实有引用，只是
我的一般扫描漏了"，后者是内部不变量破裂。

### ⑤ `different_segment` —— 段号不同

```zig
if (user_seg != alloc_seg) { first = .different_segment; fired.insert(.different_segment); }
```

```zig
z_fn root() u32 {
    var x: u32 = 0;        // 段 0
    _ = @yield();          // 段边界
    return x;              // 段 1 ⇒ different_segment
}
```

**名字为什么是"不同"而不是"更晚"**：判据是 `!=`。发射顺序里 container 的 child body 先于其后
的成员落位，所以 use 可能落在**更早**的段号上，而它照样跨过了挂起点。
（该变体原名 `later_segment`，2026-10-26 改名，理由与扫尾范围见
`docs/archive/2026-10-28-zlower-review-ledger.md` 的 D174。）

### ⑥ `loop_carried` —— 循环把它带回到挂起点之后

段比较的盲区补丁，也是语料里触发最多的一条（历史全量 97 次 / 59 例）。

```zig
if (useIsLoopCarried(sema, order_walk, user, .{ .local = alloc_inst })) { ... }
```

**盲区在哪**：循环头只写一次。

```zig
z_fn root() u32 {
    var i: u32 = 0;                    // 段 0
    while (i < 3) {
        std.debug.print("{d}", .{i});  // 段 0：读 i
        _ = @yield();                  // 边界
        i += 1;                        // 段 1：写 i
    }
}
```

第 1 轮读 `i` 在段 0，`i` 的 def 也在段 0 ⇒ 段比较说**安全**。但第 2 轮那次读跑在**上一轮的
`@yield` 之后** —— 那时栈已被销毁。段是线性的，循环不是。

实现拆两半：

```zig
if (!stationRunsAfterUse(order_walk, use_inst)) return false;                  // 必要条件
return !subjectRedefinedBefore(sema, order_walk, subject, use_body, use_pos);  // 屏障
```

**屏障**的语义：循环体若在那次读**之前**重新写了这个值，读到的就是新值，旧存储不再被需要 ⇒
不必留槽。注释把它写成"the conservative side of the same question -- a re-established value costs
frame bytes, while a missed one is a read of storage the suspension destroyed"。

### ⑦ `use_shape` —— 不是 plain access

```zig
fn allocUseIsPlainAccess(sema, user, alloc_inst) bool {
    switch (tagOf(sema, user)) {
        .load, .dbg_var_ptr, .dbg_var_val => return true,
        .store, .store_safe => {
            // store 的数据是 { lhs = 目的地, rhs = 被存的值 }
            const dest = dataOf(sema, user).bin_op.lhs.toIndexAllowNone() orelse return false;
            return dest == alloc_inst;
        },
        else => return false,
    }
}
```

白名单只有四项，且 `store` 带条件：

```zig
x = 5;          // store { lhs = alloc(x), rhs = 5 }  ⇒ plain ✓
p.* = 5;        // store { lhs = p,        rhs = 5 }  ⇒ use_shape ✗  （别名写）
const q = &x;   // alloc 的地址离开本指令              ⇒ use_shape ✗
_ = @atomicLoad(u32, &x, .monotonic);                  ⇒ use_shape ✗
```

`store` 那个条件：第一个是"写我自己的家"，第二个是"有人拿着我的地址在写" —— 后者在挂起之后
写的就是别人的栈了。

atomic 家族的出局理由写在注释里，诚实得少见：**"reading its data layout would buy frame bytes in
a shape nobody writes, and the conservative side of on-demand promotion is to move the local into
the frame"** —— 不是不能做，是不值得做。

## 4. 判定顺序

```
① alloc 自己有没有段          → no_segment（立即返回）
② 地址有没有进 site.args      → station_arg（立即返回）
③ 逐条 user 扫：
     walk 弃权                → visitor
     有未报告引用             → missed_ref
     user 没有段              → no_segment
     user_seg != alloc_seg    → different_segment
     循环携带                 → loop_carried
     不是 plain access        → use_shape
④ 一条都没触发 ⇒ 驻留栈（stack_resident += 1）
```

前两步**立即返回**，后五步在循环里只**记录**（`fired.insert`），因为同一个 local 可能同时踩好几
条 —— 首因对外报告，其余进 `alloc demote also:` 日志：

```zig
if (first) |reason| {
    demote.* = reason;
    var fired_it = fired.iterator();
    while (fired_it.next()) |hidden| {
        if (hidden == reason) continue;
        log.debug("alloc demote also: alloc={d} reason={s} also={s}", ...);
    }
    return false;
}
return true;
```

这个设计让 census 能回答"哪条规则挡住多少" —— doc 明说 **"a rule that blocks nothing is free,
and a rule that blocks most locals is the one whose necessity is worth proving"**。

## 5. 每条规则在防什么

| 规则 | 它在防的事 |
|---|---|
| `no_segment` | 看不到这条指令，说不出它在哪一段 |
| `station_arg` | 地址出境了，别人拿着它跨挂起点用 |
| `visitor` | 读不懂这条指令的操作数 |
| `missed_ref` | 读懂了、确实有引用，但一般扫描漏报了 |
| `different_segment` | 定义和使用之间有挂起点 |
| `loop_carried` | 没有挂起点，但循环把这次执行带到上一轮的挂起点之后 |
| `use_shape` | 这次访问不是"读写我自己家"，而是地址离开或别名写入 |

前四条是**关于分析自身的怀疑**（能不能看见），后三条是**关于程序的判断**（看见了，安不安全）。
这条分界线也解释了为什么 `visitor`/`missed_ref` 的日志那么啰嗦 —— 它们出问题意味着分析有盲区，
而不是程序有形状。

## 6. 实测

### 6.1 读数怎么打出来

`log.debug` 默认**关闭**（`main.zig` 的自定义 `logFn` 要求 `build_options.enable_logging` **且**
`--debug-log <scope>`），所以要看这些读数：

```bash
./zig build-exe tests/locals-var.zig -femit-bin=work/tmp/x \
    --zig-lib-dir work/zig-src/lib --debug-log z_lower \
    2>&1 | grep -E 'alloc promotion|alloc demote'
```

输出形状：

```
debug(z_lower): alloc demote: reason=different_segment
debug(z_lower): alloc promotion: locals=1 stack_resident=0
```

`frame-bytes-census.py` 的 `DEMOTE_RE = r"alloc demote: reason=(\w+)"` 是**通配**抓取，所以理由名
改名后无需改工具。

### 6.2 分布

**历史全量**（`run-tests-0920-223756`，497 例 / 895 帧）：

| 理由 | 行数 | 例数 |
|---|---|---|
| `different_segment` | 163 | 94 |
| `loop_carried` | 97 | 59 |
| `use_shape` | 73 | 60 |
| `no_segment` | 26 | 24 |
| `station_arg` | 2 | 2 |

**本轮抽样**（14 个含 suspend 的测试点）：`locals=33 stack_resident=0`；分布 `loop_carried` 20、
`different_segment` 10、`use_shape` 2、`no_segment` 1。

### 6.6 槽位复用的上界：942 B，不做（2026-10-27，`run-tests-1027-122644`）

`local promotion` 补齐了 `frame_fields`／`bytes`／`max_slot`，于是"完美复用能省多少"有了**上界**：
每帧至少留一个槽 ⇒ 省下 ≤ `bytes - max_slot`。

| 量 | 值 |
|---|---|
| 上界（全语料 494 body） | **942 B** ＝ 均 1.91 B/body、**0.95 B/帧** |
| 0 或 1 个本地槽的 body | **398 / 494（80.6%）** |
| 槽数分布 | 0:145、1:253、2:63、3:24、4:3、5:2、8:1、10:1、16:1、30:1 |

**结论：槽位复用不做**（按实测否决，不是"以后再说"）。上界已 <1 B/帧，真实收益更小（生命周期重叠、
大小/对齐兼容只会继续压缩）；八成 body 连共享机会都没有。若重开，需要的证据是语料形状改变。

三处对账（工具内置，不符即退出）：`slots == frame_fields`（537/537）、槽字节 == 帧表 `locals`
（3,753）、与四条阶梯线之和差 15/15（循环 switch 档）。

### 6.5 locals 侧的按需比率（2026-10-27，`run-tests-1027-115942`）

`local promotion: defs=<候选> slots=<槽位>` 覆盖**全部**会要本地槽位的阶梯，不只是 allocs：

| 阶梯 | 候选 | 槽位 | 未进帧 |
|---|---|---|---|
| `alloc`（`alloc promotion`） | 437 | 391 | 46（栈驻留） |
| 站结果（`station delivery`） | 306 | 81 | 225（栈 177 + 直接 48） |
| 值容器（`value block slot`） | 109 | 43 | 66（栈） |
| resume 值（`yield slot`） | 59 | 7 | 52（直接） |
| 循环 switch 操作数 | 15 | 15 | 0（该阶梯只有帧） |
| **合计** | **926** | **537（58.0%）** | **389（42.0%）** |

对照帧字节（同轮）：`locals` 组 **3,753 B**（组和 12,207 的 **30.7%**，均帧 **3.8 B**），
即一个本地槽平均 ≈7.0 B。

**这对槽位复用意味着什么**：spills 侧（§6.4）上限 1,260 B / 207 槽；locals 侧是 **537 槽 / 3,753 B**
—— 复用若要做，规模在这里。但**本读数不回答"能省多少"**：复用需要槽位生命周期的重叠信息（哪些槽
的区间不相交），这一层还没有读数，不要拿槽位数当收益。

**一致性核对**（两处独立求和，2026-10-27 手工做过一次）：四条阶梯线的候选/槽位之和 = **911 / 522**；
`local promotion` 合计 = 926 / 537；差额 **15 / 15** 恰好是循环 switch 那一档（没有单独的阶梯行，
且它只有帧档）。差额相等说明聚合没有漏掉第二个未登记的阶梯。

### 6.4 spills 侧的按需比率（2026-10-27，`run-tests-1027-110039`）

`spill promotion: defs=<候选> slots=<槽位>` 把 spill 那一半的"按需"变成可量化的比率：

| 量 | 值 |
|---|---|
| 候选（有段、需要判定的寄存器值定义） | **8,365** |
| 实际拿到槽位 | **207（2.5%）** |
| 同段留在寄存器 | **8,158（97.5%）** |
| 覆盖 | 989 个 planned body / 552 例；993 帧 |

对照帧字节（同一轮）：`spills` 组 **1,260 B**（组和 12,207 的 **10.3%**，均帧 **1.3 B**），
即一个 spill 槽平均 ≈6.1 B。

**判据价值**：槽位复用（`appendSpill`/`appendLocal` 一 def 一槽）若只针对 spills，上限就是这
1,260 B —— 全帧的 10.3%，均帧 1.3 B；而 97.5% 的候选本来就没进帧，复用它们无从谈起。要做复用，
主战场是 `locals`（3,753 B / 30.7%），而 locals 侧目前**没有**同形状的"候选 vs 槽位"读数 ——
这是下一个该补的分母，不是本文的结论。

### 6.3 三个隔离探针（2026-10-26，`work/tmp/framecensus/`）

| 形状 | 读数 |
|---|---|
| 同段，只 `load`/`print` 访问 | `locals=1 stack_resident=1` ✅ 驻留 |
| **同段**，但一次 `@atomicLoad(&x)` | `reason=use_shape` ❌ |
| **同段**，但 `&x` 流向 spawn | `reason=use_shape`（`ref` 先命中）❌ |

⇒ **"同段"是必要条件，不是充分条件。**

## 7. 诚实边界

- **实战收益 ≈ 0**（抽样 0/33 驻留）。这不是缺陷：z 程式的 local 几乎必然跨 suspend，
  `loop_carried` 占多数说明"循环里的 local 基本都不驻留"是真实形状。这个机制的价值是"不亏"
  而非"赚"，它只在单段 local 上省字节。
- **槽位不复用 —— 已实测否决（§6.6，D178）**：`FrameLayout.appendSpill`/`appendLocal` 每个 def
  一个独立槽位。上界 `bytes - max_slot` 全语料 **942 B（0.95 B/帧）**、八成 body 只有 0 或 1 个
  本地槽 ⇒ 不值得做；理由已从"没记录成决定"升级为"有上界的否决"。
- **spills 侧的比率已可量**（2026-10-27 起）：`spillAnalyze` 把候选数记进 `SpillPlan.candidates`，
  槽位落盘处打 `spill promotion: defs=… slots=…`（**不在**分析处打：计划重建会用相等的集合重跑
  分析，打在那里会把一个体算两次）。全量读数见 §6.4：候选 **8,365** → 槽位 **207（2.5%）**。
- 本文的七条规则描述针对 **locals**；`spillAnalyze` 用的是同一套段/循环判据，但规则集更小
  （只有 `use_seg > def_seg` 与 `useIsLoopCarried`，没有 `station_arg`/`use_shape` 那类形状检查）。
