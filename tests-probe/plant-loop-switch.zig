// plant 循环内switch形：while体内switch，case臂挂起（状态机常见形）。
// 期望：PASS，RUN=0（k=1→3次resume→done(3)；k=0→直通done(3)无挂起）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(k: u32) u32 {
    var i: u32 = 0;
    while (i < 3) {
        switch (k) {
            1 => {
                _ = @yield();
                i += 1;
            },
            else => {
                i += 1;
            },
        }
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
}
