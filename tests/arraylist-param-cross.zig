// ArrayList as a zfn parameter (passed by value, built in main) across a suspend --
// sum=60.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn sum_list(list: std.ArrayList(u32)) u32 {
    @yield();
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(alloc);
    try list.append(alloc, 10);
    try list.append(alloc, 20);
    try list.append(alloc, 30);
    const task = try @spawn(alloc, sum_list, .{list});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 60) return error.Want60;
    std.debug.print("ok: ArrayList param\n", .{});
}
