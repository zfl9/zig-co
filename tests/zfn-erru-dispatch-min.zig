// Minimal return-dispatch tail: a single station whose error-union result is returned
// directly. Sema lowers `return <dynamic error union>` to a bare cond over is_non_err
// with a ret on both arms; the join-block convergence (see rewriteRetDispatch) carries
// both roads to the terminal delivery, which stores the complete error-union value.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn id(v: u32) anyerror!u32 {
    _ = @yield();
    return v;
}

z_fn worker(n: u32) anyerror!u32 {
    const r = z_call id(n);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{7});
    while (rt.state == .yielded) @resume(rt, .{});
    // worker(7): r = id(7) = 7, returned directly through the dispatch join
    if ((try rt.state.done) != 7) return error.Want7;
}
