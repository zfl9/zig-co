const std = @import("std");
// V72 graduated: two local structs pointing at each other (a.peer=&b; b.peer=&a) across a suspend
// -- reading the
// bidirectional chain back gives a.peer.?.tag * 100 + a.peer.?.peer.?.tag = 22/11.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const N = struct {
    tag: u32,
    peer: ?*N = null,
};
z_fn job() u32 {
    var a = N{ .tag = 10 };
    var b = N{ .tag = 20 };
    a.peer = &b;
    b.peer = &a;
    _ = @yield();
    a.tag = 11;
    b.tag = 22;
    return a.peer.?.tag * 100 + a.peer.?.peer.?.tag;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 2211) {
        std.debug.print("FAIL selfref-pair: {d}\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok selfref-pair: {d}\n", .{rt.state.done});
}
