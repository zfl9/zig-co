// Two perspectives meet in this case: the application that owns a task's business, and the
// event-loop library that owns everything around suspension.
//
// Business (this file): a task is one business flow. The program chooses `ZContext.Result`,
// spawns the flows, owns cancellation, and decides what result each flow must produce. It never
// sees a callback or a resume value.
//
// `ZContext` is the carrier of that business context. The compilation declares the type once
// (`Result`, `ResumeArg`, hooks); every `@spawn` constructs a fresh value of it in that task's
// head. `init` builds one context, `on_finish` finishes it on the terminal route. The flows run
// logically concurrently: the loop interleaves their requests, while each flow is written as
// ordinary synchronous calls.
//
// Library (lib/event_loop.zig): `connect`/`write`/`read`/`sleep` deliver a request's completion
// through a callback. The callback parameter is the request's one `Result`; the resume value is
// the library's `ResumeArg`, a tagged union of `.req_done` (that Result) and `.task_cancel` (the
// business's `@cancel`). `@yield()` returns the union, which the program adopts as
// `ZContext.ResumeArg`.
//
// Cancellation is a business decision (`@cancel(task, .task_cancel)`) whose entire async
// reaction happens in the library: the leaf asks the loop to cancel its outstanding request,
// keeps yielding until that request's one Result arrives (ok or canceled), and only then
// returns to the zcall site. The compiler then cuts the caller's done path, the flow's cleanup
// runs, the task settles `.canceled`, and `on_finish` observes the state. The canceled flow
// never sees any of it; the decision is taken elsewhere in the program (here, by the watchdog
// flow), and the mechanism is entirely the library's.
//
// Ownership follows the same split. The task is driven by the loop, not by the spawning scope,
// so it must not carry pointers into main's stack: `init` receives the allocator and the
// expected result by value, and `on_finish` validates the committed state and releases the
// task. That is why main only spawns the flows and calls `loop.run()`.
//
// The two payload declarations the compiler derived from `ZContext` are published on the head:
// `@Task().Result` is `ZContext.Result` (or void) and `@Task().ResumeArg` is
// `ZContext.ResumeArg` (or void). They are the field types of `state`, not a parallel copy; the
// file-root `comptime` block below pins both, and each against its `state` payload.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const EventLoop = @import("lib/event_loop.zig");

pub const ZContext = struct {
    /// The business result: only the program chooses it.
    pub const Result = u32;
    /// The library's resume value, adopted as the task's resume argument.
    pub const ResumeArg = EventLoop.ResumeArg;

    /// Values, not pointers into the spawning scope: the loop completes the task after that
    /// scope is gone, so `init` copies both into the head's ctx. `alloc` is what the terminal
    /// hook releases with; `expected` is the result this flow must produce.
    alloc: std.mem.Allocator,
    /// null: this flow is expected to end in `.canceled`, not to produce a result.
    expected: ?u32,

    pub fn init(self: *@This(), alloc: std.mem.Allocator, expected: ?u32) void {
        self.alloc = alloc;
        self.expected = expected;
    }

    /// The terminal route, and the only place that validates and releases the task.
    ///
    /// A flow spawned with an `expected` value must commit `.done` with that result; a flow
    /// spawned with null must have been canceled by its canceler and commit `.canceled`. The
    /// business owns both decisions, so either mismatch is a bug in the program, hence `@panic`
    /// rather than a returned error: there is no caller left to report it to.
    pub fn on_finish(self: *@This(), task: *@Task()) void {
        switch (task.state) {
            .done => |value| {
                const expected = self.expected orelse @panic("task completed but was expected to cancel");
                if (value != expected) @panic("business result disagrees with the expected value");
            },
            .canceled => {
                if (self.expected != null) @panic("task canceled but was expected to complete");
            },
            else => @panic("task settled outside .done/.canceled"),
        }
        task.free(self.alloc);
    }
};

comptime {
    // The two declarations the library and the program share. Check the head against both, and
    // against the state payloads the compiler built from them.
    const Head = @Task();
    const State = @FieldType(Head, "state");
    if (Head.Result != ZContext.Result) @compileError("@Task().Result disagrees with ZContext.Result");
    if (Head.ResumeArg != EventLoop.ResumeArg) @compileError("@Task().ResumeArg disagrees with the event-loop resume value");
    if (Head.Result != @FieldType(State, "done")) @compileError("@Task().Result disagrees with the .done payload");
    if (Head.ResumeArg != @FieldType(State, "resuming")) @compileError("@Task().ResumeArg disagrees with the .resuming payload");
}

/// Business flow A: connect, write, read, then report the bytes that moved. Each zcall is one
/// library request; the flow suspends inside it and continues after the loop callback resumes
/// it with that request's completion.
zfn session(loop: *EventLoop.Loop) u32 {
    const conn = zcall EventLoop.connect(loop, 7, 2);
    const sent = zcall EventLoop.write(loop, conn, 40, 1);
    const got = zcall EventLoop.read(loop, conn, 64, 3);
    return sent + got;
}

/// Business flow B: its own connection and two reads, with a different final computation. It
/// shares the loop with flow A but keeps its own request chain, task pointer and expected value.
zfn probe(loop: *EventLoop.Loop) u32 {
    const conn = zcall EventLoop.connect(loop, 9, 1);
    const first = zcall EventLoop.read(loop, conn, 16, 2);
    const second = zcall EventLoop.read(loop, conn, 16, 1);
    return first + second + conn.id;
}

/// The flow that must be canceled while its read is outstanding. It connects, then waits for a
/// response the driver never delivers; the cancellation arrives from its watchdog.
zfn victim(loop: *EventLoop.Loop) u32 {
    const conn = zcall EventLoop.connect(loop, 11, 1);
    const got = zcall EventLoop.read(loop, conn, 999, 100);
    return got;
}

/// Business-side cancellation: wait for the deadline, then cancel the victim. The victim's leaf
/// absorbs the cancellation; this flow only sees its own sleep return and then its own result.
zfn watchdog(loop: *EventLoop.Loop, target: *@Task()) u32 {
    zcall EventLoop.sleep(loop, 2);
    @cancel(target, .task_cancel);
    return 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    var loop = EventLoop.Loop.init();

    // The victim handle is only handed to its canceler; ownership stays with `on_finish`. No
    // caller keeps a handle of the other flows either: the loop owns the in-flight tasks and
    // each terminal hook validates the state and releases its own allocation.
    const victim_task = try @spawn(alloc, victim, .{&loop}, .{ alloc, null });
    _ = try @spawn(alloc, watchdog, .{ &loop, victim_task }, .{ alloc, 1 });
    _ = try @spawn(alloc, session, .{&loop}, .{ alloc, 104 });
    _ = try @spawn(alloc, probe, .{&loop}, .{ alloc, 42 });

    loop.run();
}
