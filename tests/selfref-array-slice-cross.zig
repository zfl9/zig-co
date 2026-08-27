const std = @import("std");
// V72 转正：局部数组元素互指 + slice 中转跨挂起——s[0].link.?.val=3
// （arr[2]）、链二跳 link.?.link.?.val=20（arr[1] 挂起后改写）。
// slice 基址与元素指针同帧内寻址，跨挂起一致。
const N = struct { val: u32, link: ?*N = null };
z_fn job() u32 {
    var arr = [3]N{ N{ .val = 1 }, N{ .val = 2 }, N{ .val = 3 } };
    arr[0].link = &arr[2];
    arr[2].link = &arr[1];
    const s: []N = &arr;
    @yield();
    arr[1].val = 20;
    return s[0].link.?.val * 100 + s[0].link.?.link.?.val;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 320) { std.debug.print("FAIL selfref-slice: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok selfref-slice: {d}\n", .{rt.result});
}
