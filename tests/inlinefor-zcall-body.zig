const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// zcall inside an `inline for` body: unrolling leaves one call site per round and the
// accumulator crosses every suspend. Expect: 0*10+1*10+2*10+3*10 = 60.
zfn foo(item: u32) u32 {
    @yield();
    return item * 10;
}
zfn bar(item: u32) u32 {
    const v = zcall foo(item);
    return v;
}
zfn job() u32 {
    var res: u32 = 0;
    inline for ([_]u32{ 0, 1, 2, 3 }) |item| {
        res += zcall bar(item);
    }
    return res;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 60) {
        std.debug.print("FAIL probe-inline-for-zcall: got {d} want 60\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok probe-inline-for-zcall: {d}\n", .{got});
}
