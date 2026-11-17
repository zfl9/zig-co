// `zfor (it, 0..)`: the index and the payload both cross the condition site's suspension, and
// `else` runs only on natural exhaustion (a `break` skips it).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == self.end) return null;
        const value = self.at * 10;
        self.at += 1;
        return value;
    }
};

var g_else_ran: u32 = 0;

zfn sumWithIndex() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it, 0..) |value, index| {
        total += value + @as(u32, @intCast(index));
    } else {
        g_else_ran += 1;
    }
    if (g_else_ran != 1) return 0xffff;
    return total;
}

zfn breakSkipsElse() u32 {
    const before = g_else_ran;
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
        break;
    } else {
        g_else_ran += 1;
    }
    if (g_else_ran != before) return 0xffff;
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    // 0 + 0, 10 + 1, 20 + 2.
    const indexed = try @spawn(alloc, sumWithIndex, .{});
    while (indexed.state == .yielded) @resume(indexed, .{});
    if (indexed.state.done != 33) return error.WrongIndexed;

    const broken = try @spawn(alloc, breakSkipsElse, .{});
    while (broken.state == .yielded) @resume(broken, .{});
    if (broken.state.done != 0) return error.WrongBreak;
    indexed.free(alloc);
    broken.free(alloc);
}
