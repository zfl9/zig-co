const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn callee(x: u32) u32 {
    _ = @yield();
    return x + 1;
}
zfn caller() u32 {
    const r = zcall callee(41);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, caller, .{});
    // Single yield chain finishes on the first resume; ldone via state re-read
    // (re-driving a done task is UB).
    @resume(task, .{});
    switch (task.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (task.state.done != 42) return error.Want42;
}
