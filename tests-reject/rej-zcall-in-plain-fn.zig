// error: zcall is not allowed outside a zfn
// error: zfn must contain zcall or @yield
// This case carries two meaningful diagnostics and documents both (the checker matches each
// annotation against a distinct log error line; order does not matter). The first is the
// subject: zcall inside a plain fn. The second belongs to the helper zfn below, which has no
// pseudo-instruction of its own (the must-contain rule). Cascades that follow error recovery (for example
// the z lowering pseudo-instruction backstop) are deliberately not annotated.
const std = @import("std");
zfn leaf() u32 {
    return 1;
}
fn plain_b() u32 {
    return zcall leaf();
}
pub fn main() !void {
    _ = plain_b();
}
