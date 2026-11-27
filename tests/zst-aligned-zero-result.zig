// A zero-sized Result whose declared alignment is 64. Expect: .done with a zero-sized payload.
// The task head inlines the `.done` payload, so the result's alignment has to reach the head and
// the one allocation: an implementation that sized the head from @sizeOf(Result) alone would
// under-align the task pointer, which the driver and every hidden parameter address rely on.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const AlignedZero = struct {
    z: [0]u8 align(64) = .{},
};

pub const ZTaskContext = struct {
    pub const Result = AlignedZero;
    pub const ResumeArg = struct {};
};

comptime {
    if (@sizeOf(AlignedZero) != 0) @compileError("this test must keep a zero-sized result");
    if (@alignOf(AlignedZero) != 64) @compileError("this test must keep an over-aligned result");
}

zfn worker() AlignedZero {
    _ = @yield();
    return .{};
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    if (t.alloc_align != 64) return error.BadAllocAlign;
    if (@intFromPtr(t) % 64 != 0) return error.BadTaskAlignment;
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
            if (@alignOf(@TypeOf(v)) != 64) return error.BadResultAlign;
        },
        else => return error.NotDone,
    }
}
