// Staged control: a zero-bit operand labeled switch in an ordinary function, with no z-dialect
// involvement. The AIR keeps the operand at runtime -- a labeled switch cannot be resolved at
// comptime -- and `airSwitchBr` plans its jump table on two premises the shape violates: that the
// operand has runtime bits (`void` fails its tag test, a zero-bit enum or int reaches
// `Builder.intType(0)`), and that the case list is non-empty (`switchCaseItemRange` unwraps a null
// range). The z pass folds such an operand into the first item-carrying case instead
// (`tests/zst-loop-switch-*`), so this file keeps the difference between "the pass invented the
// crash" and "the shape was already fatal" checkable.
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
