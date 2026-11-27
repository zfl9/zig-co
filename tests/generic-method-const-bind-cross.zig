// A generic instance method call (Wrap(u32).get()) with the result bound to a const
// across a suspend: fieldCallRetTy obj inference extracts zFieldCallObjTy (recursively supporting
// ref wrapping) -- make_ptr_const's block_comptime type ref is no longer blocked by the stale
// guard and takes the zirTypeInstLazy execution gate once the scan-time closure context is
// complete); zirStructMethodRetTy ret_ty body evaluation resolves the instance namespace
// (closure_get reads T from the instance captures).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic instance method call result across a suspend.
// Expect: 6.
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
    const x = w.get();
    _ = @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL generic-method-const-bind-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok generic-method-const-bind-cross: {d}\n", .{got});
}
