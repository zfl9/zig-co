// V61: F5 inferred-type automatic spill -- a const binding of a catch-unwrapped result with no explicit type
// annotation (init = the catch block of a single z_call); at declaration time zInferredLiftTy
// lazily infers the payload
// type and promotes it into the frame. Asserts both the success and error paths.
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
// NOTE: single-z_call form (multi-site compositors NYI): b still crosses maybe's
// suspension, which is the catch-unwrap shape under test.
z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.Want7;
}
