// Graduated (stable after the V59 B1 fix): two try-unwrapped results combined across segments --
// two try z_calls in the same segment, with return a+b crossing a suspend (B1 once had a residual
// Liveness crash, rc=134)
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call
// into this leaf, which suspends the same number of times (z_call only connects; the leaf
// owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() anyerror!u32 {
    const a = try z_call maybe(1);
    const b = try z_call maybe(2);
    _ = z_call yield_leaf();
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