// Multiple pointer parameters plus aliasing (the same target) across a suspend --
// swap 3/5 -> 5/3; alias +1/+10 -> 11.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn swap(a: *u32, b: *u32) u32 {
    _ = @yield();
    const t = a.*;
    a.* = b.*;
    b.* = t;
    return a.* + b.*;
}

zfn same_target(p1: *u32, p2: *u32) u32 {
    _ = @yield();
    p1.* += 1;
    p2.* += 10; // alias: the same target
    return p1.*;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();

    // two-pointer swap
    var x: u32 = 3;
    var y: u32 = 5;
    const t1 = try @spawn(gpa, swap, .{ &x, &y });
    defer t1.free(gpa);
    while (t1.state == .yielded) @resume(t1, .{});
    if (x != 5 or y != 3 or t1.state.done != 8) {
        return error.SwapWant538;
    }

    // same-target alias
    var z: u32 = 0;
    const t2 = try @spawn(gpa, same_target, .{ &z, &z });
    defer t2.free(gpa);
    while (t2.state == .yielded) @resume(t2, .{});
    if (z != 11 or t2.state.done != 11) {
        return error.AliasWant11;
    }

    std.debug.print("ok: multi-ptr + alias\n", .{});
}
