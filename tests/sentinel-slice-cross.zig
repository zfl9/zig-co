const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A sentinel slice field ([:0]const u8) across a suspend: len plus element reads.
// Expect: 144 (5*8+104).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const S = struct { name: [:0]const u8 };
zfn job() u32 {
    const s: S = .{ .name = "hello" };
    const n: u32 = @intCast(s.name.len);
    _ = @yield();
    return n * 8 + s.name[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const rt = try @spawn(gpa.allocator(), job, .{});
    defer rt.free(gpa.allocator());
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 144) {
        std.debug.print("FAIL sentinel-slice-cross: got {d} want 144\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok sentinel-slice-cross: {d}\n", .{got});
}
