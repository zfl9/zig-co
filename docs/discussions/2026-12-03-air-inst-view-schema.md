# AIR 操作数载荷视图：单点 schema 与 Data/extra 漏参考审计

> **记录日期**：2026-12-03。
> **状态**：读侧已落地（2026-12-03），2026-12-04 裁定收尾为“上层全部走 typed 接口”。已落地：
> 只读 `InstSchema`（tag → `Air.Inst.Data` 成员与 `PayloadForm`）与 `InstView` 的 `Data`、合并
> `Payload`（Data、固定 extra、trailing Ref/mask、简单 body index、switch case/else）与
> `Window`/`SwitchCase` handle；`InstView.fieldPtrOf` 已切换，视图拆为 `AirView` raw 层与
> `InstView` typed 层。`check-air-data-lockstep.py` 的 `schema_agreement` 与
> `check-walk-lockstep.py` 的 `schema_payload_agreement` 已按 schema 对账。漏参考审计的只读窗口
> 枚举与 `scanMissedRefs`/`findRefPayloadOffset`/`findPayloadRefIn` 的 Data/extra 窗口扫描已落，
> 日志带 `payload_kind` 与统一 word offset；`PayloadWindow` 已退役（Data 窗口由
> `InstSchema.rows` 推导），`Operands` 的 tag 目录也已退役（Data/extra 两半都按 form 读，
> `visitExtra`/`leadingRefCount` 的 tag 表消失）。收尾目标与四模块边界见 §3.6 与 §9：
> `InstView.dataAs`、switch 全迁 typed、z 三头进 `PayloadForm`、软解码搬 `InstView`、最小
> `InstWriter`、`AirWriter` 硬化与 `AirView` 收窄。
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
单点；但它只能让 consumer 层类型安全，mapping 层仍需 gate 与上游对账。**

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

pub fn dataAs(sema, inst, comptime form: DataForm) FieldType(Data, form); // schema 校验的 Data 成员（收尾新增）
pub fn payloadAs(sema, inst, comptime form: PayloadForm) FieldType(Payload, form); // 合并载荷
fn data(self: InstView) Data;       // 文件内解码器
fn payload(self: InstView) Payload; // 文件内解码器
fn rawData(self: InstView) Air.Inst.Data; // 唯一 raw 成员读，`data()` 的解码输入
```

导出面是 `dataAs`/`payloadAs`、`fieldPtrOf`、`forEachExtraOperandRef`、
`dataMemberBytes`、`windowAt` 与 `Switch`/`SwitchCase`/`Window` 类型；
`data`/`payload`/`rawData` 是本文件内部的解码。`dataAs`/`payloadAs` 用 schema 的 form 校验 tag
（`InstSchema.dataForm`/`payloadForm`），读错成员在此 `abortCompilation`，不落到字节上。
`Data` 的每个字段用 `@FieldType` 取 `Air.Inst.Data` 的同名成员类型，tag 不另写：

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
不能反向 import `InstView`，而 `rows` 必须用同一个 form 键。`Payload` 同样用
`union(InstSchema.PayloadForm)`：variant 名与 form 名相同，`payloadAs(sema, inst, .ty_pl_block)`
既是 schema 行的键，也是 union 的字段名，表和解码器不会各自维护一套名字。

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
- `Window` 不提供游标：`get()` 的切片只在当时用，逐位读走 `windowAt`；在 impure scope 里绑
  `get()` 的切片由 `bound_get` 拦下，`for (window.get())` 由 `cursorless_loop` 拦下。
- 这些改动只扩展现有 `check-borrow-lifetimes.py` 的规则/anchor，不新写第二套借用门。

### 3.3 对外单一 `Payload`，低层保留 raw

建议上层消费者只看到一个 `Payload`，而不是让每个读者先 `data()` 再 `extra()`：

```zig
pub const Payload = union(InstSchema.PayloadForm) {
    data: Data,
    ty_pl_bin: struct { ty: Air.Inst.Ref, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref },
    pl_op_call_args: struct { operand: Air.Inst.Ref, args: RefWindow },
    ty_pl_try_ptr: struct { ty: Air.Inst.Ref, ptr: Air.Inst.Ref, body: IndexWindow },
    pl_op_switch: struct { operand: Air.Inst.Ref, cases: Switch },
    // ...
};
```

- 这是按 **form** 分组的 union，不是 221 个 per-tag variant；variant 名与 `PayloadForm` 同名。
  精确的 `Air.Inst.Tag` 仍由 `AirView.tagOf`（以及 `InstSchema.dataForm`/`payloadForm`）回答
  （`AllocStorage.useRole` 等语义表需要它）。`tagOf` 留在 raw 面是裁定：读 tag 没有类型风险；
  `Data` 的成员读则收进 `InstView.rawData`（私有），raw union 不出现在 raw 层的导出面（§9）。
- 一个 variant 可以同时携带 `Data` 字段与 extra 窗口，例如 `ty_pl_try_ptr` 的 `ty` + `ptr` + `body`。
- `Data` 与 `Payload` 的窗口仍是内部实现或低层 accessor；正常 pass 代码按 tag/form 调
  `payloadAs`/`dataAs`，不再出现“忘了读 extra”的第二段 switch。
- **命名**：不要把这个合并视图叫 `data()`。`data` 已经指 `Air.Inst.Data`，而合并视图还包含
  `air_extra`。消费入口是 `payloadAs(sema, inst, form)`；`dataAs(sema, inst, form)` 是“只读某个
  `Data` 成员”的窄入口；`payload()`/`data()` 只是本文件内部的解码器，`rawData()` 是它们唯一的
  raw 输入。原始 extra 读取仍走 `AirView`（这是 raw 层，不是 consumer 面）。

### 3.4 consumer 的形状

```zig
// payloadAs 的 form 是 comptime 参数，所以分派键仍是 tag（或 InstSchema.payloadForm），
// 每个臂里点名本臂的 form；不是先取一个“全 form 的 Payload”再 switch。
switch (AirView.tagOf(sema, inst)) {
    .add, .sub, .mul, ... => {
        const bin = InstView.dataAs(sema, inst, .bin_op);
        try visit(bin.lhs); try visit(bin.rhs);
    },
    .call => {
        const call = InstView.payloadAs(sema, inst, .pl_op_call_args);
        try visit(call.operand); try visitRefs(call.args);
    },
    .try_ptr => {
        const try_ptr = InstView.payloadAs(sema, inst, .ty_pl_try_ptr);
        try visit(try_ptr.ty); try visit(try_ptr.ptr);
    },
    // ...
}
```

`walk` 的四种上下文（find/replace/check/collect）保持不变；`visitOperand` 的
`writableRef`/`writableExtra` supplier 仍然存在，只是地址由 `InstView` 的字段游标给出。

### 3.5 写路径

- `InstView` 是只读投影；操作数替换仍走 `Operands.RefRewriter` 的 transient 字段指针（那是一次
  walk 内的地址写，不是载荷重写）。
- `AirWriter` 是 raw 写层：append 整条指令/整条记录，拥有预留、无 gap、`setPayload` 的
  tag→字段映射与 switch case 编码。它的 storage 原语（`dataPtrOf`/`setTag`/`setExtraWord`/
  `setPayload`/`appendSwitchPayload`）只给 `InstWriter` 与自身；上层只用构造面。
- `InstWriter` 是 typed 写层：先经 `InstView.payloadAs` 读懂旧载荷，再决定新记录/新臂，自己
  不碰 `sema.air_instructions`/`air_extra`。最小面：`setTag`（只改 tag）、`setData`（按
  当前 tag 的 schema form 写 `Data`，不读旧成员）、`replaceInlineBody`、`replaceCondArm`、
  `replaceSwitchArm`、`setZCallCleanup`。不做全量 schema 派生 writer。
- switch 的编码只在 `AirWriter.appendSwitchPayload` 一份：`appendSwitchBr`（新建）与
  `replaceSwitchArm`（重写）共用它；`InstLoc.writeSwitchBody` 的本地编码消失。
- 不构造长期存活 `[]*Air.Inst.Ref`：`MultiArrayList` 或 `air_extra` 的 append 都可能移动底层数组；
  回调式 `forEachOperand` 在 append 之间立即完成写入，和现在的 `Operands` 一样。appender 的
  调用方切片必须在 `air_extra` 之外；`AirWriter` 用 `assertOwned` 把这条契约变成运行时检查。
- 上游 Sema 的写入不在这一层；`schema` 只覆盖 pass 读取的 AIR，不能替 Sema 做类型检查。

### 3.6 四模块边界（目标态）

读/写 × raw/typed 是四个模块，不是一个模块的四个侧面：

| | 读 | 写 |
|---|---|---|
| **raw（上游 `Air` 的 word 布局）** | `AirView` | `AirWriter` |
| **typed（schema 的 form/record 形状）** | `InstView` | `InstWriter` |

职责、API 归属与使用时机：

| 模块 | 知道什么 | 拥有的 API | 允许 import | 什么时候用 |
|---|---|---|---|---|
| `AirView` | `Air` 的两张表、`air_extra` 窗口边界、`Air.X` 头长度、body 偏移 | `of`/`tagOf`；`windowFits`/`assertExtraWindowFits`/`headerWordCount`/`headerOf`（`assertHeaderFits` 是 `headerOf` 内的私有守卫）；`BodyRef`/`BodyCursor`/`borrowBody`/`mainBodyRef` | 上游、`FailureChannel` | 只有解码层、审计层、写出层；上层不得调 `headerOf`/`extraData`，不得取 `air_instructions` 的 `Data` 列 |
| `InstView` | `InstSchema` 的 tag→form 表、extra record 的合并形状、switch case 窗口 | `dataAs`/`payloadAs`；`Switch`/`SwitchCase`/`Window`；`fieldPtrOf`/`forEachExtraOperandRef`/`dataMemberBytes`；软解码 `childBodies`、`zCallCleanup`、`switchFold`；私有 `rawData`（唯一 raw 成员读） | `AirView`、`InstSchema`、`FailureChannel`、`TypeFacts` | 所有载荷/Data 读；新增 consumer 只走这里；`tagOf` 仍走 `AirView`（已定） |
| `AirWriter` | 预留/追加/无 gap、switch case 编码、`setPayload` 的 tag→字段映射 | 构造：`appendInst` + typed appender、`appendSwitchBr`、`setBlockBody`/`setMainBody`；storage：`dataPtrOf`/`setTag`/`setExtraWord`/`setPayload`/`appendSwitchPayload` | 上游、`AirView`、`FailureChannel` | 构造整条指令/整条记录；storage 原语只给 `InstWriter` 与自身；`setExtraWord` 另给 `TaskSpawn.expandSpawnOne` 回填 Sema 预留位（门按函数钉住） |
| `InstWriter` | `InstView` 解码出的旧载荷形状 | `setData`/`setTag`；`replaceInlineBody`/`replaceCondArm`/`replaceSwitchArm`；`setZCallCleanup` | `InstView`、`AirWriter`、`InstSchema`、`FailureChannel` | 先读懂旧载荷再重写（body 窗口/switch arm/cleanup/Data 成员/tag 与 Data 同步改） |

依赖方向（单向，不允许反向边）：

```
InstWriter ──> InstView ──> InstSchema ──> Air / TagSets
     │             │
     └──────────> AirWriter ──> AirView ──> FailureChannel / Air
```

`TypeFacts` 只随 `switchFold` 搬进 `InstView`；`AirView` 收窄后不再需要它。

- `AirWriter` 不 import `InstView`/`InstSchema`；`AirView` 不 import 其它三个。
- 上层（Emitter/TaskDrive/InstLoc/BodyPipeline/…）import `InstView`（读）、`AirWriter`（构造）、
  `InstWriter`（重写）；不直接调 `AirView` 的 payload/Data 面。
- `InstView` 只读、`InstWriter` 只写：两条都可由源码 gate 检查。

归口判据（按顺序问）：

1. **读 payload 或 Data 成员** → `InstView.payloadAs` / `dataAs`。没有第二种读法。
2. **append 一条新指令/新记录** → `AirWriter` 的 typed appender。`appendInst` 直调只留少数形状，
   字面量的 tag/member 由 gate 对 schema 校验。
3. **先解码旧载荷再改写** → `InstWriter`。它内部调 `AirWriter` 的 storage 原语，自己不碰表。
4. **raw 窗口/body/header/审计** → `AirView`。只有解码、审计、写出层可以调。
5. **switch 编码** → `AirWriter.appendSwitchPayload`；`appendSwitchBr` 与 `replaceSwitchArm`
   共用，`InstView.Switch` 只解码。

当前态：四模块、`dataAs`、`appendSwitchPayload`、`childBodies`/`zCallCleanup`/`switchFold`
搬迁、gate 与 `AirWriter` 硬化、审计红侧单测与 switch round-trip 单测均已落地（见 §8/§9）。
模块依赖方向与 storage 原语的调用层由 `air-data` 门从 import/调用事实对账；`tagOf`/`typeOf`
仍由 `AirView` 提供，未单独包一层。

## 4. 单点：把什么收敛，哪里仍然需要 gate

### 4.1 收敛后的单一可信基

所有需要解码 AIR 载荷的 pass 代码只面对两个东西：

1. `InstSchema.data_entries`（或 `rows`）：tag → DataForm/PayloadForm/窗口角色；
2. `InstView.payloadAs`/`dataAs`：把表变成合并的 `Payload` 或一个由 schema 校验的 `Data` 成员；
   唯一 raw 成员读是 `InstView.rawData`（私有，`data()` 的输入），原始 extra 读取仍走 `AirView`。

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

`InstSchema` 是手写的表（用户 2026-12-03 裁定不引入生成器）：

- 编译器不能证明 `.try_ptr` 的 `payload` 确实指向 `Air.TryPtr`，因为 `Air.Bin` 与 `Air.TryPtr`
  都只是 struct；只有 gate 能比较它与 `Air.zig` 的 writer 声明、`Air/Liveness.zig` 的读法。
- 编译器不能知道 `Air.extra` 的某个 word 属于哪条指令；窗口所有权来自 schema。
- 上游 Sema 可以在 pass 读取之前写出错误形状；`InstView` 只能拒绝，不能预防。
- 类型安全不覆盖 IR 语义：Ref 是否存在/支配、Index 是否在范围内、类型是否匹配、body 是否合法、
  一条指令是否被发射，仍由现有检查负责。

因此：**单点是“一个可信表 + 一个解码器”，不是“零约定”。** 这个单点必须配 schema 对账，
落在现有的 `check-air-data-lockstep.py`（`schema_agreement`）与 `check-walk-lockstep.py`
（`schema_payload_agreement`）上：把表与 `Air.zig` 文档/struct、`Air/Liveness.zig`、
fork z tag 的行一起对账。表是手写的（用户 2026-12-03 裁定不引入生成器），所以对账只能靠
gate 与 doctored 行的牙齿，不存在“生成文件 freshness”这一层。

### 4.4 建议的 boundary 纪律

- 已落：schema 建模的载荷记录只经 `InstView.payloadAs` 解码，`air_extra` 只在 decode 证明过的
  窗口上按下标读；`check-air-data-lockstep.py` 的 `payload_readers` 为此变红，白名单是
  `InstView`/`AirView`/`Operands` 三个 raw 层文件、`AirWriter`/rollback，以及
  `AirChecks.checkLowered`（主头解码）一个函数——每种都有“为什么必须 raw”的注释。
  `z_call` 的 cleanup 窗口已走 `InstView.zCallCleanup` 软解码，不再由 `BodyTree.walkBody` 取表。
- 收尾（用户 2026-12-04 裁定）：`Air.Inst.Data` 的**成员**读（`ty_op.ty`、`bin_op.lhs` 这类标量
  叶子）也设门，83 处迁 `InstView.dataAs`；`dataAs` 用 schema 的 `DataForm` 校验 tag→成员，
  错成员在此 ICE。`air-data` 的 `data_readers` 禁止上层取 `air_instructions` 的 `Data` 列；唯一
  raw 成员读是 `InstView.rawData`，`AirView` 不再导出成员读。
- switch 全迁 typed：`payloadAs(.pl_op_switch)` + `caseCursor`/`elseBody`；`EmissionOrder`、
  `EmittedBody`、`InstLoc` 不再用 raw `unwrapSwitch`；编码只在 `AirWriter.appendSwitchPayload`
  一份。
- 软解码搬到 `InstView`：`childrenOf` → 带 reason 的 `childBodies`，`z_call` 的 cleanup 头 →
  `zCallCleanup`（带 `malformed` 降级），`switchFold` 搬到 `InstView`。保留的 raw 例外只有
  `AirChecks.checkLowered` 的 `main_block` 头：它是表自身的索引，没有 tag 行可建模。
- 写侧最小 `InstWriter`：`setData` + 三个 body/switch rewriter + `setZCallCleanup`；
  `AirWriter` 的 storage 原语只给 writer 层，`setExtraWord` 另按函数允许 Sema 预留位回填；
  借用切片 `assertOwned` 与 `setMainBody` 边界断言已落。
- `AirView` 收窄为 raw 访问/窗口/header/body 句柄；不 import `InstSchema`/`InstView`/`InstWriter`。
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
| `CallSite` / `TaskSpawn` / `TaskDrive` / `Delivery` | 各自 `headerOf` 解 `Air.ZCall`/`Air.ZSpawn`、`Call`/`field_ptr` 等 | 读侧共用 `payloadAs` 的窗口；写侧“解码旧载荷再重写”走 `InstWriter`，新建仍走 `AirWriter` |
| `AirWriter` | 构造面（typed appender、`setBlockBody`/`setMainBody`）＋ storage 原语（`dataPtrOf`/`setTag`/`setPayload`/`setExtraWord`）＋ switch 编码 | 构造面保留给上层；storage 原语收给 `InstWriter`，预留位回填按函数钉住 `TaskSpawn.expandSpawnOne`；switch 编码抽成 `appendSwitchPayload`，新建与重写共用 |
| `InstWriter`（新增） | 目前不存在，重写散在 `InstLoc`/`BodyPipeline` | 最小 typed 写面：`setData`、`replaceInlineBody`、`replaceCondArm`、`replaceSwitchArm`、`setZCallCleanup`；不做全量 schema 派生 writer |
| `TagSets` | 语义集合 + `count` pin | 语义集合保留；`count` pin 可与无 `else` 的 `InstView` form switch 并存，作为过渡期双保险 |
| `failure-handling.md` / `log-schema` | `operand-walk-miss` 带 `payload_kind=data\|extra` 与 `payload_offset=<u32 word index>`；`FIELD_KEYS` 已收 `payload_kind` | 审计 Data/extra 窗口与日志字段都已落；收尾只动读取入口，不改日志契约 |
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
“Data 全量 + extra 按 schema 窗口”，剩下的缺口是 schema 本身的漏窗口，由 gate 守。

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
| 新增 extra 字段后 schema 没更新 | 固定记录头窗口来自 `Air` struct 实际大小，raw 审计能看到字段；完整窗口缺失由 gate 发现；未知 tag 拒绝 |
| 绕过视图直接读 `Data`/`air_extra` | 调用名 gate：上层不得 `headerOf`/`extraData`/`unwrapSwitch`/`dataPtrOf`，不得直接写 `air_extra`；`Data` 列只在拥有它的四层被取（`InstView`/`AirWriter`/`Operands`/`BodyPipeline`，`air-data` 的 `data_readers`，双向对账）；`air_extra` 的函数例外只剩 `AirChecks.checkLowered`（主头解码） |
| `air_extra` 追加后切片悬空 | `Window` 存 offset/len；不长期持有 `[]Ref`；遵守 §7.1 借用纪律 |
| `MultiArrayList`/`extra` 追加使字段指针移动 | 写走回调式 transient 指针，不构造长期 `[]*Ref` |
| 审计越过指令边界，误报别的 payload | 只扫 schema 声明的窗口；不盲扫整池；窗口归属由 `Payload` 决定 |
| 语义分类被误当成载荷形状 | `TagSets`/`AllocStorage.useRole` 保留；视图只解码操作数，不回答 role/container/suspend |
| 性能回退 | `InstView` 是 inline switch + offset；不新增 per-instruction 分配；形状矩阵读数见 `perf-baseline.md` §2.0（各读数带自己的水线，不与其它 stamp 拼成一条） |
| 借用纪律重复实现 | 复用 `check-borrow-lifetimes.py`：`Window` 采用 `BodyRef` 的 handle + `get()` 形状；把 `Air.Inst.Ref` slice 与 `Window.get` anchor 扩进现有规则，不新写第二套门 |
| 迁移期两套路径漂移 | 已收口：Data 窗口与 extra 半边都从 schema 推导（`PayloadWindow` 与 walker 的 tag 目录均退役），不再有第二套路径 |
| 手写 schema 与上游漂移 | 不引入生成器；`schema_agreement`/`schema_payload_agreement` 对账 `Air.zig` 文档、struct 与 liveness，牙齿用 doctored 行 |
| 只覆盖 Upstream tag，漏 fork z tag | z tag 的行手写；`check-walk-lockstep` 的 `VACUOUS_SKIP`/`LIVENESS_SILENT` 与 fork 的 unreachable 契约仍要维护 |
| appender 收到指向 `air_extra` 的切片 | `appendCall`/`appendCondBr`/`appendSwitchBr` 都是先 reserve 再读切片；`assertOwned` 在任何 append 前拒绝落在表内的切片（`replaceSwitchArm` 先把 case 窗口拷成自有列表） |
| switch 编解码各写一份 | 编码只在 `AirWriter.appendSwitchPayload`；解码只在 `InstView.Switch`；gate 对账 case/hint/else 的顺序与 `Air.SwitchBr` 常量 |
| `appendInst` 字面量的 tag/member 写错 | `air-data` 检查字面量 `.tag` 与 `.data` 成员等于 `dataForm(tag)`；非字面量数据先迁成 typed 构造 |

## 8. 验收与钉子（实施时）

1. **schema 覆盖**：每个 `Air.Inst.Tag` 恰好一行；`DataForm`/`PayloadForm` 的覆盖由 comptime 审计；
   没有 `else` 的 `InstView.data()`/`payload()`（内部解码器）在新增 form 时编译失败，新增 tag 由
   schema 审计拦下；`dataAs`/`payloadAs` 在 tag 的 form 不匹配时 `abortCompilation`。
2. **窗口形状**：每个固定记录窗口的 `Header` 与 `Air.zig` 声明一致；trailing 窗口的 count/顺序
   与 writer 一致；`Window` 越界走 `AirView.assertExtraWindowFits`。
3. **审计负例**（逐条定性；“候选漏报 → flag 置位”的路径由 `Operands` 的
   `the missed-ref audit flags a payload reference the walk skips` 钉住，其余各条钉住的是候选来源）：
   - 在一个固定记录中把 Ref 放到 scalar 之后（`UnionInit` 的形状）：已覆盖——`InstView` 的
     `audit windows cover data, fixed records and bodies` 钉住固定记录的窗口枚举（含 scalar 之后的
     Ref），置位路径同上一条；
   - `try_ptr` 的 `Data.ty_pl.ty` 不报告：已覆盖——红侧单测（`ty` 指向存活指令，walker 的
     `ty_pl` 半是 skip）；
   - `Call`/`ZSpawn` 的 trailing args 漏一个：已覆盖——`audit windows cover trailing reference
     tables` 钉住 trailing 窗口，置位路径同上；
   - `switch_br` 的 comptime items 不应被误报为 operand miss：已覆盖——`audit windows cover
     switch prongs` 钉住 `non_operand_ref` 角色，items/ranges 不进 operand 候选；
   - 共享池里别的指令的 old Ref 不应影响当前指令的审计：不适用——Data 窗口只取
     `dataMemberBytes` 那一段，extra 候选只取本行声明的窗口，扫描不读别的指令的窗口。
4. **生命周期**：`Window` 是 `BodyRef` 式 handle，绑过 growth 安全；`get()` 的结果不得绑名，
   不允许把 `[]Ref` 跨 append 持有；`check-borrow-lifetimes.py` 扩展 `Air.Inst.Ref` 类型与
   `Window.get` 规则后覆盖。
5. **失败通道**：仅 schema 未知/窗口越界/审计命中走 `refuse`；`OutOfMemory` 与 `AnalysisFail` 原样传播；
   `failure-origins` 与 `log-schema` 同批更新。
6. **语料**：现有 `run-tests`／`run-reject`／`run-unit`／`run-shape` 行为不变；新增的负例先在
   `tests-bug` 或单测里钉住；`release-lowering` 在触及 `Air.Inst.Data` 读写面时同步跑。
7. **门**：schema 的检查并入现有门，不另立新门——`check-air-data-lockstep.py` 的
   `schema_agreement` 对账 `Air.zig` 文档、`InstSchema.rows` 与 walker，
   `check-walk-lockstep.py` 的 `schema_payload_agreement` 对账固定 extra／trailing／body／
   switch 行；`check-role-coverage.py` 继续对账语义角色表；`source-ast`／`source-set-rebase`
   在源码形状变化时同步。
8. **Data 成员读**：上层所有成员读经 `InstView.dataAs`（`AirView` 不再导出成员读）；
   逐指令的 raw 成员读只在 `InstView.rawData`；gate 禁止上层取 `air_instructions` 的 `Data` 列；
   错 form 的 doctored 调用变红；`dataAs` 的单测钉住 tag→成员。
9. **switch 全 typed**：`payloadAs(.pl_op_switch)` + `caseCursor`/`elseBody`；`switchFold` 搬
   `InstView`；编码只在 `AirWriter.appendSwitchPayload`；`InstWriter.replaceSwitchArm` 的
   round-trip 单测已钉住改一个臂后其余 case/hint/else 不变；raw `unwrapSwitch` 退出上层。
10. **软解码**：`childrenOf` → `InstView.childBodies`（带 reason）；`z_call` cleanup →
    `InstView.zCallCleanup`（带 `malformed`）；两者的坏窗口都降级为具名审计而不是 panic，
    `AirChecks` 用同一软入口。
11. **写侧**：最小 `InstWriter`（`setData` + 三个 body/switch rewriter + `setZCallCleanup`）；
    `AirWriter.assertOwned` 的借用切片负例、`setMainBody` 边界、`appendInst` 字面量 tag/member
    门各有牙齿。
12. **审计红侧**：`scanMissedRefs` 的 flag 变 true 的单测（doctored `try_ptr`：`Data.ty_pl.ty`
    指向存活指令，walker 的 `ty_pl` 半是 skip）。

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
- consumer 按视图读取：`payloadAs` 覆盖 `LoweredTry`/`Delivery`/`TaskDrive`/`EmissionOrder`/
  `Emitter`/`EmittedBody`/`AllocStorage`/`CallSite`/`TaskSpawn`/`InstLoc`/`BodyTree` 的载荷解码，
  `z_call` 头成为 `ty_pl_z_call` 形式。`air-data` 的 `payload_readers` 把边界钉住：`air_extra`
  的词表只在拥有它的层被取，别名也在“取表”处就被拦下，保留位原地写走 `AirWriter.setExtraWord`。
  固定容器与 `z_call` cleanup 的读点分别走 `InstView.childBodies` 与 `InstView.zCallCleanup` 的
  软解码，坏载荷降级为具名审计；唯一的函数例外是 `AirChecks.checkLowered` 的 `main_block` 头
  （表自身的索引，没有 tag 行可建模）。
- raw 读取已清零：switch 表编码抽到 `AirWriter.appendSwitchPayload`，`InstLoc.writeSwitchBody`
  与其 `unwrapSwitch` 删除；改写走 `InstWriter.replaceSwitchArm` + typed payload。
- z 三头已建模：`z_label`/`z_br`/`z_cond_br` 分别是 `ty_pl_z_label`/`ty_pl_z_br`/
  `pl_op_z_cond_br`（`Air.ZLabel`、别名 `ZBr`、`Air.ZCondBr`），`EmittedBody` 的 4 处
  `headerOf` 改 `payloadAs`；`air-data` 删除“未建模记录可 raw 读”的口子，未建模记录的 raw 读
  现在是红。
- `Operands` 的 tag 目录已退役：`visit` 只读一次 tag 做 `dataForm`/`payloadForm` 两次查询，
  `visitDataHalf`/`visitExtraHalf` 各 18/26 个 form 臂；`visitExtra` 不复存在。

**收尾（用户 2026-12-04 裁定）**：

- 读侧全部 typed：`InstView.dataAs` 是上层唯一的 Data 成员入口，`payloadAs` 是载荷唯一解码入口；
  `Data`/`Payload` 的 union 类型保持文件私有，`InstWriter` 与其它消费者一样经 `dataAs`/`payloadAs`
  拿成员与载荷，不命名这两个 union。
- `Data` 列的 raw 读收口（用户 2026-12-04 裁定）：`AirView.dataOf` 删除，`InstView.rawData`
  直接取列，是该列唯一的逐指令读；`air-data` 的 `data_readers` 从“调用名 `dataOf`”改成“列 take”
  规则，白名单是拥有该列的四层（`InstView`/`AirWriter`/`Operands`/`BodyPipeline`）并双向对账。
- `tagOf` 留在 `AirView`：读 tag 没有类型风险，包一层只会让 raw 面多一个同义入口。
- `AirView` 缩到 raw 访问（表/窗口/header/body 句柄）；`headerOf` 留在 `AirView`（方案 A）；
  保持 `AirView` 名称（`AirView`/`AirWriter` 与 `InstView`/`InstWriter` 是 raw/typed 两行的
  读/写轴）。
- switch 全迁 typed：`payloadAs(.pl_op_switch)` + `caseCursor`/`elseBody`；`switchFold` 搬
  `InstView`；编码抽 `AirWriter.appendSwitchPayload`，`appendSwitchBr` 与
  `InstWriter.replaceSwitchArm` 共用；`InstLoc.writeSwitchBody` 已删除。
- z 三头进 `PayloadForm`（`z_label`/`z_br`/`z_cond_br`）；`EmittedBody` 4 处 `headerOf` 改
  `payloadAs`；`air-data` 删除“未建模记录可 raw 读”的口子。
- 软解码搬 `InstView`：`childrenOf` → `childBodies`（带 reason），`z_call` cleanup →
  `zCallCleanup`（带 `malformed`）；`BodyTree.walkBody` 不再取 raw 表，`AirChecks` 用同一软入口。
- 写侧最小 `InstWriter`，`InstView`/`InstWriter` 分开：`setData`/`setTag`、
  `replaceInlineBody`、`replaceCondArm`、`replaceSwitchArm`、`setZCallCleanup`；不做全量 schema
  派生 writer。
- `AirWriter` 硬化：借用切片 `assertOwned`、`setMainBody` 边界、`appendInst` 字面量 tag/member
  门、storage 原语仅 writer 层（`setExtraWord` 的预留位回填按函数钉在 `TaskSpawn.expandSpawnOne`）。
- 审计红侧单测：doctored `try_ptr` 的 `Data.ty_pl.ty` 指向存活指令，`scanMissedRefs` 的 flag 置位；
  §8.3 五条负例逐条定性。单测跑在 `builtin.is_test` 下，`reportMissedRef` 的日志在测试里不打印
  （runner 把 err 日志算作失败），flag 才是判据。`InstWriter.replaceSwitchArm` 的 round-trip
  单测用同一编码器建表、改一个臂后再用 typed payload 解码，核对其余 case/hint/else 不变。
- gate：上层禁 `headerOf`/`extraData`/`unwrapSwitch`/`dataPtrOf`/直接 `air_extra` 写；`Data` 列
  的 take 收紧到拥有它的四层；storage 原语的调用层与四模块 import 方向由 `air-data` 双向对账，
  函数例外按函数钉住；牙齿齐全。
- `Payload` 尺寸已量：`@sizeOf(InstView.Payload)` = 64 B（2026-12-04，临时单测，已还原）；
  按值返回的拷贝成本可接受，原“按值返回是否可接受”问题关闭。
- 四模块边界见 §3.6；实施顺序：docs → `dataAs` 全量迁移 → switch/软解码/z 三头 → `InstWriter`
  + `AirWriter` 硬化 → gate/牙齿/单测 → 水线。

**仍开放**：无。性能读数见 `perf-baseline.md` §2.0，全量水线见 `open-issues.md` §2
（`35fcdcdd`，2026-12-04）；后续 stamp 的读数按各自水线引用，不拼成新的一条。

**已定（用户裁定 2026-12-04）**：

- `tagOf`/`typeOf` 的归属：`tagOf` 留在 `AirView`（raw tag 读，无类型风险，是 `dataForm` 的输入）；
  `Data` 成员读收进 `InstView.rawData`，raw union 不上 raw 层导出面。`typeOf` 不搬：
  `Air.typeOf`/`typeOfIndex` 是上游 API。

**已定（用户裁定 2026-12-03）**：

- schema 手写 + gate 对账，不引入生成器；`DataForm` 成员名与 `Air.Inst.Data` 成员名相同。
- 文件边界：`InstSchema.zig` 是叶；`AirView.zig` 只做 raw extra/body/header 读取（switch 解码
  收尾时搬 `InstView`，见 §3.6）；`InstView.zig` 是 typed 视图（`Data`/`Payload`/typed windows/
  `fieldPtrOf`），用文件根类型
  `const InstView = @This();`，不写 `pub`。四模块边界见 §3.6。
- `InstView` 只读；`replace` 继续走 `Operands` 的 transient 字段指针；`InstWriter` 只记录，
  不决定（2026-12-04 增补：最小面落地，见上）。
- 漏参考审计维持默认常开；`switch_br` 的 items/ranges 在 extra 切片中按 `non_operand_ref`
  标注，不当作 operand miss。

## 10. 源码与文档锚点

- `src/Air.zig`：`Inst`/`Tag`/`Data`/`Index`/`Ref`、`extraData`、`extra`、`Block`/`Call`/`CondBr`/
  `SwitchBr`/`TryPtr`/`StructField`/`Bin`/`FieldParentPtr`/`UnionInit`/`Asm`/`Shuffle*`/`Z*`。
- `src/z_lowering/Operands.zig`：`OperandWalker`、`RefReader`/`RefRewriter`、`visit`/
  `visitDataHalf`/`visitExtraHalf`/`visitFixedRefs`/`leadingRefCount`、`scanMissedRefs`、
  `findRefPayloadOffset`、`findPayloadRefIn`、`reportMissedRef`。
- `src/z_lowering/AirView.zig`（收尾后的目标面）：`of`/`tagOf`/`windowFits`/
  `assertExtraWindowFits`/`headerWordCount`/`headerOf`（`assertHeaderFits` 私有）/`BodyRef`/
  `BodyCursor`/`borrowBody`/`mainBodyRef`。`switchPayloadFits`/`assertSwitchPayloadFits`/`switchFold`/
  `childrenOf` 已搬去 `InstView`（`childrenOf` 改名 `childBodies`）。
- `src/z_lowering/InstView.zig`：`FieldPtr`/`fieldPtrOf`/`Data`/`data`/`dataAs`/`rawData`/`InstView`/
  `Payload`/`payloadAs`/`Window`/`RefWindow`/`IndexWindow`/`Switch`/`SwitchCase`/
  `switchPayloadFits`/`assertSwitchPayloadFits`/`switchFold`/`childBodies`/`zCallCleanup`/
  `dataMemberBytes`/`dataForm`/`windowAt`。
- `src/z_lowering/InstWriter.zig`（收尾新增）：`setData`/`setTag`、`replaceInlineBody`/
  `replaceCondArm`/`replaceSwitchArm`、`setZCallCleanup`。
- `src/z_lowering/AirWriter.zig`：构造面（typed appender/`setBlockBody`/`setMainBody`）、storage
  原语（`dataPtrOf`/`setTag`/`setExtraWord`/`setPayload`）、`appendSwitchPayload`/`appendSwitchBr`、
  `assertOwned`。
- `src/z_lowering/InstSchema.zig`：`DataForm`、`PayloadForm`、`rows`（含窄成员行的 writer
  citation）、`data_entries`、`payload_entries`、`dataForm`、`payloadForm`（tag → Data/Payload
  形式的唯一表）。
- `src/z_lowering/EmissionOrder.zig`：`buildUsersIndex`、`missed_refs` 的拒绝。
- `src/z_lowering/AirChecks.zig` / `EmittedBody.zig`：`scanMissedRefs` 的两个消费点。
- `src/z_lowering/AllocStorage.zig`：`useRole`/`Flow.classify`（语义角色，不由视图替代）。
- `src/z_lowering/BodyPrologue.zig`：`redirectUses`/`auditUses`（替换后检查）。
- `src/z_lowering/CallSite.zig` / `TaskSpawn.zig` / `TaskDrive.zig` / `Delivery.zig` / `InstLoc.zig`：
  读侧已收口；`InstLoc` 的重写逻辑在收尾时移入 `InstWriter`。
- `work/gates/check-air-data-lockstep.py`、`check-walk-lockstep.py`、`check-role-coverage.py`、
  `source-ast`／`source-set-rebase`；`docs/failure-handling.md` 的 `operand-walk-miss`；
  `docs/conventions.md` §7.1；`docs/maintenance.md` §1.0/§1.2.3/§1.2.4。
