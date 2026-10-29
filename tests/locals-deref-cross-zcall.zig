const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf() u32 {
    _ = @yield();
    return 3;
}
zfn worker() u32 {
    var x: u32 = 10;
    const p: *u32 = &x;
    _ = zcall leaf();
    p.* += 5;
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 15) return error.Want15;
}
