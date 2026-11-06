// error: z lowering pass could not lower this @spawn: the allocation needs 65536-byte alignment; the task head's alloc_align field is a u16, whose largest power-of-two alignment is 32768 bytes
// A 64 KiB-aligned local forces a 64 KiB frame alignment. `alloc_align` is a u16 storing bytes, and
// the largest power of two that fits is 32768, so this @spawn is refused while the frame is still
// a compile-time shape. The refusal is the allocation's analogue of FrameTooLarge: the user can
// avoid it by lowering the local's declared alignment to 32768 or below. The cap is checked before
// the frame offset is derived and before the head store would need an @intCast, so no truncation
// or run-time trap is reachable.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Wide = struct { x: u32 align(65536) };

zfn worker(seed: u32) u32 {
    var buf: Wide = .{ .x = seed };
    _ = @yield();
    buf.x +%= 1;
    return buf.x;
}

pub fn main() !void {
    const alloc = std.heap.smp_allocator;
    const task = try @spawn(alloc, worker, .{7});
    while (task.state == .yielded) @resume(task, .{});
    task.free(alloc);
}
