// Combined: try unwrapping an error-union zcall result plus a cross-suspend use (an idiomatic Zig
// construct).
// The unwrapped try payload crosses multiple segments (two @yields) -- a supported path (measured passing).
// Note: combining two try-unwrapped results across segments is a known boundary (a Liveness crash
// from an unlowered z instruction; see progress).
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
zfn chef(n: u32) anyerror!u32 {
    const a = try zcall maybe(n);
    _ = zcall yield_leaf();
    _ = zcall yield_leaf();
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
    // chef(5): a = maybe(5) = 10, used across two @yields
    if ((try task.state.done) != 10) return error.Want10;
}
