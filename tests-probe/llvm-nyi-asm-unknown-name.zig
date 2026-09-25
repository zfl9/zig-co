// Expected: REJECT -- "TODO (LLVM): unknown input or output name: 'ghost'".
//
// The template renderer resolves %[name] through the same name map, and no earlier check in
// Sema or Air verifies that a referenced name was declared. The upstream comment at the site
// says the validation belongs in Sema; this probe is the evidence that it does not happen yet.
export fn unknown_name(value: u32) u32 {
    var scratch: u32 = 0;
    scratch = value;
    var out: u32 = 0;
    asm volatile ("add %[ghost], %[v]"
        : [o] "+r" (out)
        : [v] "r" (scratch),
    );
    return out;
}

pub fn main() void {
    std.mem.doNotOptimizeAway(unknown_name(1));
}

const std = @import("std");
