// A root composite result whose result location is direct has its field writes target the caller's
// hidden result location, which is `task.state.done`: it shares union bytes with `state.resuming`.
// The resume value is snapshotted at the yield continuation before the first result field store,
// so writing `.a` cannot clobber the `.b` value the resumed drive still needs. Expect Pair{0x11223344, 42}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn worker() Pair {
    const v = @yield();
    return .{ .a = 0x11223344, .b = v };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 42);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 0x11223344) return error.BadA;
    if (t.state.done.b != 42) return error.BadB;
}
