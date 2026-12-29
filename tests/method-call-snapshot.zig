const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A struct method call result snapshot across a suspend: `const v = c.get()` keeps 5 while
// `c.inc()` changes `c.n` to 6 before the yield; result is 5 * 1000 + 6 = 5006.
const Counter = struct {
    n: u32,
    fn inc(self: *Counter) void {
        self.n += 1;
    }
    fn get(self: Counter) u32 {
        return self.n;
    }
};

zfn job() u32 {
    var c = Counter{ .n = 5 };
    const v = c.get();
    c.inc();
    @yield();
    return v * 1000 + c.n;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 5006) {
        std.debug.print("FAIL method-call-snapshot: got {d} want 5006\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok method-call-snapshot: {d}\n", .{got});
}
