const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A snapshot through `try` unwrap across a suspend: `const v = try val` keeps 5 while `val` is
// rewritten to 9 before the yield. Result: 5 * 1000 + 9 = 5009.
pub const ZContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = void;
};
const E = error{Oops};

zfn job() E!u32 {
    var val: E!u32 = 5;
    const v = try val;
    val = 9;
    @yield();
    return v * 1000 + try val;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 5009;
    const got: u32 = try task.state.done;
    if (got != expected) {
        std.debug.print("FAIL try-unwrap-snapshot: got {d} want 5009\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok try-unwrap-snapshot: {d}\n", .{got});
}
