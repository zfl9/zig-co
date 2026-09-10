// Graduated (stable after the V59 B1 fix): two try-unwrapped results combined across segments --
// two try z_calls in the same segment, with return a+b crossing a suspend (B1 once had a residual
// Liveness crash, rc=134)
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn worker() anyerror!u32 {
    const a = try z_call maybe(1);
    const b = try z_call maybe(2);
    _ = @yield();
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 8) return error.TooManyResumes;
    }
    // a=2, b=4 -> 6
    if ((try rt.state.done) != 6) return error.Want6;
}