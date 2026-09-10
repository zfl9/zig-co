// Expect: error: cannot convert z_fn to 'fn () void'
const F = fn () void;
z_fn leaf() void {
    @yield();
}
pub fn main() void {
    const x: F = leaf;
    _ = x;
}
