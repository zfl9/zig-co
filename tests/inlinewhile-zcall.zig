const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// zcall inside an `inline while` body driven by a comptime-var counter.
// Expect: 1*10+2*10+3*10 = 60.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn job() u32 {
    var res: u32 = 0;
    comptime var i: u32 = 1;
    inline while (i <= 3) : (i += 1) {
        res += zcall leaf(i);
    }
    return res;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 60) {
        std.debug.print("FAIL probe-inline-while-zcall: got {d} want 60\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok probe-inline-while-zcall: {d}\n", .{got});
}
