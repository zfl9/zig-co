const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn child(x: u32) u32 {
    _ = @yield();
    return x + 1;
}
z_fn parent() u32 {
    const r = z_call child(41);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, parent, .{});
    // Single yield chain finishes on the first resume; ldone via state re-reads
    // (re-driving a done task is UB).
    @resume(root, .{});
    switch (root.state) {
        .done => {},
        else => return error.NotDone,
    }
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
    if (root.state.done != 42) return error.Want42;
}
