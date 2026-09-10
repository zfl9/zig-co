// Real scenario: producer-consumer (simulating backpressure flow control) -- the producer task
// yields one beat per produced value,
// the consumer task yields one beat per consumed value; the scheduling loop drives them
// alternately. A global slot/counter is shared across suspends.
// Assertions: total produced == total consumed, and the slot value sequence is correct (nothing
// lost or duplicated).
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
    // Alternate driving: produce one beat -> consume one beat (a cooperative event loop)
    while (!(sp == 1 and sc == 1)) {
        round += 1;
        if (round > 12) std.debug.panic("producer-consumer: too many rounds", .{});
        if (sp != 1) sp = @resume(p);
        if (sc != 1) sc = @resume(c);
        // when the producer finishes early, give the consumer an extra beat
        if (sp == 1 and sc != 1) sc = @resume(c);
    }
    if (g_in != 4) std.debug.panic("produced want 4, got {d}", .{g_in});
    if (g_out != 4) std.debug.panic("consumed want 4, got {d}", .{g_out});
    if (p.result != 4 or c.result != 4) std.debug.panic("results {d}/{d}", .{ p.result, c.result });
}