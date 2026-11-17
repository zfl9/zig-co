// error: cannot combine an iterator with an indexable or bounded-range for operand
// note: use an unbounded index range '0..' if an index is needed
// A bounded range would need a length the iterator does not have, so only `0..` pairs with it.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *@This()) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        self.at += 1;
        return self.at;
    }
};

zfn worker() u32 {
    var it = Counter{};
    var total: u32 = 0;
    zfor (&it, 0..3) |value, index| {
        total += value + @as(u32, @intCast(index));
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
