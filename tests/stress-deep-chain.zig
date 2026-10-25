const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: a 12-level deep z_call chain with one @yield per level; the return value is passed and
// accumulated level by level.
// Expect result = 0+1+...+11 = 66.
z_fn f0() u32 {
    // Chain base: a z_fn body needs a z element, so the leaf takes a pseudo-instruction of its own.
    _ = @yield();
    return 0;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn f1() u32 {
    _ = z_call yield_leaf();
    return z_call f0() + 1;
}
z_fn f2() u32 {
    _ = z_call yield_leaf();
    return z_call f1() + 2;
}
z_fn f3() u32 {
    _ = z_call yield_leaf();
    return z_call f2() + 3;
}
z_fn f4() u32 {
    _ = z_call yield_leaf();
    return z_call f3() + 4;
}
z_fn f5() u32 {
    _ = z_call yield_leaf();
    return z_call f4() + 5;
}
z_fn f6() u32 {
    _ = z_call yield_leaf();
    return z_call f5() + 6;
}
z_fn f7() u32 {
    _ = z_call yield_leaf();
    return z_call f6() + 7;
}
z_fn f8() u32 {
    _ = z_call yield_leaf();
    return z_call f7() + 8;
}
z_fn f9() u32 {
    _ = z_call yield_leaf();
    return z_call f8() + 9;
}
z_fn f10() u32 {
    _ = z_call yield_leaf();
    return z_call f9() + 10;
}
z_fn f11() u32 {
    _ = z_call yield_leaf();
    return z_call f10() + 11;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, f11, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 66) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
