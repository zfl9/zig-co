// Optional value parameter plus an orelse unwrap binding across a suspend.
// Mechanism: same as error-union-param-cross -- the orelse block result enters a snapshot slot (a value snapshot).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A ?u32 value parameter (an optional value, not a pointer) unwrapped with orelse across a suspend.
// Expect: 6 (5+1).
zfn job(e: ?u32) u32 {
    const v = e orelse 0;
    @yield();
    return v + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{@as(?u32, 5)});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL optional-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-param-cross: {d}\n", .{got});
}
