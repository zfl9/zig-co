const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [item 24 remainder] An error-union value crossing a z_call station rather than a plain @yield. The
// graduated siblings all exercise the leaf road, so this pins the compositor road for the same type
// family: the snapshot has to survive the site's frame slot and the resume edge, and the stale-read
// answer (+100) is distinct from the correct one.
z_fn child(x: u32) u32 {
    _ = @yield();
    return x + 1;
}
z_fn job() u32 {
    var p: error{Bad}!u32 = 41;
    const q = p;
    p = error.Bad;
    const r = z_call child(0);
    const got = q catch 99;
    return got + r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL erru-station-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-station-cross: {d}\n", .{got});
}
