// Boundary survey bnd-switch-yield: one z_call per switch arm, used across segments.
// Expect (flatten status quo): REJECT (switch_br lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (with k=1 done payload == 1010, hand-computed, pending run verification).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
    g += 1000;
}
z_fn comp(k: u32) u32 {
    switch (k) {
        0 => z_call leaf(1),
        1 => z_call leaf(10),
        else => z_call leaf(100),
    }
    return g; // k=1: g=10->1010
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1010) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
