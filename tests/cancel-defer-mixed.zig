const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Cancel propagation interleaved with defer: cancel during the suspend -> after the z_call resumes
// it checks canceled ->
// finishes early (the cancel path is the done tail; the defer runs on the completion path)
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker() u32 {
    defer std.debug.print("d1 ", .{});
    const r = z_call leaf();
    defer std.debug.print("d2 ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt, .{});
    // The cancel path converges to done; re-driving done is UB.
    while (rt.state == .yielded) @resume(rt, .{});
    switch (rt.state) {
        .done, .canceled => {},
        else => return error.NotConverged,
    }
}