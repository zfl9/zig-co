//! The library half of the z coroutine contract, imported by event-loop-task-contract.zig.
//!
//! Three concepts:
//!
//! * `Loop` owns the pending queue and drives it: one pass advances the work by one tick, then
//!   delivers every request whose work is done. The application only calls `run()`; there is no
//!   public tick.
//! * `Req` is one asynchronous request. It is submitted with its callback and user data, and it
//!   produces exactly one `Result`, delivered exactly once through that callback, whatever the
//!   outcome. Work is done when `ticks_left` reaches zero; `Req.cancel()` is the best-effort,
//!   asynchronous cancellation: it sets `ticks_left` to zero so the loop picks the request up
//!   immediately, and marks its result `.canceled`. A request whose work was already done keeps
//!   its `.ok` result.
//! * `ResumeArg` is the resume value the task sees. `@yield()` returns it and it has two
//!   sources: `.req_done` wraps the callback's `Result`, while `.task_cancel` is the business's
//!   `@cancel` notice. The main module adopts this type as `ZContext.ResumeArg`; the library owns the
//!   chain from callback to resume, and nothing else about the task.
//!
//! `connect`, `write`, `read` and `sleep` are the API surface a business flow sees. They wrap
//! `request`, the one yielding zfn: submit with `@task()` as the user data, then keep yielding
//! until the request's Result arrives. A cancellation does not fabricate a result; it only asks
//! the loop to finish the request, and the callback still delivers the request's one Result.
//! `onComplete` recovers the task from the user data and resumes it with `.req_done`, so
//! business code never calls `@resume`.
//!
//! The contract runs through the resume value: the callback parameter is `Result`, the
//! `@resume`/`@cancel` argument is `ResumeArg`, and `@yield()` returns `ResumeArg`. The file-root
//! `comptime` block below reads the compiled head and fails the compilation when a main-module context
//! disagrees.

/// What a pending request is doing; echoed in the result so an API rejects a foreign completion.
pub const Op = enum {
    connect,
    read,
    sleep,
    write,
};

/// The one execution result of a submitted `Req`, delivered through its callback exactly once.
pub const Result = struct {
    /// The execution outcome of one request. Failure is delivered as a result too, so callers
    /// never need an error channel beside the callback.
    pub const Status = enum {
        ok,
        canceled,
        failed,
    };

    status: Status,
    op: Op,
    key: u32,
    bytes: u32,
};

/// The resume value the task sees. `.req_done` comes from the request's completion callback;
/// `.task_cancel` is the business's `@cancel` notice, which the leaf answers by calling
/// `Req.cancel()` and waiting for the request's real Result.
pub const ResumeArg = union(enum) {
    task_cancel,
    req_done: Result,
};

/// A connection handle: business code passes it to `read` and `write` without knowing the loop's
/// request machinery.
pub const Connection = struct {
    id: u32,
};

/// Notified once the request's Result is final. `ud` is whatever the submitter registered, here
/// the awaiting task pointer.
pub const Callback = *const fn (ud: *anyopaque, result: Result) void;

/// One asynchronous request. The request object must stay alive until it completes, so a zfn
/// keeps it in its frame across the suspension.
pub const Req = struct {
    op: Op,
    /// Request identity, echoed in the result.
    key: u32,
    /// The payload this request produces on completion.
    bytes: u32,
    /// Ticks the loop still has to advance before the work is done. Zero means done.
    ticks_left: u32,
    callback: Callback,
    ud: *anyopaque,
    next: ?*Req = null,
    /// The cancellation won the race: the loop must report `.canceled` instead of `.ok`. A
    /// request that was already done when `cancel()` arrived keeps this false.
    canceled: bool = false,
    /// The pass this request was submitted in. Requests submitted during a pass wait for the
    /// next one, so a callback can append to the queue without the loop walking new entries.
    submitted_pass: u64 = 0,

    pub fn init(op: Op, key: u32, bytes: u32, ticks: u32, callback: Callback, ud: *anyopaque) Req {
        return .{
            .op = op,
            .key = key,
            .bytes = bytes,
            .ticks_left = ticks,
            .callback = callback,
            .ud = ud,
        };
    }

    /// Ask the loop to cancel the request. Best effort and asynchronous: an already-done request
    /// keeps its `.ok` result, an unfinished one is fast-forwarded to done and reported
    /// `.canceled`, and either way the callback fires exactly once with that Result.
    pub fn cancel(self: *Req) void {
        if (self.ticks_left == 0) return;
        self.ticks_left = 0;
        self.canceled = true;
    }

    /// The one Result this request reports. The cancellation decision is folded in here, so the
    /// loop only has to decide *when* to deliver, not *what* to deliver.
    pub fn result(self: *const Req) Result {
        return .{
            .status = if (self.canceled) .canceled else .ok,
            .op = self.op,
            .key = self.key,
            .bytes = self.bytes,
        };
    }
};

comptime {
    // The resume value is the one type the callback, `@resume`/`@cancel` and `@yield()` share;
    // a main-module context with a different declaration must fail here rather than at every call site.
    if (@Task().ResumeArg != ResumeArg) @compileError("ZContext.ResumeArg disagrees with the event-loop resume value");
}

/// The event loop body: a FIFO of pending requests. One per thread; the test is single-threaded,
/// so no wakeup handle or lock is needed.
pub const Loop = struct {
    head: ?*Req = null,
    tail: ?*Req = null,
    pass: u64 = 0,

    pub fn init() Loop {
        return .{};
    }

    /// Enqueue a request that already carries its callback and user data.
    pub fn submit(self: *Loop, req: *Req) void {
        req.next = null;
        req.submitted_pass = self.pass;
        if (self.tail) |tail| tail.next = req else self.head = req;
        self.tail = req;
    }

    /// Drive every pending request to completion. One pass advances the work by one tick, then
    /// delivers every request whose work is done. Cancellation needs no special ordering: it
    /// sets `ticks_left` to zero, so the normal delivery picks the request up as soon as the
    /// current pass reaches it.
    pub fn run(self: *Loop) void {
        while (self.head != null) {
            self.pass += 1;
            self.advance();
            self.deliver();
        }
    }

    /// Advance work by one tick for requests submitted before this pass. A request already at
    /// zero stays done; a cancel-requested one was fast-forwarded by `Req.cancel()`.
    fn advance(self: *Loop) void {
        var it = self.head;
        while (it) |req| {
            const next = req.next;
            if (req.submitted_pass < self.pass and req.ticks_left > 0) req.ticks_left -= 1;
            it = next;
        }
    }

    /// Deliver every request whose work is done. The request is unlinked before its callback
    /// runs, and everything the completion needs is copied out first: the callback resumes a
    /// task, and the application's terminal hook may free the allocation that holds this `Req`.
    fn deliver(self: *Loop) void {
        var prev: ?*Req = null;
        var it = self.head;
        while (it) |req| {
            const next = req.next;
            if (req.submitted_pass < self.pass and req.ticks_left == 0) {
                if (prev) |p| p.next = next else self.head = next;
                if (self.tail == req) self.tail = prev;
                const callback = req.callback;
                const ud = req.ud;
                const result = req.result();
                req.next = null;
                callback(ud, result);
            } else {
                prev = req;
            }
            it = next;
        }
    }
};

/// The callback the loop invokes on completion: recover the awaiting task from `ud` and resume
/// it with the request's Result. This is the library's half of the contract; the business side
/// never resumes.
fn onComplete(ud: *anyopaque, result: Result) void {
    const task: *@Task() = @ptrCast(@alignCast(ud));
    @resume(task, .{ .req_done = result });
}

/// Submit one request and keep yielding until its Result arrives. `.task_cancel` asks the loop to
/// finish the request as soon as possible; the loop still delivers the request's one Result, so
/// the leaf never fabricates one. `.req_done` is that Result, with any status.
///
/// A repeated cancellation is harmless under two independent guards, each protecting its own
/// layer: the lowering drives a canceling task at most once (`expandCancel` returns
/// immediately when the canceling flag is already set), and `Req.cancel()` is itself idempotent
/// (an already-done request keeps its result). The task state machine and the request's one
/// Result are therefore safe even if either guard is exercised twice.
zfn request(op: Op, loop: *Loop, key: u32, produced: u32, ticks: u32) Result {
    var req = Req.init(op, key, produced, ticks, onComplete, @ptrCast(@task()));
    loop.submit(&req);
    while (true) switch (@yield()) {
        // Task-side latch and request-side idempotence both make a repeated cancel a no-op.
        .task_cancel => req.cancel(),
        .req_done => |result| return result,
    };
}

/// Open a connection. The mock completes after `ticks` with `addr + 1` as the connection id.
pub zfn connect(loop: *Loop, addr: u32, ticks: u32) Connection {
    const result = zcall request(.connect, loop, addr, addr + 1, ticks);
    return .{ .id = result.bytes };
}

/// Write `bytes` to the connection. The mock completes after `ticks` with the same count.
pub zfn write(loop: *Loop, conn: Connection, bytes: u32, ticks: u32) u32 {
    const result = zcall request(.write, loop, conn.id, bytes, ticks);
    return result.bytes;
}

/// Read up to `want` bytes. The mock completes after `ticks` with exactly that count.
pub zfn read(loop: *Loop, conn: Connection, want: u32, ticks: u32) u32 {
    const result = zcall request(.read, loop, conn.id, want, ticks);
    return result.bytes;
}

/// Wait `ticks` of loop time. The mock completes with no payload; business code uses it for
/// deadlines and timeouts.
pub zfn sleep(loop: *Loop, ticks: u32) void {
    _ = zcall request(.sleep, loop, ticks, 0, ticks);
}
