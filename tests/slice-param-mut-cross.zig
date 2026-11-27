// [tests-bug] SYM-ZERO family case 6: a slice parameter across a suspend (snapshot read plus
// writing main's buffer after the suspend) -> symtab assert (idx=1947).
// Expected end state: the normal 59 with buf[1]==9.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// slice parameter across a suspend: read the snapshot plus write main's buffer through the
// parameter after the suspend.
// Expect: 59 (5*10+9); buf[1] should be written to 9 (observable on the main side).
zfn job(sl: []u32) u32 {
    const v = sl[0];
    _ = @yield();
    sl[1] = 9;
    return v * 10 + sl[1];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var buf: [2]u32 = .{ 5, 0 };
    const task = try @spawn(gpa.allocator(), job, .{buf[0..]});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 59 or buf[1] != 9) {
        std.debug.print("FAIL slice-param-mut-cross: got {d} buf[1]={d}\n", .{ got, buf[1] });
        return error.SnapshotViolation;
    }
    std.debug.print("ok slice-param-mut-cross: {d} buf[1]={d}\n", .{ got, buf[1] });
}
