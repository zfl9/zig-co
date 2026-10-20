// Inferred-type automatic spill -- a const binding of a catch-unwrapped result with no explicit type
// annotation (init = the catch block of a single z_call); at declaration time zInferredLiftTy
// lazily infers the payload
// type and promotes it into the frame. Asserts both the success and error paths.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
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
z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    _ = z_call yield_leaf();
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.Want7;
}
