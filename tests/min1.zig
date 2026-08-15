z_fn counter() void {}
pub fn main() void {
    const root = z_spawn counter();
    _ = root;
}
