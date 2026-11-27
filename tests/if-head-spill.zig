// Boundary 2b+: the head member uses a pre value (same chunk, direct, no slot) plus a cross-suspend
// tail/suffix (spill).
// Coverage: one pre-def used in three places (head direct / tail via R-load / suffix else-direct
// plus R-load) plus
// a tail-local relay (u=t+1, a pure forward reference inside R, zero demand).
// Status (Slice B+ landed): PASS, RUN=0 (v=5: t=11, g=11 -> yield -> (u=12) g=23, ret=34;
// v=0: t=1, passthrough ret=1).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    const t = v * 2 + 1;
    if (v > 0) {
        g += t;
        _ = @yield();
        const u = t + 1;
        g += u;
    }
    return t + g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |x| {
            if (x != 34) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |x| {
            if (x != 1) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
}
