// ArrayList as a zfn parameter (passed by value, built in main) across a suspend --
// sum=60.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn sum_list(list: std.ArrayList(u32)) u32 {
    _ = @yield();
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    try list.append(gpa, 30);
    const task = try @spawn(gpa, sum_list, .{list});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 60) return error.Want60;
    std.debug.print("ok: ArrayList param\n", .{});
}
