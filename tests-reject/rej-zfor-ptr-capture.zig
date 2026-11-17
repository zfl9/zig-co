// error: cannot capture a reference to an iterator element
// note: capture the value; if 'next' returns '?*T', the value is already a pointer
// The payload comes from the condition site's slot; a `|*x|` capture would hand out a reference
// to storage the next iteration overwrites.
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
    var total: u32 = 0;
    zfor (&it) |*value| {
        total += value.*;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
