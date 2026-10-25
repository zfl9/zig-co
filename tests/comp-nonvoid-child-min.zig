// Non-void child result coverage: a non-void child (a leaf returning u32 across a yield).
// compA: the pseudo-instruction is used within the segment (an else-head load plus a global remap);
// compB: the pseudo-instruction is used across segments
// (the done arm stores a frame slot, then 4c fetches it segment by segment plus a tail ret). All
// top-level spawns (block nesting is not covered by this file).
// Expect: PASS, RUN=0.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leafV(v: u32) u32 {
    g += v;
    _ = @yield();
    return g + 100;
}
z_fn leafW() void {
    g += 1000;
    _ = @yield();
}
z_fn compA() u32 {
    const a = z_call leafV(1);
    return a + 41;
}
z_fn compB() u32 {
    const a = z_call leafV(1);
    z_call leafW();
    return a + g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, compA, .{});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYieldedA,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |v| {
            if (v != 142) return error.BadResA; // (0+1)+100+41
        },
        else => return error.NotDoneA,
    }
    g = 0;
    const t2 = try @spawn(alloc, compB, .{});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYieldedB,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYieldedB2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |v| {
            // leafV: g=1, yield; resume->return 101; leafW: g=1001 yield;
            // resume -> tail: a+g = 101+1001 = 1102.
            if (v != 1102) return error.BadResB;
        },
        else => return error.NotDoneB,
    }
}
