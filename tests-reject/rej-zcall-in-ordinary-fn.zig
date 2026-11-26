// error: zcall is not allowed outside a zfn
// error: zfn must contain zcall, zfor or @yield
// This case carries two meaningful diagnostics and documents both (the checker matches each
// annotation against a distinct log error line; order does not matter). The first is the
// subject: zcall inside an ordinary fn. The second belongs to the helper zfn below, which has no
// z instruction of its own (the must-contain rule). Cascades that follow error recovery (for example
// the z lowering z instruction backstop) are deliberately not annotated.
const std = @import("std");
zfn leaf() u32 {
    return 1;
}
fn ordinary_b() u32 {
    return zcall leaf();
}
pub fn main() !void {
    _ = ordinary_b();
}
