const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An error-union *value* crossing a suspension point. The shape is the one the
// graduated siblings use: a const snapshot of a var, with the var overwritten afterwards, so a
// rematerialised copy would read the new value and the analysis has to spill the snapshot instead.
// The whitelist in the spill analysis stops after .vector, so the snapshot's type (error{Bad}!u32)
// decides the answer here. Values: q == 7 while p becomes error.Bad; reading p back would give 100,
// so the assertion tells the correct answer apart from a stale re-read.
zfn job() u32 {
    var p: error{Bad}!u32 = 7;
    const q = p;
    p = error.Bad;
    _ = @yield();
    const got = q catch 99;
    return got + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 8) {
        std.debug.print("FAIL erru-value-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-value-cross: {d}\n", .{got});
}
