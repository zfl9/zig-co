const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A station result of vector type: the callee writes it through the result pointer the caller
// handed over, which points into the caller's frame. The frame reaches a body as the byte slice
// spawn_alloc returned, so the callee may not claim more alignment for that destination than a
// byte, or the store becomes an aligned move that faults on a frame that landed low.
z_fn make(seed: u32) @Vector(4, u32) {
    _ = @yield();
    return .{ seed, seed + 1, seed + 2, seed + 3 };
}
z_fn job() u32 {
    // Forces a second frame slot so the vector result slot is not the first thing laid down.
    const pad: u8 = 7;
    const v = z_call make(pad + 4);
    return v[0] * 1000 + v[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    // seed = 11 -> {11, 12, 13, 14} -> 11_000 + 14
    if (rt.state.done != 11014) return error.Want11014;
    std.debug.print("ok {d}\n", .{rt.state.done});
}
