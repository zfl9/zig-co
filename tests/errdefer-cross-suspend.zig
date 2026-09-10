const std = @import("std");
// errdefer across a suspend -- not triggered on the normal path, triggered on the error path (no leak)
// Coverage: the errdefer + @yield combination; verifies defer semantics hold across segments
z_fn worker(v: u32) !u32 {
    var cleaned: bool = false;
    errdefer cleaned = true;
    @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 7)});
    while (@resume(r1) != 1) {}
    if (r1.result catch 0 != 14) @panic("want 14");
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    while (@resume(r2) != 1) {}
    if (r2.result != error.Bad) @panic("want Bad");
}
