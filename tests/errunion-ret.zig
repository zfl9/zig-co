// Boundary survey bnd-errunion-ret: a zfn returning an error union (try plus an error return path).
// Conclusion (2026-09-05): Sema passes it in one go (error-union zfn plus Result checking
// reject nothing);
// the reject point is only in the pass (zcall whole-function TODO). PASS after keep-body (the
// error return goes through the ret rewrite done path).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp(v: u32) anyerror!u32 {
    zcall leaf(v);
    if (v == 0) return error.Zero;
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            const x = v catch 999;
            if (x != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
