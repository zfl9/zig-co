// A `zfor` pointer operand is borrowed directly; the pointer is a register value produced before
// the loop, and the condition's `zcall` suspends. The pointer therefore has to survive the
// suspension in the task frame, and every drive has to pass the same object to `next`. The loop's
// observable is the object it borrowed: the iterator advances and the final state is the one the
// last `next` wrote.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const It = struct {
    left: u32,

    zfn next(self: *It) ?u32 {
        _ = @yield();
        if (self.left == 0) return null;
        self.left -= 1;
        return self.left;
    }
};

var g_it = It{ .left = 3 };

fn getPtr() *It {
    return &g_it;
}

zfn worker() u32 {
    var total: u32 = 0;
    zfor (getPtr()) |value| total += value;
    return total + g_it.left;
}

pub fn main() !void {
    g_it = .{ .left = 3 };
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const task = try @spawn(alloc, worker, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 3) return error.WrongSum;
    if (g_it.left != 0) return error.IteratorNotAdvanced;
    task.free(alloc);
}
