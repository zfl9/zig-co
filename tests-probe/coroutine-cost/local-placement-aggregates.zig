// [coroutine cost: local placement] Scalar vs struct local used before the suspension: the 1853d5ab
// reading kept the field-accessed aggregate in the frame under the old address_outlives_run rule;
// the current LocalAddress.Flow keeps a same-segment field access on the stack.
// Run: ./work/suites/run-coroutine-cost.sh local-placement
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §6.5.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const S = struct { a: u64, b: u64, c: u64, d: u64 };
zfn scalar(seed: u32) u32 {
    var x: u64 = seed;
    x += 1;
    const v: u32 = @intCast(x & 0xff);
    _ = @yield();
    return v;
}
zfn aggregate(seed: u32) u32 {
    var s: S = .{ .a = seed, .b = 2, .c = 3, .d = 4 };
    s.a += 1;
    const v: u32 = @intCast(s.a & 0xff);
    _ = @yield();
    return v;
}
zfn buffer(seed: u32) u32 {
    var buf: [1024]u8 = undefined;
    buf[0] = @intCast(seed);
    const v: u32 = buf[0];
    _ = @yield();
    return v;
}
zfn buffer_cross(seed: u32) u32 {
    var buf: [1024]u8 = undefined;
    buf[0] = @intCast(seed);
    _ = @yield();
    return buf[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    const a = try @spawn(alloc, scalar, .{7});
    const b = try @spawn(alloc, aggregate, .{7});
    const c = try @spawn(alloc, buffer, .{7});
    const d = try @spawn(alloc, buffer_cross, .{7});
    std.debug.print("scalar={d} aggregate={d} buffer={d} buffer_cross={d}\n", .{ a.alloc_size, b.alloc_size, c.alloc_size, d.alloc_size });
    for ([_]*@Task(){ a, b, c, d }) |t| {
        while (t.state == .yielded) @resume(t, .{});
        t.free(alloc);
    }
}
