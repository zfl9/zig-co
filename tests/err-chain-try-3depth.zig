const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};
// Error union try chain across three z_call levels plus suspends
const E = error{ Bad, Oom };

z_fn leaf(v: u32) E!u32 {
    _ = @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn mid(v: u32) E!u32 {
    const x = try z_call leaf(v);
    _ = z_call yield_leaf();
    return x + 1;
}
z_fn top(v: u32) E!u32 {
    const x = try z_call mid(v);
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, top, .{@as(u32, 5)});
    while (r1.state == .yielded) @resume(r1, .{});
    if ((r1.state.done catch 0) != 12) return error.Want12;
    const r2 = try @spawn(a, top, .{@as(u32, 0)});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != error.Bad) return error.WantBad;
}
