// zres unified (the pseudo-instruction goes through locals spill): a non-void z_call(0) result used
// across 2 segments.
// inner returns u32=7; after the mid-segment z_call leafB the tail uses r+1000+g.
// Numeric: inner R=7; leafB tail g=1111; 7+1000+1111=2118.
// Expect: link succeeds, RUN=0 (done payload == 2118).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn inner() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return 7;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn comp() u32 {
    const r = z_call inner(); // seg0 pseudo-instruction, r=7; crosses one z_call into the tail segment
    z_call leafB(100); // g: 111 -> 1111
    return r + 1000 + g; // 7+1000+1111=2118
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 111) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 2118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
