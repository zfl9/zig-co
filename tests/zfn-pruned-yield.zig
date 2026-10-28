const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// A `@yield` that Sema prunes. AstGen judges the declaration on its source form, so this is a legal
// z_fn whose AIR carries no pseudo-instruction at all; the pass used to fall through every route
// here (no frame type, no error) and the failure surfaced later from whatever spawned the function,
// as `z pass could not lower z_call: spawn_shape` pointing at the spawn site. The body now takes the
// suspension-free leaf road: nothing suspends, so the first drive runs it to its end.
const enabled = false;

z_fn leaf() u32 {
    if (enabled) {
        _ = @yield();
    }
    return 7;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const rt = try @spawn(alloc, leaf, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    if (rt.state.done != 7) return error.WantSeven;
}
