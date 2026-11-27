const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = Emp;
    pub const ResumeArg = void;
};
// An empty struct value returned across a suspend (a zero-sized type).
// Expect: the equality assertion passes.
const Emp = struct {};
zfn job() Emp {
    const e: Emp = .{};
    @yield();
    return e;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (@sizeOf(@TypeOf(task.state.done)) != 0) return error.SnapshotViolation;
    std.debug.print("ok empty-struct-cross\n", .{});
}
