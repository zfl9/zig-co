// A directly placed resume value read once inside a `switch` case and once after the switch. The
// case body is not single-entry, so its reader cannot anchor the join read, and the switch is not a
// conditional body either, so no branch anchor names it. The one point both reads reach is the
// instruction the yield resumes at, in front of the switch: the case reader reaches the join read,
// so one payload load there serves both. The runtime result pins the semantics; the count line and
// the pre-optimization IR pin lives in `check-resume-value-load.py` (`anchor_kind=delivery`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(x: u32) u32 {
    const v: u32 = @yield();
    var acc: u32 = 0;
    switch (x) {
        0 => acc +%= v,
        else => {},
    }
    acc +%= v;
    return acc;
}

fn run(x: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{x});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 5);
    const got = switch (t.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != want) return error.ValueMismatch;
}

pub fn main() !void {
    try run(0, 10);
    try run(1, 5);
}
