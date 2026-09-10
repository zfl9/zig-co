// [R3 graduated] The complete error-union chain -- a z_fn returning an error set, nested try propagation,
// and the caller's catch across a suspend (success 51 / error NotFound).

const std = @import("std");

const E = error{ NotFound, Timeout };

z_fn fetch(id: u32) E!u32 {
    @yield();
    if (id == 0) return error.NotFound;
    return id * 10;
}

z_fn handler(id: u32) E!u32 {
    @yield();
    const v = try z_call fetch(id);  // error propagation
    return v + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // Scenario A: the success path
    const ra = try @spawn(gpa, handler, .{5});
    while (@resume(ra) != 1) {}
    const va: u32 = try ra.result;
    if (va != 51) std.debug.panic("A want 51, got {d}", .{va});
    // Scenario B: the error path (id=0 -> NotFound propagates)
    const rb = try @spawn(gpa, handler, .{0});
    while (@resume(rb) != 1) {}
    const vb = rb.result catch |err| blk: {
        if (err != error.NotFound) std.debug.panic("B want NotFound, got {s}", .{@errorName(err)});
        break :blk 0;
    };
    if (vb != 0) std.debug.panic("B want 0, got {d}", .{vb});
    std.debug.print("ok: error union chain\n", .{});
}
