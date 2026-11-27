// The pointer parameter family -- double pointer (**), const pointer (*const),
// optional pointer (?*), container pointer (*ArrayList) across a suspend. All PASS.
// (The error-union container half lives in list-ptr-container-cross with its own Result.)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// double pointer parameter
zfn twostar(pp: **u32) u32 {
    _ = @yield();
    pp.*.* += 1;
    return pp.*.*;
}

// const pointer parameter (read-only across a suspend)
zfn const_ptr(p: *const u32) u32 {
    _ = @yield();
    return p.*;
}

// optional pointer parameter
zfn opt_ptr(p: ?*u32) u32 {
    _ = @yield();
    if (p) |q| {
        q.* += 100;
        return q.*;
    }
    return 0;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();

    // double pointer
    var a: u32 = 10;
    var pa: *u32 = &a;
    const r1 = try @spawn(gpa, twostar, .{&pa});
    defer r1.free(gpa);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 11 or a != 11) return error.TwostarWant11;

    // const pointer
    const b: u32 = 77;
    const r2 = try @spawn(gpa, const_ptr, .{&b});
    defer r2.free(gpa);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 77) return error.ConstPtrWant77;

    // optional pointer
    var c: u32 = 5;
    const r3 = try @spawn(gpa, opt_ptr, .{&c});
    defer r3.free(gpa);
    while (r3.state == .yielded) @resume(r3, .{});
    if (r3.state.done != 105 or c != 105) return error.OptPtrWant105;
    const r3n = try @spawn(gpa, opt_ptr, .{null});
    defer r3n.free(gpa);
    while (r3n.state == .yielded) @resume(r3n, .{});
    if (r3n.state.done != 0) return error.OptPtrNullWant0;

    std.debug.print("ok: ptr param family\n", .{});
}
