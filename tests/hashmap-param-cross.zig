// StringHashMap as a zfn parameter (by value) with a lookup across a suspend --
// hit 200 / miss NotFound.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{NotFound}!u32;
    pub const ResumeArg = struct {};
};

// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn lookup(map: std.StringHashMap(u32), key: []const u8) error{NotFound}!u32 {
    _ = @yield();
    const v = map.get(key) orelse return error.NotFound;
    return v;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var map = std.StringHashMap(u32).init(gpa);
    defer map.deinit();
    try map.put("alpha", 100);
    try map.put("beta", 200);
    // hit
    const ra = try @spawn(gpa, lookup, .{ map, "beta" });
    defer ra.free(gpa);
    while (ra.state == .yielded) @resume(ra, .{});
    const va: u32 = try ra.state.done;
    if (va != 200) return error.Want200;
    // miss
    const rb = try @spawn(gpa, lookup, .{ map, "gamma" });
    defer rb.free(gpa);
    while (rb.state == .yielded) @resume(rb, .{});
    const vb = rb.state.done catch |err| blk: {
        if (err != error.NotFound) return error.WantNotFound;
        break :blk 0;
    };
    if (vb != 0) return error.WantZero;
    std.debug.print("ok: StringHashMap param\n", .{});
}
