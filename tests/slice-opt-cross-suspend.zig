const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = usize;
    pub const ResumeArg = struct {};
};
// slice / optional written across a suspend and read back: optLen half via @spawn,
// u8 fill half via z_call from a call-flavor root (gate-free as a callee; the u8 sum
// widens to the usize ResultType at the root).
// Coverage: mismatch-R siblings under one ResultType, both paths.
z_fn fill(s: []u8, v: u8) u8 {
    _ = @yield();
    for (s) |*b| b.* = v;
    _ = @yield();
    var sum: u8 = 0;
    for (s) |b| sum +%= b;
    return sum;
}
z_fn optLen(s: ?[]const u8) usize {
    _ = @yield();
    if (s) |v| return v.len;
    return 0;
}
var buf_storage: [4]u8 = .{ 0, 0, 0, 0 };
z_fn root() usize {
    const f = z_call fill(buf_storage[0..], @as(u8, 3));
    return @as(usize, f);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, root, .{});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 12) return error.FillWant12;
    for (buf_storage) |b| if (b != 3) return error.BufBad;
    const r2 = try @spawn(a, optLen, .{@as(?[]const u8, "hi")});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 2) return error.OptWant2;
    const r3 = try @spawn(a, optLen, .{@as(?[]const u8, null)});
    while (r3.state == .yielded) @resume(r3, .{});
    if (r3.state.done != 0) return error.NullWant0;
}
