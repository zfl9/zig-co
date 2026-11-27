const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = E4!u32;
    pub const ResumeArg = struct {};
};
// errdefer modifies a global plus an error-path return across a suspend (the errdefer should fire when the
// task's error propagates). Expect: error.Trigger (rt.result presentation of the error) and g_ev==100.
var g_ev: u32 = 0;
const E4 = error{Trigger};
zfn job() E4!u32 {
    errdefer g_ev += 100;
    _ = @yield();
    return error.Trigger;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done) |_| {
        std.debug.print("FAIL errdefer-cross: expected error\n", .{});
        return error.SnapshotViolation;
    } else |e| {
        if (e != error.Trigger or g_ev != 100) {
            std.debug.print("FAIL errdefer-cross: e={s} g_ev={d}\n", .{ @errorName(e), g_ev });
            return error.SnapshotViolation;
        }
        std.debug.print("ok errdefer-cross: err propagated, g_ev={d}\n", .{g_ev});
    }
}
