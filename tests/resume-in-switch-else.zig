const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A drive in a switch's `else` prong: the one arm of the switch write-back the suite had no
// anchor for. `tests/resume-in-label-switch-arm.zig` drives in two case prongs and only breaks
// out of the else prong, so `writeSwitchBody`'s `.switch_else` sizing, `locateInstRec`'s else
// scan and `bodyContaining`'s `.switch_else` arm were pinned by nothing. The rewrite rebuilds the
// whole switch payload either way, so a wrong else length would corrupt the prong that follows
// it -- the tail loop below still drives the same task, so a lost else-length shows up as the
// task never reaching `.done`.
//
// Pinned (2026-10-21): the else prong drives exactly once and the callee finishes. Before the
// switch write-back existed the unlowered z instruction rolled the function back
// through a named body-walk step; the drive inside a case prong is covered by the labeled-switch
// case above, this file covers the else prong.
var g_drives: u32 = 0;
zfn counter(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) _ = @yield();
    return limit;
}
fn drive(sel: u32) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const task = try @spawn(alloc, counter, .{@as(u32, 2)});
    defer task.free(alloc);
    switch (sel) {
        0 => {},
        else => {
            @resume(task, .{});
            g_drives += 1;
        },
    }
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    return g_drives;
}
pub fn main() !void {
    const drives = try drive(7);
    if (drives != 1) return error.WantOneElseDrive;
    std.debug.print("ok: resume in switch else arm\n", .{});
}
