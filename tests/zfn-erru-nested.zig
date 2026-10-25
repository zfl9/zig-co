// Combined: error unions plus deep nesting (a z_call chain with the error propagating to the parent)
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(n: u32) anyerror!u32 {
    _ = @yield();
    if (n > 20) return error.TooDeep;
    return n + 1;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn mid(n: u32) anyerror!u32 {
    const r = z_call leaf(n * 2);
    _ = z_call yield_leaf();
    return r;
}

z_fn top(n: u32) anyerror!u32 {
    const r = z_call mid(n + 1);
    _ = z_call yield_leaf();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // The success chain: top(0) -> mid(0+1=1) -> leaf(1*2=2) -> 2+1=3; after the return, each segment yields
    const rt = try @spawn(alloc, top, .{0});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 10) return error.TooManyResumes;
    }
    if (rt.state.done) |v| {
        if (v != 3) return error.NestedOkWant3;
    } else |_| {
        return error.NestedOkUnexpectedError;
    }
    // The error chain: top(30) -> mid(31*2=62) -> leaf(62>20) -> error.TooDeep propagates
    const rt2 = try @spawn(alloc, top, .{30});
    var m: u32 = 0;
    while (rt2.state == .yielded) {
        @resume(rt2, .{});
        m += 1;
        if (m > 10) return error.TooManyResumes2;
    }
    if (rt2.state.done) |_| {
        return error.NestedErrExpectedError;
    } else |e| {
        if (e != error.TooDeep) return error.NestedErrWrongError;
    }
}
