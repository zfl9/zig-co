const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: a 12-level deep zcall chain with one @yield per level; the return value is passed and
// accumulated level by level.
// Expect result = 0+1+...+11 = 66.
zfn f0() u32 {
    // Chain base: a zfn body needs a z element, so the leaf takes a z instruction of its own.
    _ = @yield();
    return 0;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn f1() u32 {
    _ = zcall yield_leaf();
    return zcall f0() + 1;
}
zfn f2() u32 {
    _ = zcall yield_leaf();
    return zcall f1() + 2;
}
zfn f3() u32 {
    _ = zcall yield_leaf();
    return zcall f2() + 3;
}
zfn f4() u32 {
    _ = zcall yield_leaf();
    return zcall f3() + 4;
}
zfn f5() u32 {
    _ = zcall yield_leaf();
    return zcall f4() + 5;
}
zfn f6() u32 {
    _ = zcall yield_leaf();
    return zcall f5() + 6;
}
zfn f7() u32 {
    _ = zcall yield_leaf();
    return zcall f6() + 7;
}
zfn f8() u32 {
    _ = zcall yield_leaf();
    return zcall f7() + 8;
}
zfn f9() u32 {
    _ = zcall yield_leaf();
    return zcall f8() + 9;
}
zfn f10() u32 {
    _ = zcall yield_leaf();
    return zcall f9() + 10;
}
zfn f11() u32 {
    _ = zcall yield_leaf();
    return zcall f10() + 11;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, f11, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 66) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
