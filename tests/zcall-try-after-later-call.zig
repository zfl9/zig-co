// The `try` that unwraps a zcall result sits after another suspension, so the zcall result itself
// crosses that suspension: the pair of stand-ins that replaces the `try` reads it there. The result
// must take the frame slot (`call-result-placement` reports `frame=1`, pinned by gate
// `placement-reach`) -- a stack alloca is reissued every drive, so the callee's earlier write would be
// gone. The value assertion is the harness guard; a reissued stack alloca may still hold the callee's
// bytes, so the placement itself is pinned by that count line, not by the read.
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

zfn yield_leaf() void {
    _ = @yield();
}

zfn chef(n: u32) anyerror!u32 {
    const e = zcall maybe(n);
    _ = zcall yield_leaf();
    const a = try e;
    return a;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, chef, .{5});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
        if (n > 8) return error.TooManyResumes;
    }
    if ((try task.state.done) != 10) return error.Want10;
}
