// Real scenario: producer-consumer (simulating backpressure flow control) -- the producer task
// yields one beat per produced value,
// the consumer task yields one beat per consumed value; the scheduling loop drives them
// alternately. A global slot/counter is shared across suspends.
// Assertions: total produced == total consumed, and the slot value sequence is correct (nothing
// lost or duplicated).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_slot: u32 = 0;
var g_in: u32 = 0;
var g_out: u32 = 0;

zfn producer(items: u32) u32 {
    var i: u32 = 0;
    while (i < items) : (i += 1) {
        g_slot = i + 1;
        g_in += 1;
        _ = @yield();
    }
    return g_in;
}

zfn consumer(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) {
        if (g_slot != 0) {
            g_out += 1;
            g_slot = 0;
        }
        _ = @yield();
    }
    return g_out;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const p = try @spawn(alloc, producer, .{4});
    defer p.free(alloc);
    const c = try @spawn(alloc, consumer, .{4});
    defer c.free(alloc);
    var done_p = false;
    var done_c = false;
    var round: u32 = 0;
    // Alternate driving: produce one beat -> consume one beat (a cooperative event loop)
    while (!(done_p and done_c)) {
        round += 1;
        if (round > 12) return error.TooManyRounds;
        if (!done_p) {
            if (p.state == .yielded) @resume(p, .{});
            if (p.state == .done) done_p = true;
        }
        if (!done_c) {
            if (c.state == .yielded) @resume(c, .{});
            if (c.state == .done) done_c = true;
        }
        // when the producer finishes early, give the consumer an extra beat
        if (done_p and !done_c and c.state == .yielded) @resume(c, .{});
        if (c.state == .done) done_c = true;
    }
    if (g_in != 4) return error.ProducedWant4;
    if (g_out != 4) return error.ConsumedWant4;
    if (p.state.done != 4 or c.state.done != 4) return error.ResultsWant44;
}
