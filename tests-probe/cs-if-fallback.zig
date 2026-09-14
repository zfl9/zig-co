// Probe: catch fallback as an if-expression over the captured error. Contrasts with
// cs-const-fallback.zig (constant fallback) and tests-bug/catch-errswitch-cross.zig
// (switch fallback) to pin where Sema places the station relative to the catch container
// block: a constant fallback keeps the call inside the container block, and this probe
// tells whether the non-constant fallback alone moves it out, or whether that is
// specific to the switch expression.
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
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
