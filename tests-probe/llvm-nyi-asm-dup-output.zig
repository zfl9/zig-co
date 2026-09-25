// Expected: REJECT -- "TODO (LLVM): duplicate asm output name 'x'".
//
// Sema lowers an asm item list without checking the constraint text or the symbolic names,
// so a repeated output name reaches the LLVM backend untouched. The second colon opens the
// input list, so both entries here really are outputs. This probe pins the site at
// codegen/llvm.zig airAssembly; the product x86_64 backend has its own path and never calls it.
export fn dup_output() u32 {
    var first: u32 = 0;
    var second: u32 = 0;
    asm volatile ("mov $1, %[x]\n\tmov $2, %[x]"
        : [x] "=r" (first),
          [x] "=r" (second),
    );
    return first + second;
}

pub fn main() void {
    std.mem.doNotOptimizeAway(dup_output());
}

const std = @import("std");
