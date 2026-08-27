const std = @import("std");
// V72 转正：自引用 struct 跨挂起（n.next = &n）——帧提升机制下 local
// alloc 本就分配在帧槽，&n 取的是帧内地址，挂起/重放后指针稳定有效。
// 实测：挂起后写 n.val=9，n.next.?.val 读回 9（非旧拷贝 5）。
const Node = struct {
    val: u32,
    next: ?*Node = null,
};
z_fn job() u32 {
    var n = Node{ .val = 5 };
    n.next = &n;
    @yield();
    n.val = 9;
    return n.next.?.val;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) { std.debug.print("FAIL selfref-ptr: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok selfref-ptr: {d}\n", .{rt.result});
}
