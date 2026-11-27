// Derived addresses that are only read in the segment that declares the local keep the local on
// the stack. Each shape below derives a pointer and dereferences it before any suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Pair = struct { a: u32, b: u32 };

zfn subscript() u32 {
    var values: [4]u32 = .{ 1, 2, 3, 4 };
    const p = &values[2];
    p.* += 10;
    const result = values[0] * 100 + values[2];
    _ = @yield();
    return result;
}

zfn field() u32 {
    var pair: Pair = .{ .a = 5, .b = 7 };
    const p = &pair.b;
    p.* += 1;
    const result = pair.a * 100 + pair.b;
    _ = @yield();
    return result;
}

zfn slice() u32 {
    var values: [4]u32 = .{ 1, 2, 3, 4 };
    const s = values[1..3];
    s[0] += 20;
    const result = values[1] * 100 + values[2];
    _ = @yield();
    return result;
}

zfn ptr_cast() u32 {
    var value: u32 = 9;
    const p: *u32 = @ptrCast(&value);
    p.* += 1;
    const result = value;
    _ = @yield();
    return result;
}

fn run(comptime f: anytype) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    return switch (t.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

pub fn main() !void {
    if (try run(subscript) != 113) @panic("subscript derived address");
    if (try run(field) != 508) @panic("field derived address");
    if (try run(slice) != 2203) @panic("slice derived address");
    if (try run(ptr_cast) != 10) @panic("ptrCast derived address");
}
