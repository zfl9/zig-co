// [R3 graduated] StringHashMap as a z_fn parameter (by value) with a lookup across a suspend --
// hit 200 / miss NotFound.

const std = @import("std");

z_fn lookup(map: std.StringHashMap(u32), key: []const u8) !u32 {
    @yield();
    const v = map.get(key) orelse return error.NotFound;
    return v;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var map = std.StringHashMap(u32).init(gpa);
    defer map.deinit();
    try map.put("alpha", 100);
    try map.put("beta", 200);
    // hit
    const ra = try @spawn(gpa, lookup, .{ map, "beta" });
    while (@resume(ra) != 1) {}
    const va: u32 = try ra.result;
    if (va != 200) std.debug.panic("want 200, got {d}", .{va});
    // miss
    const rb = try @spawn(gpa, lookup, .{ map, "gamma" });
    while (@resume(rb) != 1) {}
    const vb = rb.result catch |err| blk: {
        if (err != error.NotFound) std.debug.panic("want NotFound, got {s}", .{@errorName(err)});
        break :blk 0;
    };
    if (vb != 0) std.debug.panic("want 0, got {d}", .{vb});
    std.debug.print("ok: StringHashMap param\n", .{});
}
