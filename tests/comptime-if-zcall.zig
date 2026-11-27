const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// zcall inside each arm of `if (comptime c)`: the dead arm is pruned before lowering.
// Expect: true -> 101; false -> 202.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
zfn job(comptime c: bool) u32 {
    if (comptime c) {
        return zcall leaf(100) + 1;
    } else {
        return zcall leaf(200) + 2;
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r1 = try @spawn(a, job, .{true});
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 101) {
        std.debug.print("FAIL probe-comptime-if-zcall true: {d}\n", .{r1.state.done});
        return error.TrueBranchFail;
    }
    const r2 = try @spawn(a, job, .{false});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 202) {
        std.debug.print("FAIL probe-comptime-if-zcall false: {d}\n", .{r2.state.done});
        return error.FalseBranchFail;
    }
    std.debug.print("ok probe-comptime-if-zcall: 101 202\n", .{});
}
