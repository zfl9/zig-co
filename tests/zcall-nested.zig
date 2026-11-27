const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
zfn mid() u32 {
    const a = zcall leaf(21);
    return a + 1;
}
zfn root() u32 {
    const b = zcall mid();
    return b + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    defer rt.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    // leaf(21)*2=42 -> mid +1=43 -> root +1=44
    if (rt.state.done != 44) return error.Want44;
    std.debug.print("ok {d}\n", .{rt.state.done});
}
