// Boundary survey bnd-errdefer-plain: an errdefer present but never fired, coexisting with z_call.
// Conclusion (2026-09-05 run): PASS (with no error path the errdefer leaves zero residue; g==1
// proves it did not run spuriously).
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
    errdefer g += 5000;
    z_call leaf(1);
    return g;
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
            if (v != 1) return error.BadRes;
            if (g != 1) return error.ErrdeferRan;
        },
        else => return error.NotDone,
    }
}
