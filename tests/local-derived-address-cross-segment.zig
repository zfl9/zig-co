// The same derived-address shapes as the same-segment pin, but the storage access happens after a
// suspension. The local must move into the frame; the expected values are the observable check.
const std = @import("std");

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

fn run(comptime f: anytype) !u32 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{});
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
}
