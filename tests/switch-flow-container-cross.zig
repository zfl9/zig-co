// Probe: does a value-producing switch over a cross-suspend value (no suspend point inside the
// container) ride the comp flow? The container is a block wrapping a switch_br whose arms
// branch back out with their values, i.e. the shape pureFlowContainerOk must classify.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 3;
}

z_fn worker(k: u32) u32 {
    const t = z_call leaf(k);
    // The switch operand is an argument, so the container reads nothing defined in an
    // earlier zone (the read-direction escape rule keeps the verbatim copy sound).
    const sel: u32 = switch (k) {
        2 => 1,
        else => 2,
    };
    return sel + t;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{2});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.Want7;
}
