// A `zcall` result whose destination is a field of a cell reached through a pointer local that is
// rewritten between the two stores. Both stores keep the caller-side slot (`direct=0 stack=2`).
//
// The destination is a `struct_field_ptr` whose base is a load of `cur`'s cell. A loaded value is
// not a place the delivery can derive again after the continuation label, so
// `compileDeliveryPlace` refuses it and both sites pay the entry-zone slot. `cur` also names a
// different object at each store (`p`, then `q`), so the loaded value differs between the sites:
// the value assertions cover each destination while the count line covers the placement.
//
// Contrast `tests/zcall-store-delivery-derived-param-field.zig` and `...-derived-index.zig`, the
// other load-bottomed destinations, and `...-derived-field.zig`, a projection whose base is straight
// frame storage (`direct=1`). Without this case a rule that replayed a load would stay green, because
// every one of these stores the right value on the slot path too.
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
