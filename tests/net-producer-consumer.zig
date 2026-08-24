// 真实场景: 生产者-消费者（背压流控模拟）——生产 task 每产一数让出一拍，
// 消费 task 每消一数让出一拍；调度循环交替驱动。全局槽/计数跨挂起共享。
// 断言: 总产出==总消费、槽位值序列正确（无丢失无重复）。
const std = @import("std");

var g_slot: u32 = 0;
var g_in: u32 = 0;
var g_out: u32 = 0;

z_fn producer(items: u32) u32 {
    var i: u32 = 0;
    while (i < items) : (i += 1) {
        g_slot = i + 1;
        g_in += 1;
        @yield();
    }
    return g_in;
}

z_fn consumer(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) {
        if (g_slot != 0) {
            g_out += 1;
            g_slot = 0;
        }
        @yield();
    }
    return g_out;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const p = try @spawn(alloc, producer, .{4});
    const c = try @spawn(alloc, consumer, .{4});
    var sp: u8 = 0;
    var sc: u8 = 0;
    var round: u32 = 0;
    // 交替驱动: 生产一拍 → 消费一拍（协作式事件循环）
    while (!(sp == 1 and sc == 1)) {
        round += 1;
        if (round > 12) std.debug.panic("producer-consumer: too many rounds", .{});
        if (sp != 1) sp = @resume(p);
        if (sc != 1) sc = @resume(c);
        if (sp == 1 and sc != 1) sc = @resume(c); // 生产者提前完成时补一拍消费者
    }
    if (g_in != 4) std.debug.panic("produced want 4, got {d}", .{g_in});
    if (g_out != 4) std.debug.panic("consumed want 4, got {d}", .{g_out});
    if (p.result != 4 or c.result != 4) std.debug.panic("results {d}/{d}", .{ p.result, c.result });
}