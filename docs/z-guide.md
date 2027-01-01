# 协程使用指南

> 面向使用者的协程写法指南：最小例子、原语用法、编译期拒绝与常见陷阱。

## 1. 是什么

本 fork 在 Zig 上增加**协作式**并发原语，分为可挂起函数与任务两组。

### 可挂起函数

- `zfn`：定义可挂起函数；签名与普通 `fn` 一致。
- `zcall`：调用 `zfn`；callee 挂起时，挂起沿 `zcall` 调用链逐级返回到驱动方。
- `zfor`：驱动 `next` 是 `zfn` 的迭代器，每次条件求值都可能挂起。

### 任务与任务头

- `@Task()`：任务头类型；`*@Task()` 是指向任务分配基址的句柄。
- `@spawn(alloc, f, args[, init_args])`：唯一的任务创建原语；一次分配并初始化任务，立即执行首次
  drive，返回 `*@Task()`。
- `@yield()`：挂起当前 task 的原语；控制权交回驱动方，恢复后返回 `ResumeArg`。
- `@resume(t, arg)`：恢复挂起的 task；沿挂起时的 `zcall` 链回到恢复点继续执行，`arg` 作为
  `@yield()` 的返回值。
- `@cancel(t, arg)`：协作式取消原语；置 `canceling` 并驱动一次，对已处于取消路径或终态的任务为
  no-op，不能取消当前任务自身。
- `@task()`：返回当前任务的 `*@Task()`。

任务头字段：`ctx` 是任务局部存储，类型由主模块的 `ZContext` 声明决定，生命周期随 task 而非线程，
`@task().ctx` 是唯一可写字段。`state` 是任务状态：稳定态为 `.yielded`、`.done`、`.canceled`，
`.done` 载荷保存最终结果；`.spawning`、`.resuming` 仅在同步 drive 期间存在。`canceling` 是只读取消标志。

### 取消清理

取消清理分两个阶段：

- **异步取消清理（leaf）**：`@cancel` 置位 `canceling` 并恢复一次后，leaf 通过 `@task().canceling`
  或 `ResumeArg` 约定感知取消，可继续 `@yield()` 并等待后续 `@resume`（可多次）完成外部操作收尾，
  例如等待已提交的 I/O 与取消操作完成。全部收尾后 leaf 正常返回；返回值不会被读取，不能携带
  资源所有权，通常返回不持有资源的哨兵值。此阶段由 leaf 代码协作完成。
- **同步取消清理（`zcall` 链）**：leaf 返回后，同一次 drive 沿 `zcall` 链逐级执行取消清理：
  每级站点的 cancel guard 切断站点之后的 caller 代码，同步执行站点 cleanup（站点处 live 的
  `defer` 与 `errdefer`），不可挂起，用户不能介入控制流。清理完成后任务进入 `.canceled` 终态，
  触发 `on_finish`（若声明），drive 结束。

后端只支持 LLVM。

## 2. 最小可用例子

```zig
const std = @import("std");

pub const ZContext = struct { // 放在主模块根源文件，名字与声明必须是 pub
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
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{5});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    std.debug.print("result = {d}\n", .{task.state.done});
}
```

## 3. `ZContext` 声明钩子

在主模块（`main_mod`）根源文件声明 `pub const ZContext`。被 import 的依赖模块里的同名声明不生效。

```zig
pub const ZContext = struct {
    pub const Result = u32;     // 任务返回值类型；缺省 void
    pub const ResumeArg = void; // @resume/@cancel 传入类型；缺省 void
    // 可选：pub fn init(self: *@This(), ...) void
    // 可选：pub fn on_finish(self: *@This(), task: *@Task()) void
};
```

- `ZContext` 本体与四个契约名都必须是 `pub`；缺失的逐项回退默认值。
- 没有 `init` 时，`@spawn` 以默认字段值初始化 `ctx`，且不接受第 4 参。
- 有 `init` 时，`@spawn` 分配后调用 `init(&task.ctx, ...)`，第 4 参必传（其位置实参元组，零尾参写
  `.{}`）；`init` 返回 `void`、首参 `*@This()`、非泛型、无 `comptime` 形参。
- `on_finish` 在每次进入终态时调用一次：先提交 `.done`/`.canceled`，再调用钩子；钩子返回后不得再访问
  task，可在其中释放任务。
- `ZContext` 内联进任务头；`@task().ctx` 是字段访问，`ctx` 是任务头唯一可写字段。

## 4. 原语速查

| 原语 | 用法 | 要点 |
|---|---|---|
| `zfn f(...) T` | 函数声明 | 必须包含 `@yield`、`zcall` 或 `zfor`；不能同时混用 `@yield` 与 `zcall`/`zfor` |
| `@spawn(alloc, f, args[, init_args])` | 任意代码 | 一次分配 task+帧并首驱；可能返回分配错误 |
| `@resume(t, arg)` | 任意代码 | 驱动 `.yielded` 任务；重复驱动终态是 UB |
| `@cancel(t, arg)` | 任意代码 | 置取消标志并驱动一次；对已取消或终态任务为 no-op；不能取消自己 |
| `@yield()` | `zfn` 内非 comptime | 挂起并把控制交回驱动；恢复后返回 `ResumeArg` |
| `zcall f(args)` | `zfn` 内非 comptime | 调用 `zfn`；实参是普通表达式；结果可跨挂起使用 |
| `zfor (it) \|x\| { ... }` | `zfn` 内非 comptime | 驱动 `next` 是 `zfn` 的迭代器；每轮条件处可能挂起 |
| `@task()` | `zfn` 内 | 取当前任务的 `*@Task()` |
| `@Task()` | 任意代码 | 任务头类型，可读状态字段与调用 `free`/`from_ctx` |

补充：
- `zcall` 站点在 `return zcall ...` 且满足纯尾形状时可把 callee body 内联进 caller，省去 child frame
  与参数副本；这是优化，不改变调用写法。
- 同步取消清理：`zcall` 站点的 cancel cleanup 包含站点处 live 的 `defer` 与 `errdefer`（错误退出
  cleanup 顺序）；`errdefer |err|` 在取消时捕获 `error.ZTaskCanceled`，不进入 zfn 的返回错误集。需要区分
  取消时可在 `errdefer` 中判断该错误。
- 异步取消清理（leaf）：leaf 没有 `zcall` cancel guard，不会自动被打断：在挂起点检查 `@task().canceling`
  或按 `ResumeArg` 约定收尾后正常返回；不要用 `return error.ZTaskCanceled` 触发 `errdefer`。
- `@Task()` 不要求 import 标准库：`task.free(alloc)`、`const t: *@Task() = .from_ctx(ctx)`、
  `@Task().from_ctx(ctx)` 都直接挂在句柄类型上。`@Task().Result`/`@Task().ResumeArg` 可用于库代码
  自检。`std.co.Task` 是编译器模板，用户代码不应引用。

## 5. `zfor` 迭代

```zig
const MsgIter = struct {
    conn: *Conn,
    buf: [4096]u8 = undefined,
    end: usize = 0,

    zfn next(self: *MsgIter) ?Msg {
        // ...
    },
};

zfn session(ctx: *Ctx) u32 {
    {
        var it = MsgIter{ .conn = ctx.conn };
        defer it.deinit();
        zfor (&it) |msg| {
            _ = zcall handle(ctx, msg);
        }
    }
    return 0;
}
```

- 操作数是值或一级指针；目标类型的 `next` 必须是 `zfn`、非泛型、返回 `?T`（也接受 `?E!T`）。
  值操作数复制进循环自有的 mutable 局部（源不前进），指针操作数借用原对象（`zfor (&it)` 推进原对象）。
- 索引可用无界 range（`zfor (&it, 0..) |i,x|`），不能与有界 range 混用；`else`/`break`/标签同 `for`。
- `deinit` 不在协议里：用块作用域加 `defer`/`errdefer`；取消清理会执行循环头作用域链上 live 的清理。
- `next` 挂起期间收到取消，循环体与 `else` 不执行，也不再调用 `next`。
- 限制：不能在普通 `fn`、`defer`/`errdefer`、comptime 块中使用；`inline zfor` 不支持。
- 普通 `for` 仍拒绝 `zfn` 的 `next`，并提示改用 `zfor`。

## 6. 常见编译期拒绝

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
- 实现包线：zfn body 嵌套上限约等价 512 层源级 `if`，超过会干净拒绝。

## 7. 常见陷阱

- **指针生命周期**：`&local` 交给 `@spawn`/`@resume`/`@cancel` 只在本次 drive 内有效；被调方保存到
  后续 segment 再读是 UAF。`zcall` 的帧内联在 caller 帧里，跨挂起使用指针是正常用法。
- **线程上下文**：同一 task 的不同 drive 可在不同线程执行。线程 id、`&tls_var` 等跨挂起时按普通值
  保存并在恢复后读回，不重定位、不 replay；需要当前线程上下文时在操作点实时访问 TLS/线程 API。
  线程结束后再用保存的指针访问其 TLS 是 UAF。
- **取消传播**：任务停在挂起点时收到取消，可能需要额外几次 drive 才进入 `.canceled`；取消后的结果
  不再被调用方观察到。
- **释放**：`task.free(alloc)` 必须在终态调用，并且使用与 `@spawn` 相同的 allocator；安全构建对挂起任务
  调用会断言失败。
- **分配器选择**：`@spawn` 只有一次分配（头+帧），实际占用取决于 allocator 的 size-class。单线程
  事件循环适合 libc 或池；多线程可用 `smp_allocator` 或每线程池。不要用 Debug 配置的 GPA 做基准：
  其开销是分配器成本。引用计数与 `on_finish` 释放范式见 `tests/task-ctx-reference-count.zig`。
- **句柄存放**：任务句柄可放入数组并动态下标访问。
- **从 `ctx` 回推任务**：`const t = @Task().from_ctx(&some_ctx)`；前提是该 `ctx` 确是活任务的字段，
  否则是 UB。需要可读依赖：不要用 `@ptrCast` 手算 `ctx` 偏移来绕过 `from_ctx`。

## 8. 不承诺

实现细节不是稳定契约：任务头与帧的布局/偏移、局部最终放栈还是放帧、具体 drive 次数、生成的
IR/机器码形状、诊断文案与日志格式、编译期 liveness/deliveness 策略、跨版本 ABI，均不保证。

`@typeOf(f)`/`@typeInfo` 看到的 `zfn` 类型是机器签名（含隐藏参数并返回 `DriveStatus`）；用户返回
类型不在该类型中，也不能手写 `zfn (...) T` 类型表达式。`Task.entry` 可读但不可调用。
