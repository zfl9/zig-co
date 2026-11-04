# z_lowering 的按需提升：`LocalPromotionReason` 六条规则

> 首版记录日期 2026-10-26；机制描述、术语与代码引用于 2026-11-04 按 HEAD `8d5349c9fbe0` 复核。
> 现行规则集是六条：首版记录里的 `station_arg` 已退役（地址发布规则覆盖其形状），`visitor` 与
> `use_shape` 已分别改名为 `unmodeled_operands` 与 `address_outlives_run`。§6 的比率按各自标注的
> 水线保留为测量记录；
> 2026-11-04 的全量放置读数见 §6.2 与 `docs/open-issues.md` §1.2。
> 本文回答一个问题：**locals 和 spills 是"无脑全量"提到 frame，还是按需？** 答案是按需，
> 且三个层面各有自己的判据。本文以 locals 侧为主线，因为它的判据最细（六条规则）。

## 1. 结论

**默认进 frame，证明得了才降到栈上。** 允许的方向只有一条：

```zig
for (tables.local_insts.items) |inst| {
    if (!try localStaysOnStack(...)) { log.debug("local-promotion: reason={s}", ...); continue; }
    try layout.local_stack.put(gpa, inst, {});   // 证明得了 ⇒ 栈
}
for (tables.local_insts.items) |inst| {
    if (layout.local_stack.contains(inst)) continue;
    const local_ty = dataOf(sema, inst).ty.childType(zcu);
    const slot = try frame.appendLocalSlot(gpa, local_ty.toIntern());  // 其余一律进 frame
}
```

**没有"没证明 → 栈"这个分支**，这不是风格问题：少给槽位会让 suspend 之后的读读到已被销毁的
存储（错误输出），多给只是浪费帧字节。所以每条规则都朝同一侧倒。

三个层面的按需入口：

| 层 | 函数 | 判据 |
|---|---|---|
| spill（值槽位） | `analyzeSpills` | 任一 use 满足 `use_seg > def_seg` 或 `useIsLoopCarried` |
| locals | `localStaysOnStack` | 六条 `LocalPromotionReason` 规则**全不触发** |
| value container / z 指令结果 | `valueContainerStaysOnStack` / `zInstReadsStayInRun` | 所有读都在产出它的那一 run 内 |

## 2. 先定义"段"（segment）

一切判据都建立在段上。

**suspend point（挂起点）= `z_yield` 或 `z_call`**（`OrderWalk.walk`）。`@spawn` **不是** suspend point
——它立即返回，父任务继续跑，所以不开新段：

```zig
.z_yield => { try self.record(inst); try self.suspend_points.append(self.gpa, inst); },
.z_call => {
    // A spawn's argument table is replaced by the child's entry call before the emitter
    // runs, and nothing suspends there: it is ordered like an ordinary member so its
    // arguments keep a position, and it opens no segment.
    try self.record(inst);
    if (!self.spawn_calls.contains(inst)) try self.suspend_points.append(self.gpa, inst);
},
```

段号的定义（`OrderWalk.record`）：

```zig
self.seg_of.set(inst, @intCast(self.suspend_points.items.len));  // 严格在它之前的 suspend point 数
```

```
段 0            段 1              段 2
────┬─────────────┬──────────────────┬─────
    @yield()      z_call(child)      ...
  x 定义/使用      x 定义/使用
```

**核心不变量**：`seg_of(a) == seg_of(b)` ⟺ a 和 b 之间没有挂起点 ⟺ 运行时从 a 到 b 的执行不会
被打断 ⟺ 栈上的地址在这期间一直有效。

六条规则里有五条是在给这个不变量打补丁 —— 补它**看不见**的情形：`no_segment`、
`unmodeled_operands`、`missed_ref` 补"分析自身能不能看见"，`loop_carried` 补"循环把执行带回挂起点
之后"，`address_outlives_run` 补"地址离开这条指令后，读它的存储不再以它为操作数"。只有
`different_segment` 是这个不变量的直接应用。

> 术语：首版把运行期挂起点叫 `station`；现行代码与 `docs/conventions.md` §8.1 统一用
> **suspend point**，`site` 只指识别期的记录（`CallSite`、`SpawnSite`、`YieldSite`）。

## 3. 六条规则

### ① `no_segment` —— 指令不属于任何被 survey 的 body

```zig
const local_seg = order_walk.seg_of.get(local_inst) orelse {
    promotion_reason.* = .no_segment;
    log.debug("local-no-segment: role=def tag={s} is_member={}", ...);
    return false;
};
```

use 侧同一个问题只记录、不立即返回：

```zig
const use_seg = order_walk.seg_of.get(user) orelse {
    if (first == null) {
        first = .no_segment;
        log.debug("local-no-segment: role=use tag={s} is_member={}", ...);
    }
    fired.insert(.no_segment);
    continue;
};
```

`seg_of` 是稀疏表，只有 `OrderWalk` 走过的指令才有段号。分段分析跑在发射之前，而发射器自己
会 append 一些 AIR 指令（装载/存放、入口区 alloca）—— 那些执行时不属于任何 body。

```zig
// 伪代码：发射器自己造的指令
const tmp = writer.appendLoad(ptr_to_x);   // 不属于任何被 survey 的 body ⇒ 无段号
```

⇒ 无法证明 ⇒ 回 frame。日志里的 `is_member` 把两种"没有段"分开：`false` 是 lowering 后来造的
stand-in（停车用的 store 就是这一类），`true` 是走查漏掉的 body 成员。

### ② `unmodeled_operands` —— 操作数枚举不出来

```zig
const refs = try walkInstruction(walker, user, .{ .find = local_inst });
if (!refs.ok) {
    if (first == null) first = .unmodeled_operands;
    fired.insert(.unmodeled_operands);
    continue;
}
```

`walkInstruction` 回答 `ok = false` 当它解不出这个 tag 的布局。"我读不懂它的操作数" ≠ "它没引用 x"。

### ③ `missed_ref` —— 有引用被写下来了，但扫描没报

`scanMissedRefs` 在 plan audit 时逐指令打标：这条指令的 payload 里含某个 AIR ref，而通用
walk 不会报告它。

```zig
if (!refs.found) {
    if (user_idx < missed_refs.len and missed_refs[user_idx]) {
        if (dataHoldsRef(sema, user, local_inst)) |word| {
            reportMissedRef(sema, user, local_inst, word);   // 报告
            if (first == null) first = .missed_ref;
            fired.insert(.missed_ref);
        }
    }
    continue;
}
```

这一条的措辞值得抄下来：**"the local still keeps its frame slot and the miss is reported instead
of being believed"** —— 报告归报告，槽位照给。② 是"看不懂"，③ 是"看懂了而且确实有引用，只是
我的一般扫描漏了"，后者是内部不变量破裂。`buildUsersIndex` 在建索引时已经对每个被标记的 body
指令拒绝，所以这段探针不在常用路径上；留着它是为了让那条"不可达"保持不可达。

### ④ `different_segment` —— 段号不同

```zig
if (use_seg != local_seg) {
    if (first == null) first = .different_segment;
    fired.insert(.different_segment);
}
```

```zig
zfn root() u32 {
    var x: u32 = 0;        // 段 0
    _ = @yield();          // 段边界
    return x;              // 段 1 ⇒ different_segment
}
```

**名字为什么是"不同"而不是"更晚"**：判据是 `!=`。发射顺序里 container 的 child body 先于其后
的成员落位，所以 use 可能落在**更早**的段号上，而它照样跨过了挂起点；只有"同段"是免费的。

### ⑤ `loop_carried` —— 循环把它带回到挂起点之后

段比较的盲区补丁，也是历史全量里触发最多的一条（`run-tests-0920-223756`：97 次 / 59 例）。

```zig
if (!suspendPointRunsAfterUse(order_walk, use_inst)) return false;              // 必要条件
return !isValueRedefinedBefore(sema, order_walk, cross_value, use_body, use_pos);  // 屏障
```

**盲区在哪**：循环头只写一次。

```zig
zfn root() u32 {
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

**屏障**的语义：循环体若在那次读**之前**重新写了这个值，读到的就是新值，旧存储不再被需要 ⇒
不必留槽。对 local 而言，只有**同一个 body 内**、位置在 read 之前的 `store`/`store_safe` 才算
重新建立；child body 里的写不算，因为它可能被跳过，跳过时槽里仍是挂起销毁前的值。注释把它写成
"the conservative side of the same question -- a re-established value costs frame bytes, while a
missed one is a read of storage the suspension destroyed"。

### ⑥ `address_outlives_run` —— 不是 plain access

```zig
fn localUseIsPlainAccess(sema: *const Sema, user: Air.Inst.Index, local_inst: Air.Inst.Index) bool {
    switch (tagOf(sema, user)) {
        .load, .dbg_var_ptr, .dbg_var_val => return true,
        .store, .store_safe => {
            // A store's data is { lhs = destination, rhs = stored value }, so writing through the
            // local is an access while storing the local itself publishes its address.
            const dest = dataOf(sema, user).bin_op.lhs.toIndexAllowNone() orelse return false;
            return dest == local_inst;
        },
        else => return false,
    }
}
```

白名单只有四项，且 `store` 带条件：

```zig
x = 5;          // store { lhs = alloc(x), rhs = 5 }  ⇒ plain ✓
p.* = 5;        // store { lhs = p,        rhs = 5 }  ⇒ address_outlives_run ✗  （别名写）
const q = &x;   // alloc 的地址离开本指令              ⇒ address_outlives_run ✗
_ = @atomicLoad(u32, &x, .monotonic);                  ⇒ address_outlives_run ✗
```

`store` 那个条件：第一个是"写我自己的家"，第二个是"有人拿着我的地址在写" —— 后者在挂起之后
写的就是别人的栈了。

规则判断的是**提到这个 local 的那条指令**，不是地址之后流向哪里。调用实参因此不是第二条通道：
`walkInstruction` 是 `visit` + `visitCallArgs`，普通调用的实参和 `@spawn` 实参元组里的 ref
都会作为 user 走到这里；只要那条指令不是 plain access，local 就进 frame。`@spawn`/`@resume`/
`@cancel` 把地址交给 drive 也一样：语言把该指针的可用性停在这次 drive 内（spec §6.7 第 8 条），
但放置比契约保守 —— 从 holder 之后读一次与 drive 内读一次在这里无法区分，而漏提升是静默错值。

atomic 家族的出局理由写在注释里，诚实得少见：**"reading its data layout would buy frame bytes in
a shape nobody writes, and the conservative side of on-demand promotion is to move the local into
the frame"** —— 不是不能做，是不值得做。

> 旧编号对照：首版的 ⑦ `use_shape` 现在叫 `address_outlives_run`（本节 ⑥）；首版的 ②
> `station_arg` 已退役，不再单独成条。

## 4. 判定顺序

```
① alloc 自己有没有段          → no_segment（立即返回）
② 逐条 user 扫：
     walk 弃权                → unmodeled_operands
     有未报告引用             → missed_ref
     user 没有段              → no_segment（记录）
     user_seg != alloc_seg    → different_segment
     循环携带                 → loop_carried
     不是 plain access        → address_outlives_run
③ 一条都没触发 ⇒ 驻留栈（`alloc-placement: total=<候选> stack=<驻留> frame=<进帧>`）
```

第一步**立即返回**；第二步起在循环里只**记录**（`fired.insert`），因为同一个 local 可能同时踩
好几条 —— 首因对外报告，其余进 `local-promotion-also:` 日志：

```zig
if (first) |reason| {
    promotion_reason.* = reason;
    var fired_it = fired.iterator();
    while (fired_it.next()) |hidden| {
        if (hidden == reason) continue;
        log.debug("local-promotion-also: inst={d} reason={s} also_reason={s}", ...);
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
| `unmodeled_operands` | 读不懂这条指令的操作数 |
| `missed_ref` | 读懂了、确实有引用，但一般扫描漏报了 |
| `different_segment` | 定义和使用之间有挂起点 |
| `loop_carried` | 没有挂起点，但循环把这次执行带到上一轮的挂起点之后 |
| `address_outlives_run` | 这次访问不是"读写我自己家"，而是地址离开或别名写入 |

前三条是**关于分析自身的怀疑**（能不能看见），后三条是**关于程序的判断**（看见了，安不安全）。
这条分界线也解释了为什么 `unmodeled_operands`/`missed_ref` 的日志那么啰嗦 —— 它们出问题意味着
分析有盲区，而不是程序有形状。

## 6. 实测

### 6.1 读数怎么打出来

`log.debug` 默认**关闭**（`main.zig` 的自定义 `logFn` 要求 `build_options.enable_logging` **且**
`--debug-log <scope>`），所以要看这些读数：

```bash
./zig build-exe tests/locals-var.zig -femit-bin=work/tmp/scratch/x \
    --debug-log z_lowering \
    2>&1 | grep -E 'local-promotion|alloc-placement|locals-placement'
```

输出形状：

```
debug(z_lowering): local-promotion: reason=different_segment
debug(z_lowering): alloc-placement: total=1 stack=0 frame=1 stack_bytes=0 frame_bytes=4
debug(z_lowering): locals-placement: total=2 direct=0 stack=1 frame=1 direct_bytes=0 stack_bytes=4 frame_bytes=4 frame_slots=1 max_slot_bytes=4
```

全量语料走矩阵入口：

```bash
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
python3 work/tools/instruments/frame-bytes.py
```

`frame-bytes.py` 的 `PROMOTION_RE = re.compile(r"local-promotion: reason=(\w+)")` 是**通配**抓取，
所以理由名改名后无需改工具；它还读 `locals-placement` 与 `spills-placement` 的候选/槽位行。

### 6.2 分布

**历史全量**（`run-tests-0920-223756`，497 例 / 895 帧；七条规则时代）：

| 理由 | 行数 | 例数 |
|---|---|---|
| `different_segment` | 163 | 94 |
| `loop_carried` | 97 | 59 |
| `address_outlives_run`（当时叫 `use_shape`） | 73 | 60 |
| `no_segment` | 26 | 24 |
| `station_arg` | 2 | 2 |

`station_arg` 已退役（地址发布规则覆盖其形状），现行为六条；上表只作历史读数，不能拿来当现行
规则集的分布。

**2026-10-27 抽样**（14 个含 suspend 的测试点）：`alloc-placement: total=33 stack=0 frame=33`；分布
`loop_carried` 20、`different_segment` 10、`address_outlives_run` 2、`no_segment` 1。

**当前全量放置读数**（2026-11-04，631 例，`z_lowering` 日志）：`alloc-placement: total=460
stack=53 frame=407`，其中因 `address_outlives_run` 进帧 **93 行 / 77 例**（见 `docs/open-issues.md` §1.2）。
这轮只记录了放置与 `address_outlives_run` 的份额，没有按 reason 重新分布；六条规则的完整 census
要等下一次带 `--debug-log z_lowering` 的全量运行。

### 6.3 三个隔离探针（一次性，`work/tmp` 已清理）

| 形状 | 读数（探针当时的事件名） |
|---|---|
| 同段，只 `load`/`print` 访问 | `alloc promotion: locals=1 stack_resident=1` ✅ 驻留 |
| **同段**，但一次 `@atomicLoad(&x)` | `reason=use_shape` ❌ |
| **同段**，但 `&x` 流向 spawn | `reason=use_shape`（`ref` 先命中）❌ |

现行事件名是 `alloc-placement: total=… stack=… frame=…`、`locals-placement: total=… direct=… stack=… frame=…` 与 `local-promotion: reason=…`；上表保留探针
当时的读数，没有重跑。

⇒ **"同段"是必要条件，不是充分条件。**

探针目录原本在 `work/tmp/framecensus/`，不属于长期证据；可长期引用的形状钉是
`tests/frame-addr-taken-cross-suspend.zig`（取址、全局 holder、普通调用实参、整数往返）与
`tests/loop-carried-local.zig`（环回携带与屏障）。

### 6.4 spills 侧的按需比率（2026-10-27，`run-tests-1027-110039`）

`spills-placement: total=<候选> frame=<槽位> off_frame=<未落槽> frame_bytes=<槽字节>` 把 spill 那一半的"按需"变成可量化的比率：

| 量 | 值 |
|---|---|
| 候选（有段、需要判定的寄存器值定义） | **8,365** |
| `frame`（当时按 `defs.len` 计） | **207（2.5%）** —— 零宽定义也计入；现行 `frame` 只数实际槽 |
| 同段留在寄存器 | **8,158（97.5%）** |
| 覆盖 | 989 个 planned body / 552 例；993 帧 |

对照帧字节（同一轮）：`spills` 组 **1,260 B**（组和 12,207 的 **10.3%**，均帧 **1.3 B**），
即一个 spill 槽平均 ≈6.1 B。

**判据价值**：槽位复用（`appendSpillSlot`/`appendLocalSlot` 一 def 一槽）若只针对 spills，上限
就是这 1,260 B —— 全帧的 10.3%，均帧 1.3 B；而 97.5% 的候选本来就没进帧，复用它们无从谈起。
要做复用，主战场是 `locals`（3,753 B / 30.7%），而 locals 侧的同形状"候选 vs 槽位"读数见 §6.5。

### 6.5 locals 侧的按需比率（2026-10-27，`run-tests-1027-115942`）

`locals-placement: total=<候选> direct=<直接> stack=<栈> frame=<槽位> direct_bytes=<直接字节> stack_bytes=<栈字节> frame_bytes=<槽字节> frame_slots=<字段> max_slot_bytes=<最大槽>`
覆盖**全部**会要本地槽位的阶梯，不只是 allocs：

| 阶梯 | 候选 | 槽位 | 未进帧 |
|---|---|---|---|
| `alloc`（`alloc-placement`） | 437 | 391 | 46（栈驻留） |
| 调用结果（`call-result-placement`） | 306 | 81 | 225（栈 177 + 直接 48） |
| 值容器（`value-container-placement`） | 109 | 43 | 66（栈） |
| resume 值（`resume-value-placement`） | 59 | 7 | 52（直接） |
| 循环 switch 操作数（`loop-switch-placement`） | 15 | 15 | 0（该阶梯只有帧） |
| **合计** | **926** | **537（58.0%）** | **389（42.0%）** |

对照帧字节（同轮）：`locals` 组 **3,753 B**（组和 12,207 的 **30.7%**，均帧 **3.8 B**），
即一个本地槽平均 ≈7.0 B。`locals-placement` 的 `frame` 必须等于 `frame_slots`，`frame_bytes` 必须等于
帧表 `locals`；工具在两处对不上时直接退出。

**这对槽位复用意味着什么**：spills 侧（§6.4）上限 1,260 B / 207 槽；locals 侧是 **537 槽 /
3,753 B** —— 复用若要做，规模在这里。但**本读数不回答"能省多少"**：复用需要槽位生命周期的重叠
信息（哪些槽的区间不相交），这一层还没有读数，不要拿槽位数当收益。

**一致性核对**（两处独立求和，2026-10-27 手工做过一次）：四条阶梯线的候选/槽位之和 = **911 / 522**；
`locals-placement` 合计 = 926 / 537；差额 **15 / 15** 恰好是循环 switch 那一档（没有单独的阶梯行，
且它只有帧档）。差额相等说明聚合没有漏掉第二个未登记的阶梯。

### 6.6 槽位复用的上界：942 B，不做（2026-10-27，`run-tests-1027-122644`）

`locals-placement` 补齐了 `frame_slots`／`frame_bytes`／`max_slot_bytes`，于是"完美复用能省多少"有了
**上界**：每帧至少留一个槽 ⇒ 省下 ≤ `frame_bytes - max_slot_bytes`。

| 量 | 值 |
|---|---|
| 上界（全语料 494 body） | **942 B** ＝ 均 1.91 B/body、**0.95 B/帧** |
| 0 或 1 个本地槽的 body | **398 / 494（80.6%）** |
| 槽数分布 | 0:145、1:253、2:63、3:24、4:3、5:2、8:1、10:1、16:1、30:1 |

**结论：槽位复用不做**（按实测否决，不是"以后再说"）。上界已 <1 B/帧，真实收益更小（生命周期重叠、
大小/对齐兼容只会继续压缩）；八成 body 连共享机会都没有。若重开，需要的证据是语料形状改变。

两处对账由 `frame-bytes.py` 内置（不符即退出）：`frame == frame_slots`（537/537）、槽字节 == 帧表
`locals`（3,753）。第三处"与四条阶梯线之和差 15/15（循环 switch 档）"是 §6.5 的手工核对，不在
工具里。

## 7. 诚实边界

- **按需放置不是零收益，但也不是主战场**：2026-10-27 的 14 点抽样是 0/33 驻留，2026-11-04 的全量
  读数已是 `total=460 stack=53 frame=407`（栈驻留约 11.5%）。这个机制的价值是"不亏"而非"大赚"，它只在单段 local
  上省字节；`loop_carried` 占多数说明"循环里的 local 基本都不驻留"是真实形状。
- **槽位不复用 —— 已实测否决（§6.6）**：`FrameLayout.appendSpillSlot`/`appendLocalSlot` 每个 def
  一个独立槽位。上界 `frame_bytes - max_slot_bytes` 全语料 **942 B（0.95 B/帧）**、八成 body 只有 0 或 1 个
  本地槽 ⇒ 不值得做；理由已从"没记录成决定"升级为"有上界的否决"。
- **spills 侧的比率已可量**（2026-10-27 起）：`analyzeSpills` 把候选数记进 `SpillPlan.total_count`，
  槽位落盘处打 `spills-placement: total=… frame=… off_frame=…`（**不在**分析处打：计划重建会用相等的集合
  重跑分析，打在那里会把一个体算两次）。全量读数见 §6.4：候选 **8,365** → `frame` **207（2.5%）**（历史口径，当时 `frame` = `defs.len`；现行 `frame` 是实际槽数）。
- 本文的六条规则描述针对 **locals**；`analyzeSpills` 用的是同一套段/循环判据，但规则集更小
  （只有 `use_seg > def_seg` 与 `useIsLoopCarried`，没有 `address_outlives_run` 那类形状检查）。
