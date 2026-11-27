const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A zfn with an inferred error-set return (`!u32`): the set resolves demand-driven from the
// `return error.TooBig` in the body, and the spawn Result agrees by coercion (`anyerror` on top).
// Both the success and the error path are asserted below.

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn half(id: u32) !u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const ok_task = try @spawn(gpa, half, .{4});
    defer ok_task.free(gpa);
    while (ok_task.state == .yielded) @resume(ok_task, .{});
    const ok_value = ok_task.state.done catch return error.UnexpectedError;
    if (ok_value != 8) return error.WrongResult;
    const err_task = try @spawn(gpa, half, .{11});
    defer err_task.free(gpa);
    while (err_task.state == .yielded) @resume(err_task, .{});
    if (err_task.state.done != error.TooBig) return error.WrongError;
}
