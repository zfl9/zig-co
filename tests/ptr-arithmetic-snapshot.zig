const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A snapshot read through a pointer relay across a suspend: `const p = &arr; const v = p[2]`
// keeps 7 while `arr[2]` is rewritten to 9 before the yield. Result: 7009.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const p: [*]u32 = &arr;
    const v = p[2];
    arr[2] = 9;
    @yield();
    return v * 1000 + p[2];
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 7009;
    if (task.state.done != expected) {
        std.debug.print("FAIL ptr-arithmetic-snapshot: got {d} want 7009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptr-arithmetic-snapshot: {d}\n", .{task.state.done});
}
