// A `void` zfn stores a non-void `zcall` result into a local: the call-result site is
// non-delegated and lands in a caller-side `.stack` slot even though the caller has no hidden
// result location; the caller then loads the slot and stores it into `x`. Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return 42;
}

zfn caller() void {
    var x: u32 = 0;
    x = zcall leaf();
    if (x != 42) @panic("BadStore");
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.NotDone;
}
