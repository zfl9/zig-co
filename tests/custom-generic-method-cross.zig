// [tests-bug] SYM-ZERO minimal reproduction (independent of std internals): the user-level generic
// struct method Wrap(u32).get() across a suspend -> symtab assert crash. The pure form of the generic-method
// collection gap -- the first choice for fix verification.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V74 rewrite (var explicit-type spill): a user-level generic struct method call across a suspend
// (Wrap(u32).get()). For the const-inference binding reject boundary see
// tests-reject/fail-generic-method-const-bind.zig.
// Expect: 6 (5+1).
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T {
            return self.v;
        }
    };
}
zfn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    var x: u32 = w.get();
    _ = &x;
    _ = @yield();
    x += 1;
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL custom-generic-method: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok custom-generic-method: {d}\n", .{got});
}
