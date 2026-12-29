// A load binding followed by chained arithmetic across a suspend: `const v = x; const w = v * 2`
// with x written to 5 afterwards. `v` and `w` keep their snapshot values, so w == 2.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var x: u32 = 1;
    const v = x;
    const w = v * 2;
    x = 5;
    @yield();
    return w;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL load-chain-snapshot-cross: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok load-chain-snapshot-cross: {d}\n", .{got});
}
