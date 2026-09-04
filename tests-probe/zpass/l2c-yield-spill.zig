// L2c-yield 值物化（frame 路径）：首个 yield 的值隔一个 yield 后使用，
// 中间 resume 改写 resuming payload，值须经 frame 槽存活。
// 期望：链接成功，RUN=0；两次 resume 后 out == 41（非第二次的 7）且 done。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = u32;
};

z_fn leaf(out: *u32) void {
    const a = @yield();
    _ = @yield();
    out.* = a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    @resume(t, 41);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 7);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
