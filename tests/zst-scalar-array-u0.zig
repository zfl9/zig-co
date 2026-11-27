// Zero-bit aggregate locals crossing a suspension. Expect: 1.
// `[1]u0`, `[0]u0` and `@Vector(0, u0)` have no bytes, but their element type is a zero-bit integer
// and their addresses are observable. The frame slot must keep its place across the resume, and
// lowering the slot type must not try to represent the `u0` child of a zero-length aggregate.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) u32 {
    var a: [1]u0 = .{0};
    var b: [0]u0 = .{};
    var v: @Vector(0, u0) = undefined;
    var c: [0]u0 = if (flag) .{} else .{};
    const before_a = @intFromPtr(&a);
    const before_b = @intFromPtr(&b);
    const before_v = @intFromPtr(&v);
    const before_c = @intFromPtr(&c);
    if (@sizeOf(@TypeOf(a)) != 0 or @sizeOf(@TypeOf(b)) != 0 or @sizeOf(@TypeOf(v)) != 0 or @sizeOf(@TypeOf(c)) != 0) return 0xdead;
    _ = @yield();
    a[0] = 0;
    b = .{};
    v = undefined;
    c = .{};
    if (@intFromPtr(&a) != before_a or @intFromPtr(&b) != before_b or @intFromPtr(&v) != before_v or @intFromPtr(&c) != before_c) return 0xdead;
    return 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
