const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Task pointers live in an array and the resumes read them out of it: a driver must not
// depend on the spawn chain being in scope (the zfn identity travels in the task head,
// because the same `@Task()` type is shared by every zfn of a given signature).
zfn worker(v: u32) u32 {
    @yield();
    return v + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t0 = try @spawn(a, worker, .{@as(u32, 0)});
    defer t0.free(a);
    const t1 = try @spawn(a, worker, .{@as(u32, 1)});
    defer t1.free(a);
    const TaskPtr = @TypeOf(t0);
    var tasks: [2]TaskPtr = undefined;
    tasks[0] = t0;
    tasks[1] = t1;
    var sum: u32 = 0;
    while (tasks[0].state == .yielded) @resume(tasks[0], {});
    sum += tasks[0].state.done;
    while (tasks[1].state == .yielded) @resume(tasks[1], {});
    sum += tasks[1].state.done;
    if (sum != 3) return error.Want3;
}
