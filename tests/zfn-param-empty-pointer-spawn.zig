// The mis-addressed slot used to turn the parameter behind an empty struct into an uninitialised
// pointer, which made the shift a memory-safety bug rather than a wrong number.
// Coverage: a pointer parameter behind a single-valued one is stored and reloaded at its own slot,
// and its pointee is read after the resume.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn deref(e: Empty, p: *u32) u32 {
    _ = @yield();
    _ = e;
    return p.*;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    var value: u32 = 77;
    const t = try @spawn(a, deref, .{ Empty{}, &value });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 77) return error.Want77;
}
