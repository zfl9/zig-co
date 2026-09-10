// Expect: error: z_fn cannot be inline
inline z_fn leaf() void {
    @yield();
}
pub fn main() void {}
