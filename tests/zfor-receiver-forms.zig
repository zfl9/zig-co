// Receiver forms a zfn `next` can declare: `Self` by value and `*const Self`. Neither can
// advance state inside the object, so both drive a cursor that lives elsewhere.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_cursor: u32 = 0;

const Repeat = struct {
    value: u32,
    end: u32,

    zfn next(self: Repeat) ?u32 {
        _ = @yield();
        if (g_cursor == self.end) return null;
        g_cursor += 1;
        return self.value;
    }
};

const ConstView = struct {
    value: u32,
    end: u32,

    zfn next(self: *const ConstView) ?u32 {
        _ = @yield();
        if (g_cursor == self.end) return null;
        g_cursor += 1;
        return self.value + 1;
    }
};

zfn byValue() u32 {
    // A loop-owned temporary: `Self` is copied per call, which is what the receiver takes.
    var total: u32 = 0;
    zfor (Repeat{ .value = 7, .end = 3 }) |value| {
        total += value;
    }
    return total;
}

zfn byConstPointer() u32 {
    const view = ConstView{ .value = 40, .end = 2 };
    var total: u32 = 0;
    // `&view` is a `*const ConstView`, matching the declared receiver.
    zfor (&view) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    g_cursor = 0;
    const value = try @spawn(alloc, byValue, .{});
    while (value.state == .yielded) @resume(value, .{});
    if (value.state.done != 21) return error.WrongByValue;
    value.free(alloc);

    g_cursor = 0;
    const pointer = try @spawn(alloc, byConstPointer, .{});
    while (pointer.state == .yielded) @resume(pointer, .{});
    if (pointer.state.done != 82) return error.WrongByConstPointer;
    pointer.free(alloc);
}
