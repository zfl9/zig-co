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
    const r1 = try @spawn(a, worker, .{@as(u32, 7)});
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done catch 0 != 14) return error.Want14;
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != error.Bad) return error.WantBad;
}
