# 完整范例：事件循环库 + 应用

> 面向使用者 ✓。`docs/z-guide.md` 讲每个原语怎么用、什么会被拒；本文把它们组合成一个**真实程序的完整形状**：
> 一个事件循环库 + 一个业务应用，覆盖核心 task/call 原语、多任务、多次挂起/恢复、库侧取消、终态校验与释放。
>
> **代码是判据，本文不复制全文。** 两份源文件由 `./work/run-tests.sh event-loop-task-contract` 钉住，
> 且各自带完整注释；本文只讲结构与契约。
>
> | 视角 | 源文件 |
> |---|---|
> | 库：`Loop`／`Req`／`Result`／`ResumeArg`／`connect`／`read`／`write`／`sleep` | `tests/lib/event_loop.zig` |
> | 应用：`ZContext`／业务流／`main`／`on_finish` | `tests/event-loop-task-contract.zig` |
>
> 运行：`./work/run-tests.sh event-loop-task-contract`（用例本身在 `on_finish` 断言四个 task 的终态）。

## 1. 全景：三层职责

```text
┌────────────────────────────────────────────────────────────────────┐
│ 应用（business）                                                    │
│   ZContext: Result / ResumeArg / init / on_finish                   │
│   zfn flow: session / probe / victim / watchdog                     │
│   main: 只 @spawn(...) + loop.run()                                 │
└───────────────▲────────────────────────────────┬───────────────────┘
                │ 业务结果 .done / .canceled      │ zcall connect/read/write/sleep
                │（on_finish 收尾）               │
┌───────────────┴────────────────────────────────▼───────────────────┐
│ 库（event loop）                                                    │
│   Loop: pass → advance → deliver                                    │
│   Req: submit / cancel / result                                     │
│   Result: 唯一执行结果，经 callback 交付一次                         │
│   ResumeArg: .req_done / .task_cancel                               │
└───────────────▲────────────────────────────────┬───────────────────┘
                │ @resume / @cancel 注入          │ @yield() 挂起
┌───────────────┴────────────────────────────────▼───────────────────┐
│ z 编译器 / 运行时                                                   │
│   zfn / zcall / @yield / @spawn / @cancel / task head state         │
│   zcall done 路在 canceling 时被切掉，只留下 caller 的 cleanup      │
└────────────────────────────────────────────────────────────────────┘
```

- **应用**只描述业务：每个 task 是一条业务流，业务最终返回什么由应用决定。
- **库**只描述“挂起—恢复”：谁在等、何时恢复、恢复时注入什么。
- **编译器/运行时**提供 `zfn`/`zcall`/`@yield`/`@spawn`/`@cancel` 与任务头/状态机，不掺业务。

## 2. 两条契约链

这是整个设计的主轴，二者不能混：

```text
① Result 链（库内部）
   Req ──submit──► Loop ──完成/取消──► callback(ud, Result)
                                              │
                                              ▼
                               @resume(task, .{ .req_done = result })

② ResumeArg 链（跨库与业务）
   @yield() : ResumeArg
     ├─ .req_done: Result   ← 库的 callback 注入
     └─ .task_cancel        ← 业务 @cancel(task, .task_cancel) 注入
```

应用侧还有第三条，只属于业务：

```text
zfn 返回类型 == ZContext.Result == task.state.done 的 payload
```

`Result` 是 **Req 的执行结果**（callback 参数）；`ResumeArg` 是 **任务恢复值**（`@yield()` 返回值）。
前者只有一个出口——callback；后者有两个来源。

## 3. 类型与 API 归属

| Type / API | 归属 | 角色 |
|---|---|---|
| `@Task()` / `task.state` | 编译器/运行时 | 任务头与状态（`.done`/`.canceled` 等） |
| `ZContext` | 应用（主模块 `main_mod`） | 业务上下文载体；每编译声明一次，每 task 一个值 |
| `ZContext.Result` | **应用** | 业务流最终返回类型 |
| `ZContext.ResumeArg` | **库导出、应用采纳** | 挂起恢复值类型 |
| `init` / `on_finish` | **应用** | 构造业务上下文 / 终态校验与释放 |
| `@spawn` / `@cancel` | **应用** | 任务生命周期（取消是业务决定） |
| `Loop` / `Req` / `Result` / `Result.Status` / `ResumeArg` / `Connection` / `Callback` | **库** | 事件循环、请求、结果、恢复值、连接句柄 |
| `Loop.submit` | 库内部 | 入队 |
| `Loop.run` | 库对外、应用调用 | 唯一驱动面，没有公开 tick |
| `connect` / `write` / `read` / `sleep` | **库 pub zfn API** | 业务看到的“同步”API |
| `@yield` | **库**（`request` 内） | 唯一挂起点 |
| `@resume` | **库**（`onComplete` 内） | 注入 `.req_done`，驱动任务继续 |
| `zcall` | **应用** | 组合库 API，看起来就是普通调用 |
| `task.free` | **应用**（`on_finish` 内） | 释放整块任务分配 |

## 4. 库侧

### 4.1 核心类型

```zig
pub const Result = struct {
    pub const Status = enum { ok, canceled, failed };

    status: Status,
    op: Op,
    key: u32,
    bytes: u32,
};

pub const ResumeArg = union(enum) {
    task_cancel,
    req_done: Result,
};

pub const Callback = *const fn (ud: *anyopaque, result: Result) void;
```

- `Result` 是 callback 的参数，**不是** resume 值。
- `ResumeArg` 是 `@yield()` 返回类型，也是 `@resume`/`@cancel` 的注入类型。
- 失败也走 `Result`（`status = .failed`），不需要旁路 error 通道。

### 4.2 `Req`：一个请求的一生

```zig
pub const Req = struct {
    op: Op, key: u32, bytes: u32,
    ticks_left: u32,        // 0 == done
    callback: Callback,
    ud: *anyopaque,         // 提交时注册，这里是 *@Task()
    next: ?*Req,
    canceled: bool,         // 取消赢得了 race
    submitted_pass: u64,    // 本 pass 新提交的下一 pass 才处理

    pub fn cancel(self: *Req) void {
        if (self.ticks_left == 0) return;   // 已经 done：保留 .ok
        self.ticks_left = 0;                // 尽快完成
        self.canceled = true;               // 结果记为 .canceled
    }

    pub fn result(self: *const Req) Result {
        return .{
            .status = if (self.canceled) .canceled else .ok,
            .op = self.op, .key = self.key, .bytes = self.bytes,
        };
    }
};
```

不变量：

1. 每个 submit 的 `Req` **有且只有一个** `Result`。
2. 该 `Result` **恰好一次**经 `callback` 交付，无论 ok/canceled/failed。
3. `cancel()` 是尽力而为、异步：已 done 不改写结果；未 done 则 fast-forward 到 done 并标记 canceled。
4. `result()` 把“交付什么”收进 Req；loop 只负责“何时交付”。

### 4.3 `request`：库唯一的挂起点

```zig
zfn request(op: Op, loop: *Loop, key: u32, produced: u32, ticks: u32) Result {
    var req = Req.init(op, key, produced, ticks, onComplete, @ptrCast(@task()));
    loop.submit(&req);

    while (true) switch (@yield()) {
        // Task 侧 latch 与 Req 侧幂等，两层都让重复取消成为 no-op。
        .task_cancel => req.cancel(),
        .req_done => |result| return result,
    };
}
```

- 一个 leaf zfn 只有 **一个 `@yield()`**，在循环里反复使用。
- `.task_cancel` 不发起新 `Req`，只对当前 `Req` 调 `cancel()`，然后继续等。
- `.req_done` 返回的 `Result` 状态可以是 ok / canceled / failed，形状不变。
- `@cancel` 只 drive 一次：`TaskDrive` 的 `is_canceling` guard 保证 `.task_cancel` 至多出现一次。

### 4.4 `Loop`：pass → advance → deliver

```zig
pub fn run(self: *Loop) void {
    while (self.head != null) {
        self.pass += 1;
        self.advance();     // 在途 Req 的 ticks_left -= 1
        self.deliver();     // ticks_left == 0：摘链、构造 Result、callback 一次
    }
}
```

- `done` 判据就是 `ticks_left == 0`。
- `cancel()` 把 ticks 清零，所以不需要搬队列；deliver 会自然把它取走。
- `submitted_pass` 让回调中新提交的 Req 等到下一 pass，避免边走边扩表。
- 交付前先摘链并拷出 `callback/ud/result`：回调可能 resume task，而 `on_finish` 可能释放承载该 `Req` 的帧。

### 4.5 回调与 API 面

```zig
fn onComplete(ud: *anyopaque, result: Result) void {
    const task: *@Task() = @ptrCast(@alignCast(ud));
    @resume(task, .{ .req_done = result });
}

pub zfn read(loop, conn, want, ticks) u32 {
    const result = zcall request(.read, loop, conn.id, want, ticks);
    return result.bytes;
}
```

`connect`/`write`/`read`/`sleep` 都只是 `request` 的领域适配器；业务代码只看到这些 API。

## 5. 应用侧

### 5.1 `ZContext`：业务上下文载体

```zig
pub const ZContext = struct {
    pub const Result = u32;                    // 业务结果
    pub const ResumeArg = EventLoop.ResumeArg; // 采纳库的恢复值

    alloc: std.mem.Allocator,                  // 值，不是 driver 栈指针
    expected: ?u32,                            // 值；null 表示此流应被取消

    pub fn init(self: *@This(), alloc: std.mem.Allocator, expected: ?u32) void { ... }

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        switch (task.state) {
            .done => |value| { /* 校验 value == expected */ },
            .canceled => { /* 校验 expected == null */ },
            else => @panic("task settled outside .done/.canceled"),
        }
        task.free(self.alloc);
    }
};
```

- **类型**每编译声明一次；**值**每次 `@spawn` 一个，内联在 task head 里。
- `init` 构造业务上下文（allocator、期望值）。
- `on_finish` 是唯一的终态收尾点：校验 `.done`/`.canceled`，然后释放 task。
- 不把 `main` 栈上的指针存进 task：task 由 loop 异步驱动，生命周期独立。

### 5.2 业务流：普通同步代码

```zig
zfn session(loop) u32 {                       // 104
    const conn = zcall EventLoop.connect(loop, 7, 2);
    const sent = zcall EventLoop.write(loop, conn, 40, 1);
    const got  = zcall EventLoop.read(loop, conn, 64, 3);
    return sent + got;
}

zfn probe(loop) u32 {                         // 42
    const conn = zcall EventLoop.connect(loop, 9, 1);
    const first = zcall EventLoop.read(loop, conn, 16, 2);
    const second= zcall EventLoop.read(loop, conn, 16, 1);
    return first + second + conn.id;
}

zfn victim(loop) u32 {                        // 被取消
    const conn = zcall EventLoop.connect(loop, 11, 1);
    const got = zcall EventLoop.read(loop, conn, 999, 100);
    return got;
}

zfn watchdog(loop, target: *@Task()) u32 {    // 1
    zcall EventLoop.sleep(loop, 2);
    @cancel(target, .task_cancel);
    return 1;
}
```

业务流里没有 callback、没有 `@yield`、没有 `@resume`；只有 `zcall`。

### 5.3 `main`：只做两件事

```zig
const victim_task = try @spawn(alloc, victim, .{&loop}, .{ alloc, null });
_ = try @spawn(alloc, watchdog, .{ &loop, victim_task }, .{ alloc, 1 });
_ = try @spawn(alloc, session, .{&loop}, .{ alloc, 104 });
_ = try @spawn(alloc, probe, .{&loop}, .{ alloc, 42 });

loop.run();
```

没有 `free`、没有状态轮询、没有 tick。谁完成谁在 `on_finish` 里校验并释放。

## 6. 时序

### 6.1 一次普通请求

```text
business zfn            library request              Loop                     callback
    │                        │                         │                         │
    │ zcall read(...)        │                         │                         │
    │───────────────────────►│ Req.init / submit       │                         │
    │                        │ @yield() ──────────────►│ pending                 │
    │                        │                         │ advance: ticks--        │
    │                        │                         │ deliver: ticks == 0     │
    │                        │                         │──── callback(ud,Result)►│
    │                        │                         │                         │ @resume(.req_done)
    │                        │◄────────────────────────┼─────────────────────────│
    │                        │ return Result           │                         │
    │◄───────────────────────│                         │                         │
    │ 继续执行（同一 task）  │                         │                         │
```

多个 task 就是这样在同一 loop 里被交错推进：逻辑并发、单线程、同步风格。

### 6.2 取消的完整时序

```text
watchdog task                victim task / leaf request          Loop
    │                                 │                            │
    │ @cancel(victim, .task_cancel)   │                            │
    │────────────────────────────────►│ @yield 返回 .task_cancel   │
    │                                 │ req.cancel(): ticks = 0    │
    │                                 │         canceled = true    │
    │                                 │ 再次 @yield（同一个点）    │
    │                                 │                            │ deliver:
    │                                 │◄── callback(.canceled) ────│
    │                                 │ return Result              │
    │                                 │ zcall done 路被编译器切掉   │
    │                                 │ caller cleanup 执行         │
    │                                 │ task.state = .canceled      │
    │                                 │ on_finish: 校验 + free      │
```

需要特别注意的两层语义：

- **task cancel**（业务）：`@cancel` 置位取消标志并 drive 一次；之后这个 task 的终态是 `.canceled`。
- **req cancel**（库）：`Req.cancel()` 只是尽力让当前请求尽快产出 Result；如果请求已经 done，Result 仍是 `.ok`，不会改写。

所以即使“取消来晚了”，Req 的 Result 仍是 `.ok`；但任务已经在取消路上，zcall 边界会切掉 caller 的 done 路，
task 仍落 `.canceled`。`on_finish` 看到的是业务层终态，不是 Req 的 Result 状态。

## 7. 覆盖的核心原语

| 原语 | 用在哪 | 作用 |
|---|---|---|
| `zfn` | 库 `request`／`connect`／`write`／`read`／`sleep`；应用业务流 | 可挂起函数 |
| `@yield` | 库 `request` | 唯一挂起点；返回 `ResumeArg` |
| `@resume` | 库 `onComplete` | 回调注入 `.req_done` 并驱动任务 |
| `@cancel` | 应用 `watchdog` | 注入 `.task_cancel`；只 drive 一次 |
| `@spawn` | 应用 `main` | 创建 task；第 4 参转发 `init` |
| `zcall` | 应用业务流；库 API 内部调 `request` | 同栈调用，业务看起来同步 |
| `@task()` | 库 `request` | 取当前 task 指针作为 `ud` 注册给 Req |
| `@Task()` | 库 `onComplete`；应用 `on_finish` 与类型自检 | 任务头类型 |
| `Task.free` | 应用 `on_finish` | 释放整块任务分配 |
| `init` / `on_finish` | 应用 `ZContext` | 构造业务上下文 / 终态校验与释放 |
| `ZContext.Result` / `ResumeArg` | 应用 | 业务返回类型 / 采纳库的恢复值类型 |

分工要点：

- `@yield`、`@resume` 只出现在库里；业务从不写。
- `@cancel`、`@spawn`、`zcall` 是业务面的；库不调用 `@cancel`。
- `@task()` 是 library 把 task 指针注册给 `Req` 的唯一入口；`ud` 在回调里还原为 `*@Task()`。

## 8. 幂等与恰好一次

两层独立保护，各司其职：

| 层 | 机制 | 防住的东西 |
|---|---|---|
| task 侧 | `expandCancel` 先读 `canceling`；已置位直接跳过；终态 `.done`/`.canceled` 也跳过 | 不重复 drive、不重复注入 `.task_cancel`、不改判终态 |
| Req 侧 | `Req.cancel()` 在 `ticks_left == 0` 时直接返回；未 done 才清零并置 `canceled` | 不产生第二个 Result、不改写已就绪的 `.ok`、callback 仍恰好一次 |

task 侧的前提同样是 `@cancel` 的前提：`t` 指向存活 task、不是当前 task 自己（自取消时目标处于 `.spawning`／`.resuming`，drive guard 直接 trap：安全档 panic，优化档 UB），
且没有未同步的并发 drive。满足后，只有第一次对挂起任务的调用 drive 一次，从 `@yield` 点唤醒；
`canceling` 已置位或 task 已终态时都是 no-op。所以即使 `.task_cancel` 真的走到第二次，
`req.cancel()` 也是 no-op；反过来即使 `Req.cancel()` 被重复调用，task 侧的 latch 也保证只有一次 drive。

## 9. 编译期契约钉子

库文件根：

```zig
comptime {
    if (@Task().ResumeArg != ResumeArg)
        @compileError("ZContext.ResumeArg disagrees with the event-loop resume value");
}
```

应用文件根：

```zig
comptime {
    const Head = @Task();
    const State = @FieldType(Head, "state");
    if (Head.Result != ZContext.Result) ...
    if (Head.ResumeArg != EventLoop.ResumeArg) ...
    if (Head.Result != @FieldType(State, "done")) ...
    if (Head.ResumeArg != @FieldType(State, "resuming")) ...
}
```

一旦主模块的 `Result`/`ResumeArg` 与库的预期不一致，编译期会同时报出：库的契约、`onComplete` 的 `@resume`、
`request` 的 `@yield` 类型、应用侧的 `@Task()` 校验。

## 10. mock 与真实事件循环

| mock | 真实实现（libuv / io_uring） |
|---|---|
| `ticks_left` | poller / timeout / worker 完成 |
| `Loop.advance` | 事件等待、超时推进 |
| `Loop.deliver` | 完成队列（CQ）出队 + 回调 |
| `Req.submitted_pass` | 事件循环的 generation / 队列边界 |
| `Req.cancel()` 清零 ticks | 提交 async_cancel SQE；已完成的请求不受影响 |
| `onComplete` → `@resume` | CQE 到达后恢复 coroutine |
| 单线程 | 每线程一个 loop |

API 面和所有权关系不变，变的只是 Loop 内部如何等待与唤醒。

## 11. 阅读顺序

1. `tests/event-loop-task-contract.zig` 文件头与 `ZContext`：先看业务侧怎么声明契约、怎么收尾。
2. 四条业务流：看 `zcall` 如何把库 API 写成同步代码。
3. `tests/lib/event_loop.zig` 文件头与 `Req`／`Result`／`ResumeArg`：看类型与归属。
4. `request`：唯一的 `@yield()` 循环，理解取消只作用在当前 Req 上。
5. `Loop.run`／`advance`／`deliver`：看 pass、done 判据与恰好一次交付。
6. `onComplete`：看 callback 如何变成 `.req_done` 的 resume。
7. 回读 `on_finish`：看终态校验与释放如何收尾。

## 12. 参考

`docs/z-guide.md`（原语与拒绝清单 ✓）· `docs/z-spec.md`（语义与 ABI ✓）· `docs/glossary.md`（术语 ✓）·
`tests/event-loop-task-contract.zig` 与 `tests/lib/event_loop.zig`（本范例的可执行代码 ✓）
