// Dependency module of the cross-`-M` inlining probe, ordinary-function arm. `leaf` is the control
// for the `zcall` arm: an ordinary function with the same call shape and the same cross-module edge,
// so any difference between the two arms belongs to the `zcall` lowering and not to the module
// boundary. `pub` makes it reachable from the root module without exporting it from the binary.
pub fn leaf(v: u32) u32 {
    return v * 2;
}
