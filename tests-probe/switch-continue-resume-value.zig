const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// The dispatch plus a resume value read after a further suspension: the value needs the frame slot
// the rejoin arm fills, so the first rewrite walk to meet the dispatch is the one that redirects
// reads of that slot. Staged for the same lowering; must PASS with the assertion below once it
// lands.
z_fn machine() u32 {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    const v = @yield();
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    var n: u32 = 0;
    while (root.state == .yielded) {
        n += 1;
        // The read after the second yield must see this drive's argument.
        @resume(root, if (n == 2) 41 else 7);
    }
    // 1 resumed with 7, then with 41: the returned value is the last one delivered.
    if (root.state.done != 41) return error.SnapshotViolation;
}
