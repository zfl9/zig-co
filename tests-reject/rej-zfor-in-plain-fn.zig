// error: zfor is not allowed outside a zfn
// The condition of a `zfor` is a zcall site, so the loop needs a compositor body.
fn worker() void {
    var it: u32 = 0;
    zfor (&it) |_| {}
}

pub fn main() void {}
