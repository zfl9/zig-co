# Task/Frame 字段对齐与 tuple align 扩展审查

> **落档（2026-10-29）**：只读审查。读的是当前 fork 的 `InternPool` / `Type` / `z_lowering` /
> `codegen/llvm` 及相关后端；**未改编译器源码**。定向跑了现有对齐用例，并在 `/tmp` 放了临时探针
> （不入库）。本文只作参考，不作判据；可执行项转正时按 `docs/README.md` 的层级更新
> `docs/open-issues.md`，语义契约仍以 `docs/z-spec.md` 为准。
>
> **基线**：仓 HEAD `3d6ec9fa`，工作树干净。下文行号是落档时工作树的定位；若后续 HEAD 前进，
> 按符号名重新定位。
>
> **证据边界**：本次只跑了 11 个定向 `tests/` 用例和若干临时探针，**未跑全量矩阵、未跑
> ReleaseFast/ReleaseSafe 对照、未做非 x86-64 目标验证**。因此“未发现当前可达错码”限定在
> 已检查的代码路径与已跑用例上；实施后仍应按项目水线跑完整矩阵。

---

## 0. 结论

1. **在受支持的 LLVM-only 路径上，zfn 局部变量的 `align(N)` 保证是闭合的**。局部 alloc 的
   `*align(N) T` 会进入 frame 槽的 declared align，进而进入 tuple 版式、任务分配对齐、
   frame 起始偏移和子帧槽；`@alignCast`、地址取模、vector 参数/结果、零尺寸对齐局部等形状
   都能通过。
2. **当前未发现 LLVM 路径上可达的错码**。主链的 `alloc_align`、`frame_start`、`alloc_size`
   三者由同一组公式推导；`checkSlotAlign` 又把 frame 派生指针限制为自然指针，实际更高对齐由
   版式保证。
3. **tuple 的 align 扩展不是“全仓库完整自洽”**。`InternPool -> Type -> LLVM` 主链完整，但
   `link/Dwarf`、C 后端、self-hosted AArch64/x86_64、SPIR-V 以及 `Sema` 的 `@typeInfo`
   仍按自然对齐读取 tuple；`codegen/llvm.zig` 的 `lowerValue` 也还保留 zero-bit 字段的旧口径。
   这些缺口目前不可达或位于非 z 支持后端，因为用户源码无法构造“字段对齐超过自然对齐”的 tuple，
   而 frame tuple 又只经指针使用。
4. **两个当前就值得修的小问题**：
   - `InternPool.TupleTypeInit.field_aligns` 的注释仍写 “replaces”，与代码的 floor/max 语义相反。
   - 子帧槽总是写 declared align，即使它等于槽类型的自然对齐；这会让每个带 zcall 的 frame
     都携带 `any_aligned_fields` 元数据，破坏“没有需要就不带 align”的默认关成本模型。
5. **设计总体合理，但适合按“内部 frame 表示”而不是“通用 tuple 特性”来维护**。如果以后
   开放非 LLVM 后端，应把 tuple 布局收成一个共享 helper，或在不支持的 tuple 分支对
   `aligns.len != 0` 显式 fail-loud，避免逐后端静默分叉。

---

## 1. 当前对齐链路盘点

### 1.1 Task 头

Task 头是普通 auto struct，不需要额外的字段对齐扩展：

- `@alignOf(@Task())` 自动包含 `entry`、`state` payload、`ctx`、指针字段的最大对齐。
- `@spawn` 计算：
  - `A = alloc_align = max(@alignOf(@Task()), frame_align(f))`
  - `frame_start = alignForward(@sizeOf(@Task()), A)`
  - `allocation_size = frame_start + frame_size`
  见 `z_lowering.zig:5000-5019`。
- `alloc_align` / `alloc_size` 写进任务头：`z_lowering.zig:5373-5394`。
- `@resume` / `@cancel` 不存 frame offset，而是从任务头读 `alloc_align` 重算同一个
  `alignForward`：`z_lowering.zig:4045-4110`。
- `Task.free` 使用头里保存的 `alloc_align`，不用 `@alignOf(Task)`。

这条链是自洽的：任务头对齐、frame 对齐、分配请求、frame 起始、释放对齐都用同一组值。
`allocation_size > u32::max` 会走 `frame-too-large` decline；`Alignment` 的上限来自
`align_ty = u29`，最大 2^28，装得进 `alloc_align: u32`。

### 1.2 Frame 槽

1. `var x: T align(N)` 在 AIR 里表现为 alloc 指针类型 `*align(N) T`。
2. frame 槽收集时读 `alloc_ty.ptrAlignment()`；只有 `N > @alignOf(T)` 才写
   `FrameLayout.aligns`：`z_lowering.zig:9911-9924`。
3. `FrameLayout.requireSlotAlign` 用 max 记录：`z_lowering.zig:1144-1151`。
4. 收口成 tuple 时传 `.field_aligns`：`z_lowering.zig:1259-1267`。
5. `InternPool.getTupleType` 把逐字段对齐打包进 extra，并让 `any_aligned_fields` 参与
   key/hash/eql：`InternPool.zig:9116-9171`。表示层的其它闭环也已在位：
   `Tag.encodings.type_tuple` 有 `field_aligns` 条件尾随 schema（`InternPool.zig:5827-5842`），
   `InternPool` size stats 计入 align word（`InternPool.zig:11280-11287`），static tuple key
   的 `aligns = .empty` 已更新（`InternPool.zig:5336-5341`）。
6. `Type` 的布局入口读 declared align：
   - `abiAlignmentInner`：`Type.zig:1116-1135`
   - `fieldAlignmentInner`：`Type.zig:3192-3202`
   - `structFieldOffset`：`Type.zig:3379-3410`
   - `abiSizeInner` 通过 `structFieldOffset(field_count)` 得到 size：`Type.zig:1508-1518`
7. LLVM 后端同步：
   - `lowerType` 用 `t.fieldAlignment` 插 padding，并**先对齐再跳过 zero-bit 字段**：
     `codegen/llvm.zig:3358-3405`
   - debug info 同样处理 zero-bit 字段：`codegen/llvm.zig:2311-2365`
   - `lowerValue` 的 tuple 常量路径也读 `ty.fieldAlignment`，但 zero-bit 顺序仍有缺口，见 §3.3
8. 子帧槽取所有 child frame 的最大对齐，用 declared slot align 表达：
   `z_lowering.zig:9799-9807`、`9992-9995`。
9. `checkSlotAlign` 要求 frame 派生指针仍声明**自然指针类型**，实际更高对齐由 tuple 布局保证：
   `z_lowering.zig:9100-9149`。

核心语义是：

> declared alignment 是**下界（floor）**，布局取 `max(自然对齐, 声明值)`。

这比“replace”语义安全：frame 槽不能比字段类型的自然对齐更弱，声明值低于自然值时也不会破坏
ABI。`Type.zig` 当前实现与 `docs/z-spec.md` 的“取较大者”描述一致。

### 1.3 局部变量的访问指针

frame 槽的访问指针使用 `naturalPtrType`（`*T`），不是 `*align(N) T`：

- local slot 改写：`z_lowering.zig:10242-10250`
- spill 槽：`z_lowering.zig:10346-10349`
- loop-switch 槽：`z_lowering.zig:10396-10399`
- value container 槽：`z_lowering.zig:10435-10438`
- call result 槽：`z_lowering.zig:10458-10461`
- yield 槽：`z_lowering.zig:10482-10495`
- spawn frame / child frame 参数槽：`z_lowering.zig:5500-5513`、`7908-7928`

这不是丢对齐，而是刻意把“实际地址至少自然对齐”与“用户声明的更高对齐”分开：
地址由 tuple 版式保证，用户级的 `@alignCast` 由程序自己表达；`checkSlotAlign` 会拒绝
声明高于实际保证的指针类型，避免 LLVM 把对齐声明当成真。

---

## 2. 已验证的部分

定向用例：

```sh
./work/run-tests.sh frame-align spawn-align vector-param-cross vector-result-cross \
    spawn-vector-arg aligncast task-head-layout
```

结果：`pass=11`，覆盖：

- `tests/frame-align-32-cross.zig`
- `tests/frame-align-child-mixed.zig`
- `tests/frame-align-hostile-alloc.zig`
- `tests/frame-align-zero-sized-cross.zig`
- `tests/spawn-align-request.zig`
- `tests/vector-param-cross.zig`
- `tests/vector-result-cross.zig`
- `tests/spawn-vector-arg.zig`
- `tests/aligncast-cross.zig`
- `tests/aligncast-u8ptr-cross.zig`
- `tests/task-head-layout.zig`

另用 `/tmp` 临时探针（未改源码、未入库）验证：

- 三层 zcall 级联，局部变量分别 `align(512)`、`align(256)`、`align(64)`：
  `alloc_align=512`、`alloc_size=2048`，所有地址检查通过。
- `align(64)` 局部变量跨 `@yield` 后 `@cancel`：地址保持 64 对齐，任务进入 `.canceled`。
- `align(64)` 局部变量任务正常 `t.free(gpa)`：GPA 无 leak、无 alignment mismatch。
- zero-sized aligned local 放在中间和末尾：地址稳定、`alloc_align` / `alloc_size` 与预期一致。

以下行为看起来是正确的：

- **普通 tuple 零成本兼容**：没有非 `.none` declared align 时，extra/key/hash 不增加 align 数据。
- **zero-sized over-aligned local**：`structFieldOffset` 对 runtime 零位字段先参与对齐、再决定
  是否推进 size；`tests/frame-align-zero-sized-cross.zig` 直接钉住了 `alloc_align=64`、
  `alloc_size=192`。
- **子帧尺寸与对齐可以来自不同候选**：槽的存储类型按 size 选，槽的 declared align 按所有 child
  frame 的最大 alignment 选；`tests/frame-align-child-mixed.zig` 覆盖了“小帧高对齐、大帧低对齐”。
- **`@spawn` 的分配请求覆盖 frame**：`frame_align > task_align` 时 `alloc_align = frame_align`；
  `tests/frame-align-hostile-alloc.zig` 用固定缓冲区把 cursor 挪出对齐网格来验证。
- **resume/cancel 重推 frame offset**：`alloc_align` 存在任务头，drive 层和 spawn 层用同一公式；
  不是依赖分配器“通常会多给对齐”。
- **零位局部字段的顺序**：LLVM `lowerType` 先 forward 再跳过 zero-bit，和 `structFieldOffset`
  一致；zero-sized 测试已经钉住这个形状。

---

## 3. 发现的问题与实施建议

### 3.1 文档与实现相反：`TupleTypeInit.field_aligns` 仍写 “replaces”

**位置**：`work/zig-src/src/InternPool.zig:9120-9123`

当前注释：

> an explicit alignment **replaces** the field type's own exactly like a struct field's `align`

但 `Type.zig` 三处实现都是 `max(自然对齐, 声明值)`：

- `abiAlignmentInner`：`Type.zig:1116-1135`
- `fieldAlignmentInner`：`Type.zig:3192-3202`
- `structFieldOffset`：`Type.zig:3379-3410`

**影响**：无运行时影响，但会误导后续实现者。struct field 的显式 `align` 可以**降低**自然对齐，
tuple 的 declared align 是**只升不降**的下界；两者不是同一种语义。

**修法**：把注释改成“declared alignment is a lower bound; layout uses
`max(field type alignment, declared)`, unlike a struct field's `align`”。`Key.TupleType.aligns`
的注释（`InternPool.zig:2162`）也可补一句“floor”。

**验收**：注释与 `Type.zig` 行为一致；无需改代码。

---

### 3.2 子帧槽无条件写 declared align，破坏“默认关”的成本模型

**位置**：`work/zig-src/src/z_lowering.zig:9992-9995`

```zig
if (child.ty) |child_slot_ty| {
    const slot = try frame.appendChild(gpa, child_slot_ty.toIntern());
    frame.requireSlotAlign(slot, child.alignment);
}
```

`child.alignment` 来自所有 child frame 的 `abiAlignment` 最大值，永远不是 `.none`。因此：
**只要 frame 有 zcall 子帧，即使所有 child frame 的对齐都等于槽存储类型的自然对齐，
frame tuple 也会被标记为 `any_aligned_fields = true`。**

`getTupleType` 只在“全部 `.none`”时才丢弃 align 数组（`InternPool.zig:9142-9147`），所以：

- 每个带 zcall 的 frame 都多出逐字段的 align 字节（按 4 字节 word 打包）；
- tuple key/hash 包含这些字节；
- 与 spec/commit 里“没有对齐的 tuple extra/key/hash 逐字节不变”的默认关目标不完全一致。

这不是布局错误：当 declared 等于 natural 时，max 后的版式完全相同，是表示成本和类型身份问题。

本地槽路径已经做了正确的比较（`z_lowering.zig:9920-9922`）：

```zig
const declared_align = alloc_ty.ptrAlignment(zcu);
if (declared_align.compare(.gt, local_ty.abiAlignment(zcu))) {
    frame.requireSlotAlign(slot, declared_align);
}
```

子帧路径应同样处理，例如：

```zig
if (child.ty) |child_slot_ty| {
    const slot = try frame.appendChild(gpa, child_slot_ty.toIntern());
    if (child.alignment.compare(.gt, child_slot_ty.abiAlignment(zcu))) {
        frame.requireSlotAlign(slot, child.alignment);
    }
}
```

或者让 `requireSlotAlign` 自己拿到槽类型自然对齐并比较，避免两个调用点重复。

**验收**：

- child alignment 等于槽类型自然对齐时，frame tuple 不带 align 元数据；
- child alignment 更大时，frame tuple 仍带 declared align，布局不变；
- `tests/frame-align-child-mixed.zig` 仍通过；
- 如能在 `FrameLayout` / `getTupleType` 级加单测，断言“等值不写、超值写”。

---

### 3.3 `lowerValue` 的 zero-bit tuple 字段仍与 `lowerType` / `structFieldOffset` 不一致

**位置**：`work/zig-src/src/codegen/llvm.zig:4004-4006`

```zig
if (field_val != .none) continue;
if (!Type.fromInterned(field_ty).hasRuntimeBitsIgnoreComptime(zcu)) continue;
```

它**在读取 `fieldAlignment` 之前**就跳过了 zero-bit 字段。而：

- `lowerType`（`codegen/llvm.zig:3358-3405`）先按 declared alignment forward、插 padding，
  再判断 zero-bit 是否推 offset；
- `structFieldOffset`（`Type.zig:3379-3410`）也是先 forward、再决定是否推 size。

对一个“合成的 zero-bit + declared align”tuple，`lowerValue` 会：

- 不插 `lowerType` 已经插了的 padding；
- 不把 zero-bit 字段的 declared align 计入 `big_align`，末尾 padding 也可能偏小；
- 最终可能触发 `assert(llvm_index == llvm_len)`，ReleaseFast 下则可能生成字段数不足或含
  未初始化字段的常量，而不是静默正确。

**可达性**：当前不可达。超过自然对齐的 tuple 只能由 z lowering 合成，frame 类型只经指针
使用，不会作为常量值走 `lowerValue`；源码 tuple 也不允许字段 align（见 §4.2）。这是潜在边界，
不是当前 z 程序的错码。

**修法（二选一）**：

1. 把 zero-bit 判断移到 alignment/padding 之后，和 `lowerType`、struct 的 `lowerValue` 分支同构；
2. 如果暂不修，在 `lowerValue` 的 tuple 分支对 `tuple.aligns.len != 0 && zero-bit` 做
   fail-loud（`assert`/`unreachable`/明确报错），不要让它以未初始化字段或 ReleaseFast
   下的断言失效形式出现。

**验收**：若修，补一个合成 aligned tuple 常量的回归测试，或至少让“aligned tuple + zero-bit”
在常量路径不再静默生成错误结构；若只加守卫，确认守卫在 Debug/ReleaseSafe/ReleaseFast 都能
按项目 fail-loud 口径触发。

---

### 3.4 其他 tuple 布局读取者没有同步

以下位置仍按自然对齐手工计算 tuple 字段偏移，没有读 `fieldAlignment` / `structFieldOffset`：

- `src/link/Dwarf.zig:3798-3845`：手工 tuple 布局，`field_align = field_type.abiAlignment(zcu)`。
  对 declared align 的 tuple，DWARF 成员偏移和成员对齐会偏小。
- `src/codegen/c/Type.zig:2557-2584`：C 后端 tuple 字段的 `alignas` 用
  `field_type.abiAlignment`，没有 `fieldAlignment`；C 结构布局可能与 Zig 侧
  `structFieldOffset` 分叉。
- `src/codegen/aarch64/Select.zig:7090-7115`、`10420-10440`、`11438-11445` 等：self-hosted
  AArch64 的 tuple 聚合读写用 `field_ty.abiAlignment`。
- `src/arch/x86_64/CodeGen.zig:167127` 等：self-hosted x86_64 的 tuple 初始化同样用自然对齐。
- `src/codegen/spirv/CodeGen.zig` 的 tuple 路径本身大多不完整/TODO。

按 `docs/z-spec.md`，z 原语只支持 LLVM，其它后端本就应该失败/拒绝，因此这些不是当前 z
支持范围的正确性缺口。但 tuple align 是加在 `InternPool` 核心类型上的，不是私有 frame 类型；
一旦将来：

- 某个非 LLVM 路径需要处理 frame tuple，或
- 内部 frame tuple 通过缓存/诊断/常量泄漏到这些路径，

它们会**静默错位**，而不是响亮失败。

建议二选一：

1. 把这些分支改为 `ty.fieldAlignment` / `ty.structFieldOffset`，与 LLVM 主路径共用同一套规则；
2. 在这些分支显式检查 `tuple.aligns.len != 0`，遇到就 `todo` / decline / assert，执行项目的
   fail-fast 原则。最低成本是先在 `link/Dwarf`、C backend、self-hosted 的 tuple 布局分支加
   “遇到 declared tuple align 就报未支持”，不要继续按自然对齐静默算。

另外，`Sema.zig:19283` 的 `@typeInfo` tuple 分支仍用：

```zig
Type.fromInterned(field_ty).abiAlignment(zcu)
```

而不是 `ty.fieldAlignment(field_index, zcu)`。同样因为用户无法构造超自然对齐的 tuple，
当前不可见；但它是 tuple 反射语义的不一致点。建议统一，或在注释中明确“aligned tuple 是内部
类型，不进入 @typeInfo”。

**验收**：

- 非 LLVM tuple 分支遇到 declared align 时不再静默按自然对齐布局；
- 普通 tuple 的行为/字节不变；
- `@typeInfo` 对普通 tuple 的 alignment 保持原值，对内部 aligned tuple（若测试可构造）
  与 `fieldAlignment` 一致。

---

### 3.5 单元测试覆盖偏薄

现有集成用例已经覆盖主要的 z 形状，但 `Type.zig` / `InternPool.zig` / `z_lowering.zig`
的单测里没有直接针对 `field_aligns` 的布局断言。建议补：

- `getTupleType` 的 all-`none` 归一化、hash/eql、extra 回读；
- `abiAlignment` / `structFieldOffset` / `abiSize` 在以下形状的期望值：
  - declared < natural：floor 不降低；
  - declared > natural；
  - zero-bit runtime 字段在中间/末尾；
  - 多字段混合；
- child slot align 等于/高于槽类型自然对齐时，frame tuple 是否带 align 元数据
  （配合 §3.2 的修复）；
- 若修 §3.3，补一个 synthetic aligned tuple constant 的回归测试，或至少补 fail-loud 的守卫测试。

可直接使用的布局断言例子（按当前 floor 语义）：

- tuple `{u8, u64}`，`field_aligns = [.none, .@"64"]`：
  `fieldAlignment(1) = 64`、`structFieldOffset(1) = 64`、`abiAlignment = 64`、
  `abiSize = 128`。
- tuple `{u64}`，`field_aligns = [.@"1"]`（低于自然对齐）：
  `fieldAlignment(0) = 8`、`structFieldOffset(0) = 0`、`abiAlignment = 8`、`abiSize = 8`。
- tuple `{u8, [0]u8, u8}`，`field_aligns = [.none, .@"64", .none]`：
  `structFieldOffset(1) = 64`、`structFieldOffset(2) = 64`、`abiAlignment = 64`、
  `abiSize = 128`。

---

## 4. 设计评价与未处理边界

### 4.1 做得好的地方

- **下界语义正确**：frame 槽不能表达“比类型自然对齐更弱”的承诺，用 max 是唯一不会产生错误
  布局的选择。
- **默认关表示**：普通 tuple 不增加 extra/key/hash，避免影响全部 Zig 程序。
- **布局规则集中在 `Type`**：`abiAlignment`、`fieldAlignment`、`structFieldOffset` 是主入口，
  LLVM 的 `lowerType` / debug 已同步，减少了后端各写一套公式的风险。
- **zero-sized 字段处理正确**：这是 fork 里实际踩过的坑，测试钉得很硬。
- **child slot 用“最大尺寸类型 + 最严 declared align”**，而不是把 alignment 混进类型选择，
  语义清晰。
- **spawn 端只存 `alloc_align`，drive 端重算 frame offset**，避免重复存储和漂移；free 用存储的
  alloc_align，高对齐下的释放也已验证。
- **`checkSlotAlign` 用自然指针做兜底**：不把“声明更高”当成“可以虚报”，把漏读版式的错误
  变成 decline。

### 4.2 设计上的主要风险

1. **aligned tuple 不是源码可表达类型**：`lib/std/zig/AstGen.zig:5391` 直接拒绝 tuple field
   align；`Sema.zig:23029` 也拒绝非自然对齐的 tuple 字段；`@Type` reify tuple 同样只允许等于
   自然对齐。也就是说，`field_aligns` 目前完全是 z 内部表示。这解释了为什么 §3.3/§3.4 还没
   造成用户可见错码，但也意味着这些路径没有被“真实用户会不会走到”验证过。

2. **declared alignment 低于自然对齐时被忽略**。这不是 bug，而是 spec 的 max 语义；但用户如果
   期待 `var x: u64 align(1)` 让 frame 槽紧凑排列，frame 不会满足这个期待。应在文档中说明
   “只抬升、不降低”。

3. **child slot 的 align 元数据目前过度写入**（见 §3.2）。这是表示成本问题，不是版式问题，
   但和“默认关”目标冲突，建议修。

4. **`frame_ty` 的布局只对 LLVM 后端闭合**。如果未来开放其它后端，建议不要逐个后端手改，
   而是把 tuple 字段遍历收成一个 `TupleLayout` 迭代器/helper，放在 `Type.zig` 里，所有后端
   （LLVM、C、self-hosted、Dwarf）统一读它；否则每加一个 tuple 布局特性，都会重复今天这种
   “LLVM 改了、别处忘了”的问题。

5. **诊断/反射仍不显示 tuple 的 declared align**：`Type.print`、`InternPool.dump`、
   `IncrementalDebugServer` 都只显示 tuple 类型名，不显示 align。对 z 内部类型问题不大，但如果
   将来 aligned tuple 出现在错误信息里，会少一条关键信息。

### 4.3 未处理/需明确记录的边界

- **低于自然对齐的声明**：不降低 frame 槽对齐，实际地址更强；按 spec 是预期行为。
- **frame tuple 作为常量值**：当前不可达；`lowerValue` 是潜在缺口，见 §3.3。
- **非 LLVM 后端**：按 spec 不支持 z 原语；但 tuple 类型的全局表示没有在那些后端 fail-loud，
  见 §3.4。
- **`@typeInfo` / `@typeName` / 诊断打印**：不反映 declared align；源码 tuple 不可构造，当前
  不影响用户程序。
- **非 x86-64 / 大端目标**：本次未验证。`Alignment` 通过 `@bitCast` 打包成 u32 word、
  `Alignment.Slice` 再按字节读回，理论上保持本机字节序，但缺少跨目标测试；实施后若要扩展目标
  范围，应补一条。

---

## 5. 建议的实施顺序

1. **文档修正（零风险）**
   - 修改 `InternPool.zig:9120-9123` 的 “replaces” 为 floor/max 语义。
   - 在 `Key.TupleType.aligns`（`InternPool.zig:2162`）补“lower bound”说明。

2. **修子帧槽的冗余 declared align（小改动）**
   - 在 `z_lowering.zig:9992-9995` 加 `child.alignment > child_slot_ty.abiAlignment(zcu)`
     判断，或把比较收敛进 `requireSlotAlign`。
   - 加单测：等值不写、超值写；`frame-align-child-mixed` 保持通过。

3. **修 `lowerValue` 的 zero-bit 顺序**
   - 把 `hasRuntimeBitsIgnoreComptime` 判断移到 `fieldAlignment` / padding 之后，和
     `lowerType` 同构；或对“aligned tuple + zero-bit”加 fail-loud。
   - 能做到就补 synthetic 常量回归；不能做则记录“内部不可达但已守卫”。

4. **统一 `Sema` 的 tuple 反射对齐**
   - `Sema.zig:19283` 改用 `ty.fieldAlignment(field_index, zcu)`，或注释明确 aligned tuple
     不进入 `@typeInfo`。

5. **处理非 LLVM 的 tuple 消费者**
   - `link/Dwarf.zig`、`codegen/c/Type.zig`、AArch64/x86_64 self-hosted、SPIR-V：
     要么改用 `fieldAlignment` / `structFieldOffset`，要么在 `tuple.aligns.len != 0` 时
     fail-loud。当前最低要求是“不要静默按自然对齐布局”。
   - 保持 z 原语仅 LLVM 的支持边界，不要把“tuple 表示”误当成“所有后端都支持 z”。

6. **补单元测试**
   - 按 §3.5 的布局断言补 `Type` / `InternPool` 单测；
   - 视需要把 high-align free/cancel、nested zcall 等临时探针转成正式用例。

7. **回归**
   - 定向：`frame-align`、`spawn-align`、`vector-*`、`aligncast`、`task-head-layout`；
   - 全量矩阵 + Debug/ReleaseSafe/ReleaseFast 对照；
   - 非 LLVM 后端至少确认 z 原语仍是干净拒绝，且新加的 fail-loud 不会误伤普通 tuple。

---

## 6. 复现与证据

定向运行（本次已做）：

```sh
./work/run-tests.sh frame-align spawn-align vector-param-cross vector-result-cross \
    spawn-vector-arg aligncast task-head-layout
```

临时探针形状（未入库，仅记录预期）：

1. 三层 zcall：root -> mid -> leaf，局部变量分别 `align(512)`、`align(256)`、`align(64)`；
   leaf 跨 `@yield` 后检查地址；预期 `alloc_align` 为 512，所有地址取模为 0。
2. `align(64)` 局部变量跨 `@yield` 后 `@cancel`；预期任务进入 `.canceled`，地址检查和取消
   路径都不触发 misalignment。
3. `align(64)` 局部变量任务正常 `t.free(gpa)`；预期 GPA 不报告 leak 或 alignment mismatch。
4. zero-sized aligned local 放在中间/末尾；预期 `alloc_align` / `alloc_size` 与 frame 版式
   一致，地址稳定。

本次没有运行的部分：全量 `tests/`、`tests-reject/`、Release* 对照、跨目标/大端、非 LLVM
后端的 z 拒绝路径。

---

## 7. 非目标

- 不讨论 frame 槽的复用/压缩、字段重排、首段寄存器优化。
- 不讨论非 LLVM 后端实现 z 原语；本文只要求它们在遇到 aligned tuple 时不要静默算错。
- 不改变 spec 的 max/floor 语义，也不把 tuple field align 开放给用户源码。
- 不讨论 Task 头字段本身的重新布局；本次只审查对齐值如何进入 Task 分配和 frame 版式。
