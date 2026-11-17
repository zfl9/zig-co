// error: zfor loop operand has a storage location
// note: use 'zfor (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// The receiver is `Self` here; the operand form is rejected on its own, so the diagnostic is
// identical to the `*Self` and `*const Self` cases.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: Counter) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        return self.at;
    }
};

zfn worker() u32 {
    var it = Counter{};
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
