// A local whose only reads sit in a loop head re-entered after every suspension, so it is live
// across the yield even though every use is statically in the same linear segment as its
// allocation. Four shapes: (1) write in one iteration, read in the next -> 209; (2) conditional
// write in a nested body -> 95; (3) write before the outer loop, read in the inner loop with the
// suspend in the outer body -> 25; (4) two tasks sharing native frame addresses so a stale read
// would be visible -> 7 and 1112.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Mode = enum { a, b };

zfn spinner(id: u32) u32 {
    var mode: Mode = .a;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 4) : (round += 1) {
        switch (mode) {
            .a => sum += 1,
            .b => sum += 100,
        }
        if (round == 1) mode = .b;
        @yield();
    }
    return sum + id;
}

zfn guarded(id: u32) u32 {
    var x: u32 = 11;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 4) : (round += 1) {
        if (round == 0) {
            x = 22;
        }
        sum += x;
        @yield();
    }
    return sum + id;
}

zfn nested(id: u32) u32 {
    var flag: u32 = 0;
    flag = 3;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 3) : (round += 1) {
        var inner: u32 = 0;
        while (inner < 2) : (inner += 1) {
            sum += flag;
        }
        @yield();
    }
    return sum + id;
}

zfn retained_local(id: u32, seed: u32) u32 {
    var held: u32 = seed;
    // A second write keeps the local a real allocation: a variable with a single write is folded into
    // a value, and then no slot exists for a suspension to invalidate. The condition never holds for
    // the tasks below, so the write leaves the result alone while keeping the storage.
    if (id == 0) held = 1;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 2) : (round += 1) {
        sum += held;
        @yield();
    }
    return sum + id;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, spinner, .{7});
    defer t.free(alloc);
    while (t.state != .done) {
        if (t.state == .yielded) @resume(t, {});
    }
    if (t.state.done != 209) return error.Want209;
    const g = try @spawn(alloc, guarded, .{7});
    defer g.free(alloc);
    while (g.state != .done) {
        if (g.state == .yielded) @resume(g, {});
    }
    if (g.state.done != 95) return error.Want95;
    const n = try @spawn(alloc, nested, .{7});
    defer n.free(alloc);
    while (n.state != .done) {
        if (n.state == .yielded) @resume(n, {});
    }
    if (n.state.done != 25) return error.Want25;
    const a = try @spawn(alloc, retained_local, .{ 1, 3 });
    defer a.free(alloc);
    const b = try @spawn(alloc, retained_local, .{ 2, 555 });
    defer b.free(alloc);
    while (a.state != .done or b.state != .done) {
        if (a.state == .yielded) @resume(a, {});
        if (b.state == .yielded) @resume(b, {});
    }
    if (a.state.done != 7) return error.Want7;
    if (b.state.done != 1112) return error.Want1112;
}
