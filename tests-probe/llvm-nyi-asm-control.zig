// Expected: PASS -- the well-formed twin of the five asm probes.
//
// Same output-plus-input shape, distinct names, a constraint that opens with '='. It passes on
// the product x86_64 backend and on the LLVM backend alike, which is what makes the five
// rejections attributable to the malformed item rather than to the shape itself.
export fn control(value: u32) u32 {
    var scratch: u32 = 0;
    scratch = value;
    var out: u32 = 0;
    asm volatile ("add %[v], %[o]"
        : [o] "=r" (out)
        : [v] "r" (scratch),
    );
    return out;
}

pub fn main() !void {
    if (control(21) != 42) return error.SnapshotViolation;
}

const std = @import("std");
