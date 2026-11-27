// A parameter read in a loop-switch case whose dispatch runs after a yield: each drive executes the
// reader at most once, so the load belongs at the reader rather than in the prologue.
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
            _ = @yield();
            continue :sw .second;
        },
        .second => {},
    }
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
