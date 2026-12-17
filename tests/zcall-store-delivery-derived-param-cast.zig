// A `zcall` result stored through a casted pointer parameter. Expect: 7 on completion; the
// destination keeps its pre-call value on cancel.
//
// The destination pointer is an ordinary source operand of the caller's store. The callee writes
// the caller-side result slot, and the store runs in the caller tail behind the site's cancel
// guard: completion copies the loaded result through the cast, while cancellation cuts before the
// copy.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_cast(p: *Counter) u32 {
    const q: *u32 = @ptrCast(p);
    q.* = zcall idx(7);
    return p.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var c: Counter = .{ .hits = 0 };
    {
        const t = try @spawn(alloc, store_cast, .{&c});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 7) return error.BadResult;
        if (c.hits != 7) return error.BadStore;
    }
    c.hits = 0;
    {
        const t = try @spawn(alloc, store_cast, .{&c});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (c.hits != 0) return error.CanceledStoreWritten;
    }
}
