// Resource-owning iterators are named and borrowed: the loop-owned temporary has
// no name, so it cannot be cleaned up, while a scope `defer` covers exhaustion,
// `break`, `return`, and error propagation alike.
// Coverage: `deinit` runs exactly once on normal exhaustion, on `break`, and on
// an early `return`; the loop itself never calls `deinit` or relies on `else`.
const assert = @import("lib/assert.zig").assert;

const ResourceIterator = struct {
    at: u32 = 0,
    end: u32,
    deinit_calls: *u32,

    fn next(self: *ResourceIterator) ?u32 {
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }

    fn deinit(self: *ResourceIterator) void {
        self.deinit_calls.* += 1;
    }
};

fn exhaust(deinit_calls: *u32) u32 {
    var it = ResourceIterator{ .end = 3, .deinit_calls = deinit_calls };
    defer it.deinit();
    var total: u32 = 0;
    for (&it) |value| total += value;
    return total;
}

fn stopEarly(deinit_calls: *u32) void {
    var it = ResourceIterator{ .end = 4, .deinit_calls = deinit_calls };
    defer it.deinit();
    for (&it) |value| {
        if (value == 1) break;
    }
}

fn returnInside(deinit_calls: *u32) u32 {
    var it = ResourceIterator{ .end = 5, .deinit_calls = deinit_calls };
    defer it.deinit();
    for (&it) |value| {
        if (value == 2) return value;
    }
    return 99;
}

pub fn main() void {
    var deinit_calls: u32 = 0;
    assert(exhaust(&deinit_calls) == 0 + 1 + 2, @src());
    assert(deinit_calls == 1, @src());

    stopEarly(&deinit_calls);
    assert(deinit_calls == 2, @src());

    assert(returnInside(&deinit_calls) == 2, @src());
    assert(deinit_calls == 3, @src());
}
