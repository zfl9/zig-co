const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The frame alignment promise rests on the allocation request: an allocator only owes the
// alignment it is asked for, so a frame that needs 64 has to be requested with 64 and not with the
// task head's 8. A general purpose allocator tends to hand out stronger memory than that, which
// hides a request that is too weak, so this case drives the spawn through a fixed buffer whose
// cursor is pushed off the 64 grid first.
// Expect: 0.
zfn job() u32 {
    var a: [8]u8 align(64) = [_]u8{0} ** 8;
    const before = @intFromPtr(&a[0]) % 64;
    _ = @yield();
    const after = @intFromPtr(&a[0]) % 64;
    if (before != 0 or after != 0) {
        std.debug.print("FAIL frame-align-hostile-alloc: before={d} after={d}\n", .{ before, after });
        return 1;
    }
    return 0;
}
pub fn main() !void {
    var backing: [8192]u8 align(4096) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&backing);
    // Move the cursor eight bytes off the grid: a spawn that asks for the head's 8 now hands the
    // frame a base that is only 8 aligned, while a request for 64 still gets what the frame needs.
    _ = try fba.allocator().alloc(u8, 8);
    const task = try @spawn(fba.allocator(), job, .{});
    defer task.free(fba.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 0) return error.AlignmentViolation;
    std.debug.print("ok frame-align-hostile-alloc: the allocation request covered the frame\n", .{});
}
