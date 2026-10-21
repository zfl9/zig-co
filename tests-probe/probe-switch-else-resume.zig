const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A drive in a switch's `else` prong: the one arm of the switch write-back the suite does not
// reach. `tests/resume-in-label-switch-arm.zig` drives in two case prongs and only breaks out of
// the else prong, so `writeSwitchBody`'s `.switch_else` sizing, `locatePseudoRec`'s else scan and
// `ownerBodyOf`'s `.switch_else` arm were pinned by nothing. The expansion rebuilds the whole
// switch payload either way, so a wrong else length would corrupt the prong that follows it (the
// while loop below still drives the same task, so a lost else-length shows up as a wrong state).
//
// The observation is both that the else prong drove once and that the child finished: `g_drives`
// counts the prong, `rt.state` must reach `.done` after the tail loop.
var g_drives: u32 = 0;
z_fn counter(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) _ = @yield();
    return limit;
}
fn drive(sel: u32) !u32 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const rt = try @spawn(alloc, counter, .{@as(u32, 2)});
    switch (sel) {
        0 => {},
        else => {
            @resume(rt, .{});
            g_drives += 1;
        },
    }
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    return g_drives;
}
pub fn main() !void {
    const drives = try drive(7);
    if (drives != 1) return error.WantOneElseDrive;
    std.debug.print("ok: resume in switch else arm\n", .{});
}
