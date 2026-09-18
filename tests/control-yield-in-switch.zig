const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// G6: @yield inside a switch branch
z_fn worker(tag: u8) u32 {
    switch (tag) {
        0 => {
            _ = @yield();
            return 100;
        },
        1 => {
            _ = @yield();
            _ = @yield();
            return 200;
        },
        else => return 300,
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // tag=1 takes two yields; drive exactly to completion (re-driving done is UB).
    const rt = try @spawn(alloc, worker, .{1});
    @resume(rt, .{});
    switch (rt.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(rt, .{});
    switch (rt.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (rt.state.done != 200) return error.ValueMismatch;
}
