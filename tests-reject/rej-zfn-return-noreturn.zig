// error: zfn return type must be able to hold a value, found 'noreturn'
// note: the head's 'state.done' payload must hold a value a caller reads back, and this type has none
// A task's result is written into the head at completion, so a zfn whose body cannot return can never
// fill it: the task would never enter a terminal state, and only a terminal task may be freed
// (`Task.free` asserts `.done` or `.canceled`). The substitute is `void`: the same never-returning
// body shape, but it can return when it observes `@task().canceling`, so the task stays cancellable
// and releasable.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = noreturn;
    pub const ResumeArg = struct {};
};

zfn worker() noreturn {
    _ = @yield();
    unreachable;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    _ = t;
}
