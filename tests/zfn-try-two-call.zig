// Two try-unwrapped results combined across segments: two try z_calls in the same segment,
// with return a+b crossing a suspend.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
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
