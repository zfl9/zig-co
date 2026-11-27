const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A zero-sized local that declares an alignment above its type's, placed between two value locals
// whose checksum must survive a suspend. The slot owns no bytes but pins an observable address, so
// the frame layout has to honor the declared alignment for its position; a layout that skipped
// zero-bit fields before reading their alignment would under-size the frame and misplace every
// field after it (the LLVM struct already pads). Expect: 0x33333336.
zfn job() u32 {
    var a: u32 = 0x11111111;
    var z: [0]u8 align(64) = .{};
    var b: u32 = 0x22222222;
    const za = @intFromPtr(&z);
    _ = @yield();
    if (@intFromPtr(&z) != za or za % 64 != 0) {
        std.debug.print("FAIL frame-align-zero-sized-cross: address moved or misaligned\n", .{});
        return 0xdead;
    }
    a +%= 1;
    b +%= 2;
    return a +% b;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    // The frame holds pc(u8) + a(u32) + z([0]u8, align 64, no bytes) + b(u32) + a usize
    // spill. Honoring z's declared alignment pads the frame to 128 bytes; the head (24 for this
    // Result=u32 shape) is padded to the frame alignment (64), so the one allocation is 64 + 128 = 192.
    // A layout that skipped zero-bit fields before reading their alignment sized the frame
    // at 24 (allocation 88) while LLVM laid out 128 -- under-allocation a tight allocator
    // would turn into corruption. This pins the size, like task-head-layout pins the head.
    if (task.alloc_align != 64 or task.alloc_size != 192) {
        std.debug.print("FAIL frame-align-zero-sized-cross: alloc_align={d} alloc_size={d} want 64/192\n", .{ task.alloc_align, task.alloc_size });
        return error.BadAllocSize;
    }
    const got: u32 = task.state.done;
    if (got != 0x33333336) {
        std.debug.print("FAIL frame-align-zero-sized-cross: got {x} want 33333336\n", .{got});
        return error.BadResult;
    }
    std.debug.print("ok frame-align-zero-sized-cross: zero-sized aligned slot kept its place\n", .{});
}
