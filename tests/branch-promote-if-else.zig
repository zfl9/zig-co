const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Minimal: zcall inside an if branch, no @yield in the branch, return after the branch
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = zcall leaf(1);
    } else {
        r = zcall leaf(2);
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) return error.ValueMismatch;
}
