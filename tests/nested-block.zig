// Boundary survey bnd-nested-block: z_call inside a label block plus a break with a value, used
// across segments.
// Expect (flatten status quo): REJECT (block lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (r==2, g==11 -> done payload == 13, hand-computed, pending run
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
}
z_fn comp() u32 {
    const r = blk: {
        z_call leaf(1);
        break :blk g * 2;
    };
    z_call leaf(10);
    return r + g; // r=2, g=11 -> 13
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 2) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 13) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
