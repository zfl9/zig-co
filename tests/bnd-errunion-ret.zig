// Boundary survey bnd-errunion-ret: a z_fn returning an error union (try plus an error return path).
// Conclusion (2026-09-05): Sema passes it in one go (error-union z_fn plus ResultType checking
// reject nothing);
// the reject point is only in the pass (z_call whole-function TODO). PASS after keep-body (the
// error return goes through the ret rewrite done path).
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = anyerror!u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(v: u32) anyerror!u32 {
    z_call leaf(v);
    if (v == 0) return error.Zero;
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{5});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            const x = v catch 999;
            if (x != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
