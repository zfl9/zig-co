// No Result gate applies to a zcall callee: the same zfn may serve a caller whose
// result type differs, and only a @spawn target has its return compared against Result. The
// call site therefore delivers through a slot of its own type, which is what the caller
// reads back at each consumer instead of the caller's result location.
// Expect: link succeeds, RUN=0; the caller returns (5 + 7) == 12.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee(n: u32) u64 {
    _ = @yield();
    return @as(u64, n) * 1000;
}

zfn caller(a: u32, b: u32) u32 {
    const first: u64 = zcall callee(a);
    const second: u64 = zcall callee(b);
    return @intCast((first + second) / 1000);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), caller, .{ 5, 7 });
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 12) return error.BadResult;
}
