// Expected: REJECT -- "TODO (LLVM): unsupported output constraint on result type '+r'".
//
// A (-> Type) output has no location to read from, so '+' is meaningless there. This is the
// second output-constraint site: it differs from the lvalue one in that it types the value as
// the instruction result, which is how std spells its asm.
export fn result_constraint() u32 {
    return asm ("mov $7, %%eax"
        : [r] "+r" (-> u32),
    );
}

pub fn main() void {
    std.mem.doNotOptimizeAway(result_constraint());
}

const std = @import("std");
