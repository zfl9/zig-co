// Staged probe: a legal program the pass refuses today. The defer is cloned into the cancel
// drain of the `z_call` below, and the drain's copy of the `@spawn` (plus the `@resume` and the
// `z_call` it synthesizes) sits in a body no container references: the main-body-rooted pseudo
// search never reaches it, while the residue check does, because that one scans the flat
// instruction table. Measured verdict: rejected as `z pass could not lower z_call: emit_shape`,
// debug `decline step=body-walk-tag tag=z_spawn`, residue `pseudos=2` (the pseudo plus the
// `z_call` this spawn synthesizes). Evidence for the drain-side search, which needs a pseudo
// location that can name a drain body (a write into a drain goes through the `z_drain_ranges`
// table, not through a container payload); kept here until that lands.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

z_fn helper(v: u32) u32 {
    _ = @yield();
    return v * 2;
}

z_fn worker(v: u32) u32 {
    defer {
        // The drain copy of this spawn: a child task made on the cancel road. A defer body
        // cannot return, so the spawn error is absorbed here.
        if (@spawn(std.heap.page_allocator, helper, .{v})) |h| {
            while (h.state == .yielded) @resume(h, .{});
            if (h.state.done != v * 2) {}
        } else |_| {}
    }
    const r = z_call leaf(v);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.Want6;
}
