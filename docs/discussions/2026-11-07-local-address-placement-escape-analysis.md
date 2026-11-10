# 局部放置：地址流、存储访问与逃逸判据

> **已被 `docs/discussions/2026-11-09-cfg-reachability-placement.md` 取代（2026-11-09）**：本文
> 的层 1（跨挂起）判据已被发射序控制流图取代。`seg_of`、`different_segment`、`loop_carried`、
> `useIsLoopCarried`、`suspendPointRunsAfterUse`、`isValueRedefinedBefore`、`localUseIsPlainAccess`
> 都只作历史名出现，不在代码里；现行判据是 `SuspensionGraph.separation`（层 1）与
> `LocalAddressFlow.classify`／`AddressState`（层 2 捕获上界）。本文仍有效的是层 2 的地址流模型、
> 分类表与 `classify` 的判定；`算法` 节里的 `seg_of`／`useIsLoopCarried` 是当时的层 1 实现，
> 不是现行代码；扩展 pass 时按 `docs/z-lowering-maintenance.md` 的变更面清单执行。
>
> 记录日期 2026-11-07；对象是 `src/z_lowering.zig` 的 `localPromotionReason`（当时叫
> `localStaysOnStack`）与 `LocalAddressFlow`。本文是设计记录，只作参考、**不作判据**；语义权威是
> `docs/z-spec.md`，判词在 `docs/closed-issues.md` 的「局部地址放置」条，纪律是
> `docs/conventions.md`。
>
> 当前水线与目标面：`alloc-placement: total=460 stack=53 frame=407`，其中
> `address_outlives_run` 93 行 / 77 例（2026-11-04 全量读数，631 例）。这些是**目标面**，
> 不是可回收收益；先导测量要先回答这 93 行里有多少是可追踪派生、多少是真逃逸。
>
> **落地读数（2026-11-07，657 例）**：`alloc-placement: total=494 stack=94 frame=400`；
> `address_outlives_run` 42 行 / 36 例。实现落在 `src/z_lowering.zig` 的
> `LocalAddressFlow`、`AddressState` 与 `classify`；新增 `local-derived-address-*`／
> `local-drive-arg-*`／`local-call-return-address` 六个钉子与门 `check-local-address-reach.py`。两处实现口径比设计稿更窄：① 派生指令本身与 alloc 隔着挂起时
> 按 `crosses_suspend` 进帧（`tests/zst-local-address.zig` 的零宽地址稳定性）；② Sema 把 slice
> 指针先 store 进一个临时 local 再 load，闭包把那个 local 记为地址 cell 并沿 load 继续追。
> 检查构建下 `@ptrFromInt` 带对齐 `bit_and`，非直接 bitcast，仍按整数丢失来源处理（进帧）。

## 目标与非目标

目标：把一个 `.alloc` 局部是否进帧，从“有没有一条 use 看起来像在发布地址”改成
“**沿可追踪地址派生收集到的真实存储访问，是否跨了挂起点**”。判据只影响放置，不改变
z 的语义：多给帧槽只是多几个字节，漏给才是静默错值。

具体要覆盖：

* `&x`、`x[i]`、`x[start..end]`、`&x.field`、一层 `@ptrCast` / `@alignCast`、
  `@fieldParentPtr`、optional / error-union 包装；
* `@intFromPtr` ↔ `@ptrFromInt` 的直接往返；
* tuple / struct / slice 这类**值级载体**，以及 `@spawn` / `@resume` / `@cancel` 的
  drive 实参；
* 同 run 且不被回边携带的派生访问留栈；访问跨挂起或被回边携带则进帧；
* 地址交给分析跟不上的持有者时仍然进帧。

非目标：

* 过程间分析。普通调用、`zcall` 的 callee 可能把指针存下来，仍按逃逸处理。
* 内存内容分析。任何把地址写进内存的 store 仍按逃逸处理；本设计不追“哪个 load 会再把它读出来”。
* 形式化的健全性证明。本文给的是工程上的封闭世界论证，保守边界写清楚即可。
* 改变帧版式、ABI、`Frame.locals` 组序或现有放置计数口径。

## 结论先行：当时的放置判据（层 1 已被取代）

对一个 `.alloc` 局部 `origin`：

1. `origin` 不在 order walk ⇒ 内部不变量破（`abortCompilation`），不是提升理由。
2. 从 `origin` 出发，沿**可追踪派生**与**值级载体**做闭包，得到所有“基于该局部的地址值”。
3. 对闭包中的每个 use 分类：
   * **access**：通过该地址读写 `origin` 存储；
   * **derive**：产生另一个基于 `origin` 的地址或载体；
   * **drive_arg**：交给 `@spawn` / `@resume` / `@cancel` 的全部用户操作数（首驱/init
     实参、allocator、allocation、ctx，以及 resume/cancel 的 lhs/rhs）；
   * **ignore**：debug、tag/len/predicate 读取等不访问存储、也不携带地址继续走的 use；
   * **escape**：其余一切。地址进了分析跟不上的持有者。
4. 对每个 access 与 drive_arg：
   * `seg_of(use) != seg_of(origin)` ⇒ `different_segment`，进帧；
   * 否则 `useIsLoopCarried(..., .local = origin)` ⇒ `loop_carried`，进帧。
5. 任一 escape ⇒ `address_outlives_run`，进帧。
6. 以上都没有 ⇒ 留栈。

关键变化：**derive 本身不是进帧理由**。`p = &x[i]` 只是产生了一个地址值；只有
`load p` / `store p, v` / `p[i]` 这类真正读写 `x` 存储的指令，才接受段与回边判据。
`address_outlives_run` 从“任何非 plain use”收窄为“地址逃逸到分析跟不上的持有者”。

一个需要写进 spec 的口径：**纯地址值的携带或比较不构成存储访问**。`p = &x[i]` 之后
只把 `p` 带过挂起、或只做 `p == q`，不提升；这类形状按现行 spec 仍是“栈地址跨 run
使用”的 UB，编译器不承诺其行为。若用户要求把地址值观察也作为提升理由，就加回一个
observation 类，代价是更多帧字节；本设计按“存储访问”的口径，不把它
作为默认判定。

## 为什么这是健全的：封闭世界别名论证

局部 `x` 的存储地址只有一条来源：`.alloc` 的引用本身。派生操作（字段、下标、切片、
指针运算、指针 cast、直接整数往返）产生的每个地址仍然基于 `x`。

如果整个函数里没有发生 escape，那么没有任何值把 `x` 的地址存进内存、交给未知 callee、
返回给调用者、交给 asm 或原子操作。于是：

* 内存里没有 `x` 的地址；
* 任何从内存 load 出来的指针都不可能指向 `x`；
* 外部代码也拿不到这个地址。

因此所有能访问 `x` 存储的指针，必然在从 `origin` 出发的派生闭包里。闭包里的每个
access 都接受段与回边判据后，栈上的 `x` 在其被访问的每个 run 里都还活着。反过来，
一旦某个地址逃逸，本设计不再声称知道谁会读它，直接进帧。

这条论证也是“把地址写进内存”必须 fail-closed 的原因：一旦 store 把地址写进内存，
后续 load 得到的是一个全新的 AIR 值，它不以 `x` 为操作数；没有内存内容分析就追不到。
当前 `localUseIsPlainAccess` 用“非 plain use”一刀切地覆盖了这一点，新设计把它收窄为
“真正的 store-of-address 才算逃逸”。

## 地址流模型

### origin 与地址值

`origin` 是一条 `.alloc` 指令。它的初值是 `.address`：该值本身就是 `origin` 的地址。

派生闭包里的值有两种形状：

```zig
const AddressState = union(enum) {
    /// The value itself is an address (a pointer, or an integer laundering one).
    address,
    /// The value is an aggregate/optional/error-union/slice carrying the address in
    /// some top-level field. `mask` is a one-level field bitset; saturated forms mean
    /// "any field may carry it".
    carrier: CarrierMask,
};
```

`CarrierMask` 是一级字段位图，用于 tuple/struct/union/array/vector 的构造与取字段：

* `aggregate_init` 的第 i 个元素把状态并进第 i 位；
* `struct_field_val` / `union_init` / `array_elem_val` 按字段号取出；
* `slice` / `array_to_slice` 只把指针放进“ptr”位；
* `wrap_optional` / `wrap_errunion_payload` 放进 payload 位；
* 嵌套聚合、动态下标、字段数超过位图容量时饱和成“任意字段”，宁可多进帧。

`carrier` 只影响“字段提取是否还带着这个 origin”，不改变 access 判据：任何基于
origin 的地址，无论指到哪个子对象，load/store 都是对 origin 存储的访问。

### use 分类

`classifyAddressUse(sema, user, tracked_value, state)` 是唯一的分类点。它必须回答：

* 这个 use 把 `tracked_value` 放在什么角色上？
* 产生的新值是什么状态（如果有）？
* 是 access、drive_arg、ignore，还是 escape？

分类表按“角色”组织，不按上游 tag 的分组组织。任何不在表里的 tag 且带 tracked 操作数，
一律 **escape**（fail-closed），而不是猜它安全。

## 分类表

### 派生与载体（derive）

| tag / 形状 | tracked 操作数 | 结果 |
|---|---|---|
| `ptr_add`, `ptr_sub` | 指针基址 | pointer |
| `ptr_elem_ptr`, `slice_elem_ptr` | 指针/切片基址 | pointer |
| `struct_field_ptr`, `struct_field_ptr_index_0..3` | 聚合指针基址 | pointer |
| `field_parent_ptr` | 字段指针 | pointer |
| `optional_payload_ptr`, `optional_payload_ptr_set` | optional 指针 | pointer（`_set` 另记 access） |
| `unwrap_errunion_payload_ptr`, `errunion_payload_ptr_set` | error-union 指针 | pointer（`_set` 另记 access） |
| `ptr_slice_ptr_ptr`, `ptr_slice_len_ptr` | slice 指针 | pointer |
| `slice_ptr` | slice 载体 | pointer（ptr 位） |
| `array_to_slice` | 数组指针 | slice 载体（ptr 位） |
| `slice` | 指针 | slice 载体（ptr 位；len 若 tracked 则 escape） |
| `bitcast`, `addrspace_cast` | pointer ↔ pointer / pointer ↔ integer / pointer ↔ optional-pointer | 按结果类型继续为 address 或 carrier；其他结果类型 escape |
| `wrap_optional`, `wrap_errunion_payload` | payload 值 | carrier（payload 位） |
| `optional_payload`, `unwrap_errunion_payload` | carrier | 按结果类型取 payload 位 |
| `aggregate_init` | 各元素 | carrier（逐元素位） |
| `union_init` | payload | carrier（字段位） |
| `struct_field_val` | carrier | 按字段号取；字段是聚合则饱和为该字段“任意” |
| `array_elem_val` | 数组 carrier | 元素位；下标若 tracked 则 escape |
| `select` | 两个值操作数 | 合并为 address / carrier；条件若 tracked 则 escape |
| `br` | 操作数 | 把状态合并进 `block_inst` 容器 |
| `switch_dispatch` | 操作数 | 把状态合并进 `block_inst`（loop switch） |
| `loop_switch_br` | 初始操作数 | 把状态合并进该 loop switch 容器 |

`ptr_add` / `ptr_elem_ptr` / `slice_elem_ptr` 的 offset / index 操作数如果本身就是 tracked
地址（例如 `@intFromPtr` 结果被拿来做下标），按 escape 处理：地址进入了整数算术，
分析不再声称能追踪。

### 存储访问（access）

| tag / 形状 | tracked 角色 | 说明 |
|---|---|---|
| `load` | 指针操作数 | 读 origin 存储 |
| `store`, `store_safe` | 目标指针 | 写 origin 存储；**值操作数 tracked ⇒ escape** |
| `ptr_elem_val`, `slice_elem_val` | 基址 | 直接元素读；不是 `load`，但同样是存储访问 |
| `memset`, `memset_safe` | 目标指针 | 写 origin；值/长度 tracked ⇒ escape |
| `memcpy`, `memmove` | 两个指针操作数 | 源与目标都是访问；长度 tracked ⇒ escape |
| `vector_store_elem` | vector 指针 | 写 origin；元素/下标 tracked ⇒ escape |
| `set_union_tag` | union 指针 | 写 tag 是存储访问 |
| `optional_payload_ptr_set` | optional 指针 | 写 tag 是访问；结果指针同时 derive |
| `errunion_payload_ptr_set` | error-union 指针 | 写 tag 是访问；结果指针同时 derive |

`store` 的“值操作数 tracked ⇒ escape”包括把 `&x` 写进 `x` 自己（自引用）：当前实现
本来就对字段指针 store 判 `address_outlives_run`；新实现保持这条保守边界，不做内存内容
追踪。将来若要优化“同 run 自引用对象留栈”，需要另做“内存里哪些字段存了哪个 origin”的
分析，不能只靠本条；本项未采纳，不登记为待办。

### drive 实参（drive_arg）

`@spawn` / `@resume` / `@cancel` 是**同步 drive 原语**：它们在 caller 的当前调用栈上执行目标
task，目标 task 在本次 drive 内对 `&local` 的访问是安全的；本次 drive 结束后再访问同一地址
是 UB（spec §6.7 第 8 条）。因此，这些原语求值出的、携带 local 地址的用户操作数一律归为
**drive_arg**，**不是 escape**。它们和 access 一样只过层 1 的 run/可达性判据：只要 drive 与
origin 在同一个 run，且不被回边带过挂起点，origin 就可以留栈。

| 形状 | 说明 |
|---|---|
| `@spawn` 首驱 inner call 的实参表 | 参数值按值写入 child frame；其中指向 caller local 的指针目标在后续 run 再访问是 UB |
| `@spawn` 的 `init_args` 尾表 | init 在首次 drive 前同步执行；若 init 把指针存进 ctx，后续 run 使用是 UB |
| `@spawn` 的 `allocator` | 只在本次 spawn 的分配调用中使用；后续 `Task.free` 是用户侧调用，另行受普通调用判据约束 |
| `@spawn` 的 `allocation` | 承载 task head/frame 的内存；若它指向 caller local，后续 run 访问 task head/frame 是 UB；稳定堆分配则正常存活 |
| `@spawn` 的 `ctx_value` | 值内联写进 task head；后续 run 读 ctx 本身安全，但其中指向 caller local 的指针字段后续使用是 UB |
| `@resume` / `@cancel` 的 `rhs` | 值写入 `state.resuming` 的 ResumeArg，只在本次 drive 内有效；后续 run 使用是 UB |
| `@resume` / `@cancel` 的 `lhs` | 任务句柄；句柄指向 task head，不是 caller local。读一个保存句柄的 local 是 access；若 head 在 caller local allocation 中，后续 run 使用是 UB；直接以 tracked 地址作句柄则按 drive_arg |

`@spawn` 的 `entry` / `init_fn` 是函数指针，不携带 local 存储地址；读取保存它们的 local 是
普通 access。`@spawn` 首驱 inner call 不是 body member，它的实参表不在 `users` 索引里，由
`checkSpawnArgs` 单独检查；其余操作数在 `z_spawn` 的 extra 里，按正常 use 分类即可。

这里的“放置到稳定内存”是**浅拷贝**语义：spawn 把 `ctx` 和实参的**值**写进 task head 或
frame 槽；`allocation` 是承载 task head/frame 的内存，`allocator` 只在分配调用中使用，不写入
task。如果 `allocation` 来自稳定堆，槽本身随 task 存活，但槽里的指针仍指向原对象，不会把
被指向的 caller local 一起搬走。`ctx` 的值内联进 task head，其中的指针字段同样只是被复制。
`allocator` 的实现若把 `self` 保存到本次 drive 之后，那是分配器自己的逃逸；编译器同样不为它
延长 caller local 的寿命。

因此“之后不会再访问”不是编译器的保证，而是 spec 把之后的访问定为 UB；分析只按这个契约
放行，不延长任何被指向对象的寿命。

drive_arg 仍然要过 run/可达性判据：drive 在 caller 的当前 run 内执行；若它和 origin 不同 run，
origin 的栈存储已经不在了，必须进帧。

### ignore

这些 use 只读 tag/长度/谓词，不通过地址读写 origin 存储，也不把地址继续携带到别的值：

* `dbg_var_ptr`, `dbg_var_val`, `dbg_arg_inline`：只进调试信息；
* `is_null`, `is_non_null`, `is_null_ptr`, `is_non_null_ptr`；
* `is_err`, `is_non_err`, `is_err_ptr`, `is_non_err_ptr`；
* `cmp_*` 比较；
* `get_union_tag`, `slice_len`；
* `prefetch`（不构成可观察的存储读写）。

这些形状在跨挂起后仍可能观察到一个过期的地址值；按本文的“只认存储访问”口径，它们不提升。
若将来要恢复“地址值观察也提升”，把上述集合改成 observation 并接受与 access 相同的
run/可达性判据即可；本项未采纳，不登记为待办。

### escape（fail-closed）

除 derive/access/drive_arg/ignore 之外，带 tracked 操作数的 use 一律 escape。最重要的有：

* 普通 `call*`，`z_call`：callee 可能保存指针；`zcall` 还会让 caller 挂起。
* `ret`, `ret_safe`, `ret_load`：返回地址给调用者。
* `store`/`store_safe` 的值操作数；任何把地址写进内存的 store。
* `assembly`：不透明，可能读写任意内存。
* `atomic_load` / `atomic_store_*` / `atomic_rmw` / `cmpxchg_*`：本落地按保守边界整体当 escape；若以后测量证明值得，可把 atomic load/store 建模成 access。
* `memset` / `memcpy` 的值或长度操作数；`vector_store_elem` 的元素/下标。
* `intcast`, `trunc`, 指针/整数算术、浮点互转、位运算等丢失来源的整数操作。
* 未知 tag，或分类函数读不懂的 payload。

`@intFromPtr` / `@ptrFromInt` 本身是 `bitcast`，属于 derive；但一旦 integer 进入上述
丢失来源的操作，就按 escape。

## 算法

### 建立一次性的输入

在 `SlotLayout.init` 的局部放置之前：

* `order_walk.users` 已经由 `buildUsersIndex` 建好；它按 body member 的 operand walk
  给出反向边。`buildUsersIndex` 同时保证了 body 内每条指令的操作数都枚举完整，否则整个
  函数在放置之前就失败。因此地址流只消费这张索引，不再对每个 use 重跑 `find` 走查。
* 收集 `z_spawn` 首驱实参表。`buildUsersIndex` 故意不收录 inner call（它不是 body member），
  所以 `@spawn(..., .{&x})` 的实参不会出现在 `users` 里。必须单独解码
  `Air.ZSpawn.first_call` 指向的 `.call` 的实参表，并在每个 origin 的闭包完成后检查这些
  实参的状态；它们按 drive_arg 处理，sink 的段号取 `z_spawn` 的段号。
* 不持有跨 AIR append 的切片：用 offset handle 或在没有 append 的窗口内解码
  `air_extra`；这与 `conventions.md` 的 `air_extra` 借用纪律一致。

### 每个 origin 的闭包

```zig
fn localStaysOnStack(origin) !bool {
    const origin_seg = order_walk.seg_of.get(origin) orelse {
        reason = .no_segment;
        return false;
    };

    var flow = LocalAddressFlow.init(sema, order_walk, spawn_sites);
    defer flow.deinit();
    try flow.seed(origin, .address);

    while (flow.pop()) |node| {
        var users = order_walk.users.usersCursor(node.value);
        while (users.next()) |user| {
            if (!order_walk.seg_of.contains(user)) {
                flow.note(.no_segment, user);
                continue;
            }
            const use = try flow.classify(user, node.value, node.state);
            if (use.escape) flow.note(.address_outlives_run, user);
            if (use.access) flow.checkRun(user, origin_seg);
            if (use.drive_arg) flow.checkRun(user, origin_seg);
            if (use.derive) |derived| try flow.merge(derived.value, derived.state);
        }
    }

    // z_spawn 的 allocator/allocation/ctx/init_args 已在 users 里，按 drive_arg 处理；
    // 首驱 inner call 的实参表不在 users 里，所以单独扫。
    try flow.checkSpawnArgs(origin, origin_seg);
    return flow.decide();
}
```

`checkRun` 只对 access/drive_arg 做两件事：

```zig
if (order_walk.seg_of.get(use) != origin_seg) note(.different_segment, use);
else if (useIsLoopCarried(order_walk, use, .{ .local = origin })) note(.loop_carried, use);
```

`useIsLoopCarried` 的屏障暂时沿用现有 `.local` 形式：只有同一个 body 里、位于读之前的
直接 `store` 才算重新建立。派生 store 不当作屏障，因此可能多进帧；这是安全方向，后续
若要做路径敏感屏障再扩展。

### 状态合并

* `address` 与 `address` 合并为 `address`；
* `carrier` 与 `carrier` 按字段位 OR；任何“任意字段”饱和态吸收其他状态；
* `address` 与 `carrier` 冲突 ⇒ escape（一个值不可能同时是标量地址和聚合载体；这通常
  意味着分类或 payload 读错了，保守进帧）；
* 合并出新状态才把目标重新入队；否则闭包终止。

### 违规记录的优先级

`LocalPromotionReason` 现在是两条，语义是：

* `address_outlives_run`：任一 escape；
* `crosses_suspend`：access/drive_arg 与 origin 不在同一个 run（含回边携带）。

漏参考与读不懂的操作数不是 reason：`buildUsersIndex` 在放置前就拒绝整个 body
（`emit-verify-missed-ref`／`operand-walk`）。origin 或闭包中的值不在 order walk 里也不是
reason：那是 body 收集与走查不一致的内部不变量，`abortCompilation` 报 ICE。

reason 取所有违规中 **use 指令号最小** 的那一条，保证日志稳定；同一条 use 同时命中
escape 与层 1 判据时，escape 优先（它无条件进帧）。其余命中仍走
`local-promotion-also:`，与今天一致。

### 复杂度

每个 origin 的闭包只沿 `users` 边访问可达值一次；合并状态可能带来少量重复入队。
总代价是 `O(sum_over_origins(reachable_edges))`，通常远小于今天的
`O(locals × air_len)` 全指令扫描。`spawn` 实参检查是 `O(#spawn_sites × #origins)`，
两者都很小；如果测量发现热点，再把 spawn 实参反向索引或把多个 origin 的位图合并。

## 特殊形状

### `x[i]`、`x[a..b]`、`&x.field`

* `&x.field` 是 `struct_field_ptr`（或 index 变体），结果是 pointer。
* `x[i]` 可能是 `ptr_elem_ptr` + `load`，也可能直接是 `ptr_elem_val`；前者 derive 后
  access，后者直接 access。
* `x[a..b]` 通常是 `slice` / `array_to_slice` 产生 slice 载体，随后
  `slice_elem_ptr`/`slice_elem_val` 访问；只要不把这个 slice 值 store/传参/返回，就追得到。
* `@ptrCast` / `@alignCast` 只改变指针类型，仍是同一个地址。

### optional / error-union / tuple / slice 载体

这些是**值级**载体，不是内存：

```zig
var x: u32 = 1;
const opt: ?*u32 = &x;   // carrier(payload)
if (opt) |p| p.* = 2;    // optional_payload -> address; store -> access
```

如果 `opt` 被 store 到别的存储、传给普通调用或返回，则 `&x` 逃逸，`x` 进帧。
这是有意的：没有内存内容分析，不能追“之后哪个 load 会把 `opt` 读出来”。

### `@intFromPtr` / `@ptrFromInt`

Sema 把两者都落成 `bitcast`：pointer → integer，integer → pointer。`bitcast` 在结果类型
是 pointer/integer/optional-pointer 时保留 provenance，所以直接往返可追：

```zig
const i = @intFromPtr(&x);
_ = @yield();
const p: *u32 = @ptrFromInt(i);
p.* = 9;                  // access in a later segment -> x promoted
```

中间出现 `intcast`、`trunc`、加减、位运算、浮点互转等，按 escape 处理；直接往返之外的
整数算术不声称可追。

### 自引用与写内存

```zig
var node: Node = undefined;
node.prev = &node;        // store 的值是 tracked address -> escape
```

即使目标 `node.prev` 在 `node` 自己内部，也按 escape 处理。原因不是 store 目标，而是
“地址进了内存”：之后 `const p = node.prev; ...; p.val` 可能从一个不以 `node` 为操作数的
load 得到 `&node`。当前实现对字段指针 store 也是进帧；新设计保持这个保守边界，不把
“同 run 自引用对象留栈”作为本轮目标。

### `@spawn` / `@resume` / `@cancel`

```zig
var x: u32 = 5;
const t = try @spawn(alloc, child, .{&x});  // same segment as x
while (t.state == .yielded) @resume(t, .{}); // drive it inside this run
const got = x;                               // same segment as the spawn
_ = @yield();                                // x is not accessed after this
return got;                                  // return the copy, not x
```

`&x` 经 `aggregate_init` → `struct_field_val` 进入 inner call 的实参表；这张表不在
`users` 索引里，所以由 `checkSpawnArgs` 单独检查。sink 是 `z_spawn`，要求它和 `x`
同 run 且不被回边携带。满足时 `x` 可以留栈；子任务在后续 run 再读该指针是 spec 的
UB，不写断言。

`@spawn` 的 `allocator`、`allocation`、`ctx_value`、`init_args` 与 `@resume`/`@cancel`
的 `rhs` 是同一类 drive 实参，不是 escape。`@resume`/`@cancel` 的 `lhs` 是任务句柄；
读取保存句柄的 local 是 access，不按 escape。`entry`/`init_fn` 是函数指针，不是 local
存储地址。

### 普通调用、`zcall`、返回

* 普通 `call`：callee 可能保存指针，且没有过程间分析 ⇒ escape。
* `zcall`：caller 会在调用点挂起，子帧还可能持续存在 ⇒ escape。
* `return`：调用者持有地址 ⇒ escape。
* `@memcpy` 的指针操作数是 access；如果它拷贝的字节里含有某个 origin 的地址，那个地址
  在更早进入源内存时已经按 store-of-address 的 escape 规则进帧了。

普通调用返回指针时，escape 的是**被取址的对象**，不是那个指针变量：

```zig
fn identity(p: *T) *T { return p; }

var obj: T = .{};
const p = identity(&obj);   // &obj 进了普通调用 -> obj 进帧
_ = @yield();
return p.*;                 // p 的值跨挂起 -> p 自己走值放置/spill
```

`obj` 的地址可能被 callee 保存，也可能被原样返回；没有过程间分析就只能按 escape
处理。`p` 是一个跨挂起存活的指针值，它由值容器/spill 放置负责，和 `obj` 的 `alloc`
判据是两件事。

### 循环与回边

```zig
var x: u32 = 0;
var round: u32 = 0;
const p = &x;
while (round < 4) : (round += 1) {
    p.* += 1;              // access in the loop body
    _ = @yield();          // back edge carries the next iteration past this suspend
}
```

段号比较看不出回边；`useIsLoopCarried` 对每个 access/drive_arg 仍然要跑。今天的屏障只认
同一个 body 里的直接 `store`，派生 store 不当作重新建立；这是安全方向，可能多进帧。
`tests/loop-carried-local.zig` 的四个形状继续作为钉子。

### 零宽局部

零宽 local 的地址仍可观察，现有规则是：留栈则不建帧槽，进帧则仍占一个零宽字段以保持
地址稳定。本设计不改变这条；只是“地址有没有逃逸/被跨段访问”的判据变了。

## 代码落点

保持变体逻辑集中在 `src/z_lowering.zig`，不新增上游文件、不改 `FrameLayout`：

* 新增一个私有结构 `LocalAddressFlow`（名字可按实现再收口），放在
  `localStaysOnStack` 附近。它持有状态表、worklist、spawn 实参句柄和违规记录。
* `localStaysOnStack` 的签名改为接收 `order_walk` 与预先解码的 spawn 实参句柄；
  不再为每个 use 调用 `walkInstruction(..., .find)`。完整性仍由 `buildUsersIndex` 承担。
* 删除或收窄 `localUseIsPlainAccess`：它的“plain access”概念被 `classifyAddressUse`
  的 access/derive/ignore 取代。若保留函数名，必须让它只回答“这个 use 是否是对
  tracked 地址的存储访问”，不再承担“地址有没有发布”的全集判断。
* `LocalPromotionReason.address_outlives_run` 的 doc 改成“地址到达了分析跟不上的持有者”，
  不再写“任何非 plain use”。
* `SlotLayout.init` 的调用点只多传 spawn 实参句柄；帧组、槽分配、`redirectUses`、
  `emitSpills` 都不变。

本分析不新增用户可见拒绝：分类读不懂、payload 不完整或状态冲突都收敛为 escape/进帧；
内存不足按现有 `Zcu.SemaError` 向上传播。这样地址分析的任何保守缺口都只表现为更多帧字节，
不会把一个合法程序变成编译错误。

## 测量先导（不改放置）

先只加诊断，不改判定：

1. 在现有 `localStaysOnStack` 判定 `address_outlives_run` 的位置，临时打印每条触发 use 的
   `tag`、它属于派生/载体/调用/存储/返回/asm/atomic/drive/unknown 的哪一类；确认日志
   只在 `--debug-log z_lowering` 下出现。
2. 用当前编译器跑全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`，
   分别按“行数”和“用例数”统计 93 行 / 77 例的组成。
3. 记录：可追踪派生、值级载体、drive 实参、真逃逸、未知 tag 各多少；据此决定核心闭包
   是否需要一次做完载体，还是先只做 scalar 派生。
4. 临时诊断在核心落地前删除；留给历史的读数写进本文或 `docs/perf-baseline.md`，
   不靠 `work/log` 长期保存。

## 落地与对照

核心闭包落地时，先让新分析**只记录决策、不改变放置**，与旧判定同跑全量：

* `old=stack, new=frame`：每一条都要能解释。若来自“派生 store 不当屏障”“atomic/asm
  本来就没建模”等已知保守边界，记录；若是分类表漏了一个安全 use，补分类。
* `old=frame, new=stack`：这些是候选收益。每条都要有形状测试；没有测试的候选不进
  默认路径。
* `old=stack, new=stack` 与 `old=frame, new=frame` 用来确认没有把两边的判定写反。

对照通过后再切换判定。切换后的验收：

* `./work/run-tests.sh` 全量 Debug；
* `./work/run-reject.sh` 全量；
* `./work/gates.sh` 全量；
* `./work/run-unit.sh`；
* 至少一次 ReleaseFast 里程碑读数；
* `frame-bytes.py` 的帧字节、`alloc-placement` 的 stack/frame、`local-promotion` 的
  reason 分布与基线对照，读数追加到 `docs/perf-baseline.md`。

## 测试与门

新增正例（已落地）：

* `tests/local-derived-address-same-segment.zig`：下标、字段、切片、`@ptrCast`、
  直接 `@intFromPtr` 往返都在同一 run 访问；`alloc-placement` 应为 `stack`，值必须对。
* `tests/local-derived-address-cross-segment.zig`：同形状的访问落在 `@yield` 之后；
  `alloc-placement` 应为 `frame`，值必须对。
* `tests/local-derived-address-loop-carried.zig`：派生访问在循环里被回边带到挂起点之后；
  `frame`，并让 `crosses_suspend` 理由与 `live-across-suspend: kind=local` 可观测。
* `tests/local-drive-arg-same-run.zig`：`@spawn(..., .{&x})`，子任务只在本次 drive 内读；
  `stack`，值必须对。
* `tests/local-drive-arg-cross-segment.zig`：`x` 在 `@yield` 前声明、spawn 在之后；
  drive 实参与 origin 不在同一 run ⇒ `frame`，值必须对。
* `tests/local-call-return-address.zig`：普通 `fn identity(p: *T) *T` 返回 `&obj`，
  `@yield` 后读返回值；`obj` 必须是 `frame`（普通调用 escape），返回值指针自身按值放置；
  值必须对。
* 可选（未加入语料，不构成待办）：`tests/local-address-memory-builtin.zig`：`@memset`/`@memcpy`
  通过派生指针在同一 run 内访问，验证内存内建被当作 access 而不是 escape。

保留用例（已落地）：

* `tests/frame-addr-taken-cross-suspend.zig` 四形状仍绿：裸指针跨挂起访问、全局 holder、
  普通调用实参、整数洗白都进帧；测试头部的说明要从“取址本身即进帧”改成“跨挂起访问/
  逃逸进帧”。
* `tests/loop-carried-local.zig`、`tests/selfref-*.zig`、`tests/addr-local.zig`、
  `tests/locals-*.zig`、`tests/zcall-*` 与 `tests/spawn-*` 全量绿。

新增门（已落地）：

> 下面是落地时的清单；六个钉子和门都已落地。门的**现行**断言不再含 `different_segment`／
> `loop_carried`：它读 `crosses_suspend` 与 `address_outlives_run`（见
> `work/tools/gates/check-local-address-reach.py`）。本节其余句子保留当时的口径。

* `work/tools/gates/check-local-address-reach.py`：运行上述 `local-derived-address-*`／
  `local-drive-arg-*`／`local-call-return-address` 用例，
  按 `alloc-placement` 的精确计数断言 `stack` / `frame` 仍被命中；再断言
  `local-promotion: reason=crosses_suspend` 与 `address_outlives_run` 都命中。门只证明
  “判据可达且放置对”，不替代值断言。
* 现有 `placement-reach`、`live-across-suspend-reach`、`frame-bytes.py` 不改口径；
  新门与它们并列，注册进 `work/gates.sh`。

单测：

* `AddressState` 的合并/字段提取/饱和规则；
* `classifyAddressUse` 对代表 tag 的角色表（store 的 dest/rhs、bitcast、slice、
  `z_spawn` 的 init arg / allocator / allocation / ctx、`z_resume` 的 rhs 与 lhs）；
* 分类表 fallback：未知 tag 带 tracked 操作数 ⇒ escape。

## 文档同步

实现落地时同一批改：

* `docs/z-spec.md` 的帧层地址发布判据：按“地址派生闭包 + 同 run 存储访问判据 + escape”重写；
  “关键不变量”里的地址稳定性句子收窄为“跨 run 的存储访问非法；纯地址值携带/比较不在
  编译器保证内”；§6.7 第 8 条的“放置不承诺与契约一致”改为“drive_arg 按本次 drive
  的 run/可达性判据放置，跨 run 访问仍是 UB”。
* `docs/discussions/2026-10-26-promotion-and-spill-on-demand.md`：把“今天的
  `address_outlives_run`”描述换成新判据，删掉“目标面”措辞。
* `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` 的
  `address_outlives_run` 保守面一节：改成已落地的派生/访问判据。
* `docs/discussions/2026-10-26-self-referential-locals-across-suspend.md`：自引用对象
  跨挂起仍在帧；说明“地址写内存仍按 escape”，不把“取址本身”作为唯一理由。
* `docs/glossary.md`：如新增 `origin`、`derived address`、`carrier`、`drive argument`
  等术语，按术语表规则登记；若只是局部实现词，不登记。
* `docs/open-issues.md` / `docs/closed-issues.md`：验收全部满足后已移入 `closed-issues.md` 的「局部地址放置」条。

## 风险与对策

| 风险 | 对策 |
|---|---|
| 漏掉一条 access 路径，导致栈局部跨挂起被写/读 | 分类表 fallback 一律 escape；`users` 索引完整性由 `buildUsersIndex` 保证；未知 tag 不猜安全 |
| 派生 store 当屏障造成错误的回边判定 | 本轮不把派生 store 当屏障，保守进帧；路径敏感屏障未采纳，不登记为待办 |
| `@spawn` 首驱实参不在 `users` 索引里 | 单独解码 `first_call` 实参表，按 drive_arg 检查段与回边 |
| 自引用/写内存的地址被 load 后再次使用 | 任何 store-of-address 都 escape；不做内存内容追踪 |
| 整数算术洗掉 provenance | 只有直接 `bitcast` 往返可追；其他整数操作 escape |
| atomic/asm 本身就能存指针 | 整体 escape；等测量证明值得再建模 |
| 多 origin/字段位图导致编译期变慢 | 闭包只走可达边；先导测量与切换后的全量编译时间对照；必要时把 spawn 实参索引化 |
| 新的 reason 分布让旧工具误读 | 保留 `LocalPromotionReason` 词表与 `local-promotion` 事件形状；新门单独读 `alloc-placement` |
| 地址值只比较不访问的 UB 形状不再提升 | 这是“只认存储访问”的明确口径；在 spec 与文档里写清“不属于编译器保证”，不静默承诺 |
| drive_arg 被目标 task 存进自己的帧，在后续 run 再访问 | spec §6.7 第 8 条明确这是 UB；放置只覆盖本次 drive，不承诺后续 run；测试不写这种形状 |

## 需要确认的设计选择

下面几条是本文的默认选择；没有一项登记为待办。若不采纳，改动点都在分类表里，不需要改闭包
算法；重开须先在 `docs/open-issues.md` 立条目并给出语料或读数证据：

1. **只认存储访问**：纯地址值的携带/比较不提升。若要求“地址值观察也提升”，加 observation
   类，与 access 共用 run/可达性判据。
2. **atomic 家族整体 escape**：按本轮保守边界；若以后要建模，建议只把
   `atomic_load` / `atomic_store_*` 当 access，`atomic_rmw` / `cmpxchg` 仍 escape。
3. **写内存即 escape，包括自引用**：本轮不优化同 run 自引用对象的栈驻留。
4. **drive 原语的全部用户操作数都按 drive_arg 处理**：`@spawn` 的首驱/init 实参、
   allocator、allocation、ctx，以及 `@resume`/`@cancel` 的 lhs/rhs。它们不 promote，只过
   本次 drive 的 run/可达性判据；跨 run 访问按 spec 是 UB。`entry`/`init_fn` 是函数指针，
   不在此列。
5. **整数往返只认直接 bitcast**：`intcast` / `trunc` / 算术 / 浮点互转 escape。
6. **一级字段位图**：嵌套聚合、动态下标、超宽字段饱和为“任意字段”，只影响精度，不影响
   安全性。

## 源码锚点

* `src/z_lowering.zig`：`localPromotionReason`、`LocalAddressFlow`（`AddressState`、`classify`、
  `decide`）、`LocalPromotionReason`、`SuspensionGraph.separation`、`OrderWalk.pos_of`、
  `UsersIndex`、`buildUsersIndex`、`SlotLayout.init`、`reportPlacementCounts`。
* `src/Air.zig`：`Air.ZSpawn`、`Air.Call`、`Air.Bin`、`Air.StructField`、
  `Air.FieldParentPtr`、`Air.UnionInit`；`Air.Inst.Tag` 的 pointer/aggregate 家族。
* `src/Sema.zig`：`zirZResumeOrCancel`、`zirZSpawn`、`zirIntFromPtr`、
  `zirPtrFromInt`、`zirPtrCastFull`、`zirFieldParentPtr`、`addPtrElemPtr`、
  `addSliceElemPtr`、`addStructFieldPtr`、`addStructFieldVal`。
* 测试：`tests/frame-addr-taken-cross-suspend.zig`、`tests/loop-carried-local.zig`、
  `tests/selfref-*.zig`、`tests/addr-local.zig`、`tests/locals-*.zig`。
* 工具：`work/tools/instruments/frame-bytes.py`、`work/tools/gates/check-placement-reach.py`、
  `work/tools/gates/check-live-across-suspend-reach.py`。
