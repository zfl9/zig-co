// `if (comptime c)` branch pruning plus a suspend: with c = true only the runtime branch remains,
// so n becomes 42 before the yield.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn job() u32 {
    const c = comptime true;
    var n: u32 = 21;
    if (comptime c) {
        n *= 2;
    } else {
        n += 1;
    }
    @yield();
    return n;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-cross: {d}\n", .{got});
}
