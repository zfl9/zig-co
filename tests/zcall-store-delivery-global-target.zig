// A `zcall` result whose only consumer is a store into a global. Expect: 42 on completion; the
// source-visible destination is left unchanged on cancel.
//
// Call results are never delivered directly into a source-visible destination: the callee writes
// its caller-side stack slot and the source store copies the loaded value into the global after
// the site's cancel guard. The completed path still produces 42; the cancel path cuts before the
// copy, so `g` keeps its pre-call value. The same rule is pinned for parameter and threadlocal
// destinations in `...-param-target.zig` and `...-threadlocal-target.zig`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_global() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), store_global, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g != 42) return error.BadStore;
    }
    // The site is parked inside `idx` when the cancel arrives. `idx` still returns to the caller
    // slot, but the caller's guard cuts before the source store copy, so `g` stays 0.
    g = 0;
    {
        const t = try @spawn(heap.allocator(), store_global, .{});
        defer t.free(heap.allocator());
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (g != 0) return error.CanceledStoreWritten;
    }
}
