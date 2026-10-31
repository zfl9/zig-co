// error: @spawn args must be a tuple, found 'u32'
// The third @spawn operand is the zfn argument tuple; a bare value is rejected up front, before
// the hidden-tail spread and the backfill that builds the frame.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, leaf, @as(u32, 41));
    while (t.state == .yielded) @resume(t, .{});
}
