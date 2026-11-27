// Two try-unwrapped results combined across segments: two try z_calls in the same segment,
// with return a+b crossing a suspend.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() anyerror!u32 {
    const a = try zcall maybe(1);
    const b = try zcall maybe(2);
    _ = zcall yield_leaf();
    return a + b;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
        if (n > 8) return error.TooManyResumes;
    }
    // a=2, b=4 -> 6
    if ((try task.state.done) != 6) return error.Want6;
}
