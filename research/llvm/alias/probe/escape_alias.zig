// Frame-address probe: a local's address is published through a global and read back before the
// frame slot is read again.
//
// `v` is frame-resident because `ValueRequests.classifyAllocs` places address-escaping locals
// in the frame (`address_escape` in `src/z_lowering/PointerFlow.zig`); `holder.?.* = 7` therefore
// writes the frame through a pointer loaded from memory, which is not "based on" the frame
// parameter under the LangRef rules. The two direct reads of `v` are frame-derived. Adding
// `noalias` to the frame parameter lets GVN fold the second read to the first and the program
// returns 505 instead of 507.
//
// Build: `lib` symlinks to tests/lib (the tests-probe convention); the compiler is the tree's
// stage3 build, so run from the tree root with the project cache variables. See
// research/llvm/alias/README.md for the reproduction commands.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var holder: ?*u32 = null;

zfn escape_alias() u32 {
    var v: u32 = 5;
    holder = &v;
    @yield();
    const a = v;
    holder.?.* = 7;
    const b = v;
    return a * 100 + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const t = try @spawn(alloc, escape_alias, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |rv| {
            if (rv != 507) {
                std.debug.print("got {d}, want 507\n", .{rv});
                return error.AliasFolded;
            }
        },
        else => return error.NotDone,
    }
    std.debug.print("ok\n", .{});
}
