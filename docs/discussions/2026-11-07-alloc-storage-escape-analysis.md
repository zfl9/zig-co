# alloc 存储：地址流与逃逸判据

本文解释 `PointerFlow.Flow` 的地址流：一个 `.alloc` 局部能否留在原生栈，取决于它的地址
有没有（1）跨挂起运行、或（2）逃逸出可追踪的闭包。语义规则在 `docs/z-spec.md` §3.1，
回归钉在 `tests/alloc-{derived-address,drive-arg}-*.zig` 与门 `alloc-placement-reach`；跨挂起可达性本身
（`SuspensionGraph.classifyCrossing`，放置路径经 `liveAcrossSuspend` 消费）见
`docs/discussions/2026-11-09-cfg-suspend-crossing.md`，本文只讲地址流这一半。

## 判据

`ValueRequests.classifyAllocs` 只在两条理由下把局部放进帧：

* `crosses_suspend`：某个存储访问或派生地址观察与分配不在同一个 segment，包括回边把一次读
  带到挂起之后的情形；
* `address_escape`：地址到达了一个闭包跟不上的持有者，或派生合并时同一目标出现两个
  不同状态（`merge` 冲突）。

两条都不成立时局部留栈。`alloc` 或它的 use 不在发射序里不是提升理由，而是 body
收集与走查不一致的内部不变量（`abortCompilation`）。

`crosses_suspend` 的比较锚点默认是 `.alloc` 自身，但一个在挂起之后才有首次可观察使用的局部可以
用它的初始化写作为存储建立锚点：`PointerFlow.allocEstablishmentAnchor` 取按发射序最早的非 silent
use（debug record 等 `TagSets.isDebugRecord` 忽略），仅当它是直接写该 alloc 的 `.store`/`.store_safe`
且支配其余所有非 silent use 时，才用该 store 作为 `Flow.anchor` / `Result.anchor`；否则保持 `.alloc`。
因此 `var x = zcall f(); return x;` 与 `var x = @yield(); return x;` 的存储留栈，而初始化后还有
挂起、地址逃逸或分支里各自 store（首个 store 不支配另一条路径）的形状仍按 `crosses_suspend` /
`address_escape` 进帧。`ValueRequests.classifyAllocs` 把 anchor 记入 `alloc_anchor`；`Storage.allocAnchor`
供最终体复验与帧展开证明查询同一锚点，`Storage.allocEmission` 把这类栈局部的 AIR `.alloc` 定义统一发在
prologue entry zone（不改变 AIR 指令与发射序），使定义支配后续 segment 的读与全部 debug record。
原因是扁平体在入口 `z_switch_br(pc)` 派发前先执行序言材料，而 resume 直接进入 continuation label，
会绕过原 body 中位于续点之前的成员；anchor store 可能正好位于某个挂起之后，若 `.alloc` 留在原成员位置，
续点后的 store 会读到未执行的定义。LLVM 本就把 AIR alloc 提到入口块，但 AIR 层自身仍需满足支配/可见性检查。

## 目标与非目标

目标：把一个 `.alloc` 局部是否进帧，从“有没有一条 use 看起来像在发布地址”改成
“沿可追踪地址派生收集到的真实存储访问，是否跨了挂起点或逃出了闭包”。判据只影响放置，
不改变 z 的语义：多给帧槽只是多几个字节，漏给才是静默错值。

具体要覆盖：

* `&x`、`x[i]`、`x[start..end]`、`&x.field`、一层 `@ptrCast` / `@alignCast`、
  `@fieldParentPtr`、optional / error-union 包装；
* `@intFromPtr` ↔ `@ptrFromInt` 的直接往返；
* tuple / struct / slice 这类值级载体，以及 `@spawn` / `@resume` / `@cancel` 的 drive 实参；
* 同 segment 且不被回边携带的派生访问留栈；访问跨挂起或被回边携带则进帧；
* 地址交给分析跟不上的持有者时仍然进帧。

非目标：

* 过程间分析。普通调用、`zcall` 的 callee 可能把指针存下来，仍按逃逸处理。
* 内存内容分析。任何把地址写进内存的 store 仍按逃逸处理；本设计不追“哪个 load 会再把它
  读出来”。
* 形式化的健全性证明。本文给的是工程上的封闭世界论证，保守边界写清楚即可。
* 改变帧版式、ABI、`Frame.locals` 组序或现有放置计数口径。

## 为什么这是健全的：封闭世界别名论证

局部 `x` 的存储地址只有一条来源：`.alloc` 的引用本身。派生操作（字段、下标、切片、
指针运算、指针 cast、直接整数往返）产生的每个地址仍然基于 `x`。

如果整个函数里没有发生 escape，那么没有任何值把 `x` 的地址存进内存、交给未知 callee、
返回给调用者、交给 asm 或原子操作。于是：

* 内存里没有 `x` 的地址；
* 任何从内存 load 出来的指针都不可能指向 `x`；
* 外部代码也拿不到这个地址。

因此所有能访问 `x` 存储的指针，必然在从 `origin` 出发的派生闭包里。闭包里的每个 access
都通过 `SuspensionGraph.liveAcrossSuspend` 的 segment 判据之后，栈上的 `x` 在其被访问的每个 segment 里
都还活着。反过来，一旦某个地址逃逸，本设计不再声称知道谁会读它，直接进帧。

这条论证也是“把地址写进内存”必须 fail-closed 的原因：一旦 store 把地址写进内存，后续
load 得到的是一个全新的 AIR 值，它不以 `x` 为操作数；没有内存内容分析就追不到。

## 地址状态

`PointerFlow.State` 是四种形状：

```zig
// PointerFlow 的成员，所以缩进一层、不带 `PointerFlow.` 前缀。
const State = enum {
    /// 值本身就是地址（指针，或直接 bitcast 往返得到的整数）。
    address,
    /// 值是按值聚合/optional/error-union/slice，地址在其中一个字段里。
    carrier,
    /// 一个装着地址的局部内存单元；Sema 物化 slice/指针时会先 store 再 load。
    cell_address,
    /// 同上，装着 carrier。
    cell_carrier,
};
```

`carrier` 只有一位，不记录字段号：多给帧槽只是多一点字节，漏给才是漏掉一次访问。派生规则：

* `PointerFlow.derivedPointer`：`address → address`，`carrier → address`，`cell_address` /
  `cell_carrier` 保持原状（从 cell 指针 load 出来的仍是 cell 里的内容）；
* `PointerFlow.cellContent`：只有 `address` 与 `carrier` 能进入 cell，分别变成 `cell_address` /
  `cell_carrier`；其他状态写进 cell 按 escape 处理。

## 分类

`PointerFlow.Flow.classify(tracked, user)` 是唯一的分类点，返回一个 `PointerFlow.UseRole`。
判决本身是**一个** tagged union，不是一组 bool：一次 use 只有一个成员，所以"既 escape 又 observe"
这类组合在类型上不可表示，`solve()` 也就能一个 `switch` 一臂一行为地消费它。

不需要 `PointerFlow.State` 的那一半由纯函数 `PointerFlow.useRole(tag)` 先答，签名是
`fn useRole(tag: Air.Inst.Tag) ?PointerFlow.UseRole`：`null` 恰好表示"判决取决于被跟踪值的
状态"，只有这些 tag 才落到 `classify` 里按状态与操作数位置精化的逐 tag 表。call 族的判决属于
**site** 而不属于 tag：表里四个 `.call*` 一律 `.escape`（只有 tag 时唯一安全的答案），`classify`
在查表之前用 `EmissionOrder.SpawnFirstCalls` 把 `@spawn` 首驱判成 `.borrow`。逐 tag 表对同一个
需要状态的 tag 没有答案（缺 arm）是内部不变量，`abortCompilation` 报 ICE。`solve()` 对 `access`、`borrow`、`observe` 与 `carrier_field` 调
`noteCrossesSuspend`（`SuspensionGraph.liveAcrossSuspend`），对
`derive` 调 `noteCrossesSuspend` 后把状态 `merge` 到目标（`derive` 这一支带着状态与目标指令）；`merge` 用显式 `PointerFlow.joinState` 合并，
cell 状态与任何非 cell 状态、或两个不同 cell 状态合并时是冲突：值可能两种形状都成立，记
`address_escape`（放置理由的词表不变），并由 `alloc-state-join` 事件点名实际原因。
表里未列出的 tag 一律 `escape`，不猜安全。`tracked` 的状态缺失（`states.get(tracked)`）是分析
丢了自己的表，`abortCompilation` 报 ICE：这条路径上没有任何“缺了就保守”的方向可取，旧的 `{}` 回退
把未记录的地址读当作不 access、不 escape，恰好是漏掉一次真实访问而把它留在栈上。

放置决策之后、发射体落成之后还有一次 `assertAllocPlacements` 复验：决策发生在 `TaskSpawn.expand` 与
发射器自身 append 之前，而两者都可能用一条 `classify` 没见过的指令去命名栈籍 `alloc`；最终体上的
图节点复用同一个 segment 查询，非节点（发射器 append）只允许是“把地址**值**写进别处”的 store。
这与 Clang `CoroFrame` 在最终 IR 上做 spill 分析同向：属性在产物上验证，而不是在变换前的中间
表示上假定。

### access：指针谓词

`is_null_ptr`、`is_non_null_ptr`、`is_err_ptr`、`is_non_err_ptr` 是 **access，不是 observe**：
`Air.zig` 把它们的操作数写成 `*?T`／`*E!T`，后端在操作数是指针时真的 `load`（`llvm.zig` 的
`airIsNonNull`），所以它们和 `load` 一样读 origin 存储。把四个与值形式合在同一个角色里，
会让“只有 tag 测试”的跨挂起形状留在栈上；今天 Sema 的 `if (x) |*v|`／ref 模式 `orelse`/`catch`
和 `LoweredTry.lower` 都会在同一路径上陪一个 payload-pointer 派生，掩盖了漏提升，但那是巧合，不是契约。
角色表把它们钉成 `access`，并用单测枚举四个 tag 防止回退。

### borrow：drive 实参

`@spawn` / `@resume` / `@cancel` 是**同步 drive 原语**：它们在 caller 的当前调用栈上执行
目标 task，目标 task 在本次 drive 内对 `&local` 的访问是安全的；本次 drive 结束后再访问
同一地址是 UB（`z-spec.md` §6.7 第 8 条）。因此这些原语的用户操作数一律归为 **borrow**，
不是 escape；它们和 access 一样过 segment 判据，只要 drive 与 origin 在同一个 segment 且不被回边
带过挂起点，origin 就可以留栈。

`@spawn` 首驱 inner call 的实参表在 `users` 索引里：inner call 是 body member（`expandSpawnOne`
用 `locateBody` 定位它，要求 `alloc < first call < z instruction`），且放置发生在 `TaskSpawn.expand`
之前，所以它的实参就是索引边。`EmissionOrder.SpawnFirstCalls` 只记“哪些 `.call` 是首驱”，让 `classify` 把它的
实参归为 borrow 而不是普通调用的 escape；`allocator`、`allocation`、`ctx_value`、`init_args`
以及 `@resume`/`@cancel` 的 `lhs`/`rhs` 都在 `z_spawn`/`z_resume`/`z_cancel` 自己的操作数里，走
同一条 use 分类。

这个 site 事实看似可以靠换形状消掉，两条路都不通。

**先 `TaskSpawn.expand` 再放置，被帧循环挡住。** 首驱实参不走调用约定：`expandSpawnOne` 把每个实参
`store` 进子任务帧的参数槽（槽号来自目标帧布局），task head 的尺寸也从目标帧算；而自 spawn 与
互相 spawn 必须读到一个已经定稿的帧，所以帧在 expansion **之前**就发布进 `zfn_frame_types`，
expansion 只重建 plan 层的表（`session.rebuild()` 加 `FrameSignature` 对账），帧本身不重建。顺序
若真倒过来，`&x` 会变成 prologue 那批 store 的操作数——destination 是分析不建模的子帧指针，
`useRole` 只能答 `escape`，比 borrow 加段判据更保守，不是更少特例。

**为首驱新开一个 AIR tag，代价大于收益。** carrier `.call` 是故意写成普通调用的：Sema 的调用机
（callee 解析、参数强制、arity 检查）照常工作，再由 expansion 把它擦成 `(task, frame, result, params)`；
`Air.ZSpawn.first_call` 的注释写的正是这个形状。专用 tag 是瞬态的（expansion 之后不许存在），
于是每处“这是不是一次调用”的判断要么当 `.call` 处理，要么挂一个永不执行的臂，而这类判断还要
进 `isZFrontendTag` 那一组闭集，维护成本按 tag 数计。`EmissionOrder.SpawnFirstCalls` 编码的是位置而不是拼写，
它是 carrier call 与“某次首驱”的唯一连接键。

`z_call` 不需要对应事实，因为两件事同时成立：实参是它自己的操作数，且正确答案就是 `escape` ——
调用方会挂起，被调方可以把地址留在自己的帧里、挂起之后再读。不对称来自契约而非表示：spawn 把
地址借给一次同步首驱，而它的实参挂在 Sema 复用的调用机上。

### observe

地址值被读，但地址命名的存储没被触碰：比较、值形式的指针谓词（`is_null`／`is_non_null`／
`is_err`／`is_non_err`，tag 在寄存器里）、`prefetch`。它们不写任何存储、也不派生新值；但读的是
那份在声明段建立的值，跨 segment 读到的不再同一份，所以它们和真实访问一样过 segment 判据
（`noteCrossesSuspend`），跨段就进帧。

比较要按 **tag 拼写**而不是按形状枚举：`cmp_*` 的严格与 `_optimized` 是不同 AIR tag
（`Air.Inst.Tag.fromCmpOp` 按 float mode 选，与操作数类型无关），标量与向量也是不同 tag
（`cmp_vector`／`cmp_vector_optimized`），四种组合都读地址位。漏掉 `_optimized` 或 `cmp_vector`
不会让程序错（`else => escape` 会进帧），但会把一次跨段观察记成 `address_escape`，让
`alloc-promotion: func=... inst=... reason=...` 的读数撒谎。

### carrier_field

读承载地址的聚合里**另一个字段**：`slice_len` 读切片的长度，`get_union_tag` 读 union 的 tag。
既不是地址的位，也不是地址命名的存储——那正是它与 `observe` 分开的理由（“读地址的位”这句话
对它不成立）。但它读的仍然是声明段产生的那份值，所以过同一条 segment 判据：聚合整个进了帧
或留在栈上，它的每个字段随它走；读与写落在不同 segment，读到的就不是声明段写下的那一份。

### silent

这些 debug record（`debug_record`：`dbg_var_ptr`／`dbg_var_val`／`dbg_arg_inline`／`dbg_param_ptr`）都不作为运行期 reader：
`dbg_arg_inline` 不发射，其余作为 metadata 保留；没有运行期读取点，所以它们既不过 segment 判据，也不触发提升。把 `observe`
与 `silent` 合成一个 `ignore` 角色会让前者静默留栈（`emit-verify-dominance` 才会发现），而把后者并
进 `observe` 会让每条丢弃的调试记录换来一次无谓的进帧。

### derived：派生与载体

| tag / 形状 | tracked 操作数 | 结果 |
|---|---|---|
| `load` | `cell_address` / `cell_carrier` | 派生 `address` / `carrier` |
| `ptr_elem_val`, `slice_elem_val` | cell 基址 | 派生 `address` / `carrier` |
| `store`, `store_safe` | 值操作数，目标是另一个 `.alloc` 且不是本 local | 把 `address` / `carrier` 记进那个 cell |
| `ptr_add`, `ptr_sub`, `ptr_elem_ptr`, `slice_elem_ptr` | 基址 | `PointerFlow.derivedPointer` |
| `slice` | 基址 | `carrier`；cell 状态按 escape |
| `struct_field_ptr`, `struct_field_val`, `struct_field_ptr_index_0..3` | 聚合/字段指针 | `PointerFlow.derivedPointer` |
| `field_parent_ptr` | 字段指针 | `PointerFlow.derivedPointer` |
| `optional_payload_ptr`, `unwrap_errunion_{payload,err}_ptr`, `optional_payload`, `unwrap_errunion_{payload,err}`, `ptr_slice_{ptr,len}_ptr`, `slice_ptr` | 操作数 | `PointerFlow.derivedPointer` |
| `optional_payload_ptr_set`, `errunion_payload_ptr_set` | 操作数 | 派生 `PointerFlow.derivedPointer`；写 tag 也是访问，但一次 use 只有一个判决，`derive` 分支本来就过 segment 判据，所以不必再记一次 access |
| `wrap_optional`, `wrap_errunion_{payload,err}`, `array_to_slice` | 操作数 | `carrier`；cell 状态按 escape |
| `bitcast`, `addrspace_cast` | 操作数 | 保持原状态 |
| `aggregate_init`, `union_init` | 任一 tracked 元素/字段 | `carrier`；cell 状态按 escape |
| `array_elem_val` | 数组基址 | `address` |
| `select` | 任一 tracked 值 | `address`；cell 状态按 escape |
| `br` | `operand` | 把状态合并进 `block_inst` 容器（块的结果就是后续消费者的名字） |

### derived：存储访问

| tag / 形状 | tracked 角色 | 说明 |
|---|---|---|
| `load` | `address` 操作数 | 读 origin 存储；`carrier` 直接 load 按 escape |
| `store`, `store_safe` | 目标指针 | 写 origin；值操作数 tracked 且目标不是可追的另一个 `.alloc` ⇒ escape |
| `ptr_elem_val`, `slice_elem_val` | `address` 基址 | 直接元素读 |
| `memset`, `memset_safe` | 目标指针 | 写 origin；值操作数 tracked ⇒ escape |
| `memcpy`, `memmove` | 两个指针操作数 | 源与目标都是访问；cell 状态被字节拷贝 ⇒ escape |
| `vector_store_elem` | vector 指针 | 写 origin；元素/下标 tracked ⇒ escape |
| `set_union_tag` | union 指针 | 写 tag 是访问；值操作数 tracked ⇒ escape |
| `optional_payload_ptr_set`, `errunion_payload_ptr_set` | 操作数 | 派生指针（见上一张表：写 tag 与派生是同一次 `derive` 判决） |

### escape（fail-closed）

`PointerFlow.useRole` 表里没有列出的 tag 一律 escape；逐 tag 表对需要状态的 tag 没有 arm 则是内部不变量（ICE），不是回退。最重要的有：

* 普通 `call*`（表里的答案；`@spawn` 首驱由 site 判成 borrow）与 `z_call`（caller 会挂起，子帧还可能持续存在）；
* `ret`, `ret_safe`, `ret_load`：返回地址给调用者；
* `assembly`：不透明，可能读写任意内存；
* `atomic_*`, `cmpxchg_*`：本实现整体当 escape；
* `switch_dispatch`, `loop_switch_br`, `try_ptr`, `try_ptr_cold`：这张表不建模它们携带的
  地址形状；遇到即 escape；
* `store` 的值操作数写进非 cell 位置，或写进本 local 自己；
* `memset`/`memcpy`/`memmove` 的值/长度操作数，`vector_store_elem` 的元素/下标；
* 指针/整数算术、`intcast`、`trunc`、浮点互转、位运算等丢失来源的整数操作；
* 未知 tag，或分类函数读不懂的 payload。

`@intFromPtr` / `@ptrFromInt` 本身是 `bitcast`，属于派生；但一旦 integer 进入上述丢失来源的
操作，就按 escape。检查构建里 `@ptrFromInt` 带对齐检查（`bit_and`），因此只有不带安全
检查的直接 bitcast 往返可追。

## 特殊形状

### `x[i]`、`x[a..b]`、`&x.field`

* `&x.field` 是 `struct_field_ptr`（或 index 变体），结果是 pointer。
* `x[i]` 可能是 `ptr_elem_ptr` + `load`，也可能直接是 `ptr_elem_val`；前者派生后 access，
  后者直接 access。
* `x[a..b]` 通常是 `slice` / `array_to_slice` 产生 carrier，随后
  `slice_elem_ptr`/`slice_elem_val` 访问；只要不把这个 slice 值 store/传参/返回，就追得到。
* `@ptrCast` / `@alignCast` 只改变指针类型，仍是同一个地址。

### optional / error-union / tuple / slice 载体

这些是值级载体，不是内存：

```zig
var x: u32 = 1;
const opt: ?*u32 = &x;   // carrier
if (opt) |p| p.* = 2;    // optional_payload -> address; store -> access
```

如果 `opt` 被 store 到别的存储、传给普通调用或返回，则 `&x` 逃逸，`x` 进帧。没有内存内容
分析，就不能追“之后哪个 load 会把 `opt` 读出来”。

### `@intFromPtr` / `@ptrFromInt`

Sema 把两者都落成 `bitcast`：pointer → integer，integer → pointer。`bitcast` 在结果类型是
pointer/integer/optional-pointer 时保留 provenance，所以直接往返可追：

```zig
const i = @intFromPtr(&x);
_ = @yield();
const p: *u32 = @ptrFromInt(i);
p.* = 9;                  // access in a later segment -> x promoted
```

中间出现 `intcast`、`trunc`、加减、位运算、浮点互转等，按 escape 处理。

### 自引用与写内存

```zig
var node: Node = undefined;
node.prev = &node;        // store 的值是 tracked address -> escape
```

即使目标 `node.prev` 在 `node` 自己内部，也按 escape 处理。原因不是 store 目标，而是
“地址进了内存”：之后 `const p = node.prev; ...; p.val` 可能从一个不以 `node` 为操作数的
load 得到 `&node`。同 segment 自引用对象留栈需要内存内容分析，不在本设计内。

### `@spawn` / `@resume` / `@cancel`

```zig
var x: u32 = 5;
const t = try @spawn(alloc, child, .{&x});  // same segment as x
while (t.state == .yielded) @resume(t, .{}); // drive it inside this segment
const got = x;                               // same segment as the spawn
_ = @yield();                                // x is not accessed after this
return got;                                  // return the copy, not x
```

`&x` 经 `aggregate_init` → `struct_field_val` 进入 inner call 的实参表；这张表就是 users 索引
里的普通 `.call` 边，`EmissionOrder.SpawnFirstCalls` 只用来把该 `.call` 认成首驱。sink 是首驱 `.call`，要求它和
`x` 同 segment 且不被回边携带。满足时 `x` 可以留栈；新 task 在后续 segment 再读该指针是 spec 的
UB，编译器不写断言，也不延长任何被指向对象的寿命。

`entry`/`init_fn` 是函数指针，不携带 local 存储地址；读取保存它们的 local 是普通 access。

### 普通调用、`zcall`、返回

* 普通 `call`：callee 可能保存指针，且没有过程间分析 ⇒ escape。
* `zcall`：caller 会在调用点挂起，子帧还可能持续存在 ⇒ escape。
* `return`：调用者持有地址 ⇒ escape。
* `@memcpy` 的指针操作数是 access；如果拷贝的字节里含有某个 origin 的地址，那个地址在
  更早进入源内存时已经按 store-of-address 的 escape 规则进帧了。

普通调用返回指针时，escape 的是被取址的对象，不是那个指针变量：

```zig
fn identity(p: *T) *T { return p; }

var obj: T = .{};
const p = identity(&obj);   // &obj entered an ordinary call -> obj goes to the frame
_ = @yield();
return p.*;                 // p itself is a value crossing a suspend -> value placement/spill
```

### 循环与回边

```zig
var x: u32 = 0;
var round: u32 = 0;
const p = &x;
while (round < 4) : (round += 1) {
    p.* += 1;              // access in the loop body
    _ = @yield();          // the back edge carries the next iteration past this suspend
}
```

`SuspensionGraph.classifyCrossing` 的 `.back_edge` 回答的正是“写在挂起之前、回边又把它带到挂起
之后执行”的读；位置比较看不见这种形状。`tests/alloc-derived-address-loop-carried.zig` 与
`tests/loop-carried-local.zig` 钉住它。

### 零宽局部

零宽 local 的地址仍可观察：留栈则不建帧槽，进帧则仍占一个零宽字段以保持地址稳定。本设计
不改变这条。

## 代码落点

保持变体逻辑集中在 `src/z_lowering/`，不新增上游文件、不改 `FrameLayout`：

* `PointerFlow.Flow`：状态表、worklist 与 `fired_reasons`，以及
  `solve`/`noteCrossesSuspend`/`merge`/`classify`/`trackedOperandState`；
  `PointerFlow.useRole` 的角色表与 `PointerFlow.joinState` 的显式合并各自独立，spawn 首驱集合由
  `EmissionOrder.buildSpawnFirstCalls` 从发射序解码一次保存在 `EmissionOrder.spawn_first_calls`，`Flow.init` 直接读取。`decide` 按严重度选主理由：
  `address_escape` > `crosses_suspend`，所以真实逃逸不会被派生的读穿越盖住。
* `ValueRequests.classifyAllocs`：由 `PointerFlow.Flow` 给出 `PointerFlow.Placement`（`.stack` 留栈，
  `.frame(reason)` 进帧）与 `Result.anchor`，用穷尽 `switch` 决定是否进 `alloc_stack`，
  把 store 锚点记入 `alloc_anchor` 并把 frame 侧记入 `alloc_frame_requests`；`Storage.build` 的布局相位只为这些请求分配 `alloc_frame_slots`。`allocEmission` 回答每个
  `.alloc` 的定义落在 `prologue`（entry-zone 提升）还是原 `member` 位置，供 `BodyPrologue.rewriteStorage`
  与 `Emitter.emitBody` 共用。
* `assertAllocPlacements`：发射完成后在最终体上复验栈籍 local 的 use；debug record 按 silent 跳过，
  节点走同一个 `crossesSuspend`（锚点取 `Storage.allocAnchor`），非节点的发射器 append 只允许是写
  地址值的 store；`FrameSignature` 的展开证明查询同一锚点；`BodyPrologue` 对 hoisted stack alloc 的 debug
  home 直接按 prologue 定义支配所有位置判定。
* `SuspensionGraph.classifyCrossing` / `crossesSuspend` / `liveAcrossSuspend`：跨挂起判定；
  `UsersIndex`/`buildUsersIndex`：操作数反向边；
  `SpillAnalysis.analyze`：值级 spill 的同一套 segment 判据。
* `Storage.build`：只读这些结果并分配帧槽；帧组、槽分配、`redirectUses` 与 `emitSpills`
  不因地址流改变。

本分析不新增用户可见拒绝：分类读不懂、payload 不完整或状态冲突都收敛为 escape/进帧；
内存不足按现有 `Zcu.SemaError` 向上传播。这样地址分析的任何保守缺口都只表现为更多帧字节，
不会把一个合法程序变成编译错误。

## 测试与门

门 `work/gates/check-alloc-placement-reach.py` 跑下列用例，按 `alloc-placement` 的
精确计数断言 `stack` / `frame` 仍被命中，并断言 `alloc-promotion: func=... inst=... reason=crosses_suspend`
与 `address_escape` 都可达：

* `tests/alloc-loop-exit-not-carried.zig`：循环在挂起后退出，环不携带任何访问；
* `tests/alloc-br-block-result.zig`：源 `.block` 的结果值把地址交给后续消费者；
* `tests/alloc-derived-address-same-segment.zig`：下标、字段、切片、`@ptrCast`、
  直接 `@intFromPtr` 往返都在同一 segment 访问，`stack`；
* `tests/alloc-derived-address-cross-segment.zig`：同形状的访问落在 `@yield` 之后，`frame`
  （含两个用户 cell 形状）；
* `tests/alloc-derived-address-loop-carried.zig`：派生访问被回边带到挂起点之后，`frame`，
  并打 `live-across-suspend: func=... kind=alloc`；
* `tests/alloc-drive-arg-same-segment.zig`：`@spawn(..., .{&x})`，新 task 只在本次 drive 内读；
  `stack`；
* `tests/alloc-drive-arg-cross-segment.zig`：`x` 在 `@yield` 前声明、spawn 在之后；
  drive 实参与 origin 不在同一 segment ⇒ `frame`；
* `tests/alloc-call-return-address.zig`：普通 `fn identity(p: *T) *T` 返回 `&obj`，
  `@yield` 后读返回值；`obj` 是 `frame`（普通调用 escape），返回值指针自身按值放置。
* `tests/alloc-init-zcall-stack.zig` 与 `tests/alloc-init-yield-stack.zig`：初始化 store 支配其余
  use 的栈籍正例；yield 例同时断言 `resume-value-placement` 为 `direct`（resume 值没有 stack 档）；
  两例都断言没有 `debug-drop`；
* `tests/alloc-init-zcall-cross-segment.zig`：初始化后又有挂起，仍 `frame`（`crosses_suspend`）；
* `tests/alloc-init-zcall-address-escape.zig`：`return &x` 与 `&x` 传入普通调用，两个 local 都
  `frame`（`address_escape`）；
* `tests/alloc-init-zcall-branch-init.zig`：两条分支各自 store 的失败闭路径判 `crosses_suspend`，
  合并 `if` 表达式只有一个静态 store 的形状留栈。

保留用例：`tests/frame-addr-taken-cross-suspend.zig`（裸指针跨挂起访问、全局 holder、普通
调用实参、整数洗白都进帧）、`tests/loop-carried-local.zig`、`tests/selfref-*.zig`、
`tests/addr-local.zig`、`tests/locals-*.zig`、`tests/zcall-*` 与 `tests/spawn-*`。
`placement-reach` 与 `live-across-suspend-reach` 的口径不变。

## 风险与决定

| 风险 | 对策 |
|---|---|
| 漏掉一条 access 路径，导致栈局部跨挂起被写/读 | 分类表 fallback 一律 escape；`users` 索引完整性由 `buildUsersIndex` 保证；未知 tag 不猜安全 |
| `@spawn` 首驱实参的归属 | 首驱 `.call` 是 body member，实参走 users 索引；`EmissionOrder.SpawnFirstCalls` 只把该 `.call` 认成 borrow |
| 自引用/写内存的地址被 load 后再次使用 | 任何 store-of-address 都 escape；不做内存内容追踪 |
| 整数算术洗掉 provenance | 只有直接 `bitcast` 往返可追；其他整数操作 escape |
| atomic/asm 本身就能存指针 | 整体 escape |
| 多 origin/载体导致编译期变慢 | 闭包只走可达边；`UsersIndex.cursor` 复用操作数索引 |

已定的边界（未登记为待办）：

1. **只认存储访问**：纯地址值的携带/比较不提升；
2. **atomic 家族整体 escape**；
3. **写内存即 escape，包括自引用**；
4. **drive 原语的全部用户操作数按 borrow 处理**，跨 segment 访问按 spec 是 UB；
5. **整数往返只认直接 bitcast**；
6. **carrier 只有一位**：不记录字段号，嵌套聚合与动态下标饱和为“任意”状态，只影响精度，
   不影响安全性。

当前读数见 `docs/perf-baseline.md` §2.19；水线见 `docs/open-issues.md` §2。

## 源码锚点

* `src/z_lowering/`：`ValueRequests.classifyAllocs`、`Storage.allocAnchor`、`Storage.allocEmission`、
  `PointerFlow.Placement`、`PointerFlow.Flow`
  （`PointerFlow.State`、`PointerFlow.useRole`、`PointerFlow.joinState`、`allocEstablishmentAnchor`、
  `classify`、`noteCrossesSuspend`、`merge`、`trackedOperandState`）、`EmissionOrder.SpawnFirstCalls`、
  `EmissionOrder.spawnFirstCalls`、`assertAllocPlacements`、`PointerFlow.PromotionReason`、
  `FrameSignature`、`BodyPrologue.rewriteStorage`、
  `SuspensionGraph.classifyCrossing`、`EmissionOrder.pos_of`、`UsersIndex`、`buildUsersIndex`、
  `Storage.build`、`PlacementAudit.report`。
* `src/Air.zig`：`Air.ZSpawn`、`Air.Call`、`Air.Bin`、`Air.StructField`、
  `Air.FieldParentPtr`。
* `docs/z-spec.md` §3.1、§6.7 第 8 条；
  `work/gates/check-alloc-placement-reach.py`。
