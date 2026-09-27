// The user data field belongs to the user: the guard that reserves the head's other five fields has to
// leave it writable, from inside the actor and from a driver holding the task pointer. The actor adds
// each resume value to it, and the driver rewrites it in between, so the final result proves that both
// sides address the same head and that the value survives the frame round trip.

const std = @import("std");
pub const ztask_traits = struct {
    counter: u32 = 0,
    pub const Result = u32;
    pub const ResumeArg = u32;
};

z_fn count() u32 {
    const first = @yield();
    @task().ctx.counter += first;
    const second = @yield();
    @task().ctx.counter += second;
    return @task().ctx.counter;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, count, .{});
    if (rt.ctx.counter != 0) return error.UserdataNotDefault;
    @resume(rt, 5);
    if (rt.state != .yielded) return error.NotYielded;
    if (rt.ctx.counter != 5) return error.UserdataLostAcrossResume;
    rt.ctx.counter = 100; // the driver's own write: same field, same head
    @resume(rt, 1);
    switch (rt.state) {
        .done => |rv| {
            if (rv != 101) return error.BadValue;
        },
        else => return error.NotDone,
    }
}
