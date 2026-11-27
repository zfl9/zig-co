const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A zcall result chain: a->b->job over three levels; the result survives two suspends; expect 10.
zfn a() u32 {
    _ = @yield();
    return 5;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn b() u32 {
    const x = zcall a();
    _ = zcall yield_leaf();
    if (x != 5) @panic("zcall chain inner result violated");
    return x * 2;
}

zfn job() u32 {
    const r = zcall b();
    _ = zcall yield_leaf();
    if (r != 10) @panic("zcall chain outer result violated");
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const rt = try @spawn(gpa.allocator(), job, .{});
    defer rt.free(gpa.allocator());
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) return error.WrongResult;
}
