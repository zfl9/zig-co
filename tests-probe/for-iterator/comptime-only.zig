// A comptime-only iterator or payload has no runtime representation, so a runtime
// loop must reject it; inside a comptime context the same `next` is callable.
// Coverage: a comptime-only iterator object (temporary, borrowed local, and a
// function evaluated at comptime), a `?comptime_int` payload on a runtime
// iterator, a `?type` payload, and `Self`/`*const Self` receivers over external
// comptime state.
const ComptimeCounter = struct {
    end: comptime_int,
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == self.end) return null;
        const value: u32 = self.at;
        self.at += 1;
        return value;
    }
};

const ComptimePayload = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?comptime_int {
        if (self.at == 3) return null;
        self.at += 1;
        return @as(comptime_int, self.at) * 10;
    }
};

const TypeIter = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?type {
        self.at += 1;
        return switch (self.at) {
            1 => u8,
            2 => u16,
            else => null,
        };
    }
};

const ConstPayload = struct {
    cursor: *u32,

    fn next(self: *const @This()) ?comptime_int {
        if (self.cursor.* == 2) return null;
        self.cursor.* += 1;
        return @as(comptime_int, self.cursor.*) * 100;
    }
};

const ValueCounter = struct {
    end: comptime_int,
    cursor: *u32,

    fn next(self: ValueCounter) ?comptime_int {
        if (self.cursor.* == self.end) return null;
        self.cursor.* += 1;
        return @as(comptime_int, self.cursor.*);
    }
};

fn sumComptimeOnly() u32 {
    var it = ComptimeCounter{ .end = 3 };
    var total: u32 = 0;
    for (&it) |value| total += value;
    return total;
}

pub fn main() void {
    comptime {
        var temporary_total: u32 = 0;
        for (ComptimeCounter{ .end = 3 }) |value| temporary_total += value;
        if (temporary_total != 0 + 1 + 2) @compileError("comptime-only temporary");

        var named_total: u32 = 0;
        var it = ComptimeCounter{ .end = 3 };
        for (&it) |value| named_total += value;
        if (named_total != 0 + 1 + 2) @compileError("comptime-only borrowed local");
        if (sumComptimeOnly() != 0 + 1 + 2) @compileError("comptime-only function");

        var payload_total: comptime_int = 0;
        for (ComptimePayload{}) |value| payload_total += value;
        if (payload_total != 10 + 20 + 30) @compileError("comptime-only payload");

        var type_sizes: u32 = 0;
        for (TypeIter{}) |T| type_sizes += @sizeOf(T);
        if (type_sizes != @sizeOf(u8) + @sizeOf(u16)) @compileError("comptime-only type payload");

        var cursor: u32 = 0;
        var const_it = ConstPayload{ .cursor = &cursor };
        var const_total: comptime_int = 0;
        for (&const_it) |value| const_total += value;
        if (const_total != 100 + 200) @compileError("comptime-only const receiver");

        var value_cursor: u32 = 0;
        var value_it = ValueCounter{ .end = 2, .cursor = &value_cursor };
        var value_total: comptime_int = 0;
        for (&value_it) |value| value_total += value;
        if (value_total != 1 + 2) @compileError("comptime-only value receiver");
    }
}
