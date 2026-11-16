// A fallible iterator puts the optional on the outside: `next` returns `?E!T`,
// so the optional terminates the loop and the error union is an ordinary payload
// that the body may `catch` or `try`. `for` never propagates errors by itself.
// Coverage: `catch continue` skips a bad element; `try` aborts the loop and runs
// the enclosing scope's `defer`; a terminal error is delivered as a payload and
// the iterator marks itself exhausted, so the next `next` returns null.
const assert = @import("lib/assert.zig").assert;

const Skipping = struct {
    at: u32 = 0,

    fn next(self: *Skipping) ?anyerror!u32 {
        if (self.at == 3) return null;
        const value = self.at;
        self.at += 1;
        if (value == 1) return error.Bad;
        return value;
    }
};

const Terminal = struct {
    at: u32 = 0,
    failed: bool = false,

    fn next(self: *Terminal) ?anyerror!u32 {
        if (self.failed) return null;
        if (self.at == 1) {
            self.failed = true;
            self.at += 1;
            return error.Broken;
        }
        const value = self.at;
        self.at += 1;
        return value;
    }
};

const Cleanup = struct {
    at: u32 = 0,
    deinit_calls: *u32,

    fn next(self: *Cleanup) ?anyerror!u32 {
        if (self.at == 3) return null;
        const value = self.at;
        self.at += 1;
        if (value == 1) return error.Broken;
        return value;
    }

    fn deinit(self: *Cleanup) void {
        self.deinit_calls.* += 1;
    }
};

fn abortOnError(deinit_calls: *u32) !void {
    var it = Cleanup{ .deinit_calls = deinit_calls };
    defer it.deinit();
    for (&it) |item_or_error| {
        const value = try item_or_error;
        if (value == 0) continue;
        return error.UnexpectedValue;
    }
}

pub fn main() void {
    var skipping = Skipping{};
    var sum: u32 = 0;
    var skipped: u32 = 0;
    for (&skipping) |item_or_error| {
        const value = item_or_error catch {
            skipped += 1;
            continue;
        };
        sum += value;
    }
    assert(sum == 0 + 2, @src());
    assert(skipped == 1, @src());

    var terminal = Terminal{};
    var terminal_sum: u32 = 0;
    var terminal_errors: u32 = 0;
    var terminal_else = false;
    for (&terminal) |item_or_error| {
        const value = item_or_error catch {
            terminal_errors += 1;
            continue;
        };
        terminal_sum += value;
    } else terminal_else = true;
    assert(terminal_sum == 0, @src());
    assert(terminal_errors == 1, @src());
    assert(terminal_else, @src());

    var deinit_calls: u32 = 0;
    if (abortOnError(&deinit_calls)) |_| {
        assert(false, @src());
    } else |err| {
        assert(err == error.Broken, @src());
    }
    assert(deinit_calls == 1, @src());
}
