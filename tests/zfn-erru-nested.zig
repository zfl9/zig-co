// Combined: error unions plus deep nesting (a zcall chain with the error propagating to the caller)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn leaf(n: u32) anyerror!u32 {
    _ = @yield();
    if (n > 20) return error.TooDeep;
    return n + 1;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn mid(n: u32) anyerror!u32 {
    const r = zcall leaf(n * 2);
    _ = zcall yield_leaf();
    return r;
}

zfn top(n: u32) anyerror!u32 {
    const r = zcall mid(n + 1);
    _ = zcall yield_leaf();
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // The success chain: top(0) -> mid(0+1=1) -> leaf(1*2=2) -> 2+1=3; after the return, each segment yields
    const task = try @spawn(alloc, top, .{0});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
        if (n > 10) return error.TooManyResumes;
    }
    if (task.state.done) |v| {
        if (v != 3) return error.NestedOkWant3;
    } else |_| {
        return error.NestedOkUnexpectedError;
    }
    // The error chain: top(30) -> mid(31*2=62) -> leaf(62>20) -> error.TooDeep propagates
    const t2 = try @spawn(alloc, top, .{30});
    defer t2.free(alloc);
    var m: u32 = 0;
    while (t2.state == .yielded) {
        @resume(t2, .{});
        m += 1;
        if (m > 10) return error.TooManyResumes2;
    }
    if (t2.state.done) |_| {
        return error.NestedErrExpectedError;
    } else |e| {
        if (e != error.TooDeep) return error.NestedErrWrongError;
    }
}
