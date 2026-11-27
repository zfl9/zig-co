// A `zcall ... catch` whose fallback is a general expression (`catch |err| if (...) a else b`).
// The constant fallback (`catch 7`, in zfn-const-catch.zig) always compiled; this shape used to
// need the call site hoisted out of the catch container, so it was staged as the boundary z instruction
// in tests-probe/. The error arm takes arbitrary pure value code now, which is why the z instruction
// graduated: the call stays where the source puts it and the fallback computes in the arm.
// Expect: link succeeds, RUN=0; worker(77): maybe(77) = error.TooBig -> v = 111 -> 112.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const E = error{ TooBig, TooSmall };

zfn maybe(v: u32) E!u32 {
    _ = @yield();
    if (v > 10) return error.TooBig;
    return v;
}

zfn yield_leaf() void {
    _ = @yield();
}

zfn worker(n: u32) u32 {
    const v = zcall maybe(n) catch |err| (if (err == error.TooBig) @as(u32, 111) else 0);
    _ = zcall yield_leaf();
    return v + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 77)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // worker(77): maybe(77) = error.TooBig -> v = 111 -> 112
    if (task.state.done != 112) return error.Want112;
}
