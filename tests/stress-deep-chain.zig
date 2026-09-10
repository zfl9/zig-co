const std = @import("std");
// Stress: a 12-level deep z_call chain with one @yield per level; the return value is passed and
// accumulated level by level.
// Expect result = 0+1+...+11 = 66.
z_fn f0() u32 { return 0; }
z_fn f1() u32 { @yield(); return z_call f0() + 1; }
z_fn f2() u32 { @yield(); return z_call f1() + 2; }
z_fn f3() u32 { @yield(); return z_call f2() + 3; }
z_fn f4() u32 { @yield(); return z_call f3() + 4; }
z_fn f5() u32 { @yield(); return z_call f4() + 5; }
z_fn f6() u32 { @yield(); return z_call f5() + 6; }
z_fn f7() u32 { @yield(); return z_call f6() + 7; }
z_fn f8() u32 { @yield(); return z_call f7() + 8; }
z_fn f9() u32 { @yield(); return z_call f8() + 9; }
z_fn f10() u32 { @yield(); return z_call f9() + 10; }
z_fn f11() u32 { @yield(); return z_call f10() + 11; }
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, f11, .{});
    var s: u8 = 0;
    while (s != 1) s = @resume(r);
    if (r.result != 66) @panic("value mismatch");
    std.debug.print("t:ok\n", .{});
}
