// Expect: error: cannot take address of z_fn
z_fn leaf() void {
    @yield();
}
pub fn main() void {
    const p = &leaf;
    _ = p;
}
