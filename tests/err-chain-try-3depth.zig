const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};
// Error union try chain across three zcall levels plus suspends
const E = error{ Bad, Oom };

zfn leaf(v: u32) E!u32 {
    _ = @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn mid(v: u32) E!u32 {
    const x = try zcall leaf(v);
    _ = zcall yield_leaf();
    return x + 1;
}
zfn top(v: u32) E!u32 {
    const x = try zcall mid(v);
    return x + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r1 = try @spawn(a, top, .{@as(u32, 5)});
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if ((r1.state.done catch 0) != 12) return error.Want12;
    const r2 = try @spawn(a, top, .{@as(u32, 0)});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != error.Bad) return error.WantBad;
}
