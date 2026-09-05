// .canceled 终局翻译：单 yield leaf，@cancel 驱动一次即跑完 → actor done ＋
// canceling=true → state=.canceled（spec §5.5；用户语义 2026-09-05）。
// 对照：同 leaf 无 cancel 直接 resume → .done（自然完成路径，见 l2c-resume-min）。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leaf() void {
    g = 1;
    _ = @yield();
    g = 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg;
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling;
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 2) return error.WrongSeg2; // leaf 尾段跑了（驱动），但终局 canceled
}
