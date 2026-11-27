const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Each branch of a switch expression suspends separately -- verifies that values are correct after
// control-flow forking across segments
zfn pick(n: u32) u32 {
    const v: u32 = switch (n) {
        0 => blk: {
            _ = @yield();
            break :blk 10;
        },
        1 => blk: {
            _ = @yield();
            break :blk 20;
        },
        else => blk: {
            _ = @yield();
            break :blk 30;
        },
    };
    return v + n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    for ([_]u32{ 0, 1, 2 }) |n| {
        const t = try @spawn(a, pick, .{n});
        defer t.free(a);
        while (t.state == .yielded) @resume(t, .{});
        const expect: u32 = if (n == 0) 10 else if (n == 1) 21 else 32;
        if (t.state.done != expect) return error.SwitchMismatch;
    }
}
