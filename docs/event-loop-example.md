# 完整范例：事件循环库与应用

本范例以事件循环库和业务应用展示协程原语的使用方式，覆盖 `zfn`、`zcall`、`@yield`、`@resume`、
`@spawn`、`@cancel`、`ZContext`、`Result` 与 `ResumeArg` 契约链、取消幂等和 `on_finish` 收尾。

完整代码与注释位于下列源文件；本文说明结构与契约：

| 视角 | 源文件 |
|---|---|
| 库：`Loop`、`Req`、`Result`、`ResumeArg`、`connect`、`read`、`write`、`sleep` | `tests/lib/event_loop.zig` |
| 应用：`ZContext`、业务流、`main`、`on_finish` | `tests/event-loop-task-contract.zig` |

运行 `./work/run-tests.sh event-loop-task-contract` 验证范例；
用例在 `on_finish` 中检查四个任务的终态。

## 1. 三层职责

```text
┌────────────────────────────────────────────────────────────────────┐
│ 应用                                                                │
│   ZContext: Result / ResumeArg / init / on_finish                   │
│   zfn 业务流: session / probe / victim / watchdog                   │
│   main: @spawn(...) 后 loop.run()                                   │
└───────────────▲────────────────────────────────┬───────────────────┘
                │ 业务结果 .done / .canceled      │ zcall connect/read/write/sleep
                │（on_finish 收尾）               │
┌───────────────┴────────────────────────────────▼───────────────────┐
│ 事件循环库                                                          │
│   Loop: pass → advance → deliver                                    │
│   Req: submit / cancel / result                                     │
│   Result: 唯一执行结果，经 callback 交付一次                         │
│   ResumeArg: .req_done / .task_cancel                               │
└───────────────▲────────────────────────────────┬───────────────────┘
                │ @resume / @cancel 注入          │ @yield() 挂起
┌───────────────┴────────────────────────────────▼───────────────────┐
│ zig-co 编译器 / 运行时                                               │
│   zfn / zcall / @yield / @resume / @spawn / @cancel / 任务头状态    │
│   canceling 时切断 zcall 的 done 路径，只执行调用方的取消清理       │
└────────────────────────────────────────────────────────────────────┘
```

- 应用定义业务流：每个任务是一条业务流，业务返回类型由 `ZContext.Result` 决定。
- 事件循环库负责挂起与恢复：它维护等待中的请求，并决定何时恢复、注入哪个 `ResumeArg`。
- 编译器与运行时提供 `zfn`、`zcall`、`@yield`、`@resume`、`@spawn`、`@cancel` 与任务头状态机，
  不参与业务流与取消决策。
- 任务取消时，编译器切断 `zcall` 的 done 路径，只执行调用点的取消清理。

## 2. Result 与 ResumeArg 契约链

两条类型链分别连接库内部与任务恢复路径：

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

应用侧另有一条返回类型约束：

```text
由 @spawn 启动的 zfn 的返回类型 == ZContext.Result == task.state.done 的载荷
```

`Result` 是 `Req` 的执行结果，也是 callback 的参数。每个 `Req` 只产生一个 `Result`，
并经 callback 交付一次。`ResumeArg` 是任务恢复值，由 `@yield()` 返回；
库通过 `@resume` 注入 `.req_done`，业务通过 `@cancel` 注入 `.task_cancel`。
应用在 `ZContext.Result` 中定义业务返回类型，并通过 `ZContext.ResumeArg` 采纳库的恢复值类型。

## 3. 类型与 API 归属

| 类型或 API | 归属 | 职责 |
|---|---|---|
| `@Task()`、`task.state` | 编译器与运行时 | 任务头类型与任务状态（`.done`、`.canceled` 等） |
| `task.free` | 应用（`on_finish` 内） | 释放整块任务分配 |
| `ZContext` | 应用（主模块 `main_mod`） | 业务上下文载体；每个编译中声明一次，每个任务一个值 |
| `ZContext.Result` | 应用 | 业务流返回类型与 `.done` 载荷类型 |
| `ZContext.ResumeArg` | 库导出、应用采纳 | `@yield()` 的返回类型、`@resume`／`@cancel` 的实参类型与 `.resuming` 载荷类型 |
| `ZContext.init` | 应用 | 构造业务上下文并接收 `@spawn` 第 4 参 |
| `ZContext.on_finish` | 应用 | 校验任务终态并释放任务 |
| `@spawn` | 应用 | 创建并启动新任务 |
| `@cancel` | 应用 | 向目标任务发出取消 |
| `Loop.run` | 库公开，应用调用 | 循环的公开驱动入口 |
| `Socket.{connect,read,write}`、`sleep` | 库公开 zfn 接口 | 业务调用的同步风格接口 |
| `zcall` | 应用业务流；库 API 包装 | 调用 `zfn`，业务代码保持同步写法 |
| `@yield` | 库（`request` 内） | 库中唯一的挂起点 |
| `@resume` | 库（`onComplete` 内） | 注入 `.req_done` 并恢复任务 |

## 4. 库侧

### 4.1 核心类型

```zig
pub const Op = union(enum) {
    connect: u32,
    read: u32,
    write: u32,
    sleep,
};

pub const Result = struct {
    status: enum { ok, canceled },
    u: union(enum) {
        none,
        int: u32,
    },
};

pub const ResumeArg = union(enum) {
    task_cancel,
    req_done: Result,
};

pub const Socket = struct {
    loop: *Loop,
    id: u32,
};

pub const Callback = *const fn (ud: *anyopaque, result: Result) void;
```

`Result` 是 callback 的参数，`Result.status` 取 `.ok` 或 `.canceled`。
`Result.u` 是类型擦除载体，保存完成时的多态值（`none`／`int`），`status` 单独记录结果状态。
`ResumeArg` 是 `@yield()` 的返回类型，也是 `@resume` 与 `@cancel` 的注入类型。

### 4.2 `Req`：请求生命周期与结果

```zig
pub const Req = struct {
    op: Op,
    callback: Callback,
    ud: *anyopaque,         // 提交时注册；本范例中是 *@Task()
    ticks_left: u32,        // 0 表示已完成
    next: ?*Req,
    canceled: bool,         // 完成前收到取消请求时置位；已完成请求保持原值
    submitted_pass: u64,    // 提交所在 pass；本 pass 提交的请求在下一 pass 才处理

    pub fn cancel(self: *Req) void {
        if (self.ticks_left == 0) return;   // 已结束：保留已有结果
        self.ticks_left = 0;                // 尽快完成
        self.canceled = true;               // 结果记为 .canceled
    }

    pub fn result(self: *const Req) Result {
        return .{
            .status = if (self.canceled) .canceled else .ok,
            .u = switch (self.op) {
                .connect => |id| .{ .int = id },
                .read => |want| .{ .int = want },
                .write => |bytes| .{ .int = bytes },
                .sleep => .none,
            },
        };
    }
};
```

请求不变量：

1. 每个经 `submit` 入队的 `Req` 只产生一个 `Result`。
2. 该 `Result` 恰好经 `callback` 交付一次，
   无论状态是 `.ok` 还是 `.canceled`。
3. `cancel()` 是尽力而为的异步取消：已有结果的请求保持现有结果；
   未完成的请求清零 `ticks_left` 并置位 `canceled`，结果记为 `.canceled`。
4. `Req.result()` 将 `op` 中保存的 API 参数原样映射为 `Result.u` 并写入状态；`Loop` 只决定交付时机。

### 4.3 `request`：库侧挂起与取消

```zig
zfn request(op: Op, loop: *Loop, ticks: u32) Result {
    var req = Req.init(op, onComplete, @ptrCast(@task()), ticks);
    loop.submit(&req);

    while (true) switch (@yield()) {
        // 任务侧的取消标志与 Req 侧的幂等判断分别吸收重复取消。
        .task_cancel => req.cancel(),
        .req_done => |result| return result,
    };
}
```

- `request` 是 leaf zfn，只有一处 `@yield()`，循环让该挂起点反复生效。
- `.task_cancel` 不创建新请求；它只对当前 `Req` 调用 `cancel()`，然后继续等待。
- `.req_done` 分支返回 `Result`；状态为 `.ok` 或 `.canceled` 时都走同一返回路径。

### 4.4 `Loop`：pass、advance 与 deliver

`Loop` 每个 pass 先由 `advance` 把此前提交且未完成的 `Req` 的 `ticks_left` 减一，
再由 `deliver` 交付已完成请求。应用只调用公开入口 `run()`。

```zig
pub fn run(self: *Loop) void {
    while (self.head != null) {
        self.pass += 1;
        self.advance();     // 到期请求的 ticks_left 减一
        self.deliver();     // 交付 ticks_left == 0 的请求并调用 callback
    }
}
```

- `ticks_left == 0` 表示请求工作完成；`deliver` 只交付在本 pass 之前提交的请求。
- `Req.cancel()` 把 `ticks_left` 清零，因此取消不需要移动队列节点；
  `deliver` 扫描时会自然取走该请求。
- `submitted_pass` 记录提交时所在 pass；本 pass 内提交的请求留到下一 pass 处理，
  包括 callback 中新提交的请求，避免遍历时扩展队列。
- 交付前先摘链并复制 `callback`、`ud` 与 `Result`：callback 中的 `@resume` 可能驱动任务进入终态，
  `on_finish` 随之释放承载该 `Req` 的帧。

### 4.5 callback 与库 API

```zig
fn onComplete(ud: *anyopaque, result: Result) void {
    const task: *@Task() = @ptrCast(@alignCast(ud));
    @resume(task, .{ .req_done = result });
}

// Socket 的构造器
pub zfn connect(loop: *Loop, addr: u32, ticks: u32) Socket {
    const result = zcall request(.{ .connect = addr + 1 }, loop, ticks);
    return .{ .loop = loop, .id = result.u.int };
}

// Socket 的公开 zfn 方法
pub zfn read(sock: Socket, want: u32, ticks: u32) u32 {
    const result = zcall request(.{ .read = want }, sock.loop, ticks);
    return result.u.int;
}
```

`onComplete` 把 `ud` 还原为 `*@Task()`，并通过 `@resume` 注入 `.req_done`。
`connect` 是 `Socket` 的构造器，`read`、`write` 是 `Socket` 的公开 zfn 方法；`sleep` 是库命名空间的公开 zfn 接口，显式接收 `loop`。
`Socket` 保存创建它的 `*Loop`，因此 `read` 与 `write` 的调用点不再重复传 loop。
这些接口把 API 参数放进 `Op` 交给 `request`，`Req.result()` 原样带回其中的载荷，接口再从 `Result.u` 取回。
业务代码只调用这些接口，不写 `@yield` 或 `@resume`。

## 5. 应用侧

### 5.1 `ZContext`：业务上下文与终态收尾

```zig
pub const ZContext = struct {
    pub const Result = u32;                    // 业务结果类型
    pub const ResumeArg = EventLoop.ResumeArg; // 采纳库的恢复值类型

    alloc: std.mem.Allocator,                  // 任务生命周期内有效的 allocator
    expected: ?u32,                            // 期望结果；null 表示该流应被取消

    pub fn init(self: *@This(), alloc: std.mem.Allocator, expected: ?u32) void {
        self.alloc = alloc;
        self.expected = expected;
    }

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        switch (task.state) {
            .done => |value| {
                // 要求 expected 非空且等于 value
            },
            .canceled => {
                // 要求 expected 为空
            },
            else => @panic("task settled outside .done/.canceled"),
        }
        task.free(self.alloc);
    }
};
```

- `ZContext` 类型在每个编译中声明一次；每次 `@spawn` 创建一份 `ZContext` 值，内联在任务头中。
- `init` 在任务分配后、第一次 drive 前调用，写入 `alloc` 与 `expected`。
- `on_finish` 在任务进入 `.done` 或 `.canceled` 后调用一次；
  它校验终态与 `expected` 一致，再调用 `task.free(self.alloc)` 释放任务。
- 上下文只保存值；任务由事件循环异步驱动，生命周期独立于 `main` 的栈帧。

### 5.2 业务流：普通同步代码

```zig
zfn session(loop: *EventLoop.Loop) u32 {
    const sock = zcall EventLoop.Socket.connect(loop, 7, 2);
    const sent = zcall sock.write(40, 1);
    const got = zcall sock.read(64, 3);
    return sent + got;
}

zfn probe(loop: *EventLoop.Loop) u32 {
    const sock = zcall EventLoop.Socket.connect(loop, 9, 1);
    const first = zcall sock.read(16, 2);
    const second = zcall sock.read(16, 1);
    return first + second + sock.id;
}

zfn victim(loop: *EventLoop.Loop) u32 {
    const sock = zcall EventLoop.Socket.connect(loop, 11, 1);
    const got = zcall sock.read(999, 100);
    return got;
}

zfn watchdog(loop: *EventLoop.Loop, target: *@Task()) u32 {
    zcall EventLoop.sleep(loop, 2);
    @cancel(target, .task_cancel);
    return 1;
}
```

业务流按普通顺序代码书写，通过 `zcall` 调用库 API；
`watchdog` 还在等待结束后调用 `@cancel`。
`session` 返回 104，`probe` 返回 42，`watchdog` 返回 1；
`victim` 由 `watchdog` 取消并以 `.canceled` 结束。
`@spawn` 第 4 参传入 `alloc` 与期望值；期望值在 `on_finish` 中校验。

### 5.3 `main`：启动任务并驱动循环

```zig
const victim_task = try @spawn(alloc, victim, .{&loop}, .{ alloc, null });
_ = try @spawn(alloc, watchdog, .{ &loop, victim_task }, .{ alloc, 1 });
_ = try @spawn(alloc, session, .{&loop}, .{ alloc, 104 });
_ = try @spawn(alloc, probe, .{&loop}, .{ alloc, 42 });

loop.run();
```

`main` 创建 `Loop` 后启动四个任务；`victim` 的句柄交给 `watchdog` 用于取消，其余句柄不保存。
`on_finish` 校验任务的终态并释放任务；`main` 只调用 `loop.run()` 直到队列为空。

## 6. 时序

### 6.1 一次普通请求

```text
业务 zfn                库 request                   Loop                     callback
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
    │ 继续执行（同一任务）   │                         │                         │
```

多个任务在同一个 `Loop` 中交错推进。执行保持单线程，业务代码按同步顺序书写。

### 6.2 取消的完整时序

```text
watchdog 任务                victim 任务 / leaf request          Loop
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
    │                                 │ 调用方取消清理执行          │
    │                                 │ task.state = .canceled      │
    │                                 │ on_finish: 校验 + free      │
```

取消涉及两层独立语义：

- **任务取消**（业务）：`@cancel` 对目标任务置位 `canceling` 并 drive 一次；
  目标任务从 `@yield` 点醒来处理取消请求（如取消此前已提交的 `Req`），
  此次 drive 可能让任务到达终态，也可能继续挂起。
  `canceling` 已置位后，任务到达终态时记为 `.canceled`；
  若 `canceling` 已置位或任务已到达终态，则 `@cancel` 调用为空操作（nop）。
- **请求取消**（库）：`Req.cancel()` 尽力让当前请求尽快产出 `Result`；
  自然完成的请求保持 `.ok` 状态，迟到的取消不改写结果。

取消到达较晚时，请求可能已经完成且 `Result.status` 为 `.ok`，但任务已经置位 `canceling`。
随后 `zcall` 的 done 路径被切断，任务终态仍是 `.canceled`。
`on_finish` 校验的是 `task.state`（`.done` 或 `.canceled`）；
`task.state` 与单个 `Req` 的 `Result` 状态分别记录。

## 7. 使用的协程原语

| 原语 | 使用位置 | 作用 |
|---|---|---|
| `zfn` | 库 `request`、`connect`、`write`、`read`、`sleep`；应用四条业务流 | 定义可挂起函数 |
| `@yield` | 库 `request` | 挂起点；恢复执行时，表达式结果是 `ResumeArg` |
| `@resume` | 库 `onComplete` | 注入 `.req_done` 并恢复任务 |
| `@cancel` | 应用 `watchdog` | 置取消标志并注入 `.task_cancel` |
| `@spawn` | 应用 `main` | 创建任务；第 4 参传给 `ZContext.init` |
| `zcall` | 应用业务流；库 API 包装 | 调用 `zfn`，业务代码保持同步写法 |
| `@task()` | 库 `request` | 取当前任务指针，作为 `ud` 注册给 `Req` |
| `@Task()` | 库 `onComplete`；应用 `on_finish` 与编译期检查 | 任务头类型 |
| `task.free` | 应用 `on_finish` | 释放整块任务分配 |
| `init`、`on_finish` | 应用 `ZContext` | 初始化业务上下文；校验终态并释放任务 |
| `ZContext.Result`、`ZContext.ResumeArg` | 应用 | 业务返回类型；采纳库的恢复值类型 |

分工要点：

- 在本范例中，`@yield` 与 `@resume` 只出现在库中，业务代码不调用二者。
- 应用代码通过 `@spawn` 启动任务，并在需要时通过 `@cancel` 取消指定任务；
  库只响应当前请求的取消信号。
- 应用代码用 `zcall` 调用库 API；
  库的 `Socket.{connect,read,write}` 与 `sleep` 也用 `zcall` 调用 `request`。
- `request` 通过 `@task()` 取得当前任务指针并作为 `ud` 注册给 `Req`；
  `onComplete` 在 callback 中把 `ud` 还原为 `*@Task()`。

## 8. 取消幂等与恰好一次交付

任务取消与请求取消各有一层幂等保护，两层独立生效：

| 层 | 机制 | 保证 |
|---|---|---|
| 任务侧 | `expandCancel` 在 `canceling` 已置位或任务已终态时跳过 | 不重复 drive，不重复注入 `.task_cancel` |
| 请求侧（`Req.cancel()`） | `ticks_left == 0` 时返回；否则清零并置 `canceled` | 自然完成保持 `.ok`；callback 交付一次 |

`@cancel` 的调用前提是：`t` 指向仍存活的任务，且不是当前正在执行的任务；
同一线程上不得并发驱动同一个任务。
自取消时目标处于 `.spawning` 或 `.resuming` 瞬时态，
drive guard 直接 trap（安全档 panic，优化档 UB）。
满足前提后，`@cancel` 仅在第一次对挂起任务调用时置位 `canceling`，并从 `@yield` 点 drive 一次。
`canceling` 已置位或任务已终态时，调用为空操作。
即使 `.task_cancel` 再次到达挂起点，`Req.cancel()` 也因 `ticks_left == 0` 直接返回。
重复调用 `Req.cancel()` 不会重置已完成结果；
任务侧的取消标志也只允许第一次 `@cancel` drive 任务。

## 9. 编译期契约检查

库文件顶层的 `comptime` 块检查 `@Task().ResumeArg` 是否等于库导出的 `ResumeArg`：

```zig
comptime {
    if (@Task().ResumeArg != ResumeArg)
        @compileError("ZContext.ResumeArg disagrees with the event-loop resume value");
}
```

应用文件顶层的 `comptime` 块检查 `@Task()` 的 `Result`、`ResumeArg`，
以及 `state` 的 `.done` 与 `.resuming` 载荷类型：

```zig
comptime {
    const Head = @Task();
    const State = @FieldType(Head, "state");
    if (Head.Result != ZContext.Result)
        @compileError("@Task().Result disagrees with ZContext.Result");
    if (Head.ResumeArg != EventLoop.ResumeArg)
        @compileError("@Task().ResumeArg disagrees with the event-loop resume value");
    if (Head.Result != @FieldType(State, "done"))
        @compileError("@Task().Result disagrees with the .done payload");
    if (Head.ResumeArg != @FieldType(State, "resuming"))
        @compileError("@Task().ResumeArg disagrees with the .resuming payload");
}
```

这两组检查把 `ZContext.Result`、`ZContext.ResumeArg` 与库的预期绑定到同一个 `@Task()` 类型。
主模块声明与库预期不一致时，编译在文件顶层失败。
`onComplete` 的 `@resume`、`request` 的 `@yield` 和 `on_finish` 读取的类型保持同源。

## 10. 模拟实现与真实事件循环

| 模拟实现中的机制 | 真实实现（libuv / io_uring） |
|---|---|
| `ticks_left` | poller、timeout 与 worker 完成 |
| `Loop.advance` | 事件等待、超时推进 |
| `Loop.deliver` | 完成队列（CQ）出队并调用 callback |
| `Req.submitted_pass` | 事件循环的 generation 与队列边界 |
| `Req.cancel()` 清零 `ticks` | 提交 async_cancel SQE；已完成的请求不受影响 |
| `onComplete` → `@resume` | CQE 到达后恢复协程 |
| 单线程 | 每线程一个 `Loop` |

库 API 与所有权关系保持一致；不同后端只替换 `Loop` 内部的等待与唤醒实现，
业务流与库接口保持不变。

## 11. 阅读顺序

1. 先读 `tests/event-loop-task-contract.zig` 的文件头与 `ZContext`：
   确认业务侧如何声明契约、如何收尾。
2. 再读四条业务流：看 `zcall` 如何调用库 API，并保持同步写法。
3. 读 `tests/lib/event_loop.zig` 的文件头与 `Req`、`Result`、`ResumeArg`：确认类型定义与归属。
4. 读 `request`：库中唯一的 `@yield()` 循环，理解取消如何作用于当前 `Req`。
5. 读 `Loop.run`、`advance`、`deliver`：确认 pass、完成判据与恰好一次交付。
6. 读 `onComplete`：看 callback 如何转换为 `.req_done` 恢复值。
7. 回到 `on_finish`：确认终态校验与释放。
