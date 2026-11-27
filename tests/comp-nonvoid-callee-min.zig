// Non-void callee result coverage: a non-void callee (a leaf returning u32 across a yield).
// compA: the z instruction is used within the segment (an else-head load plus a global remap);
// compB: the z instruction is used across segments
// (the done arm stores a frame slot, then 4c fetches it segment by segment plus a tail ret). All
// top-level spawns (block nesting is not covered by this file).
// Expect: PASS, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leafV(v: u32) u32 {
    g += v;
    _ = @yield();
    return g + 100;
}
zfn leafW() void {
    g += 1000;
    _ = @yield();
}
zfn compA() u32 {
    const a = zcall leafV(1);
    return a + 41;
}
zfn compB() u32 {
    const a = zcall leafV(1);
    zcall leafW();
    return a + g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, compA, .{});
    defer settle_and_free(t1, alloc);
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
    defer settle_and_free(t2, alloc);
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
