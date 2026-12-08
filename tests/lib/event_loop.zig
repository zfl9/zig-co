//! The library half of the z coroutine contract, imported by event-loop-task-contract.zig.
//!
//! Three concepts:
//!
//! * `Loop` owns the pending queue and drives it: one pass is one simulated tick. The application
//!   only calls `run()`; there is no public tick.
//! * `Req` is one asynchronous request: the operation, the key it arrives with, the payload it
//!   produces, its tick budget, and the callback plus user data registered at submit time. A zfn
//!   keeps its `Req` in its frame across the suspension, so the pointer handed to the loop stays
//!   valid until the request completes.
//! * `Result` is the resume value the task sees: a tagged union of `.done` (a request callback
//!   delivered a completion) and `.canceled` (the business canceled the task). The same type is
//!   the callback parameter, the `@resume`/`@cancel` argument, and the `@yield()` return value;
//!   the root adopts it as `ZContext.ResumeArg`. The library owns that chain, and it owns nothing
//!   else about the task: the result the coroutine finally returns belongs to the application.
//!
//! `connect`, `write`, `read` and `sleep` are the API surface a business flow sees. They wrap
//! `request`, the one yielding zfn: submit with `@task()` as the user data, suspend, then either
//! return the request's completion or handle the business's cancellation. `onComplete` recovers
//! the task from that user data and injects a `.done` result, so business code never calls
//! `@resume`.
//!
//! Cancellation stays inside the library. The business calls `@cancel(task, cancel_arg)`; the
//! leaf wakes with `.canceled`, marks its outstanding `Req` withdrawn, submits an asynchronous
//! cancel request and yields again until that request completes. Only then does the leaf return
//! to its zcall site, whose done path the compiler cuts; the caller's forced cleanup runs and the
//! task settles `.canceled`.
//!
//! The contract runs through the resume value: the callback parameter, the `@resume`/`@cancel`
//! argument, and the `@yield()` return value. The file-root `comptime` block below reads the
//! compiled head and fails the compilation when a root context disagrees.

/// What a pending request is doing; echoed in the completion so an API rejects a foreign result.
pub const Op = enum {
    cancel,
    connect,
    read,
    sleep,
    write,
};

/// The payload a completed request hands to its callback.
pub const Completion = struct {
    op: Op,
    key: u32,
    bytes: u32,
};

/// The resume value. `.done` comes from a request's completion callback; `.canceled` is the
/// business's cancellation notice, which the leaf answers by canceling its request.
pub const Result = union(enum) {
    done: Completion,
    canceled,
};

/// The value the business passes to `@cancel`, so the leaf can tell cancellation from a request
/// completion without inspecting task state.
pub const cancel_arg: Result = .canceled;

/// A connection handle: business code passes it to `read` and `write` without knowing the loop's
/// request machinery.
pub const Connection = struct {
    id: u32,
};

/// Notified once the request completes. `ud` is whatever the submitter registered, here the
/// awaiting task pointer.
pub const Callback = *const fn (ud: *anyopaque, result: Result) void;

/// One asynchronous request. The request object must stay alive until it completes, so a zfn
/// keeps it in its frame across the suspension.
pub const Req = struct {
    op: Op,
    /// Request identity, echoed in the completion.
    key: u32,
    /// The payload this request produces on completion.
    bytes: u32,
    /// Ticks the loop still has to advance before the request completes.
    ticks_left: u32,
    callback: Callback,
    ud: *anyopaque,
    next: ?*Req = null,
    /// Set when the task's cancellation withdrew the request: the loop skips it for the rest of
    /// the current pass and unlinks it at the start of the next one.
    canceled: bool = false,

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

    /// Take the request out of the completion path from inside a callback. The loop may be
    /// walking the list right now, so this only marks the request; unlinking is deferred.
    pub fn withdraw(self: *Req) void {
        self.canceled = true;
    }
};

comptime {
    // The resume value is the one type the callback, `@resume`/`@cancel` and `@yield()` share;
    // a root context with a different declaration must fail here rather than at every call site.
    if (@Task().ResumeArg != Result) @compileError("ZContext.ResumeArg disagrees with the event-loop result");
}

/// The event loop body: a FIFO of pending requests. One per thread; the test is single-threaded,
/// so no wakeup handle or lock is needed.
pub const Loop = struct {
    head: ?*Req = null,
    tail: ?*Req = null,

    pub fn init() Loop {
        return .{};
    }

    /// Enqueue a request that already carries its callback and user data.
    pub fn submit(self: *Loop, req: *Req) void {
        req.next = null;
        if (self.tail) |tail| tail.next = req else self.head = req;
        self.tail = req;
    }

    /// Drive every pending request to completion. One pass is one simulated tick: every request
    /// pending at the start of the pass loses a tick, and those reaching zero complete and notify
    /// their callback. Requests submitted by a resumed task join the queue and are picked up by a
    /// later pass, so the callbacks and the application's `run()` are the whole public surface.
    ///
    /// A cancellation may arrive from a callback in the middle of a pass, so a withdrawn request
    /// is skipped here (never completed) and unlinked at the start of the next pass. Everything a
    /// completion needs is copied out before its callback runs: the callback resumes a task, and
    /// the application's terminal hook may free the allocation that holds this `Req`.
    pub fn run(self: *Loop) void {
        while (true) {
            self.dropCanceled();
            const stop = self.tail orelse return;
            var prev: ?*Req = null;
            var it = self.head;
            while (it) |req| {
                const next = req.next;
                const is_stop = req == stop;
                if (!req.canceled) {
                    if (req.ticks_left > 0) req.ticks_left -= 1;
                    if (req.ticks_left == 0) {
                        if (prev) |p| p.next = next else self.head = next;
                        if (self.tail == req) self.tail = prev;
                        const callback = req.callback;
                        const ud = req.ud;
                        const result = Result{ .done = .{ .op = req.op, .key = req.key, .bytes = req.bytes } };
                        req.next = null;
                        callback(ud, result);
                    } else {
                        prev = req;
                    }
                }
                if (is_stop) break;
                it = next;
            }
        }
    }

    /// Unlink every withdrawn request before a pass starts walking the list.
    fn dropCanceled(self: *Loop) void {
        var prev: ?*Req = null;
        var it = self.head;
        while (it) |req| {
            const next = req.next;
            if (req.canceled) {
                if (prev) |p| p.next = next else self.head = next;
                if (self.tail == req) self.tail = prev;
                req.next = null;
            } else {
                prev = req;
            }
            it = next;
        }
    }
};

/// The callback the loop invokes on completion: recover the awaiting task from `ud` and inject
/// the completion as the resume value. This is the library's half of the contract; the business
/// side never resumes.
fn onComplete(ud: *anyopaque, result: Result) void {
    const task: *@Task() = @ptrCast(@alignCast(ud));
    @resume(task, result);
}

/// Ticks the mock takes to deliver a request cancellation, standing in for a real loop's
/// async-cancel completion (submit the cancel SQE, wake the leaf on its CQE).
const cancel_ticks: u32 = 1;

/// Submit a request of `op`, suspend until it completes or the task is canceled, then return the
/// resume value to the zcall site. The caller writes ordinary code; the suspension is invisible
/// to it, and cancellation is invisible too: the leaf absorbs it and the compiler cuts the
/// caller's done path.
zfn request(op: Op, loop: *Loop, key: u32, produced: u32, ticks: u32) Result {
    var req = Req.init(op, key, produced, ticks, onComplete, @ptrCast(@task()));
    loop.submit(&req);
    const event = @yield();
    comptime {
        if (@TypeOf(event) != Result) @compileError("@yield() did not return the event-loop result type");
    }
    switch (event) {
        .canceled => {
            // The business canceled the task while this request was outstanding. Withdraw the
            // request and wait for its asynchronous cancellation; the second yield parks the leaf
            // until the request is really gone, and only then does the zcall return.
            req.withdraw();
            var cancel_req = Req.init(.cancel, key, 0, cancel_ticks, onComplete, @ptrCast(@task()));
            loop.submit(&cancel_req);
            _ = @yield();
            return .canceled;
        },
        .done => |completion| {
            // handle(result): a completion for another request must not reach this caller.
            if (completion.op != op or completion.key != key) @panic("event loop completed a foreign request");
            return event;
        },
    }
}

/// Open a connection. The mock completes after `ticks` with `addr + 1` as the connection id.
pub zfn connect(loop: *Loop, addr: u32, ticks: u32) Connection {
    const event = zcall request(.connect, loop, addr, addr + 1, ticks);
    return .{ .id = event.done.bytes };
}

/// Write `bytes` to the connection. The mock completes after `ticks` with the same count.
pub zfn write(loop: *Loop, conn: Connection, bytes: u32, ticks: u32) u32 {
    const event = zcall request(.write, loop, conn.id, bytes, ticks);
    return event.done.bytes;
}

/// Read up to `want` bytes. The mock completes after `ticks` with exactly that count.
pub zfn read(loop: *Loop, conn: Connection, want: u32, ticks: u32) u32 {
    const event = zcall request(.read, loop, conn.id, want, ticks);
    return event.done.bytes;
}

/// Wait `ticks` of loop time. The mock completes with no payload; business code uses it for
/// deadlines and timeouts.
pub zfn sleep(loop: *Loop, ticks: u32) void {
    _ = zcall request(.sleep, loop, ticks, 0, ticks);
}
