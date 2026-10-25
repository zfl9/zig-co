// Boundary survey bnd-zcall-in-cond: a z_call result used directly as the if condition (a consumer
// in condition position).
// Expect (flatten status quo): REJECT (cond_br plus a consumer across blocks, whole-function TODO;
// if Sema rejects first,
// it is recorded as a boundary datum just the same -- note which layer the reject comes from).
// Target (keep-body): PASS, RUN=0 (leafB(1) returns false, takes else -> g==101, hand-computed,
// pending run verification).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leafB(v: u32) bool {
    g += v;
    _ = @yield();
    return (g & 1) == 0;
}
z_fn leafA(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    if (z_call leafB(1)) {
        z_call leafA(10);
    } else {
        z_call leafA(100);
    }
    return g; // g=1->false->else->g=101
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
            if (v != 101) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
