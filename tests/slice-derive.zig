// Boundary survey bnd-slice-derive: a slice derived from a local array, read and written through a
// pointer across the suspend.
// Expect (flatten status quo): REJECT (alloc/pointer/aggregate across blocks, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (done payload == 14: buf={2,12}, hand-computed, pending run
// verification; buf goes by promotion).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(s: []u32) void {
    s[0] += 1;
    _ = @yield();
    s[1] += 10;
}
z_fn comp() u32 {
    var buf = [_]u32{ 1, 2 };
    const s = buf[0..];
    z_call leaf(s);
    return buf[0] + buf[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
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
