// error: z_call can only be used inside a z_fn
const std = @import("std");
z_fn leaf() u32 { return 1; }
fn plain_b() u32 { return z_call leaf(); }
pub fn main() !void { _ = plain_b(); }
