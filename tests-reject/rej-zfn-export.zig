// error: z_fn cannot be exported
// The pass owns the actor ABI, so `export` conflicts with it exactly like `inline`: an actor is
// only entered through the task entry pointer, never through its symbol name. `extern` is not
// banned here because it cannot carry a body.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

export z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, leaf, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, .{});
}
