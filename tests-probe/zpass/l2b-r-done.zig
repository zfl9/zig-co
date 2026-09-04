// P0a 探针：非 void R leaf（有参 + @yield），首调 yield 即停。
// 期望：链接成功，RUN=0；state == .yielded，out == 99（frame 槽写入）；
// result store（done 路径）留待 P0b + resume(L2c)。
// 附：liveness z_depth 修复（chunk ret 豁免清空）的回归钉。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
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
}
