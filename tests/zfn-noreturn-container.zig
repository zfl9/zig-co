// Two noreturn containers in a lowered zfn: a coercion wrapper `.block(noreturn)` around a runtime
// `u8 -> u32` break operand, and an `inline fn` returning `noreturn` (which Sema lays down as
// `.dbg_inline_block(noreturn)`, or `.block(noreturn)` when debug scopes are stripped). Neither
// container materializes a join label; the coercion wrapper's branch delivers into the enclosing
// block, and the inline container's `if` arm ends at its panic call. The coercion values and the
// completed sibling path pin the emitted CFG, while the custom panic handler turns the expected
// inline panic into a successful exit and any earlier assertion panic into a distinct failure.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const panic = std.debug.FullPanic(panicHandler);

var expect_inline_panic = false;

fn panicHandler(msg: []const u8, ret_addr: ?usize) noreturn {
    _ = ret_addr;
    if (!expect_inline_panic) std.process.exit(1);
    if (!std.mem.eql(u8, msg, "inline noreturn reached")) std.process.exit(2);
    std.process.exit(0);
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn coercion_worker(x: u8) u32 {
    @yield();
    const v: u32 = blk: {
        if (x == 0) break :blk @as(u32, 7);
        break :blk x;
    };
    return v;
}

inline fn die() noreturn {
    @panic("inline noreturn reached");
}

zfn inline_worker(flag: u32) u32 {
    @yield();
    if (flag != 0) die();
    return 5;
}

fn run(alloc: std.mem.Allocator, comptime f: anytype, args: anytype, want: u32) !void {
    const t = try @spawn(alloc, f, args);
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("worker result mismatch");
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    try run(alloc, coercion_worker, .{@as(u8, 0)}, 7);
    try run(alloc, coercion_worker, .{@as(u8, 200)}, 200);
    try run(alloc, inline_worker, .{@as(u32, 0)}, 5);
    expect_inline_panic = true;
    const t = try @spawn(alloc, inline_worker, .{@as(u32, 1)});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    std.process.exit(3);
}
