// Minimal return-dispatch tail: a single call site whose error-union result is returned
// directly. Sema lowers `return <dynamic error union>` to a bare cond over is_non_err
// with a ret on both arms; the join-block convergence (see rewriteRetDispatch) carries
// both paths to the terminal delivery, which stores the complete error-union value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn id(v: u32) anyerror!u32 {
    _ = @yield();
    return v;
}

zfn worker(n: u32) anyerror!u32 {
    const r = zcall id(n);
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{7});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // worker(7): r = id(7) = 7, returned directly through the dispatch join
    if ((try task.state.done) != 7) return error.Want7;
}
