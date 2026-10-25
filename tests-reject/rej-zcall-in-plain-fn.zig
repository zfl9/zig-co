// error: z_call outside z_fn
// error: z_fn must contain z_call or @yield
// This case carries two meaningful diagnostics and documents both (the checker matches each
// annotation against a distinct log error line; order does not matter). The first is the
// subject: z_call inside a plain fn. The second belongs to the helper z_fn below, which has no
// pseudo-instruction of its own (the must-contain rule). Cascades that follow error recovery (for example
// the z_lower pseudo-instruction backstop) are deliberately not annotated.
const std = @import("std");
z_fn leaf() u32 {
    return 1;
}
fn plain_b() u32 {
    return z_call leaf();
}
pub fn main() !void {
    _ = plain_b();
}
