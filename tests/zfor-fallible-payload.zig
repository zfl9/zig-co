// `next` returning `?E!T`: the optional is the loop protocol's, and the payload is an error union
// the body handles with `if`/`else` or `try` (the loop itself has no error channel).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Fallible = struct {
    at: u32 = 0,

    zfn next(self: *Fallible) ?anyerror!u32 {
        _ = @yield();
        const at = self.at;
        self.at += 1;
        return switch (at) {
            0 => 5,
            1 => error.Boom,
            2 => 7,
            else => null,
        };
    }
};

zfn sumCatch() u32 {
    var it = Fallible{};
    var total: u32 = 0;
    var errors: u32 = 0;
    zfor (&it) |result| {
        if (result) |value| {
            total += value;
        } else |err| {
            if (err != error.Boom) return 0xfffe;
            errors += 1;
        }
    }
    if (errors != 1) return 0xfffd;
    return total;
}

// The same payload shape with `try`, propagating out of a nested compositor's UserRet.
zfn sumTry() anyerror!u32 {
    var it = Fallible{};
    var total: u32 = 0;
    zfor (&it) |result| {
        total += try result;
    }
    return total;
}

zfn worker() u32 {
    const caught = zcall sumTry();
    if (caught) |_| {
        return 0xfffc;
    } else |err| {
        if (err != error.Boom) return 0xfffb;
        return zcall sumCatch();
    }
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const task = try @spawn(alloc, worker, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5 + 7) return error.WrongSum;
    task.free(alloc);
}
