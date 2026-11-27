// A `zcall` result whose only consumer is a store into a `threadlocal var`. Expect: 42.
//
// `threadlocal` storage has one instantiation per thread, and a driver may resume a task from a
// different thread, so a thread-local address is a question about *when* it is derived, not about
// whether it is a constant. The frontend lowers a thread-local nav to `runtime_nav_ptr` instead of
// interning a constant (`Sema.analyzeNavRefInner`), so this destination is a place the delivery
// derives again at the delivery point: `compileStoreDestination` answers `.rederived` and
// `Emitter.replayDeliveryPlace` appends a fresh `runtime_nav_ptr` after the continuation label, which
// names the thread running that drive. Reusing the source's instruction would hand the callee the
// instantiation the first drive ran on.
//
// The count line is the pin, in `check-placement-reach.py` (`direct=1 stack=0`): the completed path
// stores 42 under either answer, so its value cannot distinguish them.
//
// The cancel phase is the other observable, and it is the direct answer's: the callee's own `ret` is
// the write, so a cancel that arrives while the callee is parked cannot take it back -- `g` holds 42
// and the guard only cuts the caller's tail. Same phase as `...-global-target.zig` and
// `...-param-target.zig`.
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

threadlocal var g: u32 = 0;

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_threadlocal() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), store_threadlocal, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g != 42) return error.BadStore;
    }
    // The site is parked inside `idx` when the cancel arrives, so `idx` still takes its return, and
    // that return is the delivery: the destination holds 42 and the guard only cuts the tail. The
    // runtime never reaches the guard's cancel arm with a store of its own to skip.
    g = 0;
    {
        const t = try @spawn(heap.allocator(), store_threadlocal, .{});
        defer t.free(heap.allocator());
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (g != 42) return error.CanceledStoreLost;
    }
}
