// A `zcall` result stored into a promoted local after suspension. Expect: 42.
//
// The callee writes the caller-side result slot (`stack=1`), and the caller tail loads it and
// stores to the promoted local `a`. `var a: u32` lives in a frame `locals` slot; the source store
// remains ordinary caller-tail code behind the site's guard, so cancel cuts before it.
//
// The lowering log for this shape is `call-result-placement: func=... total=1 direct=0 stack=1 frame=0`.
// The same caller-side slot rule covers global (`...-global-target.zig`), parameter
// (`...-param-target.zig`) and thread-local (`...-threadlocal-target.zig`) destinations.
// Expect: 42.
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

zfn store_local() u32 {
    var a: u32 = 0;
    a = zcall idx(42);
    return a;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_local, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}
