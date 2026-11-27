// A non-generic method call (field_call) result bound to a const across a suspend:
// fieldCallRetTy gained the obj shape make_ptr_const (const local) plus param --
// type inference connects to zSnapDestTy; the ordinary const-call delivery slot mechanism takes over.
// A generic instance obj (Wrap(u32).get()) lacks the closure context during scanning (proven by a
// closure_get panic on empty captures) and is still rejected gracefully; see the same-named file
// under tests-reject.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A non-generic struct method call result across a suspend.
// Expect: 6.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const S = struct {
    v: u32,
    fn get(self: S) u32 {
        return self.v;
    }
};
zfn job() u32 {
    const s: S = .{ .v = 5 };
    const x = s.get();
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
        std.debug.print("FAIL ordinary-method-const-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ordinary-method-const-cross: {d}\n", .{got});
}
