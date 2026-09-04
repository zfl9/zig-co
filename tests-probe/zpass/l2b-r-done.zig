// P0b 探针：非 void R leaf（有参 + @yield），spawn 首调 yield，resume 后 done。
// 期望：链接成功，RUN=0；out == 99（frame 槽写入），state.done == 7（result-store
// 经 resume 触发的 done 路径写入 caller 槽）；附 liveness z_depth 回归钉。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn root(out: *u32) u32 {
    out.* = 99;
    _ = @yield();
    return 7;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), root, .{&out});
    if (out != 99) return error.BadOut;
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
