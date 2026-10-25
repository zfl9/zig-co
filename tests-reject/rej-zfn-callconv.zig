// error: z_fn must use auto calling convention
// An explicit callconv would replace the hidden actor parameter tail, and Sema/pass interpret
// those three trailing pointers by position.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) callconv(.C) u32 {
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, leaf, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, .{});
}
