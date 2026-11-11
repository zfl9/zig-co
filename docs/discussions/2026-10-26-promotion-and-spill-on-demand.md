# 按需进帧：locals 的 promotion 与 SSA 值的 spill

> 记录日期 2026-10-26；机制、术语与代码引用按 2026-11-06 的 `src/z_lowering.zig`（HEAD `700e734d`）复核。
> 本文是讨论记录，只作参考、**不作判据**；行为以 `docs/z-spec.md` 与实际编译器为准。
> 五类局部值放置（`alloc`、call result、value container、resume value、loop-switch 操作数）的家族
> 全景与计数等式见 `docs/discussions/2026-11-04-placement-family.md`；诊断行的字段契约见
> `docs/failure-handling.md`；当前水线读数见 `docs/perf-baseline.md`。
>
> **后续判据**：2026-11-07 起 `localUseIsPlainAccess` 已被 `LocalAddressFlow` 的地址闭包取代；
> 段号、`loop_carried`、`suspendPointRunsAfterUse`、`isValueRedefinedBefore` 与“写前屏障”判据也已在
> 2026-11-09 退役，跨挂起问题改由发射序控制流图的 `classifySuspendCrossing` 回答。本文 §1–§3 与 §7 里出现的
> 这些旧名字和“六条规则”都是**当时的机制记录**，不是现行代码；现行 `LocalPromotionReason` 是两条
> （`crosses_suspend`／`address_escape`），alloc/使用不在发射序是内部不变量（abort）。
> 现行规则见 `z-spec.md` §3.1、`LocalAddressFlow` 与 `SuspensionGraph.classifySuspendCrossing`，扩展步骤见
> `docs/z-lowering-maintenance.md`，读数见 `perf-baseline.md` §2.19。
>
> **术语**：该单位现在叫 **segment**（发射序 CFG 上不穿挂起点的一段执行，见 glossary）；
> 本文的“段号”是退役的线性近似（一条指令之前有几个挂起点），不是现在的 segment。

帧里只有两类存储和"按需"有关：带地址的 local（`.alloc` 指令）和会跨挂起的寄存器值。
两者问的是同一个问题——**这次访问/这个值真的要跨过挂起点吗**——但默认值相反：local 默认进帧，
当时只有六条规则全不触发才留栈；寄存器值默认留在寄存器，只有证明有读者跨段或经回边才落 `spills` 槽。
本文把两侧放在一起，因为判据的基础是同一套：段与回边。

## 1. 结论：反向的默认值，同一个问题

locals 侧的主循环（`SlotLayout.init`）：

```zig
for (tables.local_insts.items) |inst| {
    var promotion_reason: LocalPromotionReason = .no_segment;
    if (!try localStaysOnStack(
        sema,
        &session.emission_order,
        &walker,
        session.plan.missed_refs,
        inst,
        &promotion_reason,
    )) {
        log.debug("local-promotion: reason={s}", .{@tagName(promotion_reason)});
        continue;
    }
    try layout.local_stack.put(gpa, inst, {});
}
for (tables.local_insts.items) |inst| {
    if (layout.local_stack.contains(inst)) continue;
    const alloc_ty = dataOf(sema, inst).ty;
    const local_ty = alloc_ty.childType(zcu);
    const slot = try frame.appendLocalSlot(gpa, local_ty.toIntern());
    frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), local_ty.abiAlignment(zcu));
    try tables.local_slot.put(gpa, inst, slot);
}
```

**没有"没证明 → 栈"这个分支**：少给槽位会让 suspend 之后的读读到已被销毁的存储（静默错值），
多给只是浪费帧字节。所以当时的六条规则都朝同一侧倒。

spills 侧的核心只有两行（`analyzeSpills`）：

```zig
if (use_seg <= def_seg and
    !useIsLoopCarried(sema, emission_order, user, .{ .value = def })) continue;
needs_slot = true;
```

**也没有"没证明 → 落槽"这个分支**：值没有地址，读者就是操作数；一条 body 成员的操作数枚举不出来，
`buildUsersIndex` 在放置之前就让整个函数失败，所以"没找到跨段读者"是可证的，留在寄存器不会静默错值。

| | locals（promotion） | SSA 值（spill） |
|---|---|---|
| 决策单位 | 一条 `.alloc` 指令 | 一条寄存器值定义 |
| 默认归宿 | 帧 | 寄存器（不占槽） |
| 占帧的条件 | 当时的六条规则任一触发 | 读者落在更晚的段，或经回边携带 |
| 段判据 | `use_seg != alloc_seg` 即跨；同段仍可能被其它规则挡下 | `use_seg > def_seg` 即跨，另加回边携带 |
| 引用集 | **开放**：地址可以经指针、全局、调用实参离开分析视野 | **封闭**：引用就是操作数 ref，走查枚举，漏了当场拒绝 |
| 证明不了时 | 进帧（静默错值不可接受） | 到不了这里：引用表建不起来就拒绝整个函数 |
| 帧组 | `locals` | `spills` |
| 观测 | `local-promotion:`、`alloc-placement:`、`locals-placement:` | `spills-placement:` |

两侧共享的是段与回边的判据（下一节），以及"判据跑在发射之前、以 `EmissionOrder` 的发射顺序为准"这条前提。

## 2. 判据的基础：段号与回边

**suspend point（挂起点）= `z_yield` 或 `z_call`**（`EmissionOrder.recordBody`）。`@spawn`、`@resume`、`@cancel`
是 drive 原语：它们在调用者的同一次 drive 内同步创建/驱动目标 task，目标 task 可以挂起，但调用者的指令流不被切断，
所以不开新段：

```zig
.z_yield => {
    try self.record(inst);
    try self.suspend_points.append(self.gpa, inst);
},
.z_call => {
    try self.record(inst);
    try self.suspend_points.append(self.gpa, inst);
},
```

`@spawn` 的首驱是普通子调用（`appendChildCallInst`，callee = task head 里存好的擦除入口），不是 `z_call`，
所以 `EmissionOrder` 不需要 spawn 特例；每条 `z_call` 都是源级挂起点。首驱的形状与判词在 `closed-issues.md`
的「`@spawn` 首驱的伴生 `zcall` 与全参 call」一行。

段号 = 严格在它之前的挂起点数（`EmissionOrder.record`）：

```zig
self.seg_of.set(inst, @intCast(self.suspend_points.items.len));
```

```
segment 0        segment 1          segment 2
────┬─────────────┬──────────────────┬─────
    @yield()      z_call(child)      ...
  x define/use    x define/use
```

**核心不变量**：`seg_of(a) == seg_of(b)` ⟺ a 和 b 之间没有挂起点 ⟺ 运行时从 a 到 b 的执行不会
被打断 ⟺ 栈上的地址在这期间一直有效。

段号按**发射顺序**数，不是按源码顺序或运行期顺序：一个 container 的子体先于它之后的成员落位，
then/else 两臂互斥却共享同一个计数器（then 里的挂起点会把 else 里的段号推高）。所以判据不能写成
"def 在 use 之前"，只有"同段"是免费的。locals 侧因此用 `!=`；spills 侧只用 `>`——值只有一条定义，
更早段号的读者只可能经回边执行，由 `loop_carried` 那一半负责。

代价也要说清：段号是线性近似，互斥臂的 use 可能因为另一臂的挂起点被算成"更晚的段"，于是多给一个
帧槽或 spill 槽——**严，但不会漏**。这是判据选保守侧的同一个理由。

六条规则里有五条是在给这个不变量打补丁——补它**看不见**的情形（当时的口径）：`no_segment`、
`unmodeled_operands`、`missed_ref` 补"分析自身能不能看见"，`loop_carried` 补"循环把执行带回挂起点
之后"，`address_escape` 补"地址离开这条指令后，读它的存储不再以它为操作数"。只有
`different_segment` 是这个不变量的直接应用。

### 回边携带（两侧共用）

```zig
if (!suspendPointRunsAfterUse(emission_order, use_inst)) return false;
return !isValueRedefinedBefore(sema, emission_order, cross_value, use_body, use_pos);
```

`use_body`/`use_pos` 来自 `body_tree.body_of` 与 `pos_of`；第一行是必要条件（先省掉昂贵的屏障扫描），
第二行才是判据。

`suspendPointRunsAfterUse` 找一个位置在读之后、且与读共享某个 loop body 的挂起点
（`commonLoopBody` 沿两条 loop 祖先链向外比，不要求同一个 body）。**盲区在哪**：循环头只写一次。

```zig
zfn root() u32 {
    var i: u32 = 0;
    while (i < 3) {
        std.debug.print("{d}", .{i});  // segment 0: reads i
        _ = @yield();                  // boundary
        i += 1;                        // segment 1: writes i
    }
    return i;
}
```

第 1 轮读 `i` 在段 0，`i` 的 def 也在段 0 ⇒ 段比较说**安全**。但第 2 轮那次读跑在**上一轮的
`@yield` 之后**——那时栈已被销毁。段是线性的，循环不是。

**屏障**的语义：循环体若在那次读**之前**重新写了这个值，读到的就是新值，旧存储不再被需要 ⇒
不必留槽。对 local 而言，只有**同一个 body 内**、位置在 read 之前的 `store`/`store_safe` 才算
重新建立；child body 里的写不算，因为它可能被跳过，跳过时槽里仍是挂起销毁前的值。注释把它写成
"the conservative side of the same question -- a re-established value costs frame bytes, while a
missed one is a read of storage the suspension destroyed"。

调用方可以跳过屏障只问挂起点那一半（`valueContainerReadsStayInSegment` 就是这样）：它不知道有哪条写能重新
建立这个槽，保守侧同样是进帧。

## 3. locals 侧：`LocalPromotionReason` 当时的六条规则

一条 `.alloc` 局部当时只有在六条规则**全不触发**时才留在 `local_stack`；其余一律拿 `locals` 组的一个
槽。判定按下面的顺序跑：def 侧先看段，然后逐条 user 扫。

### `no_segment` —— 指令不属于任何被走查的 body

```zig
const local_seg = emission_order.seg_of.get(local_inst) orelse {
    promotion_reason.* = .no_segment;
    log.debug("local-no-segment: role=def tag={s} is_member={}", .{
        @tagName(tagOf(sema, local_inst)), emission_order.isBodyMember(local_inst),
    });
    return false;
};
```

use 侧同一个问题只记录、不立即返回：

```zig
const use_seg = emission_order.seg_of.get(user) orelse {
    if (first == null) {
        first = .no_segment;
        log.debug("local-no-segment: role=use tag={s} is_member={}", .{
            @tagName(tagOf(sema, user)), emission_order.isBodyMember(user),
        });
    }
    fired.insert(.no_segment);
    continue;
};
```

`seg_of` 是走查开始时按当时的指令数定长的稠密表：走查只给自己记录过的 body 成员写段号，
没有条目的指令回答 null。分段分析跑在发射之前，所以这里命中的"没有段"来自不被任何 body 收录的
指令——主要是 Sema 在位改写留下的旧指令（走查之后才 append 的发射器材料也在这张表的范围外，
只是这条扫描看不到它们）。判据不区分来源，一律按"看不见"处理 ⇒ 无法证明 ⇒ 回 frame。
日志里的 `is_member` 把两种"没有段"分开：`false` 是本来就不被任何 body 收录的旧指令，
`true` 是走查漏掉的 body 成员（内部不变量破裂）。

### `unmodeled_operands` —— 操作数枚举不出来

```zig
const refs = try walkInstruction(walker, user, .{ .find = local_inst });
if (!refs.ok) {
    if (first == null) first = .unmodeled_operands;
    fired.insert(.unmodeled_operands);
    continue;
}
```

"我读不懂它的操作数" ≠ "它没引用 x"。Body 内的这种指令活不到这里：`buildUsersIndex` 对每条
body 成员先跑一遍同样的走查，`ok = false` 就直接让整个函数失败（响亮），不会变成一条提升理由。
所以这条实际能命中的是没有 body 收录的指令——同样按最坏处理。

### `missed_ref` —— 有引用被写下来了，但扫描没报

`scanMissedRefs` 在 `buildPlan` 时逐指令打标：这条指令的 payload 里含某个 AIR ref，而通用
walk 不会报告它。

```zig
if (!refs.found) {
    if (user_idx < missed_refs.len and missed_refs[user_idx]) {
        if (dataHoldsRef(sema, user, local_inst)) |word| {
            reportMissedRef(sema, user, local_inst, word);
            if (first == null) first = .missed_ref;
            fired.insert(.missed_ref);
        }
    }
    continue;
}
```

这一条的措辞值得抄下来：**"the local still keeps its frame slot and the miss is reported instead
of being believed"** —— 报告归报告，槽位照给。`unmodeled_operands` 是"看不懂"，`missed_ref` 是
"看懂了而且确实有引用，只是我的一般扫描漏了"，后者是内部不变量破裂（`reportMissedRef` 走
`log.err`）。`buildUsersIndex` 在建索引时已经对每个被标记的 body 指令拒绝，所以这段探针只剩没有
body 收录的指令可能命中；留着它是为了让那条"不可达"保持不可达。

### `different_segment` —— 段号不同

```zig
if (use_seg != local_seg) {
    if (first == null) first = .different_segment;
    fired.insert(.different_segment);
}
```

```zig
zfn root() u32 {
    var x: u32 = 0;        // segment 0
    _ = @yield();          // boundary
    return x;              // segment 1 => different_segment
}
```

**判据是 `!=`，不是 `>`**：只有"同段"是免费的。段号按发射顺序数，而发射器会把 container 的子体
排在容器之后的成员之前（`pos_of` 不等于源码顺序），所以判据不把"def 在 use 之前"当作前提；`!=`
不需要那份额外的支配论证，代价只是把"同一段"当作唯一可证的安全情形。

### `loop_carried` —— 循环把它带回到挂起点之后

段比较的盲区补丁，也是抽样里最多的一条（2026-10-27 的 14 点抽样：20 次 / 33 个 local）。

```zig
if (useIsLoopCarried(sema, emission_order, user, .{ .local = local_inst })) {
    if (first == null) first = .loop_carried;
    fired.insert(.loop_carried);
}
```

判据本身在上一节；local 与值的差别只在屏障那一半：值只有一条定义（`body_of(def) == body_id`
且位置在 read 之前），local 要扫 read 所在 body 的成员找读之前的 store。`tests/loop-carried-local.zig`
的第二个形状（条件写）与第三个形状（写在外层、读在内层）就是这条的钉子。

### `address_escape` —— 不是 plain access

```zig
if (!localUseIsPlainAccess(sema, user, local_inst)) {
    if (first == null) first = .address_escape;
    fired.insert(.address_escape);
}
```

```zig
fn localUseIsPlainAccess(sema: *const Sema, user: Air.Inst.Index, local_inst: Air.Inst.Index) bool {
    switch (tagOf(sema, user)) {
        .load,
        .dbg_var_ptr,
        .dbg_var_val,
        => return true,
        .store,
        .store_safe,
        => {
            // A store's data is { lhs = destination, rhs = stored value }, so writing through the
            // local is an access while storing the local itself publishes its address.
            const dest = dataOf(sema, user).bin_op.lhs.toIndexAllowNone() orelse return false;
            return dest == local_inst;
        },
        // The atomic family stays outside on purpose: reading its data layout would buy frame bytes
        // in a shape nobody writes, and the conservative side of on-demand promotion is to move
        // the local into the frame.
        else => return false,
    }
}
```

白名单是三个总是放行的 tag（`load`、两个 debug 装饰）加 `store`/`store_safe` 一个条件分支：

```zig
x = 5;          // store { lhs = alloc(x), rhs = 5 }  => plain access
p.* = 5;        // store { lhs = p,        rhs = 5 }  => address_escape (aliased write)
const q = &x;   // the alloc's address leaves this instruction => address_escape
_ = @atomicLoad(u32, &x, .monotonic);                 => address_escape
```

`store` 那个条件：第一个是"写我自己的家"，第二个是"有人拿着我的地址在写"——后者在挂起之后
写的就是别人的栈了。

规则判断的是**提到这个 local 的那条指令**，不是地址之后流向哪里。调用实参因此不是第二条通道：
普通调用由 `memberOperands`/`extra` 读自己的实参表，`z_call` 的实参由 `visitCallArgs` 补上，
`@spawn` 的首驱也是一个普通 `.call` 成员；只要那条指令不是 plain access，local 就进帧。
`@spawn`/`@resume`/`@cancel` 把地址交给 drive 也一样：语言把该指针的可用性停在这次 drive 内
（spec「关键不变量」第 8 条），但放置比契约保守——从 holder 之后读一次与 drive 内读一次在这里
无法区分，而漏提升是静默错值。

这条规则与段无关：即使整个 zfn 没有挂起点，发布过地址的 local 也照样进帧；测试头把它写成
"taking the address is itself the promotion condition"。把这条换成按真实跨段访问判定的逃逸/别名
分析是优化，不改语义；判词见 `docs/closed-issues.md` 的「局部地址放置」。

### 每一条在防什么

| 规则 | 它在防的事 |
|---|---|
| `no_segment` | 看不到这条指令，说不出它在哪一段 |
| `unmodeled_operands` | 读不懂这条指令的操作数 |
| `missed_ref` | 读懂了、确实有引用，但一般扫描漏报了 |
| `different_segment` | 定义和使用之间有挂起点 |
| `loop_carried` | 没有挂起点，但循环把这次执行带到上一轮的挂起点之后 |
| `address_escape` | 这次访问不是"读写我自己家"，而是地址离开或别名写入 |

前三条是**关于分析自身的怀疑**（能不能看见），后三条是**关于程序的判断**（看见了，安不安全）。
这条分界线也解释了为什么 `unmodeled_operands`/`missed_ref` 的日志那么啰嗦——它们出问题意味着
分析有盲区，而不是程序有形状。

### 判定顺序与日志

```
1. alloc 自己有没有段            -> no_segment（立即返回）
2. 逐条 user 扫：
     walk 弃权                  -> unmodeled_operands
     有未报告引用               -> missed_ref
     user 没有段                -> no_segment（记录）
     user_seg != alloc_seg      -> different_segment
     循环携带                   -> loop_carried
     不是 plain access          -> address_escape
3. 一条都没触发 => 驻留栈
```

第一步**立即返回**；第二步起在循环里只**记录**（`fired.insert`），因为同一个 local 可能同时踩
好几条——首因对外报告，其余进 `local-promotion-also:` 日志：

```zig
if (first) |reason| {
    promotion_reason.* = reason;
    var fired_it = fired.iterator();
    while (fired_it.next()) |hidden| {
        if (hidden == reason) continue;
        log.debug("local-promotion-also: inst={d} reason={s} also_reason={s}", .{
            @intFromEnum(local_inst), @tagName(reason), @tagName(hidden),
        });
    }
    return false;
}
return true;
```

这个设计让计数能回答"哪条规则挡住多少"——代码注释的判据是 **"a rule that blocks nothing is
free, and a rule that blocks most locals is the one whose necessity is worth proving"**。

进帧的零宽 local 仍然占槽：地址是代码要的东西（`@intFromPtr(&x)` 必须跨挂起保持稳定），零宽
类型照样有字段偏移、只是不占字节。

## 4. spills 侧：值级判据与发射

一个寄存器值如果在定义与读者之间放得下一次挂起（包括回边把读者带回挂起之后），resume 之后
读者就找不到支配它的定义——值本身不能留在旧栈上，也不能假设它仍在寄存器里。lowering 在定义处
把值存进 `spills` 槽，在每个读者处重新 load：

```zig
zfn spill_example(v: u32) u32 {
    const doubled = v * 2;   // register value
    _ = @yield();
    return doubled;          // reader in the next segment => spills slot
}
```

`zcall` 的结果、值容器的结果和 `@yield` 的 resume 值不在这里：它们有各自的投递放置类别，落在
`frame` 时占的是 `locals` 组。`spills` 组只装普通寄存器值，组秩在 `locals` 之后。

### 判据

```zig
if ((try buildUsersIndex(sema, emission_order, missed_refs, &emission_order.users, gpa)).failureOrNull()) |failure|
    return .{ .failure = failure };
if (suspend_point_count == 0) return .{ .ok = {} };
var needs_slot = false;
var total_count: u32 = 0;
for (emission_order.order.items) |def| {
    if (!isRegisterValue(tagOf(sema, def))) continue;
    total_count += 1;
    needs_slot = false;
    var user_cursor = emission_order.users.usersCursor(def);
    while (user_cursor.next()) |user| {
        if (user == def) continue;
        if (emitsNothing(tagOf(sema, user))) continue;
        needs_slot = needs_slot or graph.crossesSuspend(&emission_order.pos_of, def, user);
    }
    if (!needs_slot) continue;
    // ... type gate (below) ...
}
```

读法：

- **单位是“发射顺序里的一条寄存器值定义”**（`isRegisterValue`，排除 alloc、参数定义、容器、
  z 指令与终结符）。走查不记录的指令不会出现在 `order` 里，所以“定义有没有节点”不需要在这一层问。
- **判据是一条图查询**：`SuspensionGraph.classifySuspendCrossing(&pos_of, def, user) != .none`，
  `crossesSuspend` 是它的布尔形式。节点是 `EmissionOrder` 记下的发射序（`pos_of` 同时兼任“这条
  指令已落盘”），边是成员链与挂起点派生出来的，所以“读者在挂起之后”和“回边把读者带回挂起之后”
  由同一次查询回答；位置比较看不见后一种，早期实现的段号近似就是为了补它。
- **发射器不落指令的记录不算读者**：`emitsNothing`（`TagSets.emits_nothing`：`dbg_var_val`／
  `dbg_var_ptr`／`dbg_arg_inline`）的记录随展开一起被丢掉，没有消费者会读这种槽；`placeReads`
  与 `emitSpills` 跳过同一组 tag，参数侧的 `readerIsEmitted` 早就这么答。`countReads` 仍用较窄的
  `readsNothing`：它问的是“有没有别的消费者和直接投递竞争”，把内联参数记录算作竞争者是对
  那一问的保守答，两问两答而不是两套判据。
- **没有 `address_escape`**：值没有地址，没有“谁拿着它”的问题；它也不会经 holder 被读。
- **没有 `unmodeled_operands`/`missed_ref` 理由**：`buildUsersIndex` 在放置之前就跑完整张
  引用表，body 成员的操作数读不懂或漏报会让整个函数失败，而不是让某个值“多占一个槽”。
- **没有任何挂起点的函数不跑逐定义的循环**（`suspend_point_count == 0` 提前返回），所以
  `spills-placement` 也不会出现。

类型门槛只对“需要落槽”的定义生效：`noreturn` 直接以 `decodeAirFailure("spill-type")` 拒绝；
`void` 定义没有位可搬，读者里能命名它的只有发射器丢掉的记录（上一段已经跳过），所以走到这里是
`abortCompilation`——那是前端与走查对“什么是一个值”的分歧，不是槽请求；其余类型走标量、
指针与聚合的白名单（int/float 含 comptime 变体，bool/enum/error_set/pointer/optional/union/
struct/array/vector/error_union），白名单之外同样是 `spill-type` 失败，不静默留寄存器。

零宽定义拿不到槽：读者直接取该类型唯一的值，而零宽槽要付的 store/load 对是任何后端都无法
lower 的流量。

### 发射

`BodyPrologue.emitSpills` 在序言里**放下槽指针、造出 store**（但不落位）：`Emitter` 走到定义
本身时把 `store_by_def` 里的那条 store 紧跟定义之后放下（"while its value is in hand"），再把
每个读者的 load 插在读者之前：

```zig
const store = try self.writer.appendStore(slot_ptr.toRef(), def.toRef());
...
const crossing = self.graph.classifySuspendCrossing(&self.emission_order.pos_of, def, user);
if (crossing == .none) continue;
if (crossing == .back_edge) {
    log.debug("live-across-suspend: kind=spill use_inst={d} anchor={d}", .{
        @intFromEnum(user), @intFromEnum(def),
    });
}
if ((try self.loadRedirect(&spill_walker, user, def, def_ty, slot_ptr)).failureOrNull()) |failure|
    return .{ .failure = failure };
```

分析放进 `defs` 的每条定义的读者都必须在发射时改写，否则它会读"定义处那条 store 之前"的寄存器值；
两边用的是同一张 `users` 索引、同一组 `emitsNothing` 跳过和同一个 `classifySuspendCrossing`，一边分叉就是错值。
（`placeReads` 还跳过 `store_filled`：那种 store 的值已由子体的写出填好，不再落指令；
`analyzeSpills` 在计划表建好之前跑，看不到那张表，所以那里不可能有它的对应跳过。）

### 计数

```zig
if (session.spill.total_count > 0) {
    log.debug("spills-placement: total={d} frame={d} off_frame={d} frame_bytes={d}", .{
        spill_total, spill_frame, spill_total - spill_frame, spill_frame_bytes,
    });
}
```

- `total` 是**分母**：发射顺序提供的寄存器值定义数，包含没有读者的定义和零宽定义，不是"候选
  spill 数"。
- `frame` 是实际拿到槽的非零宽定义数；`frame_bytes` 是这些槽承载的类型字节和。
- `off_frame = total - frame` 是"没有槽"的计数：同 segment 留寄存器、没有读者、零宽定义都在这里面。
  它不是一种放置。
- 这行记在**落槽**的地方（`SlotLayout.init`），不记在 `analyzeSpills`：计划重建会用相等的集合
  重跑分析，记在那里会把同一个体数两次。
- 零宽定义在 `defs` 里但没有 `slot_of`；`emitSpills` 对它们走 `placeReads` 的单值路径。

## 5. 两侧的对照

> 下表是当时的对照；现行 locals 判据是 `LocalPromotionReason` 两条（见 `z-spec.md` §3.1），
> spills 判据是 `SuspensionGraph.classifySuspendCrossing`。表中“发布即进帧”与“屏障”也是当时的口径。

| 问题 | locals | spills |
|---|---|---|
| 决策单位 | `.alloc` 指令 | 寄存器值定义 |
| 默认值 | 帧 | 寄存器 |
| 留栈/留寄存器的条件 | 当时六条规则全不触发 | 没有更晚的读者、也没有回边携带 |
| 地址 | 有；当时口径是发布即进帧（与段无关） | 没有 |
| 引用完整性 | 开放（地址可流出）；看不见 ⇒ 进帧 | 封闭（操作数表）；漏洞 ⇒ 整个函数失败 |
| 零宽 | 进帧后仍占槽（地址稳定） | 不占槽 |
| 回边判据 | 有屏障（同 body 的 store） | 有屏障（单一定义） |
| 计数事件 | `alloc-placement` / `locals-placement` | `spills-placement` |
| 理由标签 | `LocalPromotionReason` 当时六个 | 无（只有布尔判定） |

两个"默认值相反"不是风格差异，而是引用集是否封闭的直接结果：local 的后续读者可以完全不以它
为操作数（`p = &x; yield; p.*` 里 `p.*` 只提到 `p`），所以只能在发布地址的那条指令上拦；
值的每个读者都必须在操作数表里，漏了就是走查自身的 bug，可以响亮拒绝。

## 6. 实测

### 6.1 读数怎么打出来

`log.debug` 默认**关闭**（`main.zig` 的自定义 `logFn` 要求编译时 `-Dlog` **且**
`--debug-log <scope>`），所以要看这些读数：

```bash
./zig build-exe tests/locals-var.zig -femit-bin=work/tmp/scratch/x \
    --debug-log z_lowering \
    2>&1 | grep -E 'local-promotion|alloc-placement|locals-placement|spills-placement'
```

输出形状：

```
debug(z_lowering): local-promotion: reason=different_segment
debug(z_lowering): alloc-placement: total=1 stack=0 frame=1 stack_bytes=0 frame_bytes=4
debug(z_lowering): locals-placement: total=2 direct=0 stack=1 frame=1 direct_bytes=0 stack_bytes=4 frame_bytes=4 frame_slots=1 max_slot_bytes=4
debug(z_lowering): spills-placement: total=9 frame=1 off_frame=8 frame_bytes=4
```

前三行取自 `tests/locals-var.zig`，最后一行取自 `tests/spill-min.zig`；数字随用例变，字段形状是契约。

所有 placement 事件都只在 `total > 0` 时打印（注释：**an event whose `total` is zero prints
nothing**），所以缺行按零读，聚合工具的分母是"带该事件的体"。字段顺序与逐条形义见
`docs/failure-handling.md`；每个 body 的打印顺序是 `alloc` → `call-result` → `value-container` →
`resume-value` → `loop-switch` → `locals` → `spills` → `frame-bytes` → `frame-padding`。

全量语料走矩阵入口：

```bash
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
python3 work/tools/instruments/frame-bytes.py
```

`frame-bytes.py` 的 `PROMOTION_RE = re.compile(r"local-promotion: reason=(\w+)")` 是**通配**抓取，
所以理由名改名后无需改工具；它还读 `locals-placement` 与 `spills-placement` 的总数/槽位行。工具
在 `frame == frame_slots`、`locals-placement.frame_bytes == frame-bytes: locals` 两处对不上时退出；
spill 侧只断言 `frame <= total`；`spills-placement.frame_bytes` 与帧表 `spills` 的字节对账不在工具里。

### 6.2 locals 侧的理由分布

**2026-10-27 抽样**（14 个含 suspend 的测试点）：`alloc-placement: total=33 stack=0 frame=33`；
分布 `loop_carried` 20、`different_segment` 10、`address_escape` 2、`no_segment` 1。
抽样只说明形状，不能当全语料分布。

**2026-11-04 全量放置读数**（631 例，`z_lowering` 日志）：`alloc-placement: total=460 stack=53
frame=407`，其中因 `address_escape` 进帧 **93 行 / 77 例**（目标面读数见 `docs/perf-baseline.md` §2.19）。
这一轮只记录了放置与 `address_escape` 的份额；本文没有一次覆盖全语料、按 reason 的完整分布。

### 6.3 spills 侧的按需比率

**2026-10-27**（`run-tests-1027-110039`）：

| 量 | 值 |
|---|---|
| `total`（发射顺序里的寄存器值定义） | **8,365** |
| `frame`（当时按 `defs.len` 计，零宽定义也在内） | **207（2.5%）** |
| `off_frame`（同 segment、无读者、零宽） | **8,158（97.5%）** |
| 覆盖 | 989 个 planned body / 552 例；993 帧 |

对照帧字节（同一轮）：`spills` 组 **1,260 B**（组和 12,207 的 **10.3%**，均帧 **1.3 B**），
即一个 spill 槽平均 ≈6.1 B。

**更近的水线**在 `docs/perf-baseline.md`：§2.14（2026-11-05，633 例）为 `total 8,647 / frame
211（2.4%）`，§2.16（638 例）为 `total 8,743 / frame 212（2.4%）`。语料在增长，绝对值不能与上表
混比；稳定的是比率——约 **2.4%** 的寄存器值定义需要槽。

**这个比率说明什么**：97.5% 以上的定义本来就不该有槽，线性判据把它们留在寄存器里；要在 spills
侧单独做复用，可赢的字节只有这 1,260 B 的一部分（跨组的复用上界见 §6.5）。反过来，这也说明
spill 不是"很少发生的工作"——`total` 是分母，`frame` 才是判定结果。

### 6.4 五类 local 存储的比率（2026-10-27，`run-tests-1027-115942`）

`locals-placement` 覆盖**全部**会要局部槽位的类别：

| 类别 | 总数 | 帧槽 | 未进帧 |
|---|---|---|---|
| `alloc-placement` | 437 | 391 | 46（栈驻留） |
| `call-result-placement` | 306 | 81 | 225（栈 177 + 直接 48） |
| `value-container-placement` | 109 | 43 | 66（栈） |
| `resume-value-placement` | 59 | 7 | 52（直接） |
| `loop-switch` 档（当时无独立事件） | 15 | 15 | 0（该轮只有帧） |
| **合计** | **926** | **537（58.0%）** | **389（42.0%）** |

那一轮 `loop-switch-placement` 还不是独立事件：15/15 是 `locals-placement` 合计（926/537）减去上面
四条事件线（911/522）的差额。今天它有自己的事件行。

对照帧字节（同轮）：`locals` 组 **3,753 B**（组和 12,207 的 **30.7%**，均帧 **3.8 B**），
即一个本地槽平均 ≈7.0 B。

**读法**：这一轮的 loop-switch 操作数还全在帧里；2026-11-05 起它们改走 entry-zone stack
（`frame=0` / `stack=17` / `23 B`，见 `docs/perf-baseline.md` §2.15），所以今天这一行会记在
`stack`。当前水线（§2.16）是 `locals-placement: total 979 / frame 521（53.2%）`，与上表的语料
不同，不能混比。

今天的一致性等式（`frame-bytes.py` 对账 `frame = frame_slots` 与 `frame_bytes = frame-bytes:
locals`；第一条是逐事件聚合的读法，最后一条不在工具里）：

```
locals-placement.total = alloc + call-result + value-container + resume-value + loop-switch
locals-placement.frame = frame_slots
locals-placement.frame_bytes = frame-bytes: locals
spills-placement.frame_bytes = frame-bytes: spills
```

### 6.5 槽位复用的上界：不做

每个需要槽的值各拿一个独立槽位（`appendLocalSlot`/`appendSpillSlot` 一次一个），完美复用
能省的上界是 `frame_bytes - max_slot_bytes`（每帧至少留一个槽）：

| 量 | 2026-10-27 读数 | 2026-11-05 水线（`perf-baseline` §2.14） |
|---|---|---|
| 上界 | **942 B**（494 body，均 1.91 B/body、**0.95 B/帧**） | **946 B**（1.80 B/body） |
| 0 或 1 个本地槽的 body | 398 / 494（**80.6%**） | 81.6% |

**结论：槽位复用不做**——上界已 <1 B/帧，真实收益更小（生命周期重叠、大小/对齐兼容只会继续压缩），
八成 body 连共享机会都没有。判词与重开判据在 `docs/closed-issues.md` 的「槽位复用
（`locals`／`spills` 共享槽）」行；本文不重开论证。

### 6.6 钉子

- `tests/frame-addr-taken-cross-suspend.zig`：裸指针（走段判据）、全局 holder、普通调用实参、
  整数往返四种地址发布形状。
- `tests/loop-carried-local.zig`：四个形状；其中条件写、跨 body 写，以及"同形双任务交替"的
  陈旧读见证（禁用回边子句后读到另一个任务的种子）。
- `tests/loop-carried-value-read.zig`、`tests/z-inst-slot-loop-carried.zig`：值与 z 指令槽的
  回边判据（注意前者实际承重的是 alloc 判据，容器判据是第二票）。
- spills 面：`tests/spill-min.zig`（标量跨一次挂起）、`tests/if-*-spill.zig`（分支臂）、
  `tests/switch-continue-spill-*.zig`（loop switch 与 spill 的交界）、`tests/comp-*spill*.zig`
  （compositor）。
- 投递放置的钉子（`zcall-result-placement`、`value-container-placement`、
  `resume-value-placement`、`loop-switch-stack-placement`）见 placement 家族一文与门
  `placement-reach`。

## 7. 诚实边界与旧目标

- **按需放置不是零收益，但也不是主战场**：2026-10-27 的 14 点抽样是 0/33 驻留，2026-11-04 的
  全量读数已是 `total=460 stack=53 frame=407`（栈驻留约 11.5%）。这个机制的价值是"不亏"而非
  "大赚"，它只在单段 local 上省字节；`loop_carried` 在抽样里占多数，说明"循环里的 local 基本都
  不驻留"是真实形状。
- **`address_escape` 的旧目标面（已落地）**：2026-11-04 的 93 行 / 77 例是旧判据的读数；
  2026-11-07 的地址闭包已落地，判词见 `docs/closed-issues.md` 的「局部地址放置」；2026-11-09 的
  CFG 判据把 `different_segment`／`loop_carried` 合并为 `crosses_suspend`。本文第 3 节是历史记录，
  现行规则见 `z-spec.md` §3.1 与 `LocalAddressFlow`。
- **spills 的比率低是分母的性质，不是"没有工作"**：`total` 包含所有寄存器值定义，绝大多数本来
  就不该有槽；`off_frame` 不是放置，别拿它当"栈放置"读。
- **本文没有全语料的按 reason 分布**：6.2 的抽样与 6.3/6.4/6.5 的读数各自标注水线；当前水线在
  `docs/perf-baseline.md`，不在这里复述。
- **槽位复用已实测否决**（6.5）：重开只认语料形状改变（出现大宗"多槽且槽宽差异大"的 body），
  不认更细的读数。

## 8. 源码锚点

- `EmissionOrder`：`recordBody`（body 成员与顺序）、`record`（`pos_of`／order）、`pos_of`、`users`。
- `decideLocalPlacement` / `LocalPromotionReason`：locals 的两条规则（`crosses_suspend`／
  `address_escape`）；不在走查里是内部不变量（abort）。
- `LocalAddressFlow` / `AddressState` / `classify` / `decide`：地址派生闭包与层 2 捕获上界。
- `SuspensionGraph.classifySuspendCrossing`：跨挂起判定（取代段号与回边子句）。
- `analyzeSpills` / `SpillPlan`：spill 集合、类型门槛与 `total_count` 分母。
- `emitSpills` / `store_by_def` / `loads_by_user`：store-at-def、load-at-reader 的发射。
- `SlotLayout.init`：放置决定与槽位分配；`reportPlacementCounts`：五类计数与 `locals-placement` 聚合。
- `FrameLayout.appendLocalSlot` / `appendSpillSlot`：`locals` 与 `spills` 两个帧组。
- `work/tools/instruments/frame-bytes.py`、`work/tools/gates/check-placement-reach.py`、
  `work/tools/gates/check-live-across-suspend-reach.py`：读数与钉读数的门。
