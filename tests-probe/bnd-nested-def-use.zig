// 边界普查 bnd-nested-def-use：循环体内 yield 前定义的普通 SSA 值，被 yield 之后
// 嵌套容器（switch 臂）内的深层用点消费。
// 与 bnd-event-loop（yield 返回值被深层用点消费）成对：这里是通用 def 的同类定位。
// 期望（现状）：REJECT 或静默吞掉（通用 def 候选循环仍用直接成员直查）。
// 目标：PASS，RUN=0（tick 5＋tick 7＋stop → done payload == 47，手算见下）。
//   迭代1 base=1，tick 5 → n=5*1=5
//   迭代2 base=6，tick 7 → n=5+7*6=47
//   迭代3 base=48，stop → return 47
const std = @import("std");
const Ev = union(enum) { tick: u32, stop: void };
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = Ev; };

z_fn loop() u32 {
    var n: u32 = 0;
    while (true) {
        const base: u32 = n + 1;
        switch (@yield()) {
            .tick => |v| n += v * base,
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
            if (v != 47) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
