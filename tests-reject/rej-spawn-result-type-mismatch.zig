// error: @spawn target must return Result 'u32', found 'bool'
// The spawn site compares the zfn's declared return type against the module's
// ZContext.Result, so a mismatch is reported where the task is created.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) bool {
    @yield();
    return v != 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    _ = try @spawn(a, leaf, .{@as(u32, 41)});
}
