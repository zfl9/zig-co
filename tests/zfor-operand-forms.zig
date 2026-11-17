// The operand form and the receiver form are independent for `zfor` too: a value expression is
// materialized into the loop's iterator slot, a first-level pointer or `&place` is borrowed, and a
// value-typed place is rejected (see `tests-reject/rej-zfor-stored-operand*.zig`).
// Coverage: value expression + `*Self`; pointer operand + `*Self`; `&place` + `Self` seeing a body
// write on the next call; `&place` + `*const Self` through an external cursor.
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

const Live = struct {
    at: u32 = 0,
    end: u32,

    // `Self` cannot advance the object's own field; the loop body does it through the borrowed
    // storage, and each condition reads that same storage again.
    zfn next(self: Live) ?u32 {
        _ = @yield();
        if (self.at == self.end) return null;
        return self.at;
    }
};

const ConstView = struct {
    cursor: *u32,
    end: u32,

    zfn next(self: *const ConstView) ?u32 {
        _ = @yield();
        if (self.cursor.* == self.end) return null;
        const value = self.cursor.*;
        self.cursor.* += 1;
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

// `&it` + `Self`: the borrow reads the current storage on every call. If the loop took an entry
// snapshot, the body's write would never be seen and this would not terminate.
zfn countLivePlace() u32 {
    var it = Live{ .at = 0, .end = 3 };
    var count: u32 = 0;
    zfor (&it) |_| {
        count += 1;
        it.at += 1;
    }
    return count;
}

// `&it` + `*const Self`: the const borrow drives the explicit external cursor.
zfn sumConstBorrow() u32 {
    var cursor: u32 = 0;
    var it = ConstView{ .cursor = &cursor, .end = 2 };
    var total: u32 = 0;
    zfor (&it) |value| total += value;
    return total + cursor;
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

    const live = try @spawn(alloc, countLivePlace, .{});
    while (live.state == .yielded) @resume(live, .{});
    if (live.state.done != 3) return error.WrongLivePlace;

    const const_borrow = try @spawn(alloc, sumConstBorrow, .{});
    while (const_borrow.state == .yielded) @resume(const_borrow, .{});
    if (const_borrow.state.done != 0 + 1 + 2) return error.WrongConstBorrow;

    temporary.free(alloc);
    borrowed.free(alloc);
    live.free(alloc);
    const_borrow.free(alloc);
}
