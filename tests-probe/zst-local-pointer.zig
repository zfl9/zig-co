// A pointer to a zero-sized local used after a suspension. Expect: 1. The pointee has no bytes,
// but the pointer value and its destination must remain valid across the resume.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: Empty) u32 {
    return 1;
}

zfn worker() u32 {
    var e: Empty = .{};
    const p = &e;
    _ = @yield();
    p.* = .{};
    return take(p.*);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
