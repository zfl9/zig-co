// Single-valued types that still have runtime bits stay legal inline-assembly operands:
// `?void` has a null/non-null tag and `enum(u8) { only }` has an explicit u8 tag. The zero-bit
// rejection must not widen to `typeHasOnePossibleValue`. Expect: 1.
const One = enum(u8) { only };

fn run(opt: ?void, one: One) u32 {
    asm volatile (""
        :
        : [opt] "r" (opt),
          [one] "r" (one),
    );
    if (@intFromEnum(one) != 0) return 0xdead;
    return 1;
}

pub fn main() void {
    const got = run(null, .only);
    if (got != 1) @panic("asm-one-value-runtime-bits: want 1");
}
