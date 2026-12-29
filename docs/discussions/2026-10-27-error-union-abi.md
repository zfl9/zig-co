# error union 的运行时表示与调用 ABI（Zig 0.15.2）

> **范围**：Zig 0.15.2 普通函数的 error union（`anyerror!T`、具体 error set 的 `E!T`）；`zfn` 的 `ActorRet`/`DriveStatus` 包装是另一层 ABI，不在本文范围。
>
> **口径**：x86_64-linux，默认 `--error-limit`；布局测量值于 2026-11-05 用本仓 stage3（`0.15.2+co`）复测。本文是源码考据，不作判据。
>
> **后端**：本仓 stage3 只构建 LLVM 后端；`-fno-llvm` 在 `src/main.zig` 中被静默忽略，其他后端在 `llvm_only` 配置下被编译剔除。因此本文只讨论 LLVM `.auto` 与 C ABI，不讨论非 LLVM 的 x86_64 后端。
>
> **锚点**：源码路径相对仓库根；定位用函数/符号名，不记行号——行号会随上游与 fork 改动漂移。

## 1. 模型：product type，error 字段兼作成功标记

error union 是一个 **product type**：一个 error 字段和一个 payload 字段同时存在。error 字段存放 error set 的运行时整数，`0` 表示成功，非零值就是错误码。它同时承担“成功/失败判定”的角色，但没有额外的 tag 字段，也没有 union overlay。

由此可以直接推出三件事：

- 成功时 payload 有效，error 字段为 0；
- 失败时 error 字段非零，payload 无定义；
- 两个字段的偏移在编译期固定，不共享字节，不需要“当前哪个字段有效”的运行时状态。

`InternPool.Key.ErrorUnionType` 只保存 `error_set_type` 与 `payload_type` 两个类型，没有独立的 tag 类型。这就是“error 字段自己就是 tag”的类型层证据。

## 2. error 值

error set 在运行时是一个无符号整数，宽度由整个编译单元统一决定：

- 默认 `error_limit = 65534`，因此 `errorSetBits = 16`，即 error 字段占 2 字节。
- `ErrorInt` 本身是 `u32`，所以 error 宽度理论上可到 32 位；`--error-limit` 调小后，整个编译单元里所有 error set 一起变窄。
- 具体 error set 也按同一宽度存放，不按集合元素个数压缩。空错误集 `error{}` 没有可实例化的值（`InternPool.isNoReturn` 对 `names_len == 0` 的 `type_error_set` 判真，因此 `zirAlignOf` 以 `no align available` 拒绝 `@alignOf(error{})`），作为字段时仍占这个全局宽度：默认 `@sizeOf(error{}) = 2`、`@bitSizeOf(error{}) = 16`，`error{}!T` 的布局与 `anyerror!T` 一致。
- 所有 error 名字在编译单元内分配为从 1 开始的稠密编号；`0` 保留表示“没有错误”。
- 编号是编译期分配的，不是跨构建稳定的外部 ABI。不要把 error 的整数值写进持久化协议或跨进程协议。

因为 error 是普通整数，`switch (err)` 就是普通整数 switch，可以利用跳转表；扩张到同宽 error set 的强转通常是 no-op bitcast，收窄在安全模式另有检查。

## 3. 内存布局

设：

- `s_e = @sizeOf(anyerror)`，默认 2
- `a_e = @alignOf(anyerror)`，默认 2
- `s_p = @sizeOf(T)`，`a_p = @alignOf(T)`

`Type.abiSizeInner` 与 `Type.abiAlignmentInnerErrorUnion` 使用同一条规则：

```text
if (a_p >= a_e) {
    payload @ 0
    err     @ alignForward(s_p, a_e)
    size    = alignForward(err_off + s_e, a_p)
} else {
    err     @ 0
    payload @ alignForward(s_e, a_p)
    size    = alignForward(payload_off + s_p, a_e)
}
align = max(a_p, a_e)
```

也就是：**对齐要求大的字段放在前面**，另一个字段放在后面，最后按较大的对齐补齐。字段顺序是布局优化的结果，不是语言语义；`codegen.errUnionPayloadOffset` 与 `codegen.errUnionErrorOffset` 用同一规则计算偏移。

payload 没有运行时位时（典型是 `!void`），整个 error union 退化为 error set 本身，默认 2 字节。

### 3.1 实测大小与字段顺序

x86_64-linux，默认 `--error-limit`：

| 类型 | size | align | 低地址 → 高地址 |
|---|---:|---:|---|
| `anyerror!void` | 2 | 2 | `err:2` |
| `anyerror!u8` | 4 | 2 | `err:2, payload:1, pad:1` |
| `anyerror!u16` | 4 | 2 | `payload:2, err:2` |
| `anyerror!u32` | 8 | 4 | `payload:4, err:2, pad:2` |
| `anyerror!u64` | 16 | 8 | `payload:8, err:2, pad:6` |
| `anyerror!u128` | 32 | 16 | `payload:16, err:2, pad:14` |
| `anyerror![100]u8` | 102 | 2 | `err:2, payload:100` |
| `anyerror!*u8` | 16 | 8 | `payload:8, err:2, pad:6` |

`!u8` 与 `![100]u8` 是 **error 在前**，因为 payload 的对齐 1 小于 error 的对齐 2；`!u16` 及以上的标量通常是 payload 在前。所以“payload 永远在 offset 0”是错的。

`--error-limit 100` 会把 error 宽度降到 1 字节：`anyerror` 变成 1 字节，`!u8` 从 4 字节降到 2 字节（payload 在前）。这说明 error 字宽度不是固定的 `u16`，而是编译单元的属性。

`error{}!T` 的 size、align 与字段顺序和上表 `anyerror!T` 逐项相同：2026-12-25 用本仓 stage3 复测，`error{}!void` 为 2/2、`error{}!u8` 为 4/2、`error{}!u32` 为 8/4，LLVM IR 中仍是 `{ i32, i16, [2 x i8] }`，构造成功值时照常写 `store i16 0`。

### 3.2 为什么不是 `union { err, payload }`

因为 **`err == 0` 就是“成功”这个标记**。如果做成 C union 的 overlay：

```zig
union { err: u16, payload: T }
```

成功时 payload 会覆盖 error 字段，`0` 这个成功标记就不存在了。要让它工作，必须再加一个独立 tag/bit，或者依赖 `T` 的某个非法值做 niche。

Zig 选择让 error 字段一直存在：

- 不需要独立 tag；
- `try` 只比较 error 字；
- payload 偏移固定，`if (eu) |*p|` 可以直接拿到指向 payload 的指针；
- 没有 active field / type punning 的问题。

代价是至少多一个 error 字和 padding。也因为没有 niche 优化，`!*u8` 是 16 字节而不是 8 字节，`!u64` 也是 16 字节。

## 4. LLVM IR 类型

LLVM 后端的 `lowerType` 把 error union 降成带 padding 的 struct；`!void` 直接降成 error 整数。字段顺序与内存布局公式一致：

```llvm
; anyerror!u32
{ i32, i16, [2 x i8] }

; anyerror!u8
{ i16, i8, [1 x i8] }

; anyerror!u64
{ i64, i16, [6 x i8] }

; anyerror!void
i16
```

常量 lowering 也遵循同一形状：成功是 `{ payload, 0 }`，失败是 `{ undef, err }`。

注意：LLVM IR 类型只描述值的形状，不决定调用 ABI。下面的 `.auto` 约定会把有 payload 的 EU 作为指针传递，所以 IR 里看到 `{ i32, i16, [2 x i8] }` 并不等于函数返回值会按两个字段拆进两个寄存器。

## 5. 调用 ABI

### 5.1 `.auto`：有运行时 payload 的 EU 按 byref/sret

`codegen/llvm.zig` 的 `isByRef` 是“LLVM 值直接传递还是用指针”的唯一判断源。对 error union：

- payload 没有运行时位（`!void`）→ 按值传递，LLVM 类型是 error 整数；
- payload 有运行时位 → 一律 byref。

这不是 error union 独有的规则：LLVM 后端对多数聚合值也选择 byref，让 AIR 值与 LLVM 值的对应关系保持简单，寄存器化交给 LLVM 的 SROA/mem2reg；packed 聚合仍按整数处理。

返回侧由 `returnTypeByRef` / `firstParamSRet` 走同一条判断：

- 有 payload 的 EU：函数返回 `void`，第一个参数是 `sret` 指针；
- 参数侧同样传 `ptr`，并带 `readonly`/`nonnull`/`align` 等属性；
- `!void` 是例外：`isByRef` 为 false，直接按值返回 error 整数。

实测 `pub noinline fn make_u32(x: u32) anyerror!u32`，ReleaseFast IR：

```llvm
define internal fastcc void @make_u32(
    ptr noalias nocapture nonnull writeonly initializes((0, 6)) %0,
    i32 %1
) {
    ...
    store i32 %3, ptr %0, align 4
    %4 = getelementptr inbounds nuw i8, ptr %0, i64 4
    store i16 0, ptr %4, align 2
    ret void
}
```

不是 `{i32, i16}` 按值返回，而是返回指针。Debug 下还会多一个 error return trace 指针：

```llvm
define internal fastcc void @make_u32(
    ptr noalias nonnull sret({ i32, i16, [2 x i8] }) %0,
    ptr nonnull %1,   ; error return trace
    i32 %2
)
```

`!void` 则是真正的按值返回：LLVM 类型是 `i16`，函数直接返回 error 整数。

### 5.2 C ABI 不接受 error union

`export fn f() anyerror!u32` 会被 Sema 直接拒绝（`finishFunc` / `validateExternType`）：

```text
error: return type 'anyerror!u32' not allowed in function with calling convention 'x86_64_sysv'
```

参数同理：

```text
error: parameter of type 'anyerror!u32' not allowed in function with calling convention 'x86_64_sysv'
```

所以不存在“error union 的 C ABI”。如果手写一个纯整数字段的 `extern struct { payload: T, err: u16 }`，那才是 C ABI 的地盘；SysV x86_64 会按结构大小分类：

- `size <= 8`：一个 eightbyte，一个整数寄存器；
- `8 < size <= 16`：两个 eightbyte，两个整数寄存器；
- `size > 16`：内存返回。

例如 `extern struct { payload: u32, err: u16 }` 是 8 字节，error 与 payload 共享同一个 eightbyte、同一个寄存器；`extern struct { payload: u64, err: u16 }` 是 16 字节，error 落在第二个 eightbyte，才会单独占一个寄存器。这说明“两个寄存器”是某个 C 结构分类的结果，不是 error union 的规则。Zig 的 EU 不接受 C ABI，所以这个对比只能用来澄清误解，不能拿来描述 EU。

### 5.3 本仓的后端范围

本仓 stage3 只构建 LLVM 后端：`src/Compilation/Config.zig` 的 `llvm_only` 配置会编译掉其他后端，`src/main.zig` 对 `-fno-llvm` 是显式忽略。因此：

- 不要用 `-fno-llvm` 去观察另一套 error union ABI；在这个二进制里它不会切换后端；
- `src/arch/x86_64/CodeGen.zig` 里仍有非 LLVM 后端的源码，但它不是本仓 stage3 的产线路径；
- 本文的 ABI 结论只覆盖 LLVM `.auto` 与“C ABI 拒绝 EU”这两件事。

## 6. `try` / `catch` 的机器层行为

### 6.1 AIR 与 Sema

`try` 是一个单独的 AIR 指令，不是“先 is_err 再 unwrap”的普通组合。`Air.@"try"` 的语义是：操作数是 error union；错误时控制流进入指令携带的 block，成功时继续执行，结果就是 unwrapped payload；错误分支带 `.unlikely` hint。`try_cold` 则把错误分支标成 `.cold` 并插入 cold 假设。

`catch` 在 AstGen 里被降成 `switch_block_err_union`；Sema 再用 `is_non_err` + `cond_br` + `unwrap_errunion_payload` / `unwrap_errunion_err` 实现。两条路径最终都是“读固定偏移的 error 字段，比较是否为 0”，不做 tag 解码或 variant switch。

### 6.2 LLVM `lowerTry`

`lowerTry` 的核心可以概括为：

```zig
if (!err_union_ty.errorUnionSet(zcu).errorSetIsEmpty(zcu)) {
    const err_field = gepOrExtract(err_union, error_offset);
    const is_err = icmp(.ne, err_field, 0);
    brCond(is_err, return_block, continue_block, .else_likely);
}
const payload = gepOrLoadOrExtract(err_union, payload_offset);
```

成功路径只做一次 payload 字段读取；大 payload 可以只返回指针不复制，`isByRef(payload_ty)` 时还会尝试省掉 load。内联和 SROA 之后，整个 EU 可能完全消失。

实际 IR 形态：

```llvm
%errp = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %eu, i32 0, i32 1
%e = load i16, ptr %errp
%bad = icmp ne i16 %e, 0
br i1 %bad, label %TryRet, label %TryCont

TryCont:
%payp = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %eu, i32 0, i32 0
%p = load i32, ptr %payp
```

没有 tag 解码，没有 variant switch，没有额外分配，也没有 unwinding。

### 6.3 错误路径

`airWrapErrUnionErr` 只保证 error 字段有效，payload 留 `undef`：

```zig
// TODO set payload bytes to undef
const undef = try o.builder.undefValue(err_un_llvm_ty);
return self.wip.insertValue(undef, operand, &.{error_offset}, "");
```

“payload 留 undef”不等于“机器码只写 error 的两字节”。LLVM 可以把这次写合并成更宽的 store；例如 `!u8` 的错误路径会出现 `store i32 1`，把相邻的 payload 字节和 padding 一起写掉。语义上 payload 仍然无定义，错误路径不需要构造一个有效的 payload。

`try_u32` 的 `initializes` 属性可以精确看到这一点：

```llvm
define internal fastcc void @try_u32(
    ptr noalias nocapture nonnull writeonly initializes((4, 6)) %0,
    i32 %1
)
```

错误路径只初始化 `(4, 6)`，也就是 `!u32` 的 error 字段；payload 没有被触碰。

### 6.4 Debug 的 error return trace

Debug 默认开启 error tracing：`Compilation/Config.zig` 的 `root_error_tracing` 在 `.Debug` 为 true，在 ReleaseSafe/ReleaseFast/ReleaseSmall 为 false。开启后：

- `.auto` 函数多一个隐藏的 `*StackTrace` 参数；
- 错误路径调用 `builtin.returnError` 构建 trace；
- `try` 也要把 trace 指针传给被调用者。

这会让 Debug 下 error 返回明显变贵，但它是额外的 ABI 参数，不是 error union 布局的一部分。release 模式默认关闭；可以用 `-ferror-tracing` 在 release 强制开启，或 `-fno-error-tracing` 在 Debug 关闭。

### 6.5 安全检查与空 error set

- `try` 本身不加安全解包检查；它只是把错误继续返回。
- `catch unreachable` 的错误路径是一个 `unreachable` 指令：Debug/ReleaseSafe 下会 panic，ReleaseFast 下是 UB。它不是 EU 布局的额外开销。
- 把 `anyerror` 收窄到具体 error set 时，安全模式会插入 `error_set_has_value` 检查；ReleaseFast 不加。这个检查不是零成本，但只在窄化转换处出现。
- 当操作数的 error set 为空（显式 `error{}` 或已解析为空的推断错误集），Sema 在生成 AIR 前完成折叠：`analyzeIsNonErrComptimeOnly` 对 `names.len == 0` 的 `error_set_type` 直接给出 `.bool_true`，即使操作数是运行期值。`zirTry` / `zirTryPtr` 据此直接调用 `analyzeErrUnionPayload` / `analyzeErrUnionPayloadPtr` 取载荷，AIR 中只剩 `unwrap_errunion_payload` / `unwrap_errunion_payload_ptr`，没有 `Air.@"try"`；这两个 helper 在 `Type.errorSetIsEmpty` 为真时同时省略安全解包检查。`catch` 与 `if (eu) |p| else |err|` 在 AstGen 中仍保留 `is_non_err` + `condbr` + 错误臂，但 `zirSwitchBlockErrUnion` 对空错误集只解析成功分支，错误臂连同其副作用从 AIR 消失；返回空错误集函数里的 `errdefer` 体同样不落 AIR。构造侧仍保留 `wrap_errunion_payload`（写入 error 字 0）与 `save_err_return_trace_index` 等 trace 簿记。
- 推断错误集尚未解析时留在 AIR 中的 `Air.@"try"` 或 `is_non_err` 由后端按 `errorSetIsEmpty` 折叠：`lowerTry` 省略 `err != 0` 比较与跳转，`airIsErr` 返回常量，`airErrUnionErr` 返回 0 或原指针。

以下片段摘抄自 2026-12-25 本仓 stage3 的 Debug 输出（`fn catchValue(v: error{}!u32) u32 { return v catch |err| { ... }; }` 与同形状的 `try`）。ZIR 保留完整错误臂，折叠发生在 Sema：

```zig
%351 = is_non_err(%349)
%352 = condbr(%351, {
  ... // err_union_payload_unsafe
}, {
  %357 = err_union_code(%349)
  ... // catch body
})
```

对应的 AIR 只剩载荷读取；LLVM IR 只剩一次固定偏移的 payload load，对比 §6.2 中 `error{Boom}!u32` 的 `icmp ne` + `br`：

```zig
%0 = arg(error{}!u32, 0)
%3 = unwrap_errunion_payload(u32, %0)
%5 = ret_safe(%3)
```

```llvm
%2 = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %1, i32 0, i32 0
%3 = load i32, ptr %2, align 4
ret i32 %3
```

构造侧仍照常写入 error 字，保持 product type 的布局约定：

```llvm
%5 = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %3, i32 0, i32 1
store i16 0, ptr %5, align 2
```

## 7. 设计取舍与成本

### 7.1 设计

1. **errors are values, not exceptions**：没有 unwinding、landing pad、RTTI、异常表；错误返回就是普通 return；`try` 是显式控制流。
2. **error code 是全局稠密整数，0 = 成功**：所有 error set 共享同一个运行时宽度；扩张到同宽 error set 的强转通常是 no-op bitcast；`switch (err)` 是普通整数 switch。
3. **error 字段兼作 tag，所以不做 union overlay**：字段一直存在，代价是 error 字 + padding，收益是无独立 tag、偏移固定、payload 地址稳定。
4. **ABI 不是语言契约**：LLVM 后端选择“有运行时 payload 的 EU 统一 byref/sret”，把寄存器化留给优化器；C ABI 不接受 EU；实际 ABI 由后端和调用约定决定。

### 7.2 成本

| 维度 | 成本 |
|---|---|
| 成功路径 | 一次 `err != 0` 比较 + 分支；一次 payload 固定偏移读取；没有 tag 解码、分配或 unwinding。 |
| 错误路径 | 不需要构造有效 payload；普通 return；Debug 下额外构建 error return trace，release 模式默认关闭。 |
| 大小 | 至少多一个 error 字（默认 2 字节）+ padding；没有 niche 优化；`!void` 退化为 error set，最便宜；`--error-limit` 可以收窄 error 字。 |
| ABI | LLVM `.auto` 对有 payload 的 EU 一律 sret/byref，未内联时是内存往返；优化能消除一部分，但不保证；C ABI 不接受 EU。 |

本文没有做微基准；性能结论来自 IR/汇编形态，不是计时数字。

## 8. 常见误解

| 误解 | 实际 |
|---|---|
| error union 是 `union { err, payload }` 的 overlay。 | 不是。它是 product type，两个字段同时存在，不共享字节。 |
| 成功时用一个独立的 tag 位标记。 | 没有独立 tag；`err == 0` 就是成功标记，error 字段本身就是 tag。 |
| payload 永远在 offset 0。 | 不一定。字段顺序由对齐决定；`!u8`、`![100]u8` 是 error 在前。 |
| 有 payload 的 EU 用两个独立寄存器返回。 | LLVM `.auto` 对这类 EU 一律 byref/sret，返回的是指针；C ABI 直接拒绝 EU。 |
| 大 payload 走栈返回时，error 还在另一个独立寄存器。 | 不是。error 是返回内存块里的一个字段，偏移固定，可直接用内存比较。 |
| `try` / `catch` 需要 tag 解码或 variant 展开。 | 不需要。只有 `err != 0` 比较、分支和固定偏移字段读取。 |
| `try` 自带安全解包检查。 | 没有。`catch unreachable`、强制解包和 error set 收窄才涉及安全检查。 |
| `error{}!T` 的运行时布局等于 `T`，`try` 在 AIR 里仍保留错误分支。 | 空错误集只让错误分支在 Sema 折叠；全局 error 字与 padding 仍在，布局与 `anyerror!T` 相同；AIR 中只剩载荷读取，构造时仍写 error 字 0。 |
| `!*u8` 可以把 error 塞进空指针 niche，变成 8 字节。 | 没有 niche 优化。`!*u8` 是 16 字节。 |
| 可以用 `-fno-llvm` 观察非 LLVM 的 x86_64 后端 ABI。 | 本仓 stage3 只构建 LLVM 后端，`-fno-llvm` 被静默忽略，不会切换后端。 |
| error union 可以跨 C ABI 传递。 | 不能。`finishFunc` / `validateExternType` 会拒绝 EU 作为参数或返回值。 |

## 9. 复现

需要保留的探针放 `tests-probe/`（git 跟踪）；一次性的测量值放 `work/tmp/scratch/`。下面的命令都在仓库根执行，cache 按 `docs/workspace.md` §2 使用 `work/cache/local` 与共享的 `work/cache/global`：

```sh
source work/lib/dir.sh
zig_co_use_cache local
mkdir -p work/tmp/scratch/eu-abi
```

把最小源文件写入 `work/tmp/scratch/eu-abi/eu.zig`：

```zig
pub noinline fn make_u32(x: u32) anyerror!u32 {
    if (x == 0) return error.Bad;
    return x + 1;
}

pub noinline fn try_u32(x: u32) anyerror!u32 {
    const y = try make_u32(x);
    return y + 1;
}

export fn root(x: u32) u32 {
    return try_u32(x) catch 0;
}
```

`export fn root` 负责保留调用链，避免未使用的 `pub` 函数被优化掉。

LLVM IR：

```sh
./zig build-obj \
    -femit-llvm-ir=work/tmp/scratch/eu-abi/eu.ll \
    -femit-bin=work/tmp/scratch/eu-abi/eu.o \
    -O ReleaseFast \
    work/tmp/scratch/eu-abi/eu.zig
```

把 `@sizeOf` / `@alignOf` 探针写入 `work/tmp/scratch/eu-abi/size.zig`：

```zig
const std = @import("std");

pub fn main() void {
    std.debug.print("{} {} {} {}\n", .{
        @sizeOf(anyerror!u8), @sizeOf(anyerror!u32),
        @sizeOf(anyerror!u64), @sizeOf(anyerror!*u8),
    });
}
```

```sh
./zig run -O ReleaseFast work/tmp/scratch/eu-abi/size.zig
./zig run -O ReleaseFast --error-limit 100 work/tmp/scratch/eu-abi/size.zig
```

`--error-limit` 会改变整个编译单元的 error 宽度，所以第二行同时改变 `anyerror` 和所有具体 error set 的大小。

## 10. 源码锚点

下表路径均相对仓库根；检索时优先用符号名，不依赖行号。

| 内容 | 位置 |
|---|---|
| error union 类型 key（只有 error set 与 payload） | `src/InternPool.zig` `Key.ErrorUnionType` |
| error 值 0 保留 | `src/InternPool.zig` `GlobalErrorSet.Index.none` |
| error 整数的类型与宽度 | `src/Zcu.zig` `ErrorInt`、`errorSetBits` |
| 默认 error limit | `src/Compilation.zig` 中 `error_limit` 的默认值 |
| EU 大小/对齐公式 | `src/Type.zig` `abiSizeInner`、`abiAlignmentInnerErrorUnion` |
| 内存偏移 | `src/codegen.zig` `errUnionPayloadOffset`、`errUnionErrorOffset` |
| LLVM EU 类型 | `src/codegen/llvm.zig` `lowerType` 的 `.error_union_type` 分支 |
| byref 判定 | `src/codegen/llvm.zig` `isByRef` |
| `.auto` 返回/参数 | `src/codegen/llvm.zig` `returnTypeByRef`、`firstParamSRet` |
| `try` lowering | `src/codegen/llvm.zig` `lowerTry` |
| is_err / wrap / unwrap | `src/codegen/llvm.zig` `airIsErr`、`airWrapErrUnionPayload`、`airWrapErrUnionErr` |
| AIR `try` 语义 | `src/Air.zig` 的 `@"try"` / `try_cold` / `try_ptr` 文档 |
| Sema `try` / catch | `src/Sema.zig` `zirTry`、`zirTryPtr`、`zirSwitchBlockErrUnion`、`analyzeErrUnionPayload`、`analyzeIsNonErrComptimeOnly` |
| error set 空判定与无值类型 | `src/Type.zig` `errorSetIsEmpty`、`src/InternPool.zig` `isNoReturn`、`src/Sema.zig` `zirAlignOf` |
| AstGen catch lowering | `lib/std/zig/AstGen.zig` `switchExprErrUnion` |
| Debug error tracing 默认 | `src/Compilation/Config.zig` `root_error_tracing` |
| C ABI 拒绝 EU | `src/Sema.zig` `finishFunc`、`validateExternType` |
| `-fno-llvm` 被忽略 | `src/main.zig` 的参数解析 |
| 只构建 LLVM 后端 | `src/Compilation/Config.zig` 的 `use_llvm` / `llvm_only` 分支 |

## 11. 边界

- 尺寸与字段顺序是 x86_64-linux + 默认 `--error-limit` 的测量值；其他目标上 C ABI 分类不同，但 `.auto` 的 byref/sret 规则由 `isByRef` 按类型统一决定，不按目标散落。
- 本文没有做微基准；性能结论来自 IR/汇编形态，不是计时数字。
- `z_fn` 的 `ActorRet` 包装是另一层 ABI；普通函数的 EU 规则仍如本文。
- `--error-limit 0` 使 `errorSetBits` 归零，按布局公式 EU 会退化成 payload 的布局；本仓 stage3 在该配置下于 LLVM codegen 的 `errorIntType` 处中止（2026-12-25 测量值），因此没有可观测的运行时布局。
- 行号不入档；需要定位时用第 10 节的符号名检索。
