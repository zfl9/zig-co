// plant loop内ret形：while体内臂中早退（loopdepth>0 ret收敛DONE）。
// 期望：PASS，RUN=0（k=0→直通done(999)无挂起；k=1→2次resume→done(200)）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(k: u32, n: u32) u32 {
    var i: u32 = 0;
    while (i < n) {
        if (k == 0) return 999;
        _ = @yield();
        i += 1;
    }
    return i * 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, leaf, .{ 0, 3 });
    switch (t0.state) {
        .done => |rv| {
            if (rv != 999) return error.BadVal0;
        },
        else => return error.NotDone0,
    }
    const t = try @spawn(alloc, leaf, .{ 1, 2 });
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
        .done => |rv| {
            if (rv != 200) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
