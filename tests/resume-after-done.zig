const std = @import("std");
// Repeated resume after completion: @spawn consumes the first suspend -> s1=1 (done); after done the
// signal stays 1 (ldone re-entry semantics; the task is not restarted)
z_fn worker() u32 {
    @yield();
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt); // spawn already consumed the @yield -> done is visible directly
    const s2 = @resume(rt); // re-entry -> stays done
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt.result != 7) @panic("value mismatch");
}
