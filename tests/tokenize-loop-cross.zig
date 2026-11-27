const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A std.mem.tokenizeAny loop with one @yield per token (an iterator across segments xN).
// Expect: 42 (4*10+2).

zfn job() u32 {
    const text = "  a b  c d ";
    var it = std.mem.tokenizeAny(u8, text, " ");
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
        @yield();
    }
    return n * 10 + 2;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL tokenize-loop-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok tokenize-loop-cross: {d}\n", .{got});
}
