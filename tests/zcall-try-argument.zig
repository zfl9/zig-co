// A `try` used as a zcall argument: the try instruction's own value is the payload read the pass
// substitutes for every use, and the call site keeps its arguments in a copy made before that
// rewrite. Both the live argument table and the copy therefore have to end up naming the payload
// read, or the child frame is filled from an instruction the flat body never lays down.
// Expect: link succeeds, RUN=0; the caller returns (7 + 1) + 3 == 11.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn fallible() !u32 {
    return 7;
}

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

zfn worker(n: u32) u32 {
    const r = zcall leaf(try fallible());
    return r + n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 3)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 11) return error.Want11;
}
