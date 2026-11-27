// An ordinary `next` call inside a zfn: the `for` loop, its index, and the
// iterator state must survive suspension. Both an explicit borrow and a
// loop-owned temporary are covered.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    fn next(self: *Counter) ?u32 {
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn sumBorrowed() u32 {
    var it = Counter{ .end = 4 };
    var total: u32 = 0;
    for (&it) |value| {
        total += value;
        _ = @yield();
    }
    return total;
}

zfn sumTemporary() u32 {
    var total: u32 = 0;
    for (Counter{ .end = 3 }) |value| {
        total += value;
        _ = @yield();
    }
    return total;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();

    const borrowed = try @spawn(alloc, sumBorrowed, .{});
    defer borrowed.free(alloc);
    while (borrowed.state == .yielded) @resume(borrowed, .{});
    if (borrowed.state.done != 0 + 1 + 2 + 3) return error.WrongBorrowed;

    const temporary = try @spawn(alloc, sumTemporary, .{});
    defer temporary.free(alloc);
    while (temporary.state == .yielded) @resume(temporary, .{});
    if (temporary.state.done != 0 + 1 + 2) return error.WrongTemporary;
}
