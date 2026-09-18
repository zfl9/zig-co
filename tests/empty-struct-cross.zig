const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = Emp;
    pub const ResumeArg = struct {};
};
// An empty struct value returned across a suspend (a zero-sized type).
// Expect: the equality assertion passes.
const Emp = struct {};
z_fn job() Emp {
    const e: Emp = .{};
    _ = @yield();
    return e;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (@sizeOf(@TypeOf(rt.state.done)) != 0) return error.SnapshotViolation;
    std.debug.print("ok empty-struct-cross\n", .{});
}
