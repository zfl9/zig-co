// T3b compositor 多段：comp 顺序 z_call leafA / leafB，各自 yield。
// 可观测：main 首次 resume 后 A done 进入 B（全局 g 从 1 → 2），再 resume 全 done。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = 1;
    _ = @yield();
}

z_fn leafB() void {
    g = 2;
    _ = @yield();
}

z_fn comp() void {
    z_call leafA();
    z_call leafB();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {}, // A done，进入 B
        else => return error.NotYielded2,
    }
    if (g != 2) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
