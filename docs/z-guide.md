# 协程使用指南

> 面向使用者的协程写法指南：最小例子、原语用法、编译期拒绝与常见陷阱。

## 1. 是什么

本 fork 在 Zig 上增加的**协作式**并发原语：

### 可挂起函数

- `zfn`：定义可挂起函数；签名与普通 `fn` 一致。
- `zcall`：调用 `zfn`；callee 挂起时，挂起沿 `zcall` 调用链逐级返回到驱动方。
- `zfor`：驱动 `next` 是 `zfn` 的迭代器，每次条件求值都可能挂起。

### 协程任务

- `@Task()`：任务头类型；`*@Task()` 是指向任务分配基址的句柄。
- `@spawn(alloc, f, args[, init_args])`：唯一的任务创建原语；一次分配并初始化任务，立即执行首次
  drive，返回 `*@Task()`。
- `@yield()`：挂起当前 task 的原语；控制权交回驱动方，恢复后返回 `ResumeArg`。
- `@resume(t, arg)`：恢复挂起的 task；沿挂起时的 `zcall` 链回到恢复点继续执行，`arg` 作为
  `@yield()` 的返回值。
- `@cancel(t, arg)`：协作式取消原语；置 `canceling` 并驱动一次，对已处于取消路径或终态的任务为
  no-op。
- `@task()`：返回当前任务的 `*@Task()`，只能在 `zfn` 内使用。

### 任务头字段与方法

- `task.ctx`：任务头内联的任务局部存储，类型由主模块的 `ZContext` 声明决定，生命周期随 task
  而非线程；是任务头唯一可写字段。
- `task.state`：任务状态；稳定态为 `.yielded`、`.done`、`.canceled`，`.done` 载荷保存最终结果；
  `.spawning`、`.resuming` 仅在同步 drive 期间存在。
- `task.canceling`：取消标志；`@cancel` 置位后保持为 true。它与 `ResumeArg` 互补：常见形态下，
  leaf 在 `@yield()` 处通过 `ResumeArg` 的类型（如 tagged union）感知取消，该信号只随 `@cancel`
  的那次驱动传入；后续恢复由 `@resume` 驱动。leaf 在 `return` 时再读取 `@task().canceling`，
  据此选择正常返回值（可携带所有权）或不持有资源的取消哨兵值；多次挂起之间无需自行保存取消状态。
- `task.free(alloc)`：释放终态任务（`.done` 或 `.canceled`）；必须使用与 `@spawn` 相同的 allocator。
- `@Task().from_ctx(ctx)`：由活任务的 `ctx` 字段反推所属 `*@Task()`。

### `ZContext` 声明钩子

```zig
// 放在主模块根源文件，声明必须是 pub
pub const ZContext = struct {
    pub const Result = u32;     // 任务结果类型；缺省 void
    pub const ResumeArg = void; // @resume/@cancel 实参类型；缺省 void
    // 可选：pub fn init(self: *@This(), ...) void
    // 可选：pub fn on_finish(self: *@This(), task: *@Task()) void
};
```

- `ZContext` 本体与四个契约名都必须是 `pub`；缺失的逐项回退默认值。
- 没有 `init` 时，`@spawn` 以默认字段值初始化 `ctx`，且不接受第 4 参。
- 有 `init` 时，`@spawn` 分配后调用 `init()`，其参数取自 `@spawn` 的第 4 个实参（位置实参元组；
  零尾参写 `.{}`）。
- `on_finish`：任务进入终态（`.done` 或 `.canceled`）时调用一次；钩子返回后框架不再访问该 task，
  可在钩子中释放任务。

### 取消清理

取消清理分两个阶段：

- **异步取消清理（leaf）**：`@cancel` 置位 `canceling` 并驱动一次；在该次 drive 内，leaf 通过
  `@task().canceling` 或 `ResumeArg` 约定感知取消，可继续 `@yield()`，并等待后续 `@resume`（可多次）
  完成外部操作收尾，例如等待已提交的 I/O 与取消操作完成。收尾完成后 leaf 正常返回。返回值不会被读取，
  因此 leaf 不能通过返回值转移资源所有权，通常返回不持有资源的哨兵值。此阶段由 leaf 代码协作完成。
- **同步取消清理（`zcall` 链）**：leaf 返回后，同一次 drive 沿 `zcall` 链逐级执行取消清理：
  每级站点的 cancel guard 切断站点之后的 caller 代码，同步执行站点 cleanup（站点处 live 的
  `defer` 与 `errdefer`），不可挂起，用户不能介入控制流。清理完成后任务进入 `.canceled` 终态，
  触发 `on_finish`（若声明），drive 结束。

## 2. 最小可用例子

```zig
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    @yield();
    return v;
}

zfn worker(n: u32) u32 {
    const a = zcall leaf(n);
    const b = zcall leaf(a + 1);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const task = try @spawn(gpa.allocator(), worker, .{5});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, {});
    std.debug.print("result = {d}\n", .{task.state.done});
}
```

## 3. 原语速查

| 原语 | 可用位置 | 要点 |
|---|---|---|
| `zfn f(...) T` | 容器内声明 | 必须包含 `@yield`、`zcall` 或 `zfor`；不能同时混用 `@yield` 与 `zcall`/`zfor` |
| `@spawn(alloc, f, args[, init_args])` | 任意代码 | 单次分配 task head 与 root frame；初始化后立即首驱，返回 `*@Task()` |
| `@resume(t, arg)` | 任意代码 | 驱动 `.yielded` 状态的任务；驱动其他状态是 UB |
| `@cancel(t, arg)` | 任意代码 | 置取消标志并驱动一次；`canceling` 已置位或任务已终态时为 no-op；驱动其他状态是 UB |
| `@yield()` | `zfn` 内 | 挂起并把控制交回驱动方；恢复后返回 `ResumeArg` |
| `zcall f(args)` | `zfn` 内 | 调用 `zfn`；站点处仍存活的 `defer`/`errdefer` 进入取消 cleanup |
| `zfor (it) \|x\| { ... }` | `zfn` 内 | 驱动 `next` 是 `zfn` 的迭代器；每轮条件处可能挂起 |
| `@task()` | `zfn` 内 | 取当前任务的 `*@Task()` |
| `@Task()` | 任意代码 | 任务头类型 |

补充：
- `zcall` 站点形如 `return zcall f(args)` 且满足纯尾形状时，编译器可将 callee body 内联进 caller，
  省去 child frame 与参数副本；该优化不改变调用写法与语义。
- 同步取消清理：`zcall` 站点的 cancel cleanup 包含站点处 live 的 `defer` 与 `errdefer`；
  `errdefer |err|` 在取消时捕获 `error.ZTaskCanceled`，不进入 zfn 的返回错误集。
- 异步取消清理（leaf）：leaf 没有 `zcall` cancel guard，不会自动被打断：在挂起点检查 `@task().canceling`
  或按 `ResumeArg` 约定收尾后正常返回；不要用 `return error.ZTaskCanceled` 触发 `errdefer`。
- `@Task()` 不要求 import 标准库：`task.free(alloc)`、`const t: *@Task() = .from_ctx(ctx)`、
  `@Task().from_ctx(ctx)` 都直接挂在句柄类型上。`@Task().Result`/`@Task().ResumeArg` 可用于库代码
  自检。

## 4. `zfor` 迭代

```zig
const MsgIter = struct {
    conn: *Conn,
    buf: [4096]u8 = undefined,
    end: usize = 0,

    zfn next(self: *MsgIter) ?Msg {
        // ...
    }
};

zfn session(conn: *Conn) u32 {
    zfor (MsgIter{ .conn = conn }) |msg| {
        _ = zcall handle(conn, msg);
    }
    return 0;
}
```

- 操作数是值或一级指针；目标类型的 `next` 必须是 `zfn` 且返回 `?T`（也接受 `?E!T`）。
  值操作数复制进循环自有的 mutable 局部，指针操作数借用原对象（`zfor (&it)` 推进原对象）。
- 索引可用无界 range（`zfor (&it, 0..) |x, i|`），不能与有界 range 混用；`else`/`break`/标签同 `for`。
- 迭代器协议与普通 `for` 相同，区别仅在 `next` 是 `zfn`；每次条件求值对应的隐式 `zcall`
  会把循环头作用域链上仍存活的 `defer`/`errdefer` 纳入取消 cleanup。
- `next` 挂起期间收到取消：循环体与 `else` 属于隐式 `zcall` 站点之后的 caller tail，被 cancel guard 切断；执行站点 cleanup 后返回，不再调用 `next`。
- 限制：不能在普通 `fn`、`defer`/`errdefer`、comptime 块中使用；`inline zfor` 不支持。

## 5. 常见编译期拒绝

完整清单与判据见 `docs/z-spec.md` §11.1；这里只列常见类别：

- `zfn` 与 `zcall`：空体、`@yield` 与 `zcall`/`zfor` 混用、`inline`/`export`/变参/非默认调用约定、
  把 `zfn` 写成类型或取地址、用普通函数调用方式调用 `zfn`、`zcall` 操作数不是调用或被调者不是 `zfn`。
- 挂起位置：`defer`/`errdefer` 体内、comptime 块内、普通 `fn` 内的挂起原语；`zcall` 链递归
  （`@spawn` 递归不受限）。
- 错误与返回类型：返回 comptime-only 或无值类型（`type`、`comptime_int`、`noreturn`、`error{}`）；
  `@spawn` 结果类型与 `ZContext.Result` 不兼容。
- 任务头：写 `entry`/`alloc_align`/`alloc_size`/`state`/`canceling` 被拒（读合法）；`@spawn`
  对齐超过 32768 被拒。经函数参数或 `@memset` 等绕过指针链的写不在 guard 覆盖范围内，但仍属错误用法。
- 位置：`@yield`/`@task`/`zfor` 只能在 `zfn` 内；`@spawn`/`@resume`/`@cancel` 不能在 comptime。
- 控制流嵌套上限：zfn body 的控制流嵌套约等价 1024 层源级 `if`，超过会被明确拒绝。

## 6. 常见陷阱

- **指针生命周期**：`&local` 交给 `@spawn`/`@resume`/`@cancel` 只在本次 drive 内有效；被调方在
  后续 drive 再次读取是 UAF。`&local` 作为 `zcall` 实参传给 callee 时会被提升到 caller 的帧槽，
  在调用期间跨挂起保持有效；callee 不得将其保存到外部状态并在 `zcall` 结束后访问。
- **线程上下文**：同一 task 的不同 drive 可在不同线程执行。线程 id、`&tls_var` 等跨挂起时按普通值
  保存并在恢复后读回，不重定位、不 replay；需要当前线程上下文时在操作点实时访问 TLS/线程 API。
  线程结束后再用保存的指针访问其 TLS 是 UAF。
- **取消传播**：`@cancel` 置位 `canceling` 并驱动一次，从挂起点唤醒 leaf；进入 `.canceled` 前需要
  多少额外 drive 取决于 leaf 的协作逻辑：leaf 可在异步取消清理中继续 `@yield()`，等待后续 `@resume`
  再次驱动，直到其返回后才沿 `zcall` 链完成同步取消清理并进入 `.canceled`。取消后的结果不再被
  调用方观察到。
- **释放**：`task.free(alloc)` 必须在终态调用，并且使用与 `@spawn` 相同的 allocator；安全构建对挂起任务
  调用会断言失败。
- **分配器选择**：`@spawn` 只有一次分配（头+帧），实际占用取决于 allocator 的 size-class。单线程
  事件循环适合 libc 或池；多线程可用 `smp_allocator` 或每线程池。不要用 Debug 配置的 GPA 做基准：
  其开销是分配器成本。引用计数与 `on_finish` 释放范式见 `tests/task-ctx-reference-count.zig`。
- **任务句柄**：`*@Task()` 是指向任务头 struct 对象的指针，`@Task()` 只是该对象的类型名。
  任务对象只能由 `@spawn` 创建；`@spawn` 返回新任务的指针，`zfn` 内可用 `@task()` 取得当前任务的指针。
  用户代码不应按值赋值或绕开 `@spawn` 直接构造该对象；`*@Task()` 指针可自由保存到任意运行时
  数据结构，但要注意生命周期：`task.free(alloc)` 后任务内存被释放，指针失效且不可再访问。
- **从 `ctx` 回推任务**：用 `@Task().from_ctx(&some_ctx)` 取得所属任务的 `*@Task()`；前提是该 `ctx`
  确为活任务的字段，否则是 UB。不要用 `@ptrCast` 手算 `ctx` 偏移来绕过 `from_ctx`。

## 7. 不承诺

实现细节不是稳定契约：任务头与帧的布局/偏移、局部最终放栈还是放帧、生成的
IR/机器码形状、诊断文案与日志格式、编译期 liveness/deliveness 策略、跨版本 ABI，均不保证。

`@typeOf(f)`/`@typeInfo(f)` 看到的 `zfn` 类型是机器签名（含隐藏参数并返回 `DriveStatus`）；用户返回
类型不在该类型中，也不能手写 `zfn (...) T` 类型表达式。`Task.entry` 可读但不可调用。
