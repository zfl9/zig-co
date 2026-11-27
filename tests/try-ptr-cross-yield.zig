// try_ptr across a suspend: address-of-try on a RUNTIME error union yields a ty_pl
// instruction whose operand (TryPtr.ptr) lives in extra, not in the inline member.
// The payload pointer must survive the yield in the frame (regression: the walk once
// read the member as pl_op and skipped the extra, missing the only true reference;
// the try stand-in also needs is_non_err_ptr, not is_non_err, for pointer operands).
// NOTE: the operand must be runtime (a `const` 42 folds at comptime and emits no
// try_ptr at all - a vacuous pass).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};
const E = error{Oops};
zfn worker(x: E!u32) anyerror!u32 {
    const p: *const u32 = &(try x);
    _ = @yield();
    return p.*;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const x: E!u32 = 42;
    const task = try @spawn(alloc, worker, .{x});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    std.debug.print("value={d}\n", .{try task.state.done});
    if ((try task.state.done) != 42) return error.ValueMismatch;
}
