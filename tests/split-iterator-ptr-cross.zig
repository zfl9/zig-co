// A `std.mem.splitScalar` iterator across a suspend: the iterator state (slice plus index) crosses
// segments and `it.next().?` snapshots through a field-call result. Expect 16 (1 * 10 + 1 + 1 * 5).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    const text = "a,b,c,d,e";
    var it = std.mem.splitScalar(u8, text, ',');
    const first = it.next().?;
    _ = it.next();
    _ = it.next();
    @yield();
    const nxt = it.next().?;
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
    }
    return @intCast(first.len * 10 + nxt.len + n * 5);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 16) {
        std.debug.print("FAIL split-iterator-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok split-iterator-cross: {d}\n", .{got});
}
