// StringHashMap as a zfn parameter (by value) with a lookup across a suspend --
// hit 200 / miss NotFound.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{NotFound}!u32;
    pub const ResumeArg = void;
};

// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-error-set-fs-write.zig).
zfn lookup(map: std.StringHashMap(u32), key: []const u8) error{NotFound}!u32 {
    @yield();
    const v = map.get(key) orelse return error.NotFound;
    return v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var map = std.StringHashMap(u32).init(alloc);
    defer map.deinit();
    try map.put("alpha", 100);
    try map.put("beta", 200);
    // hit
    const t_a = try @spawn(alloc, lookup, .{ map, "beta" });
    defer t_a.free(alloc);
    while (t_a.state == .yielded) @resume(t_a, {});
    const va: u32 = try t_a.state.done;
    if (va != 200) return error.Want200;
    // miss
    const t_b = try @spawn(alloc, lookup, .{ map, "gamma" });
    defer t_b.free(alloc);
    while (t_b.state == .yielded) @resume(t_b, {});
    const vb = t_b.state.done catch |err| blk: {
        if (err != error.NotFound) return error.WantNotFound;
        break :blk 0;
    };
    if (vb != 0) return error.WantZero;
    std.debug.print("ok: StringHashMap param\n", .{});
}
