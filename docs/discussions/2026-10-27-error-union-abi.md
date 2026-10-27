# error union 的运行时表示与调用 ABI（Zig 0.15.2 源码考据）

> **落档（2026-10-27）**：为回答“error union 是否是 `union { err, payload }`、是否用两个独立寄存器、`try`/`catch` 是否有解包开销”做的源码调研。结论对理解本仓的错误路径与帧布局有参考价值，故独立成文。状态：源码考据完成，无代码改动。
>
> **判据口径**：`docs/discussions/` 只作参考、**不作判据**；行为以 `docs/zpass-final.md` 和实际编译器为准。行号是当前 `work/zig-src`（Zig 0.15.2 fork）的时点读数，会随上游漂移；每条证据同时给函数名锚点。
>
> **实测目标**：x86_64-linux，默认 `--error-limit`。IR/汇编用官方 0.15.2 实测；`work/zig-src` 的 vendor 基线就是 0.15.2，本仓 stage3 由同一源码构建。范围是普通函数的 error union；`z_fn` 的 `ActorRet` 包装不在本文范围。

## 1. 结论先行

| 猜想 | 结论 |
|---|---|
| 是 `union { err: u16, payload: T }` 的 overlay？ | **否**。运行时是 payload 与 err 两个字段的 product type（struct 式布局；字段顺序按对齐可交换，可能是 `{payload, err}` 或 `{err, payload}`），`err == 0` 表示成功；两个字段同时存在，不 overlay。 |
| 不物化 EU 时用两个独立寄存器？ | **否**。没有“按使用方式切换 ABI”的规则；ABI 由后端与调用约定决定。 |
| payload 能进寄存器时就是 2 个寄存器？ | **否**。0.15.2 LLVM `.auto` 对所有有 payload 的 EU 用 byref/sret；自研 x86_64 后端 `<= 8` 字节用**一个**寄存器，`> 8` 字节用内存。 |
| payload 太大走栈返回，error 仍是独立寄存器？ | **否**。内存模式下 error 是返回内存块里的一个字段（固定偏移），可用 `cmp word ptr [ptr+off], 0` 直接比较；不是独立寄存器。 |
| `try`/`catch` 没有解包开销？ | **语义上对，机器层要看优化**：没有 tag 解码、没有 variant 展开；只有 `err != 0` 比较 + 分支 + 固定偏移字段读取。未优化时这个读取可能是一次 load；内联/SROA 后可变成寄存器比较甚至完全消失。 |

一句话：**error 字段就是 tag（0 = 成功），EU 是 product type；`try` 只用这个 tag 做分支，payload 按固定偏移取，不做传统 tagged union 的解包。但当前 Zig 的 EU ABI 不是“两个独立寄存器”。**

## 2. 类型与内存布局

### 2.1 类型层

`InternPool` 里 error union 的 key 就是两个类型，没有独立的 bool tag：

```zig
// work/zig-src/src/InternPool.zig
pub const ErrorUnionType = extern struct {
    error_set_type: Index,
    payload_type: Index,
};
```

运行时“tag”就是 error 值本身。

### 2.2 error 值是什么

- error set 在运行时是一个无符号整数，默认 `u16`。
- 所有 error 名字在整个编译单元里被分配成从 1 开始的稠密整数；`0` 保留表示“没有错误”。

```zig
// work/zig-src/src/InternPool.zig
const Index = enum(Zcu.ErrorInt) {
    none = 0,
    _,
};
```

默认宽度：

```zig
// work/zig-src/src/Compilation.zig
const error_limit = options.error_limit orelse (std.math.maxInt(u16) - 1);
```

```zig
// work/zig-src/src/Zcu.zig
pub fn errorSetBits(zcu: *const Zcu) u16 {
    ...
    return @as(u16, std.math.log2_int(ErrorInt, zcu.error_limit)) + 1;
}
```

默认 `error_limit = 65534`，所以 `errorSetBits = 16`，即 error 字段默认 2 字节。`--error-limit` 会改变整个编译单元里所有 error set 的宽度，因此也改变 error union 的布局。`ErrorInt` 本身是 `u32`，理论上可到 32 位。

### 2.3 布局公式

源码：

- `work/zig-src/src/Type.zig:1375`（error union 的 `abiSizeInner`）
- `work/zig-src/src/Type.zig:1182`（`abiAlignmentInnerErrorUnion`）
- `work/zig-src/src/codegen.zig:1226`（`errUnionPayloadOffset`）
- `work/zig-src/src/codegen.zig:1237`（`errUnionErrorOffset`）

设：

- `s_e = @sizeOf(anyerror)`，默认 2
- `a_e = @alignOf(anyerror)`，默认 2
- `s_p = @sizeOf(T)`，`a_p = @alignOf(T)`

布局规则：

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

也就是：**谁的对齐要求大，谁放在前面**；另一个字段放在后面，最后按较大的对齐向上取整。字段顺序是布局优化的结果，不是语言语义。

### 2.4 实测大小与字段顺序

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

注意 `!u8`、`![100]u8` 是 **error 在前**，因为 payload 对齐 1 < error 对齐 2；`u16` 及以上的标量通常是 payload 在前。因此“payload 永远在 offset 0”是错的。

字节 dump 验证 `var eu: anyerror![4]u8 = .{ 1, 2, 3, 4 };`：

```text
00 00 01 02 03 04
```

前两个字节是 `err = 0`，后面是 payload，确实是 error 在前。

### 2.5 为什么不是 `union { err, payload }`

因为 **`err == 0` 就是“成功”这个 tag**。如果做成 C union 的 overlay：

```zig
union { err: u16, payload: T }
```

成功时 payload 会覆盖 `err` 字段，`0` 这个成功标记就不存在了。要让它工作，必须再加一个独立的 tag/bit，或者依赖 `T` 的某个非法值做 niche。

Zig 选择让 error 字段**一直存在**，既当 tag 又当错误码。代价是 EU 至少多一个 error 字（默认 2 字节）加 padding；收益是：

- 不需要单独的 tag；
- `try` 只比较 error 字；
- payload 地址稳定，`if (eu) |*p|` 可以直接拿到指向 payload 的指针；
- 没有 type punning / active field 的问题。

所以它更像 Rust 的 `Result<T, E>`（product type），而不是 `union(enum) { payload, err }`（sum type）。事实上，Zig 的 `union(enum)` 和 EU 在不少尺寸上相同（例如 `!u64` 与 `union(enum) { payload: u64, err: anyerror }` 都是 16 字节），但 EU 没有独立的 tag 字段。

### 2.6 没有 niche 优化

`!*u8` 是 16 字节，不是 8 字节；Zig 不会把 error 塞进空指针的 niche。布局代码永远存两个字段。payload 没有运行时位时（最常见的是 `!void`；`!noreturn` 同理），整个 EU 退化成 error set 本身（2 字节）。

## 3. LLVM IR 类型

`lowerType` 对 error union 的处理在 `work/zig-src/src/codegen/llvm.zig:3239`，逻辑和上面的布局公式一致：

```zig
.error_union_type => |error_union_type| {
    const error_type = try o.errorIntType(pt);
    if (!payload_type.hasRuntimeBitsIgnoreComptime(zcu))
        return error_type; // !void 就是 i16

    // 按对齐决定字段顺序
    if (error_align > payload_align) {
        fields = { error_type, payload_type, padding };
    } else {
        fields = { payload_type, error_type, padding };
    }
    return structType(fields);
}
```

实际 IR：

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

常量 lowering 也一样：成功是 `{ payload, 0 }`，失败是 `{ undef, err }`（`codegen/llvm.zig:3767` 附近）。

## 4. 调用 ABI：为什么“两个寄存器”不成立

### 4.1 LLVM `.auto`：有运行时 payload 的 EU 都 byref/sret

`work/zig-src/src/codegen/llvm.zig:13046` 的 `isByRef` 是“LLVM 值是直接值还是指针”的唯一判断源。对 error union：

```zig
.error_union => {
    const payload_ty = ty.errorUnionPayload(zcu);
    if (!payload_ty.hasRuntimeBitsIgnoreComptime(zcu)) {
        return false; // !void 按值 i16
    }
    return true;      // 其余 EU 一律 byref
},
```

`.auto` 参数 lowering（`ParamTypeIterator.nextInner`，约 12720 行）直接走 `isByRef -> .byref`：

- 参数：LLVM `ptr`，加 `readonly`/`nonnull`/`align` 属性；
- 返回：`sret` 指针，函数返回 `void`。

`returnTypeByRef` / `firstParamSRet` 对 `.auto` 也确认了这一点：

```zig
// codegen/llvm.zig:12457
fn returnTypeByRef(zcu, target, ty) bool {
    if (isByRef(ty, zcu)) return true;
    ...
}

// codegen/llvm.zig:12472
fn firstParamSRet(fn_info, zcu, target) bool {
    ...
    .auto => returnTypeByRef(zcu, target, return_type),
    ...
}
```

实测 `pub noinline fn make_u32(x: u32) anyerror!u32`，ReleaseFast IR：

```llvm
define internal fastcc void @t.make_u32(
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

不是 `{i32, i16}` 按值返回，而是 `ptr sret`。Debug 下还多一个 error trace 指针参数：

```llvm
define internal fastcc void @t.make_u32(
    ptr noalias nonnull sret({ i32, i16, [2 x i8] }) %0,
    ptr nonnull %1,   ; error return trace
    i32 %2
)
```

`!void` 是例外，因为 payload 没有运行时位，`isByRef` 为 false：

```llvm
define internal fastcc range(i16 0, 2) i16 @v.check(i32 %0)
```

直接返回 `i16`，这才是真正的“一个寄存器”。

### 4.2 C ABI：error union 根本不允许

`export fn f() anyerror!u32` 会被 Sema 直接拒绝：

```text
error: return type 'anyerror!u32' not allowed in function with calling convention 'x86_64_sysv'
```

参数也一样：

```text
error: parameter of type 'anyerror!u32' not allowed in function with calling convention 'x86_64_sysv'
```

原因在 `Sema.zig` 的 `finishFunc` / `validateExternType`：error union 不是 extern-compatible 类型。所以不存在“error union 的 C ABI”。

如果手动定义纯整数字段的 `extern struct { payload: T, err: u16 }`，那才是 C ABI 的地盘。SysV x86_64 的返回值分类（纯整数字段）：

- `size <= 8`：一个 eightbyte，一个寄存器；
- `8 < size <= 16`：两个 eightbyte，两个寄存器；
- `size > 16`：内存返回。

error 只有落在第二个 eightbyte 时才单独占一个寄存器。例如：

```c
struct eu32 { uint32_t payload; uint16_t err; }; // size 8
struct eu64 { uint64_t payload; uint16_t err; }; // size 16
```

clang `-O2`：

```asm
; eu32: 一个寄存器 RAX，error 在 bits 32..47
make32:
    xorl %ecx, %ecx
    testl %edi, %edi
    sete %cl
    shlq $32, %rcx
    leal 1(%rdi), %eax
    orq %rcx, %rax
    retq

; eu64: RAX = payload, RDX = error
make64:
    xorl %edx, %edx
    testq %rdi, %rdi
    sete %dl
    leaq 1(%rdi), %rax
    retq
```

所以“两个寄存器”只在“C ABI + 至少 16 字节的结构”时出现；`!u32` 这种 8 字节的 EU，即使走 C ABI 也是**一个**寄存器，error 与 payload 共享同一个 eightbyte。

### 4.3 自研 x86_64 后端：一个寄存器或内存，没有两个寄存器

`src/arch/x86_64/CodeGen.zig` 的 `.auto` ABI（`resolveCallingConventionValues`，约 185565 行）：

- 返回：`ret_size <= 8` -> 一个 GP 寄存器；否则 -> 间接内存（sret 指针）；
- 参数：`param_size <= 8` -> 一个 GP 寄存器；否则 -> 栈（`load_frame`）。

所以：

- `!u32`：size 8 -> RAX，整个 EU 在 RAX 中；error 在 bits 32..47。
- `!u64`：size 16 -> 间接内存；error 在内存块 offset 8。
- `!void`：size 2 -> 一个寄存器。
- `!u8`：size 4 -> 一个寄存器；error 在低 16 位，payload 在 bits 16..23。

反汇编 `!u32` 的 `try`：

```asm
mov %rax,%rdx
shr $0x20,%rdx      ; 取 error（offset 4）
cmp $0x0,%dx
...
and $0xffffffff,%edx ; 成功路径取 payload（offset 0）
```

这是**一个寄存器内部按偏移拆分**，不是两个独立寄存器。`!u64` 的 `try` 则是从内存 `[ptr+8]` 读 error。

## 5. `try` / `catch` 到底做了什么

### 5.1 AIR 层

`try` 是一个单独的 AIR 指令，不是“先 is_err 再 unwrap”的普通组合：

```zig
// work/zig-src/src/Air.zig:446
/// Given an operand which is an error union, splits control flow. In
/// case of error, control flow goes into the block that is part of this
/// instruction, ...
/// In the case of non-error, control flow proceeds to the next instruction
/// after the `try`, with the result of this instruction being the unwrapped
/// payload value, ...
@"try",
```

`catch` 在 AstGen 里被降成 `switch_block_err_union`（`lib/std/zig/AstGen.zig:7277` 的 `switchExprErrUnion`），Sema 再用 `is_non_err` + `cond_br` + `unwrap_errunion_payload` / `unwrap_errunion_err` 实现（`Sema.zig:12587`）。

### 5.2 LLVM 后端

`lowerTry`（`codegen/llvm.zig:6539`）的核心（示意）：

```zig
const err_field_index = try errUnionErrorOffset(payload_ty, pt);
if (operand_is_ptr or isByRef(err_union_ty, zcu)) {
    const err_field_ptr = gepStruct(err_union_llvm_ty, err_union, err_field_index);
    loaded = load(error_type, err_field_ptr);
} else {
    loaded = extractValue(err_union, &.{err_field_index});
}
const is_err = icmp(.ne, loaded, 0);
brCond(is_err, return_block, continue_block, .else_likely);
```

普通 `try` 把错误分支标成 unlikely；`try_cold` 还会在错误块加 `@llvm.assume` cold。

成功路径：

```zig
const offset = try errUnionPayloadOffset(payload_ty, pt);
if (operand_is_ptr) return gepStruct(...);
else if (isByRef(err_union_ty)) {
    const payload_ptr = gepStruct(...);
    // 大 payload 可以直接返回指针，不复制
    if (isByRef(payload_ty)) {
        if (can_elide_load) return payload_ptr;
        return loadByRef(...);
    }
    return load(payload_ty, payload_ptr);
}
return extractValue(err_union, &.{offset});
```

实际 IR：

```llvm
%errp = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %eu, i32 0, i32 1
%e = load i16, ptr %errp
%bad = icmp ne i16 %e, 0
br i1 %bad, label %TryRet, label %TryCont

TryCont:
%payp = getelementptr inbounds { i32, i16, [2 x i8] }, ptr %eu, i32 0, i32 0
%p = load i32, ptr %payp
```

没有 tag 解码，没有 variant switch，没有额外分配。`error` 字段在编译期已知的固定偏移；成功判断是 `err != 0`；payload 是另一个固定偏移的字段。

### 5.3 错误路径很轻

`airWrapErrUnionErr`（`codegen/llvm.zig:8381`）只写 error 字段，payload 留 `undef`：

```zig
// TODO set payload bytes to undef
const undef = try o.builder.undefValue(err_un_llvm_ty);
return self.wip.insertValue(undef, operand, &.{error_offset}, "");
```

在内存模式下，`airWrapErrUnionErr` 也只写 error 字段；`try` 的错误返回路径在未优化 IR 里可能整块复制，但 LLVM 可以收缩成只写 error 字段。LLVM 的 `initializes` 属性会精确记录这一点，比如 `!u32` 的 `try` 错误路径只初始化 `(4,6)`：

```llvm
define internal fastcc void @t.try_u32(
    ptr noalias nocapture nonnull writeonly initializes((4, 6)) %0,
    i32 %1
)
```

这意味着错误路径不需要碰 payload，不需要构造完整的 EU。

### 5.4 内存模式下的“解包”是一次 load / 内存比较

在 0.15.2 LLVM 后端，`.auto` 的 `!u32` 也是 sret。未优化/未内联时，调用方会：

```asm
lea rdi, [rbp - 44]
call t.try_u32
cmp word ptr [rbp - 40], 0   ; error 字段，直接内存操作数
jne ...
mov r12d, dword ptr [rbp - 44] ; 成功路径才读 payload
```

所以它不是“读一个寄存器”，而是“读返回内存块里的 error 字段”。但 x86 可以把 load 折进 `cmp` 的内存操作数，所以仍然是一条指令。

如果内联 + SROA，EU 可以完全消失。例如：

```zig
fn make_u32(x: u32) anyerror!u32 {
    if (x == 0) return error.Bad;
    return x + 1;
}
export fn root(x: u32) u32 {
    const y = make_u32(x) catch return 99;
    return y + 1;
}
```

ReleaseFast 汇编：

```asm
root:
    lea ecx, [rdi + 2]
    test edi, edi
    mov eax, 99
    cmovne eax, ecx
    ret
```

EU 的构造、error 判断、payload 读取全被优化掉了。

### 5.5 Debug 的额外成本：error return trace

Debug 默认开启 error tracing（`Compilation/Config.zig` 的 `root_error_tracing`：`.Debug => true`，ReleaseFast/Small 为 false）。开启后：

- 每个可返回 error 的 `.auto` 函数多一个隐藏的 `*StackTrace` 参数；
- 错误路径调用 `builtin.returnError` 构建 trace；
- `try` 也要把 trace 指针传给被调用者。

这会让 Debug 下 error 返回明显变贵，但它不是 EU 布局的一部分。ReleaseFast 默认关闭，可用 `-ferror-tracing` 强制打开，或 `-fno-error-tracing` 在 Debug 关闭。

### 5.6 安全检查和空 error set

- `try` 本身**不加**安全解包检查（`analyzeErrUnionPayload(..., false)`），因为它只是把错误继续返回。
- `catch unreachable` 的错误路径是一个 `unreachable` 指令：Debug/ReleaseSafe 下会 panic，ReleaseFast 下是 UB；它不是 EU 布局的额外开销。
- 把 `anyerror` 收窄到具体 error set 时，安全模式会插入 `error_set_has_value` 检查；ReleaseFast 不加。这个检查可能是一个 switch/查表，不是零成本。
- 如果 error set 被证明为空，`try`/`catch` 在 Sema 就退化为直接取 payload；后端连 `err != 0` 分支都不生成（`lowerTry` 里有 `errorSetIsEmpty` 判断）。

## 6. 设计思想

1. **errors are values, not exceptions**
   - 没有 unwinding、landing pad、RTTI、异常表；
   - 错误返回就是普通 return；
   - `try` 是显式控制流，错误路径就是一个分支到 return 块。

2. **error code 是全局稠密整数，0 = 成功**
   - 所有 error set 共享同一个运行时宽度（默认 16 位）；
   - 子集/超集强转在运行时通常是 no-op bitcast（宽度相同）；
   - `switch (err)` 就是普通整数 switch，可利用跳转表；
   - 代价是具体 error set 默认也至少 2 字节，而不是按集合大小压缩。

3. **error 字段兼作 tag，所以不做 union overlay**
   - 如果 overlay，成功时 payload 会覆盖 0 tag；
   - 要么加独立 tag，要么依赖 niche；
   - Zig 选择“error 字段一直存在”，代价是多一个 error 字 + padding，收益是无独立 tag、字段偏移固定、payload 地址稳定。

4. **ABI 不是语言契约，后端可自由选择**
   - LLVM 后端的选择是：把所有有 payload 的聚合类型（包括 EU）统一按 byref/sret 传递，AIR 值与 LLVM 值的对应关系因此很简单；寄存器化交给 LLVM 的 SROA/mem2reg。
   - 自研 x86_64 后端用“`<= 8` 字节单寄存器 / 否则内存”的简单规则；
   - C ABI 不接受 EU，所以不存在稳定的跨语言 EU ABI。

## 7. 性能结论

### 成功路径

- 一次 `err != 0` 比较 + 分支；
- 一次 payload 字段读取（寄存器或内存；大 payload 可以只返回指针不复制）；
- 没有 tag 解码、没有分配、没有 unwinding；
- 内联/SROA 后通常变成寄存器比较，甚至完全消失。

### 错误路径

- 只写/传递 error 字段，payload 不碰；
- 普通 return，不 unwinding；
- Debug 下额外构建 error return trace，ReleaseFast 默认关闭；
- `catch unreachable` 的错误路径（`unreachable`）在 Debug/ReleaseSafe 会 panic，ReleaseFast 是 UB；error set 收窄在安全模式另有 `error_set_has_value` 检查。

### 大小成本

- 至少多一个 error 字（默认 2 字节）+ padding；
- 没有 niche 优化：`!*u8` 是 16 字节，`!u64` 是 16 字节；
- `!void` 退化成 2 字节的 error set，最便宜；
- `--error-limit` 可以调小 error 字宽度（例如 100 时 `anyerror` 是 1 字节，`!u8` 从 4 字节降到 2 字节）。

### ABI 成本

- 0.15.2 LLVM `.auto`：有运行时 payload 的 EU 一律 sret，跨函数未内联时是内存往返；LLVM 优化能消除一部分，但不能保证；
- 自研 x86_64：`<= 8` 单寄存器，`> 8` 内存；
- 没有“两个独立寄存器”的 EU ABI；C ABI 也不接受 EU。

## 8. 复现方式

按仓库规范，探针放 `work/tmp/`（gitignored），不要放 `/tmp`：

```sh
mkdir -p work/tmp/eu-abi
cd work/tmp/eu-abi
```

下面的编译命令为简洁省略了 `--global-cache-dir` / `--cache-dir`；实际执行按 `conventions.md` 把它们指向仓库根下的 `work/tmp/gc-eu-abi` 与 `work/tmp/cache-eu-abi`（从当前目录写 `../../../work/tmp/...`）。

最小源文件：

```zig
pub noinline fn make_u32(x: u32) anyerror!u32 {
    if (x == 0) return error.Bad;
    return x + 1;
}
pub noinline fn make_u64(x: u64) anyerror!u64 {
    if (x == 0) return error.Bad;
    return x + 1;
}
pub noinline fn make_u8(x: u8) anyerror!u8 {
    if (x == 0) return error.Bad;
    return x + 1;
}
pub noinline fn try_u32(x: u32) anyerror!u32 {
    const y = try make_u32(x);
    return y + 1;
}
pub fn catch_u32(x: u32) u32 {
    return make_u32(x) catch 0;
}
export fn root(x: u32) u32 {
    return catch_u32(x);
}
```

LLVM IR（`.auto`）：

```sh
../../../zig build-obj -femit-llvm-ir=eu.ll -O ReleaseFast eu.zig
```

自研 x86_64 后端：

```sh
../../../zig build-obj -fno-llvm -femit-bin=eu-x86.o -O ReleaseFast eu.zig
objdump -d eu-x86.o
```

查看 `@sizeOf` / `@alignOf`：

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
../../../zig run -O ReleaseFast size.zig
```

`--error-limit` 对布局的影响：

```sh
../../../zig run -O ReleaseFast --error-limit 100 size.zig
```

## 9. 源码锚点

下表路径均相对 `work/zig-src/`。

| 内容 | 位置 |
|---|---|
| error union 类型 key | `src/InternPool.zig` `ErrorUnionType` |
| error 值 0 保留 | `src/InternPool.zig` `GlobalErrorSet.Index.none = 0` |
| 默认 error 宽度 | `src/Compilation.zig:2109`、`src/Zcu.zig:3802` |
| EU 大小/对齐公式 | `src/Type.zig:1375`、`src/Type.zig:1182` |
| 内存偏移 | `src/codegen.zig:1226`、`src/codegen.zig:1237` |
| LLVM EU 类型 | `src/codegen/llvm.zig:3239`、`:3087` |
| byref 判定 | `src/codegen/llvm.zig:13046`、`:13111` |
| `.auto` 参数/返回 | `src/codegen/llvm.zig:12720`、`:12457`、`:12472`、`:12501` |
| `try` lowering | `src/codegen/llvm.zig:6539` |
| is_err / unwrap / wrap | `src/codegen/llvm.zig:7962`、`:8097`、`:8133`、`:8334`、`:8381` |
| AIR `try` 语义 | `src/Air.zig:446`、`:504` |
| Sema `try` / catch | `src/Sema.zig:20034`、`:10243`、`:12587` |
| 自研 x86_64 `try` / ABI | `src/arch/x86_64/CodeGen.zig:179010`、`:179127`、`:185565` |
| AstGen catch lowering | `lib/std/zig/AstGen.zig:7277` |

## 10. 边界与未覆盖

- 尺寸/ABI 数据是 x86_64-linux + 默认 `--error-limit` 的读数；其他目标（尤其 AArch64/Windows）的 C ABI 分类不同，但有运行时 payload 的 EU 在 Zig `.auto` 下的 byref/sret 规则由 `isByRef` 统一决定。
- 本文没有做微基准；性能结论来自 IR/汇编形态，不是计时数字。
- `z_fn` 的 `ActorRet` 包装是另一层 ABI（见 `codegen/llvm.zig` 中 `airWrapErrUnionPayload` 的 z_fn 注释），普通函数的 EU 规则仍如本文。
- 行号是时点读数；检索时优先用函数名锚点。
