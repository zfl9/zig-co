const std = @import("std");
// V72 graduated: a threadlocal var across a suspend -- write the TLS variable, suspend, rewrite, read back.
// TLS does not participate in frame promotion (globals semantics), so it is naturally safe across suspends.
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
