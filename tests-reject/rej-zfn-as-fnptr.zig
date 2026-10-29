// error: cannot convert zfn to 'fn () void'
const F = fn () void;
zfn leaf() void {
    @yield();
}
pub fn main() void {
    const x: F = leaf;
    _ = x;
}
