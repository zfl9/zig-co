// A generic consumer of a suspendable iterator: every instance owns its own condition site,
// payload slot and iterator state, so two instantiations in one compositor stay independent.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn sumUpTo(comptime limit: u32) u32 {
    var it = Counter{ .end = limit };
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
    }
    return total;
}

zfn worker() u32 {
    const three = zcall sumUpTo(3);
    const four = zcall sumUpTo(4);
    return three * 100 + four;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, worker, .{});
    while (task.state == .yielded) @resume(task, {});
    // sum(0..2) = 3, sum(0..3) = 6.
    if (task.state.done != 306) return error.WrongInstances;
    task.free(alloc);
}
