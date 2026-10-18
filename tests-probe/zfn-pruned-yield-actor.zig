// Probe: the same unlowerable callee, spawned from a body the actor route claims.
//
// `mid` has a real @yield and a spawn in its AIR, so the actor route claims it. The spawn of
// `leaf` cannot resolve the child frame type (leaf's body is never lowered: every suspension
// point it spells sits in a pruned branch), which is the case the residue check hedges on
// (`claimed` is true, so a residual pseudo-instruction is not reported).
const std = @import("std");

const enabled = false;

z_fn leaf() void {
    if (enabled) {
        @yield();
    }
}

z_fn mid(gpa: std.mem.Allocator) void {
    const sub = @spawn(gpa, leaf, .{}) catch return;
    _ = sub;
    @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // The compile outcome is the subject here; driving it would need a ResumeArg value.
    const rt = try @spawn(gpa, mid, .{gpa});
    _ = rt;
}
