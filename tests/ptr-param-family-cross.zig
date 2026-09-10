// [R3 graduated] The pointer parameter family -- double pointer (**), const pointer (*const),
// optional pointer (?*), container pointer (*ArrayList) across a suspend. All PASS.

const std = @import("std");

pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the list_ptr scenario below
    // keeps its error union and its spawn pins the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

// double pointer parameter
z_fn twostar(pp: **u32) u32 {
    _ = @yield();
    pp.*.* += 1;
    return pp.*.*;
}

// const pointer parameter (read-only across a suspend)
z_fn const_ptr(p: *const u32) u32 {
    _ = @yield();
    return p.*;
}

// optional pointer parameter
z_fn opt_ptr(p: ?*u32) u32 {
    _ = @yield();
    if (p) |q| {
        q.* += 100;
        return q.*;
    }
    return 0;
}

// container pointer parameter (main's ArrayList; the z_fn appends and reads across a suspend)
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn list_ptr(gpa: std.mem.Allocator, list: *std.ArrayList(u32)) error{OutOfMemory}!u32 {
    _ = @yield();
    try list.append(gpa, 42);
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    // double pointer
    var a: u32 = 10;
    var pa: *u32 = &a;
    const r1 = try @spawn(gpa, twostar, .{&pa});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 11 or a != 11) return error.TwostarWant11;

    // const pointer
    const b: u32 = 77;
    const r2 = try @spawn(gpa, const_ptr, .{&b});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 77) return error.ConstPtrWant77;

    // optional pointer
    var c: u32 = 5;
    const r3 = try @spawn(gpa, opt_ptr, .{&c});
    while (r3.state == .yielded) @resume(r3, .{});
    if (r3.state.done != 105 or c != 105) return error.OptPtrWant105;
    const r3n = try @spawn(gpa, opt_ptr, .{null});
    while (r3n.state == .yielded) @resume(r3n, .{});
    if (r3n.state.done != 0) return error.OptPtrNullWant0;

    // container pointer
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    const r4 = try @spawn(gpa, list_ptr, .{ gpa, &list });
    while (r4.state == .yielded) @resume(r4, .{});
    const v4: u32 = try r4.state.done;
    // 10+20+42 = 72
    if (v4 != 72) return error.ListPtrWant72;
    if (list.items.len != 3) return error.ListLenWant3;

    std.debug.print("ok: ptr param family\n", .{});
}
