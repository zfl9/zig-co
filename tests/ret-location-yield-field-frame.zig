// A struct-literal field initialized directly with `@yield()`: the return's ret_ptr field chain
// reaches the suspension, so the leaf's result location is `frame` (its own ret_frame_slot, copied to
// the hidden result at terminal ret_load) while the resume value itself stays direct. The outer
// worker still delegates its call result to the root's hidden result location. Expect Pair{42, 20}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { x: u32, y: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn leaf() Pair {
    return .{ .x = @yield(), .y = 20 };
}

zfn worker() Pair {
    return @as(Pair, zcall leaf());
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 42);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.x != 42 or t.state.done.y != 20) return error.Bad;
}
