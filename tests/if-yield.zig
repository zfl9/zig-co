// Boundary survey bnd-if-yield: one z_call in each if arm, used across segments.
// Expect (flatten status quo): REJECT (cond_br lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (with c=true done payload == 4103, hand-computed, pending run
// verification).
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
z_fn comp(c: bool) u32 {
    if (c) {
        z_call leaf(1);
    } else {
        z_call leaf(10);
    }
    const y = g * 2;
    z_call leaf(100);
    return y + g; // c=true: 2002+2101=4103
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{true});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 4103) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
