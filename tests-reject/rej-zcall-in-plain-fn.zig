// error: z_call outside z_fn
// The subject of this case is the second diagnostic: z_call inside a plain fn. The first
// error line belongs to the helper z_fn below (`z_fn must contain z_call or @yield`, spec
// 1.1), which is why the annotation documents a later line; the run matrix prints the first
// one plus a `[+N more error line(s)]` suffix, and work/check-reject-annotations.sh reports
// this shape as OK(later).
const std = @import("std");
z_fn leaf() u32 { return 1; }
fn plain_b() u32 { return z_call leaf(); }
pub fn main() !void { _ = plain_b(); }
