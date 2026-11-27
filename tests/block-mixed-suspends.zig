const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Mixed suspends inside a block: if + loop + switch combined (computed goto supports it naturally,
// no restriction)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(x: u32) u32 {
    var acc: u32 = 0;
    if (x > 0) {
        acc += zcall leaf(1); // suspend 1 (zcall inside if)
        var i: u32 = 0;
        while (i < 2) : (i += 1) {
            _ = zcall yield_leaf(); // suspends 2, 3 (the yield leaf inside the loop)
            acc += i;
        }
        switch (acc) {
            0 => acc += 1,
            else => acc += 10,
        }
    } else {
        acc = 42;
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{7});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (task.state.done != 12) return error.ValueMismatch;
}
