// A parameter read in a loop-switch case: the case jumps back through switch_dispatch, so the
// reader is loop-carried even though the body is not a `.loop`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Phase = enum { first, second };

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    sw: switch (@as(Phase, .first)) {
        .first => {
            acc +%= k;
            continue :sw .second;
        },
        .second => {},
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{9});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 9) return error.ValueMismatch;
}
