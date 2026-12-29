// Expect: link succeeds, RUN=0 (compositor plus literal resume/cancel over the whole chain).
// Path: an anonymous struct literal passed straight to @resume/@cancel (z_resume_arg_ty as rl);
// main spawns compositor,
// resume drives compositor zcall -> leaf, cancel on the same chain; fd passes through zcall with no
// arguments (compositor forwards without arguments).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = struct {
        fd: u32,
    };
};

zfn leaf() void {
    _ = @yield();
    _ = @yield();
}

zfn compositor() void {
    zcall leaf();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    @resume(t, .{ .fd = 41 });
    // Guard (the drive entry requires state==.yielded): the leaf yields twice -- spawn stops at yield1,
    // the first resume runs seg1 and stops at yield2 (still yielded), the nested @cancel drive is legal,
    // runs seg2 to done plus canceling -> .canceled (the same two-yield structure as `tests/cancel-minimal.zig`).
    @cancel(t, .{ .fd = 0 });
}
