// error: cannot assign to @Task().canceling: the head field is reserved (only userdata is user writable)
// The cancel flag is part of the drive protocol: the driver sets it and the actor reads it, so a user
// store either fakes a cancel request or drops a real one. Reads stay legal -- sensing
// `@task().canceling` is how an actor cooperates with cancelling.
const std = @import("std");
pub const ztask_traits = struct { pub const Result = u32; };

z_fn actor() u32 {
    _ = @yield();
    @task().canceling = true;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), actor, .{});
}
