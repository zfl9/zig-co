// [V80 graduated] A comptime-foldable array length ([blen(4)]u32) across a suspend:
// zirLenLazy gains the official block_comptime evaluation branch (resolveInlineBody, the same mechanism as B3
// generic instantiation), so the length is treated like the literal [8]u32; on evaluation failure
// or a non-integer
// value it degrades to the original reject path.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A compile-time-evaluated array length (blen(4)) across a suspend.
// Expect: 42.
fn blen(n: u32) u32 { return n * 2; }
z_fn job() u32 {
    var buf: [blen(4)]u32 = [_]u32{0} ** 8;
    buf[3] = 42;
    _ = @yield();
    return buf[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-len-array-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-len-array-cross: {d}\n", .{got});
}

