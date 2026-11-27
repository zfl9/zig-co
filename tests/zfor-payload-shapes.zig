// The payload type is the optional's child, and nothing about it is special-cased: a zero-bit
// payload (`?void`, `?u0`), a pointer payload (`?*T`) and a nested optional (`??T`) all go through
// the same condition slot and the same unwrap. A zero-bit payload still advances the iterator; an
// inner `null` is data, not termination; a `?*T` payload hands out the pointer itself.
// Coverage: `?void` and `?u0` payloads with `|_|`; `?*T` mutation through `|x|` across the
// condition's suspension; `??u32` where the inner null is a payload value; `?noreturn` never
// yields a payload.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_data = [_]u32{ 1, 2, 3 };

const VoidIterator = struct {
    at: u32 = 0,

    zfn next(self: *VoidIterator) ?void {
        @yield();
        if (self.at == 2) return null;
        self.at += 1;
        return {};
    }
};

const ZeroIterator = struct {
    at: u32 = 0,

    zfn next(self: *ZeroIterator) ?u0 {
        @yield();
        if (self.at == 2) return null;
        self.at += 1;
        return 0;
    }
};

const PointerIterator = struct {
    at: u32 = 0,

    // The pointer names storage that outlives the call, so the body may write through it even
    // though the captured value crossed the condition's suspension.
    zfn next(self: *PointerIterator) ?*u32 {
        @yield();
        if (self.at == g_data.len) return null;
        const pointer = &g_data[self.at];
        self.at += 1;
        return pointer;
    }
};

const NestedOptional = struct {
    at: u32 = 0,

    zfn next(self: *NestedOptional) ??u32 {
        @yield();
        self.at += 1;
        return switch (self.at) {
            1 => @as(?u32, null),
            2 => @as(?u32, 7),
            else => null,
        };
    }
};

const Never = struct {
    at: u32 = 0,

    zfn next(self: *Never) ?noreturn {
        @yield();
        self.at += 1;
        return null;
    }
};

zfn shapes() u32 {
    var void_it = VoidIterator{};
    var void_runs: u32 = 0;
    zfor (&void_it) |_| {
        void_runs += 1;
    }

    var zero_it = ZeroIterator{};
    var zero_runs: u32 = 0;
    zfor (&zero_it) |_| {
        zero_runs += 1;
    }

    var pointer_it = PointerIterator{};
    var doubled: u32 = 0;
    zfor (&pointer_it) |pointer| {
        pointer.* *= 2;
        doubled += pointer.*;
    }

    var nested = NestedOptional{};
    var saw_inner_null = false;
    var saw_inner_value = false;
    zfor (&nested) |maybe| {
        if (maybe) |inner| {
            if (inner != 7) return 0xfff0;
            saw_inner_value = true;
        } else {
            saw_inner_null = true;
        }
    }
    if (!saw_inner_null or !saw_inner_value) return 0xfff1;

    var never = Never{};
    var never_ran = false;
    zfor (&never) |_| never_ran = true;
    if (never_ran) return 0xfff2;

    return void_runs * 1000 + zero_runs * 100 + doubled;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, shapes, .{});
    while (task.state == .yielded) @resume(task, {});
    // Two zero-bit payloads each, then 2 + 4 + 6 after the body doubled the pointed-to words.
    if (task.state.done != 2 * 1000 + 2 * 100 + 12) return error.WrongShapes;
    task.free(alloc);
}
