// [tests-bug] SYM-ZERO recurrence (cases 1-3 after V73): generic method calls across segments.
// `std.crypto.random.int(u32)` (a generic method with a comptime type parameter) --
// a const binding inside a z_fn across a suspend -> the collection and type inference lack the
// generic field_call shape
// -> the guard rejects -> body analysis fails -> a half-built NAV -> symtab assert crash.
// Same family: arena-alloc (allocator().alloc, generic), split-iterator
// (splitScalar, a generic iterator, plus it.next()).
// V74 rewrite (var explicit-type spill) graduated; after Phase E types always come from the probe table.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// V74 rewrite (var explicit-type spill): std.crypto.random.int, a generic method,
// across a suspend (a random value -- range assertion). Expect: 0..999.

z_fn job() u32 {
    var r: u32 = std.crypto.random.int(u32);
    _ = &r;
    _ = @yield();
    return r % 1000;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got >= 1000) {
        std.debug.print("FAIL crypto-random-cross: got {d} want <1000\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok crypto-random-cross: {d}\n", .{got});
}

