const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Three cancel cleanup sites in one body, the first two holding a nested body (the `if` inside the
// defer). A cleanup's members live in `air_extra`, so the body tree tables the cleanup as a body and walks
// it -- and that walk tables the nested then/else bodies right after it. Cancelling at the third
// site must run exactly the defers live there, in one pass: the outer one, the second site's block
// one and the third site's two. The defer declared after the call is not registered at the site, so
// the cut must not run it. Pinned (2026-10-21): the site-to-cleanup lookup used to assume the i-th
// cleanup body sat at `cleanup_body_base + i`, which the nested bodies of an earlier cleanup break -- the
// third site then ran the first cleanup's then-body, and emitting its instructions a second time
// failed the emitter's duplicate check.
var g_first: u32 = 0;
var g_second: u32 = 0;
var g_third: u32 = 0;
var g_fourth: u32 = 0;
var g_after: u32 = 0;

zfn leaf() u32 {
    _ = @yield();
    return 7;
}

zfn worker(a: u32) u32 {
    defer {
        if (a == 0) g_first += 1;
    }
    _ = zcall leaf();
    {
        defer g_second += 10;
        _ = zcall leaf();
        {
            defer g_third += 100;
            defer {
                if (a == 0) g_fourth += 1000;
            }
            const r = zcall leaf();
            defer g_after += 1;
            return r + a;
        }
    }
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{0});
    defer task.free(alloc);
    // One resume parks the leaf's yield, the next lets the leaf return and the done path continue.
    // Two resumes therefore leave the body parked inside the third site's leaf.
    for (0..2) |_| {
        if (task.state != .yielded) return error.WantParked;
        @resume(task, .{});
    }
    if (task.state != .yielded) return error.WantParkedAtThird;
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_first != 1) return error.OuterDeferMissing;
    if (g_second != 10) return error.SecondBlockDeferMissing;
    if (g_third != 100) return error.ThirdDeferMissing;
    if (g_fourth != 1000) return error.ThirdNestedDeferMissing;
    if (g_after != 0) return error.UnregisteredDeferRan;
}
