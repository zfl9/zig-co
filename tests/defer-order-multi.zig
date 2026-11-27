const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var order: [4]u8 = undefined;
var oi: usize = 0;
fn mark(c: u8) void {
    order[oi] = c;
    oi += 1;
}
zfn leaf() u32 {
    _ = @yield();
    return 5;
}
zfn worker() u32 {
    defer mark('A');
    {
        defer mark('B');
    }
    defer mark('C');
    const v = zcall leaf();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5) return error.Want5;
    // C runs at worker end, A after C, B ran early
    if (!std.mem.eql(u8, order[0..oi], "BCA")) return error.OrderMismatch;
}
