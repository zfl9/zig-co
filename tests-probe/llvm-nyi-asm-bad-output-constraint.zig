// Expected: REJECT -- "TODO (LLVM): unsupported output constraint on output type 'm'".
//
// An output whose constraint does not open with '=' or '+' is a malformed output; the LLVM
// backend reports it instead of accepting it. Note that the asm grammar puts the input list
// after a second colon, so writing an input here with a comma would land in this same site
// rather than the input one -- that mistake cost one injection round during this audit.
export fn bad_output_constraint() void {
    var out: u32 = 0;
    out = 1;
    asm volatile ("nop"
        : [o] "m" (out)
    );
    std.mem.doNotOptimizeAway(out);
}

pub fn main() void {
    bad_output_constraint();
}

const std = @import("std");
