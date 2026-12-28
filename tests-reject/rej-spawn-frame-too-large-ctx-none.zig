// error: z lowering pass could not lower this @spawn: the task head plus root frame needs 4294967296 bytes (root frame 4294967272), but the task head stores the allocation size in a u32 (maximum 4294967295)
// A spawn whose root frame cannot fit the 32-bit allocation size is refused by design: the root
// frame alone is 4294967272 bytes, and the 24-byte head pushes the allocation to 4294967296, one
// byte over `maxInt(u32)`. The refusal leaves the `z_spawn` z instruction in the body; the walk
// must still read that z instruction safely even though the context declares
// `init` (so the z instruction's `ctx_value` slot is `.none` by contract). The explicit empty
// fourth argument satisfies the mandatory constructor tuple for `init`. Before the fix the
// walker fed that `.none` to the asserting `Ref.toIndex`, so the compiler aborted instead of
// reporting the refusal in its own words.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    pub fn init(self: *@This()) void {
        _ = self;
    }
};

zfn worker() u32 {
    var big: [4_294_967_271]u8 = undefined;
    big[0] = 0; // The write keeps the local live, so its frame slot is real.
    @yield();
    return big[0];
}

zfn launcher() u32 {
    _ = @spawn(std.heap.page_allocator, worker, .{}, .{}) catch return 3;
    @yield(); // A zfn needs a suspension point; the refused spawn is not one.
    return 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, launcher, .{}, .{});
    while (root.state == .yielded) @resume(root, {});
}
