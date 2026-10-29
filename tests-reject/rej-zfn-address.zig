// error: cannot take address of zfn
zfn leaf() void {
    @yield();
}
pub fn main() void {
    const p = &leaf;
    _ = p;
}
