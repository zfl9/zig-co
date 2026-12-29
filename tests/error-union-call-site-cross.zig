const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An error-union snapshot crossing a zcall rather than `@yield`: `q` keeps 41 while `p` becomes
// error.Bad, and the callee returns 1; expect 42.
zfn callee(x: u32) u32 {
    @yield();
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
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL error-union-call-site-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-union-call-site-cross: {d}\n", .{got});
}
