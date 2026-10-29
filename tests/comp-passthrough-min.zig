// Expect: link succeeds, RUN=0 (the minimal compositor pure-forwarding ring: drive -> leaf yield ->
// resume chain -> done).
const std = @import("std");

zfn leaf(a: u32) void {
    _ = a;
    @yield();
}

zfn comp() void {
    zcall leaf(41);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
