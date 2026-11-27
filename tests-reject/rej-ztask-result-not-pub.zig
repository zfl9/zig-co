// error: 'Result' is not marked 'pub'
// note: declared here
// `Result` is one of the two type declarations the task head carries. Sema reads it to check the
// spawn target and the `.done` payload, while `std.ztask.Task` reads it again to build that
// payload; a private declaration would be visible to the first reader (when the z site is in the
// root file) and invisible to the second, so the head and Sema's spawn check would disagree.
// Every declaration of the contract is public or absent.
const std = @import("std");

pub const ZContext = struct {
    const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}
