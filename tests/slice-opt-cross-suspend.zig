const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = usize;
    pub const ResumeArg = struct {};
};
// slice / optional written across a suspend and read back: optLen half via @spawn,
// u8 fill half via zcall from a call-flavor root (gate-free as a callee; the u8 sum
// widens to the usize Result at the root).
// Coverage: mismatch-R siblings under one Result, both paths.
zfn fill(s: []u8, v: u8) u8 {
    _ = @yield();
    for (s) |*b| b.* = v;
    _ = @yield();
    var sum: u8 = 0;
    for (s) |b| sum +%= b;
    return sum;
}
zfn optLen(s: ?[]const u8) usize {
    _ = @yield();
    if (s) |v| return v.len;
    return 0;
}
var buf_storage: [4]u8 = .{ 0, 0, 0, 0 };
zfn root() usize {
    const f = zcall fill(buf_storage[0..], @as(u8, 3));
    return @as(usize, f);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, root, .{});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 12) return error.FillWant12;
    for (buf_storage) |b| if (b != 3) return error.BufBad;
    const t2 = try @spawn(a, optLen, .{@as(?[]const u8, "hi")});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 2) return error.OptWant2;
    const t3 = try @spawn(a, optLen, .{@as(?[]const u8, null)});
    defer t3.free(a);
    while (t3.state == .yielded) @resume(t3, .{});
    if (t3.state.done != 0) return error.NullWant0;
}
