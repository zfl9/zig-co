// A `zcall` result stored through a field of a cell reached by a pointer local that is rewritten
// between the two stores. Both sites use the caller-side stack slot (`stack=2`).
//
// The callee writes the result slot; each source store loads it in the caller tail and dereferences
// whichever cell `cur` names at that point (`p`, then `q`). The count line pins the two placements
// while the value assertions verify each destination.
//
// Contrast `tests/zcall-store-delivery-derived-param-field.zig` and `...-derived-index.zig`, the
// other composed store destinations, and `...-derived-field.zig`.
// Expect: 2.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32, misses: u32 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn bump_rewritten(p: *Counter, q: *Counter) u32 {
    var cur = p;
    cur.hits = zcall idx(1);
    cur = q;
    cur.hits = zcall idx(2);
    return cur.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var a: Counter = .{ .hits = 0, .misses = 0 };
    var b: Counter = .{ .hits = 0, .misses = 0 };
    const t = try @spawn(alloc, bump_rewritten, .{ &a, &b });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 2) return error.BadResult;
    if (a.hits != 1) return error.BadFirst;
    if (b.hits != 2) return error.BadSecond;
}
