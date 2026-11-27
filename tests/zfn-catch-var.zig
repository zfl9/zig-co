// An explicit var binding of a catch-unwrapped result plus a cross-suspend use
// (it was once wrongly rejected: the block def_seq was recorded at the wrong time; now def_seq =
// the moment the result is born = supported)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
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
zfn chef(n: u32) u32 {
    var b: u32 = zcall maybe(n + 100) catch 7;
    b *= 1; // var needs one mutation (Zig semantics)
    _ = zcall yield_leaf();
    return b;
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
        if (n > 5) return error.TooManyResumes;
    }
    // maybe(105) errors -> catch 7
    if (task.state.done != 7) return error.Want7;
}
