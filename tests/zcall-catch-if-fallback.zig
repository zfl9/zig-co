// A `z_call ... catch` whose fallback is a general expression (`catch |err| if (...) a else b`).
// The constant fallback (`catch 7`, in zfn-const-catch.zig) always compiled; this shape used to
// need the call site hoisted out of the catch container, so it was staged as the boundary pseudo-instruction
// in tests-probe/. The error arm takes arbitrary pure value code now, which is why the pseudo-instruction
// graduated: the call stays where the source puts it and the fallback computes in the arm.
// Expect: link succeeds, RUN=0; worker(77): maybe(77) = error.TooBig -> v = 111 -> 112.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const E = error{ TooBig, TooSmall };

z_fn maybe(v: u32) E!u32 {
    _ = @yield();
    if (v > 10) return error.TooBig;
    return v;
}

z_fn yield_leaf() void {
    _ = @yield();
}

z_fn worker(n: u32) u32 {
    const v = z_call maybe(n) catch |err| (if (err == error.TooBig) @as(u32, 111) else 0);
    _ = z_call yield_leaf();
    return v + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 77)});
    while (rt.state == .yielded) @resume(rt, .{});
    // worker(77): maybe(77) = error.TooBig -> v = 111 -> 112
    if (rt.state.done != 112) return error.Want112;
}
