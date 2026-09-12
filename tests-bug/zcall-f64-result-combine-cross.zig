// BOOKED GAP (2026-09-12, G3 z_call-marker NYI, float-result subfamily): a single
// anytype-f64 z_call whose result feeds @intFromFloat leaves the marker unlowered
// (`TODO (LLVM): z_call marker reached codegen`). Bisection: u32+u8 combine passes
// (P5), u32+f64 combine fails (P8); single f64 call + convert fails (this file, P13).
// Same-instance-twice and explicit-comptime-T callees are unaffected.
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
// P13: SINGLE f64 call + intFromFloat combine (minimal f64-axis repro?).
z_fn root() u32 {
    const b = z_call f(@as(f64, 2.5));
    return @as(u32, @intFromFloat(b));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 2) return error.Want2;
}
