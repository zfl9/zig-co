// The task head publishes the two payload types the compiler derived from `ZContext`:
// `@Task().Result` is `ZContext.Result` (or void) and `@Task().ResumeArg` is
// `ZContext.ResumeArg` (or void). They are the field types of `state`, not a parallel copy,
// so library code can compare them with its own callback signature at compile time and
// refuse a root context that disagrees (lib/task-types.zig does exactly that).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const TaskTypes = @import("lib/task-types.zig");

pub const ZContext = struct {
    pub const Result = TaskTypes.Result;
    pub const ResumeArg = TaskTypes.ResumeArg;
};

zfn worker(start: u32) TaskTypes.Result {
    const addend: TaskTypes.ResumeArg = @yield();
    return start + @as(u32, @intCast(addend));
}

fn checkTypeDecls() void {
    comptime {
        const Head = @Task();
        const State = @FieldType(Head, "state");
        if (Head.Result != ZContext.Result) @compileError("@Task().Result disagrees with ZContext.Result");
        if (Head.ResumeArg != TaskTypes.ResumeArg) @compileError("@Task().ResumeArg disagrees with the library callback argument");
        if (Head.Result != @FieldType(State, "done")) @compileError("@Task().Result disagrees with the .done payload");
        if (Head.ResumeArg != @FieldType(State, "resuming")) @compileError("@Task().ResumeArg disagrees with the .resuming payload");
    }
}

pub fn main() !void {
    TaskTypes.requireTaskTypes();
    checkTypeDecls();

    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{11});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, @as(TaskTypes.ResumeArg, 31));
    if (task.state.done != 42) return error.Want42;
}
