// error: zfor loop operand has a storage location
// note: use 'zfor (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// A value-typed place is not a `zfor` operand for any receiver. `next(*Self)` does not make the
// local copy meaningful: the loop never materializes a value that already has storage.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        self.at += 1;
        return self.at;
    }
};

zfn worker() u32 {
    var it = Counter{};
    // Written so the local counts as mutated, which keeps the "never mutated" lint out of the way.
    it.at += 0;
    var total: u32 = 0;
    zfor (it) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
