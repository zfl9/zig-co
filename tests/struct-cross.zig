// Boundary survey bnd-struct-cross: a const struct surviving across z_call, with fields read across segments.
// Conclusion (2026-09-05 run): PASS -- const aggregate field access does not create a cross-block
// value edge (straight through as of now),
// done payload == 7 (hand-computed value confirmed by the run). This behavior must hold at
// keep-body rewrite time (a regression anchor).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

const Pt = struct { x: u32, y: u32 };

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const p = Pt{ .x = 3, .y = 4 };
    z_call leaf(p.x);
    return p.x + p.y;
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
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
