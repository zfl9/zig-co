// The iterator protocol is defined by the optional, not by the payload's size.
// A `?void` or `?u0` payload still terminates through null and still advances the
// iterator; the payload slot holds a zero-bit optional.
// Coverage: `?void` and `?u0` payloads with a named capture and with `|_|`.
const assert = @import("lib/assert.zig").assert;

const VoidIterator = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?void {
        if (self.at == 2) return null;
        self.at += 1;
        return {};
    }
};

const ZeroIterator = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u0 {
        if (self.at == 2) return null;
        self.at += 1;
        return 0;
    }
};

pub fn main() void {
    var void_count: u32 = 0;
    for (VoidIterator{}) |value| {
        _ = value;
        void_count += 1;
    }
    assert(void_count == 2, @src());

    var zero_count: u32 = 0;
    for (ZeroIterator{}) |value| {
        assert(value == 0, @src());
        zero_count += 1;
    }
    assert(zero_count == 2, @src());

    var discard_count: u32 = 0;
    for (ZeroIterator{}) |_| discard_count += 1;
    assert(discard_count == 2, @src());
}
