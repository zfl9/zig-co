// The operand and the receiver are independent for `zfor` too: a value operand is copied into the
// loop's mutable iterator slot, a pointer operand borrows its pointee. Only the type decides.
// Coverage: value expressions and named/const locals + `*Self` across suspends; pointer operand +
// `*Self`; `&place` + `Self` seeing a body write on the next call; `&place` + `*const Self`
// through an external cursor; a `Self` receiver over a copied value.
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

const CursorView = struct {
    cursor: *u32,
    end: u32,

    // `Self` cannot advance an own field, so the sequence comes from the external cursor.
    zfn next(self: CursorView) ?u32 {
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

// A named local is a value operand: the loop copies it into its own slot, so `next(*Self)`
// advances the copy while the local stays put. Borrowing the local afterwards starts over.
zfn sumStoredCopy() u32 {
    var it = Counter{ .end = 3 };
    it.at += 0;
    var copy_sum: u32 = 0;
    zfor (it) |value| copy_sum += value;
    var borrow_sum: u32 = 0;
    zfor (&it) |value| borrow_sum += value;
    return copy_sum + borrow_sum;
}

// A const local is a value operand too: the loop's slot is mutable, so `next(*Self)` is legal
// even though `&it` would be `*const Counter`.
zfn sumConstCopy() u32 {
    const it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (it) |value| total += value;
    return total + it.at;
}

// `Self` receives a copy per call; the loop owns the copied value and the external cursor drives
// the sequence.
zfn sumSelfCopy() u32 {
    var cursor: u32 = 0;
    var it = CursorView{ .cursor = &cursor, .end = 3 };
    it.end += 0;
    var total: u32 = 0;
    zfor (it) |value| total += value;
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

    const stored_copy = try @spawn(alloc, sumStoredCopy, .{});
    while (stored_copy.state == .yielded) @resume(stored_copy, .{});
    // The first loop consumed its own copy and the second consumed the borrowed local; a broken
    // copy rule would leave only one sum here.
    if (stored_copy.state.done != (0 + 1 + 2) * 2) return error.WrongStoredCopy;

    const const_copy = try @spawn(alloc, sumConstCopy, .{});
    while (const_copy.state == .yielded) @resume(const_copy, .{});
    if (const_copy.state.done != 0 + 1 + 2) return error.WrongConstCopy;

    const self_copy = try @spawn(alloc, sumSelfCopy, .{});
    while (self_copy.state == .yielded) @resume(self_copy, .{});
    if (self_copy.state.done != (0 + 1 + 2) + 3) return error.WrongSelfCopy;

    temporary.free(alloc);
    borrowed.free(alloc);
    live.free(alloc);
    const_borrow.free(alloc);
    stored_copy.free(alloc);
    const_copy.free(alloc);
    self_copy.free(alloc);
}
