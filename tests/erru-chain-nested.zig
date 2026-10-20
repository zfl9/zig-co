// The complete error-union chain -- a z_fn returning an error set, nested try propagation,
// and the caller's catch across a suspend (success 51 / error NotFound).

const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};

const E = error{ NotFound, Timeout };

z_fn fetch(id: u32) E!u32 {
    _ = @yield();
    if (id == 0) return error.NotFound;
    return id * 10;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn handler(id: u32) E!u32 {
    _ = z_call yield_leaf();
    const v = try z_call fetch(id);  // error propagation
    return v + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // Scenario A: the success path
    const ra = try @spawn(gpa, handler, .{5});
    while (ra.state == .yielded) @resume(ra, .{});
    const va: u32 = try ra.state.done;
    if (va != 51) return error.AWant51;
    // Scenario B: the error path (id=0 -> NotFound propagates)
    const rb = try @spawn(gpa, handler, .{0});
    while (rb.state == .yielded) @resume(rb, .{});
    const vb = rb.state.done catch |err| blk: {
        if (err != error.NotFound) return error.BWantNotFound;
        break :blk 0;
    };
    if (vb != 0) return error.BWant0;
    std.debug.print("ok: error union chain\n", .{});
}
