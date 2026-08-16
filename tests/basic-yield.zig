z_fn counter() void {
    @yield();
}
pub fn main() void {
    const root = z_spawn counter();
    _ = root;
}
