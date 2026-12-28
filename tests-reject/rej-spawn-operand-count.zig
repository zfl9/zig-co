// error: @spawn expects 3 or 4 arguments, found 2
// Whether the fourth argument is required depends on `ZContext.init`, so the builtin declares no
// fixed parameter count and AstGen accepts only 3 or 4 syntactically; the count is validated in
// its "@spawn" branch first, so the count is reported rather than something the missing argument
// would have caused further in. Sema enforces the contract-dependent arity.
const std = @import("std");

zfn idle() u32 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    const gpa = std.heap.page_allocator;
    _ = @spawn(gpa, idle);
}
