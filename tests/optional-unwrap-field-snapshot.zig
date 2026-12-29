const std = @import("std");
const Heap = @import("lib/Heap.zig");
// An optional field snapshot across a suspend: `const v = opt.?.x` keeps 5 while `opt.?.x` is
// rewritten to 9 before the yield. Result: 5 * 1000 + 9 = 5009.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const Pair = struct { x: u32, y: u32 };

zfn job() u32 {
    var opt: ?Pair = Pair{ .x = 5, .y = 3 };
    const v = opt.?.x;
    opt.?.x = 9;
    @yield();
    return v * 1000 + opt.?.x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL optional-unwrap-field-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-unwrap-field-snapshot: {d}\n", .{task.state.done});
}
