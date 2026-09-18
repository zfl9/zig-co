// Promoted from the G2 inbox: the middle level now takes its z element from z_call (spec 1.1)
// instead of a marker-less body, so the shape still has a suspend-free middle level over a
// leaf that yields twice.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
z_fn mid(v: u32) u32 {
    // The point of this case: a middle level with no yield of its own. Spec 1.1 asks for a
    // z element, and a z_call satisfies it, so the middle level stays suspend-free while the
    // leaf below it suspends twice.
    return z_call leaf(v) + 1;
}
z_fn root(v: u32) u32 {
    const b = z_call mid(v);
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{3});
    // Only the leaf suspends: two resumes, the middle and top levels just re-drive.
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("resumes={d}\n", .{n});
    if (n != 2) return error.ExpectedTwoResumes;
    if (rt.state.done != 8) return error.ValueMismatch;
}
