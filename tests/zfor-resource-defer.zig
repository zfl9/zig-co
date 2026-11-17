// A resource-owning iterator is cleaned up by an explicit block-scoped `defer`, not by the loop:
// the defer runs exactly once on exhaustion, on `break`, and on an early `return`.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_freed: u32 = 0;

const Resource = struct {
    left: u32,

    zfn next(self: *Resource) ?u32 {
        _ = @yield();
        if (self.left == 0) return null;
        self.left -= 1;
        return self.left;
    }

    fn deinit(self: *Resource) void {
        _ = self;
        g_freed += 1;
    }
};

zfn exhausted() u32 {
    var total: u32 = 0;
    {
        var it = Resource{ .left = 3 };
        defer it.deinit();
        zfor (&it) |value| {
            total += value;
        }
    }
    return total;
}

zfn broken() u32 {
    var seen: u32 = 0;
    {
        var it = Resource{ .left = 3 };
        defer it.deinit();
        zfor (&it) |value| {
            seen = value;
            break;
        }
    }
    return seen;
}

zfn earlyReturn(stop: bool) u32 {
    {
        var it = Resource{ .left = 3 };
        defer it.deinit();
        zfor (&it) |value| {
            if (stop and value == 1) return 0xffff;
        }
    }
    return 0;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const done = try @spawn(alloc, exhausted, .{});
    while (done.state == .yielded) @resume(done, .{});
    // 0 + 1 + 2, and one cleanup.
    if (done.state.done != 3) return error.WrongExhausted;
    if (g_freed != 1) return error.FreedOnExhaustion;
    done.free(alloc);

    g_freed = 0;
    const broke = try @spawn(alloc, broken, .{});
    while (broke.state == .yielded) @resume(broke, .{});
    if (broke.state.done != 2) return error.WrongBroken;
    if (g_freed != 1) return error.FreedOnBreak;
    broke.free(alloc);

    g_freed = 0;
    const returned = try @spawn(alloc, earlyReturn, .{true});
    while (returned.state == .yielded) @resume(returned, .{});
    if (returned.state.done != 0xffff) return error.WrongEarlyReturn;
    if (g_freed != 1) return error.FreedOnReturn;
    returned.free(alloc);
}
