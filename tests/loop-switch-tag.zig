// loop_switch evidence shape v2: a switch as the bare while body plus a labeled continue in
// an arm plus a suspend in the same arm.
// Goal: force the loop_switch_br tag out (the switch is the direct loop body with non-empty merges).
const std = @import("std");
const settleAndFree = @import("lib/task.zig").settleAndFree;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(k: u32) u32 {
    var i: u32 = 0;
    outer: while (i < 3) : (i += 1) switch (k) {
        1 => {
            _ = @yield();
            if (i >= 100) continue :outer;
        },
        else => {},
    };
    return i;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    defer settleAndFree(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
