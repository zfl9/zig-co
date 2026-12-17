// Control for root result-location persistence across suspension: ResumeArg = void makes
// TaskDrive.emitDriveResumeStore skip the `.resuming` payload store, so tag-only state transitions
// leave the partial `state.done` payload write intact. Expected Pair{11, 22}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = void;
};

zfn worker() Pair {
    return .{ .a = 11, .b = blk: {
        @yield();
        break :blk 22;
    } };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 11) @panic("zero-width resume overwrote a terminal-less result field");
    if (t.state.done.b != 22) @panic("state.done.b mismatch");
}
