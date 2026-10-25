// Boundary survey bnd-defer-plain: defer with no suspend inside (pure cleanup) coexisting with z_call.
// Conclusion (2026-09-05 run): PASS -- the defer inlined-exit path coexists with flatten chunks,
// done payload == 1 and g == 10001 (the defer ran; hand-computed value confirmed by the run).
// Target (keep-body): PASS, RUN=0 (done payload == 1 and g == 10001; the defer must run).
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
    defer {
        g += 10000;
    }
    z_call leaf(1);
    return g; // 1; g==10001 after the defer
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
            if (g != 10001) return error.DeferNotRun;
        },
        else => return error.NotDone,
    }
}
