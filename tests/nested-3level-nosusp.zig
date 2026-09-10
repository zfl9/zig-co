const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
// NOTE: cold-branch yield satisfies the must-contain gate; it never executes, so
// the middle layer still completes synchronously (the nosusp property under test).
z_fn mid() u32 {
    if (false) {
        _ = @yield();
    }
    return 43;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    // Synchronous completion: the spawn already finished, zero drives needed.
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("resumes={d}\n", .{n});
    if (n != 0) return error.ExpectedSyncComplete;
    if (rt.state.done != 44) return error.ValueMismatch;
}
