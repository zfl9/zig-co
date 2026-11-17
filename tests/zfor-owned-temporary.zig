// Loop-owned iterator temporaries: the value lives in a slot the loop materializes, so a
// suspendable `next(*Self)` mutates storage the expression itself never named.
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
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn sumTemporary() u32 {
    var total: u32 = 0;
    zfor (Counter{ .end = 3 }) |value| {
        total += value;
    }
    return total;
}

// A pointer operand is a borrow of existing storage, so the loop must not copy it either.
zfn sumBorrowed(pointer: *Counter) u32 {
    var total: u32 = 0;
    zfor (pointer) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const temporary = try @spawn(alloc, sumTemporary, .{});
    while (temporary.state == .yielded) @resume(temporary, .{});
    if (temporary.state.done != 0 + 1 + 2) return error.WrongTemporary;

    var counter = Counter{ .end = 2 };
    const borrowed = try @spawn(alloc, sumBorrowed, .{&counter});
    while (borrowed.state == .yielded) @resume(borrowed, .{});
    if (borrowed.state.done != 0 + 1) return error.WrongBorrowed;
    // The loop drove the caller's storage in place, not a copy of it.
    if (counter.at != 2) return error.CopyAdvanced;
    temporary.free(alloc);
    borrowed.free(alloc);
}
