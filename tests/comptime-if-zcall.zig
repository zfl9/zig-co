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
    const t1 = try @spawn(a, job, .{true});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 101) {
        std.debug.print("FAIL probe-comptime-if-zcall true: {d}\n", .{t1.state.done});
        return error.TrueBranchFail;
    }
    const t2 = try @spawn(a, job, .{false});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 202) {
        std.debug.print("FAIL probe-comptime-if-zcall false: {d}\n", .{t2.state.done});
        return error.FalseBranchFail;
    }
    std.debug.print("ok probe-comptime-if-zcall: 101 202\n", .{});
}
