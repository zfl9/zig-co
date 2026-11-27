// `zfor` over an iterator whose `next` is a leaf zfn: every condition evaluation is a
// `zcall` that suspends once. The loop must see N+1 logical calls (N elements plus the
// terminating null), in order, and the iterator state must survive each suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_calls: u32 = 0;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        g_calls += 1;
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn sum() u32 {
    var it = Counter{ .end = 4 };
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, sum, .{});
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 0 + 1 + 2 + 3) return error.WrongSum;
    // Four payloads and the null that ends the loop.
    if (g_calls != 5) return error.WrongCallCount;
    task.free(alloc);
}
