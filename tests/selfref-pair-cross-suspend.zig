const std = @import("std");
// V72 转正：双局部 struct 互指（a.peer=&b; b.peer=&a）跨挂起——双向
// 链读回 a.peer.?.tag * 100 + a.peer.?.peer.?.tag = 22/11。
const N = struct {
    tag: u32,
    peer: ?*N = null,
};
z_fn job() u32 {
    var a = N{ .tag = 10 };
    var b = N{ .tag = 20 };
    a.peer = &b;
    b.peer = &a;
    @yield();
    a.tag = 11;
    b.tag = 22;
    return a.peer.?.tag * 100 + a.peer.?.peer.?.tag;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 2211) { std.debug.print("FAIL selfref-pair: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok selfref-pair: {d}\n", .{rt.result});
}
