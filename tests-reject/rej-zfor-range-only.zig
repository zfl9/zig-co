// error: 'zfor' requires an iterator operand
// Only ranges, no non-range input: this is a plain index loop, which `for` spells.
zfn worker() u32 {
    var total: u32 = 0;
    zfor (0..3) |index| {
        total += index;
    }
    return total;
}

pub fn main() void {}
