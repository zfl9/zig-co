// Staged probe: a legal program the pass refuses today. The defer is cloned into the cancel
// drain of the `z_call` below, and the drain's copy of the `@resume` is a member of a body no
// container references, so the main-body-rooted drive search never reaches it while the residue
// check does. Measured verdict: rejected as `z pass could not lower z_call: emit_shape`, debug
// `decline step=body-walk-tag tag=z_resume`, residue `pseudos=2`. Same mechanism as
// `drain-spawn.zig`; kept as evidence until the drain-side search lands.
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
    const h = @spawn(std.heap.page_allocator, helper, .{1}) catch return 0;
    defer {
        // The drain copy of this resume: drive the helper to completion on the cancel road.
        while (h.state == .yielded) @resume(h, .{});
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
