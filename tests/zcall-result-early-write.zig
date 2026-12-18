// A composite return whose first field is stored through `ret_ptr` before the body suspends.
// The early bytes live in the callee's own frame result slot and are copied to the caller's hidden
// result location at terminal `ret_load`; each caller site still delegates or uses its own
// caller-side slot by its reader shape. Expect: {7, 35} through both the store and direct-return
// callers.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = void;
};

zfn early() Pair {
    return .{ .a = 7, .b = blk: {
        @yield();
        break :blk 35;
    } };
}

zfn store_caller() Pair {
    var p: Pair = .{ .a = 0, .b = 0 };
    p = zcall early();
    return p;
}

// `return @as(Pair, zcall early())` suppresses Sema's source-level tail merge so the AIR keeps a
// real z_call site; the site delegates to the caller's hidden result location, and the callee's
// terminal copy keeps the early bytes out of the caller's stacked location until the final return.
zfn return_caller() Pair {
    return @as(Pair, zcall early());
}

fn check(value: Pair) !void {
    if (value.a != 7 or value.b != 35) return error.BadResult;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const stored = try @spawn(alloc, store_caller, .{});
    defer stored.free(alloc);
    while (stored.state == .yielded) @resume(stored, {});
    if (stored.state != .done) return error.NotDone;
    try check(stored.state.done);

    const returned = try @spawn(alloc, return_caller, .{});
    defer returned.free(alloc);
    while (returned.state == .yielded) @resume(returned, {});
    if (returned.state != .done) return error.NotDone2;
    try check(returned.state.done);
}
