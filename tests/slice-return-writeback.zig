// [R3 graduated] A z_fn returns a slice and writes back to main's buffer (the write control for
// ret-slice-escape) --
// fill 99 and return; main verifies.

const std = @import("std");

z_fn fill_slice(buf: []u32) []u32 {
    @yield();
    for (buf) |*b| b.* = 99;
    return buf;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    const rt = try @spawn(gpa, fill_slice, .{&buf});
    while (@resume(rt) != 1) {}
    // the returned slice should point at main's buf (the write-back takes effect)
    const s = rt.result;
    if (s.len != 4) std.debug.panic("len want 4, got {d}", .{s.len});
    var ok = true;
    for (s) |v| {
        if (v != 99) ok = false;
    }
    if (!ok) std.debug.panic("fill failed: {d}{d}{d}{d}", .{ s[0], s[1], s[2], s[3] });
    if (buf[0] != 99 or buf[3] != 99) std.debug.panic("main buf not written", .{});
    std.debug.print("ok: slice write-back\n", .{});
}
