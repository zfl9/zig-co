const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// `_ = zcall leaf()` discards the result (consistent with an ordinary call -- the C++
// prototype's z_ignore_result is not needed)
zfn leaf() u32 {
    @yield();
    return 42;
}
zfn worker() u32 {
    _ = zcall leaf(); // discard
    std.debug.print("ignored ", .{});
    return 9;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Single leaf yield finishes on the first resume; re-driving done is UB.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 9) return error.DiscardMustReturnOwnValue;
}
