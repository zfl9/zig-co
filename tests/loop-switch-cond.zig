// loop_switch condition shape: a switch as the while condition plus a labeled continue plus a
// suspend in the arm.
// Goal: gather evidence on whether Sema emits loop_switch_br (has_any_continues requires the switch
// to be a direct loop operand).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(k: u32) u32 {
    var i: u32 = 0;
    outer: while (switch (k) {
        1 => blk: {
            if (i >= 3) break :blk false;
            _ = @yield();
            break :blk true;
        },
        else => i < 3,
    }) : (i += 1) {
        continue :outer;
    }
    return i * 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    defer settle_and_free(t, alloc);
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
            if (rv != 300) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
