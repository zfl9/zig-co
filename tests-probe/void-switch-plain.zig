// Staged control: the same void-operand labeled switch in a plain function, with no z-dialect
// involvement at all. It crashes the backend on its own (`airSwitchBr` reaches its void-operand
// guard), and the pristine system Zig of the same version crashes on it too, so the shape itself is
// broken upstream rather than by the flattening. Kept next to the zfn probe so the difference
// between "the pass invented this crash" and "the shape was already fatal" stays checkable.
fn machine() u32 {
    var n: u32 = 0;
    sw: switch (@as(void, {})) {
        else => {
            if (n >= 1) break :sw;
            n += 1;
            continue :sw {};
        },
    }
    return n;
}

pub fn main() void {
    if (machine() != 1) @panic("want 1");
}
