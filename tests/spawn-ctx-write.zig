// The ctx field belongs to the user: the guard that reserves the head's other five fields has to
// leave it writable, from inside the zfn and from a driver holding the task pointer. The zfn adds
// each resume value to it, and the driver rewrites it in between, so the final result proves that both
// sides address the same head and that the value survives the frame round trip.

const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    counter: u32 = 0,
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn count() u32 {
    const first = @yield();
    @task().ctx.counter += first;
    const second = @yield();
    @task().ctx.counter += second;
    return @task().ctx.counter;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, count, .{});
    defer settle_and_free(task, gpa);
    if (task.ctx.counter != 0) return error.CtxNotDefault;
    @resume(task, 5);
    if (task.state != .yielded) return error.NotYielded;
    if (task.ctx.counter != 5) return error.CtxLostAcrossResume;
    task.ctx.counter = 100; // the driver's own write: same field, same head
    @resume(task, 1);
    switch (task.state) {
        .done => |rv| {
            if (rv != 101) return error.BadValue;
        },
        else => return error.NotDone,
    }
}
