// A `zcall` result whose only consumer is a store through a pointer parameter. Expect: 42 on
// completion; the pointee keeps its pre-call value on cancel.
//
// The callee writes the caller-side result slot; the caller's source store performs the copy after
// the site's cancel guard. A cancel that arrives while the callee is parked cuts the tail before
// that copy, so `p.*` stays 0. The completed path sees the copied 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_through_param(p: *u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 0;
    {
        const t = try @spawn(alloc, store_through_param, .{&x});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (x != 42) return error.BadStore;
    }
    x = 0;
    {
        const t = try @spawn(alloc, store_through_param, .{&x});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (x != 0) return error.CanceledStoreWritten;
    }
}
