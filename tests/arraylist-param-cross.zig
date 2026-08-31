// 【R3 转正】ArrayList 作为 z_fn 参数（按值传，main 建好）跨挂起——
// sum=60。

const std = @import("std");

z_fn sum_list(list: std.ArrayList(u32)) u32 {
    @yield();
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
    while (@resume(rt) != 1) {}
    if (rt.result != 60) std.debug.panic("want 60, got {d}", .{rt.result});
    std.debug.print("ok: ArrayList param\n", .{});
}
