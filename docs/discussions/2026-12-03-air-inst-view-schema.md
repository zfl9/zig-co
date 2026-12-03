# AIR 操作数载荷视图：单点 schema 与 Data/extra 漏参考审计

> **记录日期**：2026-12-03。
> **状态**：设计提案（open，实施中）。用户裁定 2026-12-03 先落地。已落地：只读 `InstSchema`
> （tag → `Air.Inst.Data` 成员与 `PayloadForm`）与 `InstView` 的 `Data`、合并 `Payload`（Data、
> 固定 extra、trailing Ref/mask、简单 body index、switch case/else）与 `Window`/`SwitchCase`
> handle；`InstView.fieldPtrOf` 已切换，视图拆为 `AirView` raw 层与 `InstView` typed 层。
> `check-air-data-lockstep.py` 的 `schema_agreement` 与 `check-walk-lockstep.py` 的
> `schema_payload_agreement` 已按 schema 对账。漏参考审计的只读窗口枚举与
> `scanMissedRefs`/`findRefPayloadOffset`/`findPayloadRefIn` 的 Data/extra 窗口扫描已落，
> 日志带 `payload_kind` 与统一 word offset；`PayloadWindow` 已退役（Data 窗口由
> `InstSchema.rows` 推导），`Operands` 的 tag 目录也已退役（Data/extra 两半都按 form 读，
> `visitExtra`/`leadingRefCount` 的 tag 表消失）；写路径的 `InstWriter` 仍未决定。
> **性质**：讨论档，供设计与实施参考，**不作判据**。语义权威是 `docs/z-spec.md`，维护面契约是
> `docs/maintenance.md` §1，纪律与命名是 `docs/conventions.md`，失败与日志是 `docs/failure-handling.md`。
> **关联**：`docs/open-issues.md` 的同名条目；`docs/maintenance.md` §1.0（文件布局）与 §1.2.3／§1.2.4
> （新增 z 原语／操作数／tag 的同步面）；`docs/conventions.md` §7.1（`air_extra` 借用纪律）。
> **术语边界**：AIR 不是 SSA；本文说“操作数引用”时指 `Air.Inst.Ref`，不引入 phi／重命名。
> `Air.Inst.Index` 是指令槽位置（高位另有 target 编码），`Ref` 才是值引用。

## 1. 问题：三个“类型系统看不见”的约定

当前 `Air` 的存储形状是：

```zig
instructions: std.MultiArrayList(Inst).Slice, // Inst = { tag: Tag, data: Data }
extra: std.ArrayListUnmanaged(u32),
```

`Air.Inst.Data` 是**无标签 union**，`tag` 是另一个字段；`Data.payload` 只是一个 `u32` offset，
`Air.extra` 是共享的 `u32` 池。由此有三层约定不在 Zig 类型系统里：

1. **`Tag` → `Data` 成员**：`tag == .try_ptr` 时，`Data` 当前激活的是 `ty_pl` 还是 `pl_op`，由 writer
   与 `Air.zig` 注释约定，不是类型关系。`Data` 是裸 union，没有运行时 tag 可以校验；读错成员
   是未定义行为，构建模式不改变这条约定。
2. **`Data.payload` → extra 记录**：`payload` 后面是 `Air.Bin`、`Air.StructField`、`Air.TryPtr`
   还是别的记录，类型系统不知道；`Air.extra` 只是 `u32` 数组。
3. **extra 记录内部布局**：哪些字段是 `Ref`、Ref 是否都在开头、长度词在哪、trailing 表从哪个
   word 开始、哪一段是 body 索引、哪一段是 shuffle mask，都是 reader/writer 的约定。

编译期确实有一些“先响”的钉子：

- `TagSets.count` 是 `Air.Inst.Tag` 数量的 comptime pin；新增 tag 会让构建失败。
- `Operands.collectUnenumerated` 拒绝 `Air.Inst.Data` 里嵌套的 `Ref`/`Index` 字段；顶层 `Ref`
  字段由 `visitMemberOperands` 的反射自动覆盖。
- `check-air-data-lockstep.py` 对账 tag 文档、`InstSchema.rows`、walker 的 Data 成员与窄成员行的
  writer citation；
  `check-walk-lockstep.py` 对账 walker、`Air.zig` 的 extra 结构与上游 `Air/Liveness.zig` 的读法。

但这些钉子覆盖的是**已有形状的声明**，不是“读法本身”：

- 漏一个 tag 的 walker arm，通常走 `else => ok = false`，最终拒绝编译；这是 fail-closed，不是静默。
- 真正危险的是 **arm 存在、返回 `ok = true`，但读错了 `Data` 成员或漏了 extra 字段**。`try_ptr`
  就是这一类：`Data.ty_pl` 只有 `ty` + `payload`，没有 Ref；真正的操作数在 extra 的
  `Air.TryPtr.ptr`。如果 walker 只读 `Data`，`findRefPayloadOffset` 也只能扫 `Data`，旧 Ref 会留在
  extra 里，编译继续。`check-walk-lockstep.py` 的模块注释把它称为
  “try_ptr class of miss (silent in release builds)”。
- extra 是共享且 append-only 的池：旧指令的 payload 不会因为指令被改写而消失，不同指令的 payload
  也相邻存放。因此“扫全部 extra 找 old ref”既无法归属，也会打到别的指令或死 payload。

结论：**不改 `Air.zig` 也能做一层类型安全投影，把这三层约定收敛到一个 `InstSchema` + `InstView`
单点；但它只能让 consumer 层类型安全，mapping 层仍需 gate/生成器与上游对账。**

## 2. 目标与非目标

### 目标

- 一个权威的 **tag → payload 形状** 表：`DataForm`、`PayloadForm`、trailing 窗口与角色。
- 一个 `InstView`：所有需要读操作数/载荷的 pass 代码都通过它，而不是自己 `switch (tag)` 读
  `Data` 或 `air_extra`。
- Data 与 extra 的 Ref 位置都有类型，且对外尽量只暴露一个 typed `Payload`：
  - `Payload` 是 `union(enum)`，把 `Data` 成员与 extra 记录/窗口合并；消费者不会忘记 `extra`；
  - `Data` 与 `Payload` 的窗口保留为内部拆分或低层 accessor，固定记录、尾随 Ref 表、body 索引表、
    shuffle mask 各自有类型；
  - `RefWindow` / `IndexWindow` 分开，避免把 body 索引当值引用走查。
- 漏参考审计可以覆盖 **Data 的有效 payload 窗口 + schema 声明的 extra 窗口**，而不是只覆盖
  `Data`，也不是盲扫整个 `air_extra`。
- 新增 tag／新增 Data 字段／新增 extra 字段时，要么编译失败，要么在单一 schema 处被 gate 抓住；
  不允许“编译通过但 walker 静默漏读”。

### 非目标

- 不把 `Air.zig` 改成 `union(enum)`、不把 `Air.extra` 改成 per-instruction slice、不引入 AoS 指令对象。
- 不替代 `TagSets` 的语义分类（body container／suspend point／non-register）、`AllocStorage.useRole`
  的角色表、`EmissionOrder`／`SuspensionGraph` 的控制流判断。
- 不证明 Sema/上游 writer 写出的每条指令都合法。投影只能解码并在不合法时拒绝；writer 侧的
  正确性仍由上游与现有自检负责。
- 不以“盲扫整个 extra”为审计手段；不引入每指令复制、arena 或长期持有的切片。
- 不改变 z 语义、帧版式、放置判据或现有日志语义；只改变 pass 内部的读取方式。

## 3. 设计形状

### 3.1 `InstSchema`：唯一载荷表

`InstSchema` 不依赖 `Sema`，只描述形状。概念上：

```zig
const DataForm = enum {
    no_op,
    un_op,
    bin_op,
    ty,
    ty_op,
    ty_pl,
    pl_op,
    br,
    repeat,
    // ...
};

const PayloadForm = enum {
    data,
    // 固定记录：Air.Bin、Air.StructField、Air.TryPtr、...
    ty_pl_bin,
    pl_op_bin,
    // 固定头 + 一条尾随表：Call args、ZSpawn init args、aggregate elements、...
    pl_op_call_args,
    ty_pl_z_spawn,
    // 固定头 + 多个窗口/交错记录：SwitchBr 的 case 表、Asm 的 Ref 表
    pl_op_switch,
    ty_pl_asm,
    // ...
};

const Row = struct {
    tag: Air.Inst.Tag,
    data_form: DataForm,
    payload_form: PayloadForm = .data,
};

const rows = [_]Row{ ... }; // 一个 tag 一行，comptime 审计覆盖、重复与同型
```

`DataForm` 只回答“`Data` 的哪个成员是活跃的”；`PayloadForm` 回答“payload 指向哪种记录/窗口，
头多长，随后哪些窗口是 Ref/Index/comptime 值”。`@FieldType(Air.Inst.Data, "ty_op")` 可以取匿名成员类型，
不需要改 `Air.zig`。

### 3.2 `InstView`：类型化投影

```zig
const InstView = @This();

sema: *const Sema,
inst: Air.Inst.Index,

fn tag(self: InstView) Air.Inst.Tag;
fn data(self: InstView) Data;        // schema 选中的 Data 成员
fn payload(self: InstView) Payload;  // 上层只读这个（Data + extra 窗口）
fn rawData(self: InstView) Air.Inst.Data; // schema/审计/gate
```

只有 `fieldPtrOf` 与 `forEachExtraOperandRef` 导出；`tag`/`data`/`payload`/`rawData` 是本文件
内部的读取。`Data` 的每个字段用 `@FieldType` 取 `Air.Inst.Data` 的同名成员类型，tag 不另写：

```zig
const Data = union(InstSchema.DataForm) {
    no_op: @FieldType(Air.Inst.Data, "no_op"),
    un_op: @FieldType(Air.Inst.Data, "un_op"),
    bin_op: @FieldType(Air.Inst.Data, "bin_op"),
    ty_op: @FieldType(Air.Inst.Data, "ty_op"),
    ty_pl: @FieldType(Air.Inst.Data, "ty_pl"),
    pl_op: @FieldType(Air.Inst.Data, "pl_op"),
    br: @FieldType(Air.Inst.Data, "br"),
    // ...
};
```

`Payload` 把 Data 成员与 extra 窗口（`Air.Bin`、`Air.TryPtr`、Call 参数表、body index 窗口等）
合成一个 union；原始 extra 读取仍归 `AirView`（`headerOf`/`extraData`），`InstView` 只提供合并
窗口。

实际 `Data` 的 tag 是 `InstSchema.DataForm`（显式 tag），不是匿名 `union(enum)`：schema 是叶，
不能反向 import `InstView`，而 `rows` 必须用同一个 form 键；`Payload` 则用 `union(enum)`，因为它的
variant 是本文件私有的解码形状，`PayloadForm` 只负责选行，不需要反向命名 union 的 tag。

`RefWindow` / `IndexWindow` 做成 `BodyRef` 形状的 offset handle，不存 `[]Ref`：

```zig
fn Window(comptime T: type) type {
    return struct {
        sema: *const Sema,
        off: u32,
        len: u32,
        extra_len: usize, // 与 BodyRef 相同的 rollback 绊线

        fn get(self: @This()) []const T {
            const items = self.sema.air_extra.items;
            const end: usize = @as(usize, self.off) + self.len;
            if (end > items.len or items.len < self.extra_len)
                abortCompilation("stale window", .{});
            return @ptrCast(items[self.off..][0..self.len]);
        }
    };
}
const RefWindow = Window(Air.Inst.Ref);
// 实现里 IndexWindow 复用已有 BodyRef：它已经提供 get/cursor/rollback 绊线，
// 不再为 body 索引复制第二套泛型句柄。
const IndexWindow = BodyRef;
```

`Window` 的价值不是省内存，而是生命周期：`air_extra` 追加会 realloc，`Window` 只在读取的瞬间
`get()`；这与 `BodyRef` 的偏移句柄是同一类做法，符合 `conventions.md` §7.1。`extra_len` 复现
`BodyRef` 的 rollback 绊线：`air_extra` 被回滚缩短后再读会 `abortCompilation`，而不是读旧内容。

这也直接复用现有借用门：

- `Window.get()` 无参返回切片，`check-borrow-lifetimes.py` 的 `bound_get` 已经禁止把
  `= x.get();` 绑到名字；`Window` 本身是 handle，绑过 growth 是安全的，和 `BodyRef` 一样。
- 但现有门的 `RET_SLICE`/`BODY_SLICE_TXT` 只认 `[]const Air.Inst.Index`，必须扩展到
  `[]const Air.Inst.Ref`，否则 `Window.get()` 的返回值可以绕过 `slice_return`/`wrapper_slice`。
- `Window.get()` 必须无参，才能命中现有 `bound_get` 的 `.get()` 文本；如果改成 `get(sema)`，
  要同步扩门，否则规则静默失效（门的 anchor check 不会替它发现）。
- 如果 `Window` 要支持跨 append 的循环，应提供 `BodyCursor` 式的 `WindowCursor`，并让
  `cursorless_loop` 认识它；否则 `for (window.get())` 在 impure scope 里仍可能在 append 后
  使用旧切片。
- 这些改动只扩展现有 `check-borrow-lifetimes.py` 的规则/anchor，不新写第二套借用门。

### 3.3 对外单一 `Payload`，低层保留 raw

建议上层消费者只看到一个 `Payload`，而不是让每个读者先 `data()` 再 `extra()`：

```zig
pub const Payload = union(enum) {
    none,
    un_op: Air.Inst.Ref,
    bin_op: Air.Bin,
    ty_op: @FieldType(Air.Inst.Data, "ty_op"),
    ty_pl_bin: struct { ty: Air.Inst.Ref, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref },
    struct_field_ptr: struct { ty: Air.Inst.Ref, base: Air.Inst.Ref, field: u32 },
    try_ptr: struct { ty: Air.Inst.Ref, ptr: Air.Inst.Ref, body: IndexWindow },
    call: struct { callee: Air.Inst.Ref, args: RefWindow },
    switch_br: struct { operand: Air.Inst.Ref, cases: Switch },
    // ...
};
```

- 这是按 **form** 分组的 union，不是 221 个 per-tag variant；精确的 `Air.Inst.Tag` 仍由
  `InstView.tag()`（以及 `InstSchema.dataForm`/`payloadForm`）回答（`AllocStorage.useRole`
  等语义表需要它）。
- 一个 variant 可以同时携带 `Data` 字段与 extra 窗口，例如 `try_ptr` 的 `ty` + `ptr` + `body`。
- `Data` 与 `Payload` 的窗口仍是内部实现或低层 accessor；正常 pass 代码只
  `switch (view.payload())`，不再出现“忘了读 extra”的第二段 switch。
- **命名**：不要把这个合并视图叫 `data()`。`data` 已经指 `Air.Inst.Data`，而合并视图还包含
  `air_extra`；实际用 `payload()`，低层保留 `rawData()`，原始 extra 读取仍走 `AirView`。

### 3.4 consumer 的形状

```zig
switch (view.payload()) {
    .none => {},
    .un_op => |r| try visit(r),
    .bin_op => |b| { try visit(b.lhs); try visit(b.rhs); },
    .ty_op => |m| { try visit(m.ty); try visit(m.operand); },
    .ty_pl_bin => |m| { try visit(m.ty); try visit(m.lhs); try visit(m.rhs); },
    .struct_field_ptr => |m| { try visit(m.ty); try visit(m.base); },
    .try_ptr => |t| { try visit(t.ty); try visit(t.ptr); },
    .call => |c| { try visit(c.callee); try visitRefs(c.args); },
    // ...
}
```

`walk` 的四种上下文（find/replace/check/collect）保持不变；`visitOperand` 的
`writableRef`/`writableExtra` supplier 仍然存在，只是地址由 `InstView` 的字段游标给出。

### 3.5 写路径

- `InstView` 是只读投影；写已有指令仍走 `Operands.RefRewriter` 的 transient 字段指针。
- `AirWriter` 的 append 原语继续是 pass 自己写 AIR 的唯一归口；可以新增从 schema form 派生的
  构造器，让 pass 写入的形状与视图读取的形状同源。
- 不构造长期存活 `[]*Air.Inst.Ref`：`MultiArrayList` 或 `air_extra` 的 append 都可能移动底层数组；
  回调式 `forEachOperand` 在 append 之间立即完成写入，和现在的 `Operands` 一样。
- 上游 Sema 的写入不在这一层；`schema` 只覆盖 pass 读取的 AIR，不能替 Sema 做类型检查。

## 4. 单点：把什么收敛，哪里仍然需要 gate

### 4.1 收敛后的单一可信基

所有需要解码 AIR 载荷的 pass 代码只面对两个东西：

1. `InstSchema.data_entries`（或 `rows`）：tag → DataForm/PayloadForm/窗口角色；
2. `InstView.payload()`：把表变成合并的 `Payload`；`rawData()` 只留给 schema、审计与 gate，
   原始 extra 读取仍走 `AirView`。

`Operands`、`AirChecks`、`EmissionOrder.buildUsersIndex`、`AllocStorage`、`BodyPrologue`、
`Delivery`、`TaskSpawn`、`InstLoc` 等不再各自维护 tag→payload 的 switch。于是“读错成员”“漏一个
extra 字段”的检查点从多个文件收敛到 `InstSchema` 与 `InstView` 的解码。

### 4.2 编译期能保证什么

- `Payload` 是 `union(enum)`；consumer 一旦进入某个 variant，只能读该 variant 的字段。
- `InstView.data()`/`payload()` 的 switch 没有 `else`：新增 form 会让 switch 编译失败；新增
  tag 由 `InstSchema` 的 comptime 审计拦下（`TagSets.count` 的 pin 仍可与它并存，`TagSets`
  继续管语义集合）。
- `RefWindow`/`IndexWindow` 由类型区分（`IndexWindow` 复用 `BodyRef`）；把 body 索引当
  Ref 传会编译失败。
- `Payload` 的固定记录窗口字段直接引用 `Air.Bin`/`Air.StructField` 等结构，字段名与类型由 Zig 检查。

### 4.3 编译期不能保证什么

`InstSchema` 仍然是“人写的表”或“脚本生成的文件”：

- 编译器不能证明 `.try_ptr` 的 `payload` 确实指向 `Air.TryPtr`，因为 `Air.Bin` 与 `Air.TryPtr`
  都只是 struct；只有 gate/生成器能比较它与 `Air.zig` 的 writer 声明、`Air/Liveness.zig` 的读法。
- 编译器不能知道 `Air.extra` 的某个 word 属于哪条指令；窗口所有权来自 schema。
- 上游 Sema 可以在 pass 读取之前写出错误形状；`InstView` 只能拒绝，不能预防。
- 类型安全不覆盖 IR 语义：Ref 是否存在/支配、Index 是否在范围内、类型是否匹配、body 是否合法、
  一条指令是否被发射，仍由现有检查负责。

因此：**单点是“一个可信表 + 一个解码器”，不是“零约定”。** 这个单点必须配 schema 对账，
落在现有的 `check-air-data-lockstep.py`（`schema_agreement`）与 `check-walk-lockstep.py`
（`schema_payload_agreement`）上：把表与 `Air.zig` 文档/struct、`Air/Liveness.zig`、
fork z tag 的行一起对账；能生成就生成，生成文件必须可复现并带 freshness 检查。

### 4.4 建议的 boundary 纪律

- 已落：schema 建模的载荷记录只经 `InstView.payloadAs` 解码，`air_extra` 只在 decode 证明过的
  窗口上按下标读；`check-air-data-lockstep.py` 的 `payload_readers` 为此变红，白名单只有
  `InstView`/`AirView`/`Operands` 三个 raw 层文件与 `BodyTree.walkBody` 一个函数（每个都有
  “为什么必须 raw”的注释）。
- 未做：`Air.Inst.Data` 的**成员**读（`ty_op.ty`、`bin_op.lhs` 这类标量叶子）没有统一入口；
  83 处仍按 tag 臂直接读。它们是类型检查过的字段读，风险不同于“读错窗口”，暂不设门。
- schema 表与 `InstView` 的解码是 review 的第一站；其它文件只按 form 读，不再出现 tag 目录。

## 5. 这套模式能增强哪些现有逻辑

| 现有逻辑 | 现在 | 接入视图后 |
|---|---|---|
| `Operands.visit` / `visitDataHalf` / `visitExtraHalf` / `visitFixedRefs` / `leadingRefCount` | 已落：Data 半边按 `DataForm`、extra 半边按 `PayloadForm` 各一臂；tag 只做两次 schema 查询 | 按 form 读；固定记录头由 `visitFixedRefs` 从声明证明，Ref 字段由 schema 标注；tag 目录只留在 `InstSchema` |
| `Operands.PayloadWindow`（已退役） | 独立的 narrow/code_cited 表，与 walker arm 对账 | 窗口由 `InstSchema.rows` 的 `DataForm` 成员类型推导（`InstView.dataMemberBytes`）；writer citation 随行迁入 schema |
| `check-air-data-lockstep.py` | tag 文档 vs schema 行 vs walker 第一个 Data 成员 ＋ 窄成员行 citation | 已落：窗口表检查退役，`InstView.dataMemberBytes` 的宽度取自 schema 行 |
| `check-walk-lockstep.py` | 已落：schema 的 form vs 上游 liveness/Air.zig（walker 不再有 tag 目录可读）；trailing 表由 schema 的窗口角色表达 | schema vs 上游 liveness/Air.zig；读 Sema 证明空槽 |
| `scanMissedRefs` / `findRefPayloadOffset` / `findPayloadRefIn` | Data 与 extra 窗口都由 schema 声明；日志带 `payload_kind` 与 `u32` word offset | 已落：Data 窗口由 `dataMemberBytes` 定界、extra operand/trailing 窗口由 schema 枚举；见 §6 与 §9 |
| `AirChecks.checkLowered` / `EmissionOrder.buildUsersIndex` / `EmittedBody.check` | 消费 `missed_refs` 标志与 `Operands.walk` | 消费同一视图审计；拒绝点与日志 origin 不变 |
| `AllocStorage.useRole` / `Flow.classify` | 语义角色表，操作数位置按 tag 读 | 角色表保留；操作数解码改走 `InstView`，不再重复 Data/extra 布局 |
| `EmissionOrder` / `BodyTree` / `SuspensionGraph` / `InstLoc` | body 窗口来自 `Air.Block`/`CondBr`/`SwitchBr`/`TryPtr`/`ZCall` 的手工解码 | schema 提供 `IndexWindow`/body 窗口；语义容器集合仍由 `TagSets` 决定 |
| `CallSite` / `TaskSpawn` / `TaskDrive` / `Delivery` | 各自 `headerOf` 解 `Air.ZCall`/`Air.ZSpawn`、`Call`/`field_ptr` 等 | 读侧共用 `InstView.payload()` 的窗口；写侧仍走 `AirWriter`／投递步骤 |
| `AirWriter` | 已有 `appendStructFieldPtr`、`appendPtrAdd`、`appendSliceElemPtr` 等构造器 | 增加由 schema form 派生的 typed 构造器；pass 自己的写入不再手拼 payload |
| `TagSets` | 语义集合 + `count` pin | 语义集合保留；`count` pin 可与无 `else` 的 `InstView` form switch 并存，作为过渡期双保险 |
| `failure-handling.md` / `log-schema` | `operand-walk-miss` 带 `payload_kind=data\|extra` 与 `payload_offset=<u32 word index>`；`FIELD_KEYS` 已收 `payload_kind` | 审计 extra 已完成；后续只剩 Data 窗口与旧窄表的退役 |
| `docs/maintenance.md` §1.0 / §1.2.3 / §1.2.4 | 新增 tag/操作数时同步 `Operands`、窗口表、walk 门 | 同步 `InstSchema`/`InstView` 与新的 lockstep gate；旧表进入退役路径 |

注意：`TagSets` 的 `body_container`/`suspend_point`/`non_register` 与 `AllocStorage.useRole`
回答的是**语义**，不是载荷形状。视图不能替代它们；它只让这些表读操作数时不再重复解码。

## 6. 漏参考审计：从 Data-only 到 schema 窗口

### 6.1 当前实现

- `scanMissedRefs`：逐指令先扫 `Air.Inst.Data` 的 active 成员窗口（`InstView.dataMemberBytes`，
  宽度来自 `InstSchema.rows` 的 `DataForm`），再通过
  `InstView.forEachExtraOperandRef` 扫 schema 声明的 extra operand 窗口；每个候选 u32 解码为 live
  `Ref` 后，用 `walk(.find)` 问 walker 是否报告。未报告就置 `missed_refs[inst]`，并按
  `payload_kind`/`payload_offset` 写 `operand-walk-miss`；`EmissionOrder.buildUsersIndex` 见到 flag
  就拒绝。
- `findRefPayloadOffset`：同样的 Data + extra operand 窗口扫描，返回
  `!?InstView.PayloadLocation`；`redirectUses` 在结构化替换后用它确认没有残留。
- `findPayloadRefIn`：多目标版本，Data + extra 一次扫完；`LoweredTry` 的重指使用它。
- 非操作数窗口（switch items/ranges）只标为 `non_operand_ref`，不报 miss；body index 与 shuffle
  mask 直接跳过。Data 与 extra 两半的窗口都由 schema 声明，只有解码入口不同。

### 6.2 可以扩展成什么

`InstView` 可以暴露：

- Data：`Data` 对应的 active 成员窗口（已落：`InstView.dataMemberBytes` 从 form 推导宽度）；
- extra：`Payload` 的固定记录头窗口（`headerWordCount(Header)`）与每一条 trailing 窗口；
- 窗口角色：`operand_ref` / `non_operand_ref`（例如 `switch_br` 的 comptime items/ranges）/
  `index`（body 索引）/ `mask`（shuffle mask）。

审计对每个 `operand_ref` 窗口做今天对 Data 做的事：扫描符合 `Ref` 编码、且目标在 live 指令范围内的
word；如果 walker 没报告，就记为 `missed_ref`。`non_operand_ref` 只检查“是否被 schema 明确标注”，
不要求 walker 报告；`index`/`scalar`/`mask` 不按 Ref 扫。

这样能抓住：

- 固定记录里新增了一个 Ref 字段但 `leadingRefCount` 没覆盖（头窗口按 `Air` struct 的实际大小走，
  即使 schema 的“leading 约定”旧了，raw 扫仍能看到它）；
- `Air.UnionInit` 这类交错记录；
- `try_ptr` 的 extra `ptr`；
- `Call` args、`ZSpawn` init args、`Asm` 的 Ref 表；
- Data 成员读错但该成员窗口里仍有 old Ref 的形状。

### 6.3 不能解决什么

- **整个窗口缺失**：如果 schema 根本不知道某条 trailing 表存在、没有把它的长度/位置写进
  `Payload`，审计没有窗口可扫。只有 schema/gate 能发现“应该有一个窗口”。
- **未填充的 body slot**：Sema 会先以 `tag = .block`、`data = undefined` 预留无标签块的槽位，
  稍后才写入载荷。`scanMissedRefs` 会走到这些槽位，所以 extra 审计在类型化解码前先按 payload form
  排除没有 operand 窗口的 body/switch 形式；Data 旧窄表仍按字节扫，不读 union 成员。
- **record 类型选错且窗口里没有 old Ref**：例如把 `Air.TryPtr` 当成 `Air.Bin`，而目标 Ref 不在被扫的
  那几个 word；需要 schema 对账。
- **writer 侧**：Sema 写错形状，视图只能拒绝；不能证明 writer 正确。
- **共享池归属**：`Air.extra` 里可能有别的指令的 payload、已死指令的旧 payload、配对常量、count、
  offset、mask；盲扫整池会误报。审计必须只扫 schema 声明的、属于当前指令的窗口。
- **IR 语义**：Ref 是否存在、支配、类型匹配、body 成员合法，仍归现有检查。

### 6.4 对“看到全部 Data 和 extra”的理解修正

更准确的说法是：

> 接入 `InstView` 后，漏参考审计可以看到**每条指令由 schema 声明的全部 Data 有效载荷窗口与
> extra 头/trailing 窗口**；不是“整个 `air_extra` 数组盲扫”。

“全部 extra”如果指整个共享池，既无法归属，也会打到别的指令；如果指“该指令的 extra payload”，
那么在 schema 窗口正确的前提下，可以覆盖。审计的完整性因此从“Data 全量 + extra 靠 arm”变成
“Data 全量 + extra 按 schema 窗口”，剩下的缺口是 schema 本身的漏窗口，由 gate/生成器守。

### 6.5 日志与接口

审计覆盖 extra 后，日志字段与类型已经同批改完：

- `operand-walk-miss` 带 `payload_kind=data|extra` 与 `payload_offset=<u32 word index>`；offset 从
  Data 成员或 `air_extra` 起点按 word 计，不再是 Data 字节偏移。
- `PayloadLocation` 是 `{ source: data|extra, offset: u32 }`；`findRefPayloadOffset` 与
  `findPayloadRefIn` 返回它（后者在 `PayloadHit.location`），调用方原样传给 `reportMissedRef`。
- `failure-handling.md` 与 `check-log-schema.py` 的 `FIELD_KEYS` 已同步；旧 `?u8` 字节偏移不再存在。
- `non_operand_ref`（switch items/ranges）只做 schema 标注完整性检查，不报 miss；角色在
  `InstView.AuditWindow` 上区分，不用一个字段兼表两种问题。

## 7. 风险与边界

| 风险 | 判据／对策 |
|---|---|
| schema 本身写错，所有 consumer 一起错 | schema 是单一可信基；用 `check-air-data-lockstep.py`（`schema_agreement`）与 `check-walk-lockstep.py`（`schema_payload_agreement`）对账 `Air.zig` 文档/struct 与上游 liveness；对 schema 做 fault injection |
| 新增 extra 字段后 schema 没更新 | 固定记录头窗口来自 `Air` struct 实际大小，raw 审计能看到字段；完整窗口缺失由 gate/生成器发现；未知 tag 拒绝 |
| 绕过视图直接读 `Data`/`air_extra` | lint/gate 限制直接访问，allowlist 只留 `InstView`/`AirView`/`AirWriter`/`InstSchema` |
| `air_extra` 追加后切片悬空 | `Window` 存 offset/len；不长期持有 `[]Ref`；遵守 §7.1 借用纪律 |
| `MultiArrayList`/`extra` 追加使字段指针移动 | 写走回调式 transient 指针，不构造长期 `[]*Ref` |
| 审计越过指令边界，误报别的 payload | 只扫 schema 声明的窗口；不盲扫整池；窗口归属由 `Payload` 决定 |
| 语义分类被误当成载荷形状 | `TagSets`/`AllocStorage.useRole` 保留；视图只解码操作数，不回答 role/container/suspend |
| 性能回退 | `InstView` 是 inline switch + offset；不新增 per-instruction 分配；实施后按 `perf-baseline` 与 `run-shape` 取读数 |
| 借用纪律重复实现 | 复用 `check-borrow-lifetimes.py`：`Window` 采用 `BodyRef` 的 handle + `get()` 形状；把 `Air.Inst.Ref` slice、`Window.get` anchor 与可选 `WindowCursor` 扩进现有规则，不新写第二套门 |
| 迁移期两套路径漂移 | 已收口：Data 窗口与 extra 半边都从 schema 推导（`PayloadWindow` 与 walker 的 tag 目录均退役），不再有第二套路径 |
| 生成文件与源码不同步 | 生成文件带 freshness 检查；CI/gate 失败；生成器本身在 `work/tools/source-ast` 上运行 |
| 只覆盖 Upstream tag，漏 fork z tag | z tag 的行必须手写或显式生成；`check-walk-lockstep` 的 `VACUOUS_SKIP`/`LIVENESS_SILENT` 与 fork 的 unreachable 契约仍要维护 |

## 8. 验收与钉子（实施时）

1. **schema 覆盖**：每个 `Air.Inst.Tag` 恰好一行；`DataForm`/`PayloadForm` 的覆盖由 comptime 审计；
   没有 `else` 的 `InstView.data()`/`payload()` 在新增 form 时编译失败，新增 tag 由 schema 审计拦下。
2. **窗口形状**：每个固定记录窗口的 `Header` 与 `Air.zig` 声明一致；trailing 窗口的 count/顺序
   与 writer 一致；`Window` 越界走 `AirView.assertExtraWindowFits`。
3. **审计负例**：
   - 在一个固定记录中把 Ref 放到 scalar 之后：`visitFixedRefs` 的前缀停在 scalar，arm 必须自己拼偏置（`UnionInit` 的形状），窗口审计应报 miss；
   - `try_ptr` 的 extra `ptr` 不报告：审计应报 miss；
   - `Call`/`ZSpawn` 的 trailing args 漏一个：审计应报 miss；
   - `switch_br` 的 comptime items 不应被误报为 operand miss；
   - 共享池里别的指令的 old Ref 不应影响当前指令的审计。
4. **生命周期**：`Window` 是 `BodyRef` 式 handle，绑过 growth 安全；`get()` 的结果不得绑名，
   不允许把 `[]Ref` 跨 append 持有；`check-borrow-lifetimes.py` 扩展 `Air.Inst.Ref` 类型与
   `Window.get`/`WindowCursor` 规则后覆盖。
5. **失败通道**：仅 schema 未知/窗口越界/审计命中走 `refuse`；`OutOfMemory` 与 `AnalysisFail` 原样传播；
   `failure-origins` 与 `log-schema` 同批更新。
6. **语料**：现有 `run-tests`／`run-reject`／`run-unit`／`run-shape` 行为不变；新增的负例先在
   `tests-bug` 或单测里钉住；`release-lowering` 在触及 `Air.Inst.Data` 读写面时同步跑。
7. **门**：schema 的检查并入现有门，不另立新门——`check-air-data-lockstep.py` 的
   `schema_agreement` 对账 `Air.zig` 文档、`InstSchema.rows` 与 walker，
   `check-walk-lockstep.py` 的 `schema_payload_agreement` 对账固定 extra／trailing／body／
   switch 行；`check-role-coverage.py` 继续对账语义角色表；`source-ast`／`source-set-rebase`
   若生成文件则同步。

## 9. 当前状态与开放问题

已落地（按层，不按顺序编号）：

- `InstSchema`：`tag → Air.Inst.Data` 成员与 `PayloadForm` 的唯一表，带 comptime 覆盖、重复与
  Data 成员同型审计。
- `InstView`：`Data`、合并 `Payload`（Data、固定 extra、trailing Ref/mask、简单 body index、
  switch case/else）与 `Window`/`SwitchCase` handle；`fieldPtrOf` 已消费投影；`AirView` 保留 raw
  读取。
- 门：`check-air-data-lockstep.py` 的 `schema_agreement` 与 `check-walk-lockstep.py` 的
  `schema_payload_agreement` 已按 schema 对账，不另立门。
- 审计：只读窗口枚举（Data、固定 extra 头、trailing Ref/body/switch/mask；单测覆盖）与
  `scanMissedRefs`/`findRefPayloadOffset`/`findPayloadRefIn` 的 Data/extra 窗口扫描；Data 窗口由
  `InstView.dataMemberBytes` 给出（schema 的 `DataForm` 成员宽度），日志带 `payload_kind`/`u32`
  word offset。
- 窗口对账：`PayloadWindow` 的 narrow/code_cited 两表退役，宽度改从 `InstSchema.rows` 推导；
  未文档化窄成员行的 writer citation 迁入 schema 行，`air-data` 现在对账上游文档、schema 行、
  walker arm 与 citation 四项。

待收尾：

- consumer 已按视图读取：`payloadAs` 覆盖 `LoweredTry`/`Delivery`/`TaskDrive`/`EmissionOrder`/
  `Emitter`/`EmittedBody`/`AllocStorage`/`CallSite`/`TaskSpawn`/`InstLoc`/`BodyTree` 的载荷解码，
  `z_call` 头成为 `ty_pl_z_call` 形式。`BodyTree.walkBody` 是唯一有意留在 raw 层的读点（先证明
  窗口再解码，写坏的载荷降级为具名审计而非视图内 panic），`air-data` 的 `payload_readers` 把这条
  边界钉住。
- 仍走 raw 读取的两类：switch 派发（`unwrapSwitch` 的 case 项与提示权重是语义比较，不是载荷
  窗口）与 `ZLabel`/`ZBr`/`ZCondBr` 三个只带 id 的头（schema 未建模）。
- `Operands` 的 tag 目录已退役：`visit` 只读一次 tag 做 `dataForm`/`payloadForm` 两次查询，
  `visitDataHalf`/`visitExtraHalf` 各 18/22 个 form 臂；`visitExtra` 不复存在。

开放问题（实施前需要裁定）：

- schema 手写还是由 `Air.zig`/`Air/Liveness.zig` 生成？fork 的 z tag 是手写行还是生成后的补丁？
- `InstSchema`/`InstView` 的文件边界：已定为 `InstSchema` 叶、`AirView` raw、`InstView` typed 三层。
- 对外 API 是否确定只暴露 `payload()`；`Payload` 按 form 分组的粒度与 union 最大尺寸是否可接受？
- 审计是否在默认构建常开（与今天 `scanMissedRefs` 一样），还是只在 Debug/CI？成本要测量。
- `switch_br` items/ranges 这类 `Ref` 但非 operand 的窗口如何标注？已定：标 `non_operand_ref`，
  审计只查 schema 标注完整性，不报 miss。
- `payload_kind`/offset 的日志字段与 `failure-handling.md` 的更新范围：已定并已落，见 §6.5。
- 是否允许 `AirView`/`AirWriter` 之外直接读 `Data`/`air_extra`；如何写 lint/gate。
- 写路径是否引入 `InstWriter`（与 `AirWriter` 对仗、由 schema 派生的写视图）？用户 2026-12-03
  提出，待评估；当前 `replace` 仍走 `Operands` 的 transient 字段指针，`InstView` 只读。
- 迁移期两套表的并存期限：Data 窗口已收口（`PayloadWindow` 与 `air-data` 的窗口表检查已删除）；
  `Operands` 的 extra arm 与 `InstView.payload()` 并存到 walker 切换为止。

**已定（用户裁定 2026-12-03）**：

- schema 手写 + gate 对账，不引入生成器；`DataForm` 成员名与 `Air.Inst.Data` 成员名相同。
- 文件边界：`InstSchema.zig` 是叶；`AirView.zig` 只做 raw extra/body/header/switch 读取；
  `InstView.zig` 是 typed 视图（`Data`/`Payload`/typed windows/`fieldPtrOf`），用文件根类型
  `const InstView = @This();`，不写 `pub`。
- `InstView` 只读；`replace` 继续走 `Operands` 的 transient 字段指针；`InstWriter` 只记录，
  不决定。
- 漏参考审计维持默认常开；`switch_br` 的 items/ranges 在 extra 切片中按 `non_operand_ref`
  标注，不当作 operand miss。

## 10. 源码与文档锚点

- `src/Air.zig`：`Inst`/`Tag`/`Data`/`Index`/`Ref`、`extraData`、`extra`、`Block`/`Call`/`CondBr`/
  `SwitchBr`/`TryPtr`/`StructField`/`Bin`/`FieldParentPtr`/`UnionInit`/`Asm`/`Shuffle*`/`Z*`。
- `src/z_lowering/Operands.zig`：`OperandWalker`、`RefReader`/`RefRewriter`、`visit`/
  `visitDataHalf`/`visitExtraHalf`/`visitFixedRefs`/`leadingRefCount`、`scanMissedRefs`、
  `findRefPayloadOffset`、`findPayloadRefIn`、`reportMissedRef`。
- `src/z_lowering/AirView.zig`：`of`/`tagOf`/`dataOf`/`windowFits`/`headerOf`/`assertExtraWindowFits`/
  `switchPayloadFits`/`assertSwitchPayloadFits`/`switchFold`/`BodyRef`/`BodyCursor`/`borrowBody`/
  `mainBodyRef`/`childrenOf`。
- `src/z_lowering/InstView.zig`：`FieldPtr`/`fieldPtrOf`/`Data`/`data`/`InstView`/
  `Payload`/`Window`/`RefWindow`/`WindowCursor`/`IndexWindow`/`Switch`/`SwitchCase`/
  `dataMemberBytes`。
- `src/z_lowering/InstSchema.zig`：`DataForm`、`PayloadForm`、`rows`（含窄成员行的 writer
  citation）、`data_entries`、`payload_entries`、`dataForm`、`payloadForm`（tag → Data/Payload
  形式的唯一表）。
- `src/z_lowering/EmissionOrder.zig`：`buildUsersIndex`、`missed_refs` 的拒绝。
- `src/z_lowering/AirChecks.zig` / `EmittedBody.zig`：`scanMissedRefs` 的两个消费点。
- `src/z_lowering/AllocStorage.zig`：`useRole`/`Flow.classify`（语义角色，不由视图替代）。
- `src/z_lowering/BodyPrologue.zig`：`redirectUses`/`auditUses`（替换后检查）。
- `src/z_lowering/CallSite.zig` / `TaskSpawn.zig` / `TaskDrive.zig` / `Delivery.zig` / `InstLoc.zig`：
  现有 `headerOf`/`extraData` 读点，适合逐步收口。
- `work/tools/gates/check-air-data-lockstep.py`、`check-walk-lockstep.py`、`check-role-coverage.py`、
  `source-ast`／`source-set-rebase`；`docs/failure-handling.md` 的 `operand-walk-miss`；
  `docs/conventions.md` §7.1；`docs/maintenance.md` §1.0/§1.2.3/§1.2.4。
