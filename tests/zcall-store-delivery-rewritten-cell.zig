// A `zcall` result whose destination bottoms out in a cell with two writes: the negative control for
// the single-written-cell rule. Both stores keep the caller-side slot (`direct=0 stack=2`).
//
// `cur` is a local pointer that names `p` at the first store and `q` at the second, so the
// temporary's cell is written twice -- once by the initializer, once by the reassignment. Replaying
// either read would depend on which write ran last, which is the aliasing question the rule refuses
// to answer; `compileDeliveryPlace` therefore declines the load and both sites pay the entry-zone
// slot. The frame placement of the cell itself is unrelated: it is promoted for its own reads, and
// the admission still asks `admittedCellOf` rather than the placement.
//
// Contrast `tests/zcall-store-delivery-derived-param-field.zig` and `...-derived-index.zig`, the same
// load-bottomed destinations whose cells have exactly one write. Without this case a rule that
// admitted every cell would stay green, because all three store the right value either way.
// Expect: 2.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct { hits: u32, misses: u32 };

zfn idx(v: u32) u32 {
    _ = @yield();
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
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const alloc = gpa.allocator();
    var a: Counter = .{ .hits = 0, .misses = 0 };
    var b: Counter = .{ .hits = 0, .misses = 0 };
    const t = try @spawn(alloc, bump_rewritten, .{ &a, &b });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 2) return error.BadResult;
    if (a.hits != 1) return error.BadFirst;
    if (b.hits != 2) return error.BadSecond;
}
