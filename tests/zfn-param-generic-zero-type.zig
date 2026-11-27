// The natural generic wrapper: `pack(comptime T, v: T, fallback: u32)` instantiated with a
// single-valued `T`. The template is legal for any `T`, so the slot rule has to come from the
// instantiated type rather than from the spelling of the parameter list.
// Coverage: both the `@spawn` path and the `zcall` path return the runtime argument that sits behind
// the single-valued one.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn pack(comptime T: type, v: T, fallback: u32) u32 {
    _ = v;
    _ = @yield();
    return fallback;
}

zfn caller() u32 {
    return zcall pack(Empty, Empty{}, 20);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();

    const t1 = try @spawn(a, pack, .{ Empty, Empty{}, 10 });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 10) return error.Want10;

    const t2 = try @spawn(a, caller, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 20) return error.Want20;
}
