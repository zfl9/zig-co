// The same `for` body is analyzed once per generic instantiation; the loop state
// table is per analysis, so two payload types must not share iterator state.
// Coverage: u8 and u64 instances at runtime, plus one instance evaluated at
// comptime.
const assert = @import("lib/assert.zig").assert;

fn Counter(comptime T: type) type {
    return struct {
        end: T,
        at: T = 0,

        fn next(self: *@This()) ?T {
            if (self.at == self.end) return null;
            const value = self.at;
            self.at += 1;
            return value;
        }
    };
}

fn sum(comptime T: type, end: T) T {
    var it = Counter(T){ .end = end };
    var total: T = 0;
    for (&it) |value| total += value;
    return total;
}

pub fn main() void {
    assert(sum(u8, 3) == 0 + 1 + 2, @src());
    assert(sum(u64, 5) == 0 + 1 + 2 + 3 + 4, @src());

    comptime {
        if (sum(u8, 4) != 0 + 1 + 2 + 3) @compileError("generic instantiation at comptime");
    }
}
