// error: zfor loop operand has a storage location
// note: use 'zfor (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// The `*const Self` receiver rejects the value-typed place just like the other two receivers;
// there is no const-receiver copying exception.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *const Counter) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        return self.at;
    }
};

zfn worker() u32 {
    const it = Counter{};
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
