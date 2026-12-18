// A `zcall` result whose only consumer is a store into a `threadlocal var`. Expect: 42 on
// completion; the thread's instance keeps its pre-call value on cancel.
//
// `threadlocal` storage has one instance per thread. The callee writes the caller-side result
// slot, and the caller tail loads it and executes the source store; on this single-thread drive
// the saved destination names that thread's `g` (see `...-threadlocal-cross-thread.zig` for the
// frozen-value behavior when a second thread drives the tail). The source store is caller tail code
// behind the cancel guard, so a cancelled site never writes the destination at all.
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
    g = 0;
    {
        const t = try @spawn(heap.allocator(), store_threadlocal, .{});
        defer t.free(heap.allocator());
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (g != 0) return error.CanceledStoreWritten;
    }
}
