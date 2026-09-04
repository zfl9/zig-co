// L2c 最小 resume：void R＋空 ResumeArg，单 yield，resume 后应 done。
// 期望：链接成功，RUN=0；首调 state == .yielded，resume 后 state == .done。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

z_fn leaf() void {
    _ = @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
