// The state a drive runs under, read from inside the zfn itself.
//
// The direct placement of a yield's resume value reads the payload in place, which is sound only
// while `.resuming` and its payload stay valid for the whole drive. An implementation that consumed
// the argument at the yield and switched the tag back to the first-drive state would pass every other
// test in the corpus, so this pin reads the tag from inside the running zfn: `@task()` names the
// zfn's own task on every drive, and the zfn refuses to finish unless the first drive sees
// `.spawning` and every resumed drive still sees `.resuming` after its `@yield` returned.
//
// Expect: 42. A tag that moved would return 43, 44 or 45 instead, so the driver's value check reports
// exactly which read disagreed.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn probe() u32 {
    var mismatch: u32 = 0;
    switch (@task().state) {
        .spawning => {},
        else => mismatch = 1,
    }
    _ = @yield();
    switch (@task().state) {
        .resuming => {},
        else => mismatch = 2,
    }
    _ = @yield();
    switch (@task().state) {
        .resuming => {},
        else => mismatch = 3,
    }
    return mismatch + 42;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), probe, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 42) return error.StateDuringRunWant42;
}
