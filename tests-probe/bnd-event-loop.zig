// 边界普查 bnd-event-loop：终极目标形状 while(true)+switch(@yield()) 事件循环。
// 期望（flatten 现状）：REJECT（loop＋switch＋var 跨段三重 deny，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（tick 5＋tick 7＋stop → done payload == 12，手算待跑验）。
const std = @import("std");
const Ev = union(enum) { tick: u32, stop: void };
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = Ev; };

z_fn loop() u32 {
    var n: u32 = 0;
    while (true) {
        switch (@yield()) {
            .tick => |v| n += v,
            .stop => return n,
        }
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, loop, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{ .tick = 5 });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{ .tick = 7 });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, .{.stop = {}});
    switch (t.state) {
        .done => |v| {
            if (v != 12) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
