const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic zfn returning the generic T -- poison at declaration time, re-evaluated in synth_block
// at instantiation time
// Coverage: a single @spawn instantiation of zfn gen(comptime T, v:T) T (it crashed with
// generic_poison before the fix)
zfn gen(comptime T: type, v: T) T {
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const gpa_alloc = gpa.allocator();
    const t1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    defer t1.free(gpa_alloc);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 42) return error.Bad;
}
