const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An error-union value crossing a zcall rather than a plain @yield. The
// graduated siblings all exercise the leaf path, so this pins the compositor path for the same type
// family: the snapshot has to survive the call site's frame slot and the resume edge, and the stale-read
// answer (+100) is distinct from the correct one.
zfn callee(x: u32) u32 {
    _ = @yield();
    return x + 1;
}
zfn job() u32 {
    var p: error{Bad}!u32 = 41;
    const q = p;
    p = error.Bad;
    const r = zcall callee(0);
    const got = q catch 99;
    return got + r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL erru-call-site-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-call-site-cross: {d}\n", .{got});
}
