// Boundary survey bnd-comptime-block: comptime block evaluation coexisting with z_call
// (the pseudo-instruction must stay outside comptime).
// Conclusion (2026-09-05 run): PASS (no runtime residue from the comptime block; hand-computed
// value confirmed).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const k = comptime blk: {
        break :blk 7;
    };
    z_call leaf(k);
    return g + k; // 7+7=14
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 14) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
