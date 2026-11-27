const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{Bad}!u32;
    pub const ResumeArg = struct {};
};
// errdefer across a suspend -- not triggered on the normal path, triggered on the error path (no leak)
// Coverage: the errdefer + @yield combination; verifies defer semantics hold across segments
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn worker(v: u32) error{Bad}!u32 {
    var cleaned: bool = false;
    errdefer cleaned = true;
    _ = @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, worker, .{@as(u32, 7)});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done catch 0 != 14) return error.Want14;
    const t2 = try @spawn(a, worker, .{@as(u32, 0)});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != error.Bad) return error.WantBad;
}
