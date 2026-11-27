const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The named branch-promote/switch-arm cases (branch-promote-if-else, opt-if-capture-orelse,
// zcall-switch-enum-payload, zcall-in-if-return) are all green in tests/ now, and the "straight-line
// var promotion exclusion" wall they hit belonged to the pre-flat lowering machinery that has since
// been retired. So instead of relying on that coverage, this file pushes the same family through
// unnamed shapes: a single arm with no counterpart z instruction, post-code after the
// z instruction, a nested block, a switch arm, two sites in one arm, a loop inside an arm, and
// a var declared inside an arm. Each has its own zfn so a rejection names the shape in the
// compiler diagnostics.
zfn leaf1(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
// 1. one arm only (the other arm has no site at all)
zfn zarm_single(flag: bool) u32 {
    var r: u32 = 5;
    if (flag) {
        r = zcall leaf1(1);
    }
    return r;
}
// 2. arm post-code: a store plus arithmetic after the z instruction
zfn zarm_postcode(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        const t = zcall leaf1(3);
        r = t + 1;
    } else {
        r = 9;
    }
    return r;
}
// 3. the site sits in a block nested inside the arm
zfn zarm_nested_block(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        {
            const t = zcall leaf1(4);
            r = t;
        }
    } else {
        r = 1;
    }
    return r;
}
// 4. the site sits in a switch arm
const K = enum { a, b };
zfn zarm_switch(k: K) u32 {
    var r: u32 = 0;
    switch (k) {
        .a => {
            r = zcall leaf1(5);
        },
        .b => {
            r = 2;
        },
    }
    return r;
}
// 5. two sites in one arm
zfn zarm_two_sites(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        const a = zcall leaf1(1);
        const b = zcall leaf1(2);
        r = a + b;
    }
    return r;
}
// 6. a loop inside the arm, with a site in the loop body
zfn zarm_loop_in_arm(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        var i: u32 = 0;
        while (i < 2) : (i += 1) {
            r += zcall leaf1(1);
        }
    } else {
        r = 7;
    }
    return r;
}
// 7. a var declared inside the arm and carried out through an outer var
zfn zarm_var_in_arm(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        var t: u32 = zcall leaf1(2);
        t += 1;
        r = t;
    } else {
        r = 1;
    }
    return r;
}
fn expect(rt: *const @Task(), want: u32, name: []const u8) !void {
    if (rt.state.done != want) {
        std.debug.print("FAIL {s}: got {d} want {d}\n", .{ name, rt.state.done, want });
        return error.ValueMismatch;
    }
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t1 = try @spawn(alloc, zarm_single, .{true});
    defer t1.free(alloc);
    while (t1.state == .yielded) @resume(t1, .{});
    try expect(t1, 10, "single");
    const t2 = try @spawn(alloc, zarm_postcode, .{true});
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, .{});
    try expect(t2, 31, "postcode");
    const t3 = try @spawn(alloc, zarm_nested_block, .{true});
    defer t3.free(alloc);
    while (t3.state == .yielded) @resume(t3, .{});
    try expect(t3, 40, "nested-block");
    const t4 = try @spawn(alloc, zarm_switch, .{K.a});
    defer t4.free(alloc);
    while (t4.state == .yielded) @resume(t4, .{});
    try expect(t4, 50, "switch-arm");
    const t5 = try @spawn(alloc, zarm_two_sites, .{true});
    defer t5.free(alloc);
    while (t5.state == .yielded) @resume(t5, .{});
    try expect(t5, 30, "two-sites");
    const t6 = try @spawn(alloc, zarm_loop_in_arm, .{true});
    defer t6.free(alloc);
    while (t6.state == .yielded) @resume(t6, .{});
    try expect(t6, 20, "loop-in-arm");
    const t7 = try @spawn(alloc, zarm_var_in_arm, .{true});
    defer t7.free(alloc);
    while (t7.state == .yielded) @resume(t7, .{});
    try expect(t7, 21, "var-in-arm");
    std.debug.print("ok zarm-family: single/postcode/nested/switch/two-sites/loop/var\n", .{});
}
