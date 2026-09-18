// [R3 graduated] ArrayList as a z_fn parameter (passed by value, built in main) across a suspend --
// sum=60.

const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn sum_list(list: std.ArrayList(u32)) u32 {
    _ = @yield();
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    try list.append(gpa, 30);
    const rt = try @spawn(gpa, sum_list, .{list});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 60) return error.Want60;
    std.debug.print("ok: ArrayList param\n", .{});
}
