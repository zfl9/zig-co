const std = @import("std");
// ArrayList append across a suspend (the list itself lives on the stack -- pointer stability is
// guaranteed by the allocator)
z_fn leaf(v: u32) u32 { @yield(); return v * 10; }
z_fn worker(alloc2: std.mem.Allocator) !u32 {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, z_call leaf(1));
    try list.append(alloc2, 2);
    @yield();
    try list.append(alloc2, z_call leaf(3));
    var sum: u32 = 0;
    for (list.items) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{alloc});
    while (@resume(rt) != 1) {}
    if (try rt.result != 42) @panic("want 42");
}
