// error: 'Result' is not marked 'pub'
// note: declared here
// `Result` is one of the two type declarations the task head carries. Sema reads it to check the
// spawn target and derives from it the `.done` payload type it hands to `std.co.Task`. A private
// declaration would be visible to a z site in the root file and invisible to one in an imported
// file, so validity would depend on where the z construct sits. Every declaration of the contract
// is public or absent.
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
