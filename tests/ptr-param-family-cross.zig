// [R3 graduated] The pointer parameter family -- double pointer (**), const pointer (*const),
// optional pointer (?*), container pointer (*ArrayList) across a suspend. All PASS.

const std = @import("std");

// double pointer parameter
z_fn twostar(pp: **u32) u32 {
    @yield();
    pp.*.* += 1;
    return pp.*.*;
}

// const pointer parameter (read-only across a suspend)
z_fn const_ptr(p: *const u32) u32 {
    @yield();
    return p.*;
}

// optional pointer parameter
z_fn opt_ptr(p: ?*u32) u32 {
    @yield();
    if (p) |q| {
        q.* += 100;
        return q.*;
    }
    return 0;
}

// container pointer parameter (main's ArrayList; the z_fn appends and reads across a suspend)
z_fn list_ptr(gpa: std.mem.Allocator, list: *std.ArrayList(u32)) !u32 {
    @yield();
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
    while (@resume(r1) != 1) {}
    if (r1.result != 11 or a != 11) std.debug.panic("twostar want 11, got {d} a={d}", .{ r1.result, a });

    // const pointer
    const b: u32 = 77;
    const r2 = try @spawn(gpa, const_ptr, .{&b});
    while (@resume(r2) != 1) {}
    if (r2.result != 77) std.debug.panic("const_ptr want 77, got {d}", .{r2.result});

    // optional pointer
    var c: u32 = 5;
    const r3 = try @spawn(gpa, opt_ptr, .{&c});
    while (@resume(r3) != 1) {}
    if (r3.result != 105 or c != 105) std.debug.panic("opt_ptr want 105, got {d} c={d}", .{ r3.result, c });
    const r3n = try @spawn(gpa, opt_ptr, .{null});
    while (@resume(r3n) != 1) {}
    if (r3n.result != 0) std.debug.panic("opt_ptr null want 0, got {d}", .{r3n.result});

    // container pointer
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    const r4 = try @spawn(gpa, list_ptr, .{ gpa, &list });
    while (@resume(r4) != 1) {}
    const v4: u32 = try r4.result;
    // 10+20+42 = 72
    if (v4 != 72) std.debug.panic("list_ptr want 72, got {d}", .{v4});
    if (list.items.len != 3) std.debug.panic("list len want 3, got {d}", .{list.items.len});

    std.debug.print("ok: ptr param family\n", .{});
}
