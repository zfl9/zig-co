// The captured payload is read from the condition site's slot and then crosses a second
// `zcall` inside the body, so it must be placed where the suspension cannot clobber it.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn double(value: u32) u32 {
    _ = @yield();
    return value * 2;
}

zfn sum() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it) |value| {
        // `value` is live across the inner site's suspension.
        total += value + zcall double(value);
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const task = try @spawn(alloc, sum, .{});
    while (task.state == .yielded) @resume(task, .{});
    // meta: 0 + 0, 1 + 2, 2 + 4.
    if (task.state.done != 9) return error.WrongSum;
    task.free(alloc);
}
