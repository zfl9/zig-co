const std = @import("std");
// V72 转正：threadlocal var 跨挂起——TLS 变量写、挂起、改写、读回。
// TLS 不参与帧提升（globals 语义），跨挂起天然安全。
threadlocal var tls_counter: u32 = 0;
z_fn job() u32 {
    tls_counter = 7;
    @yield();
    tls_counter += 1;
    return tls_counter;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 8) { std.debug.print("FAIL threadlocal-cross: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok threadlocal-cross: {d}\n", .{rt.result});
}
