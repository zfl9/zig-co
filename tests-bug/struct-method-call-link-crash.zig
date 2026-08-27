const std = @import("std");
// 【bug 在账 V69】struct 方法调用跨挂起：link 段崩溃。
//
// 现象：编译期 link 阶段 panic —— ZigObject.zig assert(name.len > 0)
// （symbol 名为空）。非 Sema 快照路径，是独立 link 层 bug。
//
// 场景语义（修复后期望）：
//   v = c.get()  读方法快照 5；c.inc() 后 c.n=6；挂起后
//   return v*1000 + c.n → 期望 5006。
//
// 注：run-all.sh 不扫描本目录；此文件为排查铁证。
const Counter = struct {
    n: u32,
    fn inc(self: *Counter) void {
        self.n += 1;
    }
    fn get(self: Counter) u32 {
        return self.n;
    }
};

z_fn job() u32 {
    var c = Counter{ .n = 5 };
    const v = c.get();
    c.inc();
    @yield();
    return v * 1000 + c.n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
