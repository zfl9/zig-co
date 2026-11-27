const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @bitReverse(u8) + @byteSwap(u16) across a suspend.
// Expect: 8020 (8*1000 + 0x12).

zfn job() u32 {
    const a: u8 = @bitReverse(@as(u8, 0b0001_0000));
    const b: u16 = @byteSwap(@as(u16, 0x1234));
    @yield();
    return @as(u32, a) * 1000 + (b & 0xFF) + 2;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 8020) {
        std.debug.print("FAIL bitrev-byteswap-cross: got {d} want 8020\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok bitrev-byteswap-cross: {d}\n", .{got});
}
