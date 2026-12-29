const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An error-union value snapshot crossing a suspend: `q` keeps 7 while `p` becomes error.Bad;
// expect 8.
zfn job() u32 {
    var p: error{Bad}!u32 = 7;
    const q = p;
    p = error.Bad;
    @yield();
    const got = q catch 99;
    return got + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 8) {
        std.debug.print("FAIL error-union-value-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-union-value-cross: {d}\n", .{got});
}
