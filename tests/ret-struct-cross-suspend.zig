const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V72 graduated: a zfn returns a struct value (a composite return value across a suspend) -- a
// local Pair crosses the suspend
// and its field values are assembled correctly for the return; main destructures and asserts.
pub const ZTaskContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = struct {};
};
const Pair = struct { a: u32, b: u32 };
zfn job() Pair {
    var p = Pair{ .a = 3, .b = 4 };
    const save = p.a;
    _ = @yield();
    p.a = 30;
    return Pair{ .a = save, .b = p.b };
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done.a != 3 or task.state.done.b != 4) {
        std.debug.print("FAIL p02: got {any}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p02: {d},{d}\n", .{ task.state.done.a, task.state.done.b });
}
