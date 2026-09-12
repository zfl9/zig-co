// A z_fn anytype parameter spawned with a matching ResultType (u32 here).
// Coverage: param_anytype instantiation through @spawn (u32 and f64 get independent
// instantiations; a unit admits one ResultType, so only the matching instance lives here).
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.U32Fail;
}
