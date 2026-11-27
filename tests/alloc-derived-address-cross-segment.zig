// The same derived-address shapes as the same-segment pin, but the storage access happens after a
// suspension. The last two shapes reach the read through a source `var p: *T` instead of a bare
// derived pointer, so the closure has to follow the cell it filled. The local must move into the
// frame; the expected values are the observable check.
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
    _ = @yield();
    p.* += 10;
    return values[0] * 100 + values[2];
}

zfn field() u32 {
    var pair: Pair = .{ .a = 5, .b = 7 };
    const p = &pair.b;
    _ = @yield();
    p.* += 1;
    return pair.a * 100 + pair.b;
}

zfn slice() u32 {
    var values: [4]u32 = .{ 1, 2, 3, 4 };
    const s = values[1..3];
    _ = @yield();
    s[0] += 20;
    return values[1] * 100 + values[2];
}

zfn ptr_cast() u32 {
    var value: u32 = 9;
    const p: *u32 = @ptrCast(&value);
    _ = @yield();
    p.* += 1;
    return value;
}

zfn int_round_trip() u32 {
    var value: u32 = 3;
    const i = @intFromPtr(&value);
    _ = @yield();
    const p: *u32 = @ptrFromInt(i);
    p.* += 4;
    return value;
}

// The address reaches this segment's read through a user `var` of pointer type, so the closure has
// to follow the cell: the store fills it, and the load after the yield is a derivation rather than an
// escape. Both locals have to move into the frame -- the cell holds the address across the
// suspension, and the value it points at is read afterwards.
zfn cell_holder() u32 {
    var values: [2]u32 = .{ 6, 7 };
    var p: *u32 = &values[0];
    p = &values[1];
    _ = @yield();
    p.* += 2;
    return values[0] * 10 + values[1];
}

// The same cell filled by a plain assignment instead of an initializer.
zfn cell_assigned() u32 {
    var value: u32 = 9;
    var p: *u32 = undefined;
    p = &value;
    _ = @yield();
    p.* += 3;
    return value;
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
    if (try run(int_round_trip) != 7) @panic("integer round-trip derived address");
    if (try run(cell_holder) != 69) @panic("cell-held derived address");
    if (try run(cell_assigned) != 12) @panic("assigned cell-held derived address");
}
