// BOOKED GAP (2026-09-12, G3 z_call-marker NYI, slice-field-use subfamily): a .len
// read on a z_call-result slice crossing segments leaves the marker(s) unlowered
// (`TODO (LLVM): z_call marker reached codegen`; in the two-call shape BOTH markers
// die). Bisection: single ?T call passes (P4), single slice call passes (P6),
// discard-both passes (P7), return-o passes (P10); any .len read fails (P9/P11/this file).
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
// P12: SINGLE sliceRet call + .len read (minimal opt-axis repro?).
const arr_storage = [_]u32{ 1, 2, 3 };
z_fn root() u32 {
    const s = z_call sliceRet(u32, @as([]const u32, &arr_storage));
    return @as(u32, @intCast(s.len));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 3) return error.Want3;
}
