// error: z lowering pass could not lower this zfn: control-flow nesting deeper than 1024 levels is not supported
// The pass walks a body and its containers recursively, so the nesting it accepts is a stated limit
// rather than an open-ended shape: past `max_body_nesting` it refuses the function by name instead
// of recursing until the stack gives out. The bodies have to be runtime control flow -- a comptime
// `if (true)` folds into its parent and never becomes a container -- so the condition reads a value
// the suspension produced.
// The 1,100 levels are generated, one `if` per level: one over the limit is the whole point, and
// nothing else in the file is interesting to read.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = u32;
};
zfn deep() void {
    const r = @yield();
    const c = (r & 1) == 1;
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
    if (c) {
        _ = @yield();
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), deep, .{});
    _ = t;
}
