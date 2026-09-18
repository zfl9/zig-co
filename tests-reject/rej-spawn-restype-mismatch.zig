// error: @spawn target must return ResultType 'u32', found 'bool'
// The spawn site compares the actor's declared return type against the module's
// ztask_traits.ResultType, so a mismatch is reported where the task is created.
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn leaf(v: u32) bool {
    _ = @yield();
    return v != 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    _ = try @spawn(a, leaf, .{@as(u32, 41)});
}
