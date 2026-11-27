const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Promoting the local that receives a zcall inside a switch prong: its result crosses an @yield inside the prong
// (verifies the preventive switch fix for that pitfall -- analyzeProngRuntime saves and restores
// the derived state)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(tag: u8) u32 {
    var r: u32 = 0;
    switch (tag) {
        0 => {
            r = zcall leaf(10);
            _ = zcall yield_leaf();
            return r + 1;
        },
        1 => return 99,
        else => return 0,
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{0});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("t:{d}\n", .{n});
    if (task.state.done != 21) return error.ValueMismatch;
}
