// Expect: link succeeds + RUN=0. An `inline fn` helper carries its spawn/resume/cancel z instructions
// into the caller's AIR, inside a `dbg_inline_block` body: the z instruction search, the locate walk
// and the constant tripwire all have to read that body slot, otherwise the caller fails with
// an unlowered z instruction that names an internal tag instead of compiling the helper like a
// handwritten one.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn counter(steps: u32) u32 {
    var i: u32 = 0;
    while (i < steps) : (i += 1) _ = @yield();
    return steps;
}

zfn cancellable() u32 {
    _ = @yield();
    if (@task().canceling) return 0;
    return 7;
}

inline fn drive_counter(alloc: std.mem.Allocator, steps: u32) !u32 {
    const task = try @spawn(alloc, counter, .{steps});
    defer task.free(alloc);
    var drives: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        drives += 1;
    }
    if (task.state.done != steps) return error.WrongState;
    return drives;
}

inline fn cancel_mid_flight(alloc: std.mem.Allocator) !bool {
    const task = try @spawn(alloc, cancellable, .{});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    return task.state == .canceled;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // Spawning drives the first segment: a leaf that never yields is already done, and each
    // further yield costs exactly one resume.
    const cold = try drive_counter(alloc, 0);
    var warm: u32 = 0;
    var steps: u32 = 2;
    while (steps <= 3) : (steps += 1) warm += try drive_counter(alloc, steps);
    const canceled = try cancel_mid_flight(alloc);
    std.debug.print("cold={d} warm={d} canceled={}\n", .{ cold, warm, canceled });
    if (cold != 0 or warm != 5 or !canceled) return error.ValueMismatch;
}
