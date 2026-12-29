const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A zfn returning a struct value across a suspend: the local `Pair` crosses the suspension and
// its field values are assembled for the return; main checks the fields.
pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = void;
};
const Pair = struct { a: u32, b: u32 };
zfn job() Pair {
    var p = Pair{ .a = 3, .b = 4 };
    const save = p.a;
    @yield();
    p.a = 30;
    return Pair{ .a = save, .b = p.b };
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done.a != 3 or task.state.done.b != 4) {
        std.debug.print("FAIL return-struct-cross-suspend: got {any}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok return-struct-cross-suspend: {d},{d}\n", .{ task.state.done.a, task.state.done.b });
}
