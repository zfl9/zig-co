// Expected: REJECT -- "TODO (LLVM): duplicate asm input name 'v'".
//
// The input list after the second colon shares one name map with the outputs, so an input
// repeating an earlier input is caught only in codegen. The scratch local is assigned twice
// because Sema rejects an asm operand that names a never-mutated local.
export fn dup_input(value: u32) u32 {
    var scratch: u32 = 0;
    scratch = value;
    var out: u32 = 0;
    asm volatile ("add %[v], %[v]"
        : [o] "=r" (out)
        : [v] "r" (scratch),
          [v] "r" (scratch),
    );
    return out;
}

pub fn main() void {
    std.mem.doNotOptimizeAway(dup_input(1));
}

const std = @import("std");
