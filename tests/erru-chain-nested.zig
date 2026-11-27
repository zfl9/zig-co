// The complete error-union chain -- a zfn returning an error set, nested try propagation,
// and the caller's catch across a suspend (success 51 / error NotFound).

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};

const E = error{ NotFound, Timeout };

zfn fetch(id: u32) E!u32 {
    _ = @yield();
    if (id == 0) return error.NotFound;
    return id * 10;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn handler(id: u32) E!u32 {
    _ = zcall yield_leaf();
    const v = try zcall fetch(id); // error propagation
    return v + 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    // Scenario A: the success path
    const ra = try @spawn(gpa, handler, .{5});
    defer ra.free(gpa);
    while (ra.state == .yielded) @resume(ra, .{});
    const va: u32 = try ra.state.done;
    if (va != 51) return error.AWant51;
    // Scenario B: the error path (id=0 -> NotFound propagates)
    const rb = try @spawn(gpa, handler, .{0});
    defer rb.free(gpa);
    while (rb.state == .yielded) @resume(rb, .{});
    const vb = rb.state.done catch |err| blk: {
        if (err != error.NotFound) return error.BWantNotFound;
        break :blk 0;
    };
    if (vb != 0) return error.BWant0;
    std.debug.print("ok: error union chain\n", .{});
}
