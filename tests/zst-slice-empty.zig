// A slice whose element type is zero-sized. Expect: 3. The slice itself has runtime bits (pointer
// and length), while each element has none; this pins the aggregate/slice path around ZST elements.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(s: []const Empty) u32 {
    _ = @yield();
    return @intCast(s.len);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const items = [_]Empty{ .{}, .{}, .{} };
    const t = try @spawn(a, f, .{items[0..]});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 3) return error.BadResult,
        else => return error.NotDone,
    }
}
