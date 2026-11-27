const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A zfn with an inferred error-set return (`!u32`): the set resolves demand-driven from the
// `return error.TooBig` in the body, and the spawn Result agrees by coercion (`anyerror` on top).
// Both the success and the error path are asserted below.

pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

zfn half(id: u32) !u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const ok_task = try @spawn(alloc, half, .{4});
    defer ok_task.free(alloc);
    while (ok_task.state == .yielded) @resume(ok_task, {});
    const ok_value = ok_task.state.done catch return error.UnexpectedError;
    if (ok_value != 8) return error.WrongResult;
    const err_task = try @spawn(alloc, half, .{11});
    defer err_task.free(alloc);
    while (err_task.state == .yielded) @resume(err_task, {});
    if (err_task.state.done != error.TooBig) return error.WrongError;
}
