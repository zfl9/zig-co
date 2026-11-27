const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Narrow declared Result set: the inferred set {A} is a subset of error{A}, so the spawn
// Result agrees by coercion and both paths run. Widening the body to also return error.B
// is rejected (see tests-reject/rej-spawn-result-errset-superset.zig).
pub const ZContext = struct {
    pub const Result = error{A}!u32;
    pub const ResumeArg = void;
};

zfn worker(id: u32) !u32 {
    @yield();
    if (id > 10) return error.A;
    return id * 2;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const ok_task = try @spawn(alloc, worker, .{4});
    defer ok_task.free(alloc);
    while (ok_task.state == .yielded) @resume(ok_task, {});
    const ok_value = ok_task.state.done catch return error.UnexpectedError;
    if (ok_value != 8) return error.WrongResult;
    const err_task = try @spawn(alloc, worker, .{11});
    defer err_task.free(alloc);
    while (err_task.state == .yielded) @resume(err_task, {});
    if (err_task.state.done != error.A) return error.WrongError;
}
