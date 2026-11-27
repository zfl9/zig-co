const std = @import("std");
const Heap = @import("lib/Heap.zig");
// a threadlocal var across a suspend -- write the TLS variable, suspend, rewrite, read back.
// TLS does not participate in frame promotion (globals semantics), so it is naturally safe across suspends.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
threadlocal var tls_counter: u32 = 0;
zfn job() u32 {
    tls_counter = 7;
    _ = @yield();
    tls_counter += 1;
    return tls_counter;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 8) {
        std.debug.print("FAIL threadlocal-cross: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok threadlocal-cross: {d}\n", .{task.state.done});
}
