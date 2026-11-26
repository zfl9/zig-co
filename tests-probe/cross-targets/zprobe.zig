const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { inc: u32 = 1 };
};

var task_storage: [16384]u8 align(16) = undefined;

fn sum_ordinary(a: u32, b: u32) u32 {
    return a * 3 + b;
}

zfn worker(limit: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < limit) : (i += 1) {
        const event = @yield();
        acc += 1 + event.inc;
    }
    return acc;
}

pub fn main() u8 {
    var fba = std.heap.FixedBufferAllocator.init(&task_storage);
    const alloc = fba.allocator();
    const task = @spawn(alloc, worker, .{3}) catch return 2;
    while (task.state == .yielded) @resume(task, .{ .inc = 2 });
    const got = switch (task.state) {
        .done => |value| value,
        else => return 3,
    };
    return if (got == 9 and sum_ordinary(2, 3) == 9) 0 else 1;
}
