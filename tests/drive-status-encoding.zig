// The two drive statuses are an ABI contract, not a naming convention: the flattening encodes
// `yielded` as 0 and `done` as 1 (a resumed call returns to the pc it stored, a finished one hands
// back the result), and `Sema.getZDriveStatusType` re-checks the declaration order by name at every
// zfn. That check is a backstop; this case is the statement of the invariant itself, so a reorder
// in `lib/std/ztask.zig` fails here first, where the reason is visible, instead of only at the
// next zfn the compiler happens to analyze.
const std = @import("std");

pub fn main() void {
    if (@intFromEnum(std.ztask.DriveStatus.yielded) != 0) @panic("DriveStatus.yielded must encode as 0");
    if (@intFromEnum(std.ztask.DriveStatus.done) != 1) @panic("DriveStatus.done must encode as 1");
}
